/// One linear equation in the interior track boundaries: coefficients · x = constant.
#[derive(Clone, Debug)]
pub(crate) struct Equation {
    pub coefficients: Vec<f64>,
    pub constant: f64,
}

pub(crate) fn dot(a: &[f64], b: &[f64]) -> f64 {
    a.iter().zip(b).fold(0.0, |sum, (x, y)| sum + x * y)
}

impl Equation {
    pub fn new(unknowns: usize) -> Self {
        Equation { coefficients: vec![0.0; unknowns], constant: 0.0 }
    }

    /// Adds `value` × (boundary `edge` of `n` tracks). The outer boundaries
    /// are the constants 0 and 1, not unknowns. `offset` is where that
    /// axis's boundaries start among the unknowns.
    pub fn add(&mut self, value: f64, edge: i64, n: usize, offset: usize) {
        if edge == n as i64 {
            self.constant -= value;
        } else if edge > 0 && edge < n as i64 {
            self.coefficients[offset + edge as usize - 1] += value;
        }
    }

    /// The point nearest `x` that satisfies every equation, or `None` if they
    /// contradict each other. Equations that repeat others are ignored.
    pub fn nearest(x: &[f64], equations: &[Equation]) -> Option<Vec<f64>> {
        let tolerance = 1e-9;
        // Keep an independent set: reduce each equation by those kept so far.
        let mut kept: Vec<&Equation> = Vec::new(); // original form
        let mut reduced: Vec<Equation> = Vec::new(); // row-echelon form, for the independence test
        let mut pivots: Vec<usize> = Vec::new();
        for equation in equations {
            let mut row = equation.clone();
            for (other, &pivot) in reduced.iter().zip(&pivots) {
                if row.coefficients[pivot].abs() > 0.0 {
                    let factor = row.coefficients[pivot] / other.coefficients[pivot];
                    for i in 0..row.coefficients.len() {
                        row.coefficients[i] -= factor * other.coefficients[i];
                    }
                    row.constant -= factor * other.constant;
                }
            }
            // The first of the largest coefficients.
            let mut pivot: Option<usize> = None;
            for i in 0..row.coefficients.len() {
                match pivot {
                    Some(best) if row.coefficients[best].abs() >= row.coefficients[i].abs() => {}
                    _ => pivot = Some(i),
                }
            }
            match pivot {
                Some(pivot) if row.coefficients[pivot].abs() > tolerance => {
                    kept.push(equation);
                    reduced.push(row);
                    pivots.push(pivot);
                }
                _ => {
                    if row.constant.abs() > tolerance {
                        return None; // 0 = something: contradiction
                    }
                }
            }
        }
        if kept.is_empty() {
            return Some(x.to_vec());
        }

        // x' = x − Aᵀy, where (A Aᵀ) y = A x − b.
        let m = kept.len();
        let mut matrix: Vec<Vec<f64>> =
            (0..m).map(|i| (0..m).map(|j| dot(&kept[i].coefficients, &kept[j].coefficients)).collect()).collect();
        let mut rhs: Vec<f64> = kept.iter().map(|e| dot(&e.coefficients, x) - e.constant).collect();
        for column in 0..m {
            // Gaussian elimination with partial pivoting
            let mut best = column;
            for row in column..m {
                if matrix[best][column].abs() < matrix[row][column].abs() {
                    best = row;
                }
            }
            if matrix[best][column].abs() <= 1e-12 {
                return None;
            }
            matrix.swap(column, best);
            rhs.swap(column, best);
            for row in (column + 1)..m {
                let factor = matrix[row][column] / matrix[column][column];
                for k in column..m {
                    matrix[row][k] -= factor * matrix[column][k];
                }
                rhs[row] -= factor * rhs[column];
            }
        }
        let mut y = vec![0.0; m];
        for row in (0..m).rev() {
            let mut sum = rhs[row];
            for k in (row + 1)..m {
                sum -= matrix[row][k] * y[k];
            }
            y[row] = sum / matrix[row][row];
        }
        let mut result = x.to_vec();
        for (equation, multiplier) in kept.iter().zip(&y) {
            for i in 0..result.len() {
                result[i] -= equation.coefficients[i] * multiplier;
            }
        }
        Some(result)
    }
}
