/// True when version `a` is later than `b`, comparing the dotted numbers one
/// by one ("0.10.0" is later than "0.9.2"; a leading "v" is ignored; a
/// missing part counts as 0). Anything that is not a number counts as 0.
pub fn is_newer(a: &str, b: &str) -> bool {
    fn parts(version: &str) -> Vec<u64> {
        version.trim_start_matches(['v', 'V']).split('.').filter(|p| !p.is_empty()).map(|p| p.parse().unwrap_or(0)).collect()
    }
    let (x, y) = (parts(a), parts(b));
    for index in 0..x.len().max(y.len()) {
        let (left, right) = (x.get(index).copied().unwrap_or(0), y.get(index).copied().unwrap_or(0));
        if left != right {
            return left > right;
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::is_newer;

    #[test]
    fn versions_compare_number_by_number() {
        assert!(is_newer("0.10.0", "0.9.2"));
        assert!(is_newer("v1.0", "0.99.99"));
        assert!(!is_newer("0.9.2", "0.10.0"));
        assert!(!is_newer("1.0", "1.0.0"));
        assert!(is_newer("1.0.1", "1.0"));
        assert!(!is_newer("nonsense", "0.0.0"));
    }
}
