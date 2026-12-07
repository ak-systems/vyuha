import CoreGraphics
import Foundation

/// A rectangle of grid cells that a window can be dropped on.
public struct Zone: Codable, Equatable, Hashable {
    public var column: Int
    public var row: Int
    public var columnSpan: Int
    public var rowSpan: Int

    public init(column: Int, row: Int, columnSpan: Int = 1, rowSpan: Int = 1) {
        self.column = column
        self.row = row
        self.columnSpan = columnSpan
        self.rowSpan = rowSpan
    }

    public var columns: Range<Int> { column..<(column + columnSpan) }
    public var rows: Range<Int> { row..<(row + rowSpan) }

    public func contains(column: Int, row: Int) -> Bool {
        columns.contains(column) && rows.contains(row)
    }

    /// The tracks the zone covers along one axis.
    public func span(_ axis: Axis) -> Span {
        axis == .width ? Span(start: column, length: columnSpan) : Span(start: row, length: rowSpan)
    }
}

public enum Axis: String, Codable, Hashable {
    case width, height
}

/// A run of adjacent columns or rows.
public struct Span: Codable, Equatable, Hashable {
    public var start: Int
    public var length: Int
    public var end: Int { start + length }
}

/// "These tracks together are as wide (or tall) as those." Set from a zone
/// (`a`) to another zone (`b`), and holds both ways.
public struct SizeConstraint: Codable, Equatable, Hashable {
    public var axis: Axis
    public var a: Span
    public var b: Span
}

/// A named arrangement of zones: column and row tracks with relative sizes,
/// and zones that each cover one cell or a rectangle of merged cells.
/// Rows are numbered from the top.
public struct Layout: Codable, Equatable, Identifiable {
    public static let maxColumns = 6
    public static let maxRows = 4
    /// The smallest a track may become, as a fraction of the screen.
    public static let minTrack = 0.08
    /// The drop target is the centre of each zone: this fraction of its width
    /// and height. Dropping outside every target moves the window normally.
    public static let padFraction: CGFloat = 0.5

    public var id: UUID
    public var name: String
    /// Track sizes as fractions of the whole; each list sums to 1.
    public private(set) var columns: [Double]
    public private(set) var rows: [Double]
    /// Covers every cell exactly once, in reading order.
    public private(set) var zones: [Zone]
    /// Keep the left and right (top and bottom) tracks the same size.
    public private(set) var mirrorColumns: Bool
    public private(set) var mirrorRows: Bool
    /// Zones held to the same width or height as another. The track sizes
    /// always satisfy every one of these, and the mirror switches.
    public private(set) var constraints: [SizeConstraint]

    public init(id: UUID = UUID(), name: String, columns: [Double], rows: [Double], zones: [Zone]? = nil,
                mirrorColumns: Bool = false, mirrorRows: Bool = false) {
        self.id = id
        self.name = name
        self.columns = Self.normalised(columns)
        self.rows = Self.normalised(rows)
        self.zones = Self.sorted(zones ?? Self.cells(columns: columns.count, rows: rows.count))
        self.mirrorColumns = mirrorColumns
        self.mirrorRows = mirrorRows
        self.constraints = []
    }

    /// Equal columns and rows, one zone per cell.
    public init(name: String, columns: Int, rows: Int) {
        self.init(name: name, columns: Array(repeating: 1, count: columns), rows: Array(repeating: 1, count: rows))
    }

    /// Files written before constraints existed have no such key.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        columns = try container.decode([Double].self, forKey: .columns)
        rows = try container.decode([Double].self, forKey: .rows)
        zones = try container.decode([Zone].self, forKey: .zones)
        mirrorColumns = try container.decode(Bool.self, forKey: .mirrorColumns)
        mirrorRows = try container.decode(Bool.self, forKey: .mirrorRows)
        constraints = try container.decodeIfPresent([SizeConstraint].self, forKey: .constraints) ?? []
    }

    // MARK: Geometry

    /// Track boundaries as fractions from the left: 0, …, 1.
    public var columnEdges: [Double] { Self.edges(columns) }
    /// Track boundaries as fractions from the top: 0, …, 1.
    public var rowEdges: [Double] { Self.edges(rows) }

    /// The zone in a unit square, y-down (for drawing a preview).
    public func unitRect(of zone: Zone) -> CGRect {
        let xs = columnEdges, ys = rowEdges
        return CGRect(x: xs[zone.column], y: ys[zone.row],
                      width: xs[zone.column + zone.columnSpan] - xs[zone.column],
                      height: ys[zone.row + zone.rowSpan] - ys[zone.row])
    }

    /// The zone in `area`, which is y-up (Cocoa). Track boundaries are rounded
    /// to whole points from the area's edges, so the zones tile it exactly.
    public func frame(of zone: Zone, in area: CGRect) -> CGRect {
        let xs = columnEdges, ys = rowEdges
        let left = (area.width * xs[zone.column]).rounded()
        let right = (area.width * xs[zone.column + zone.columnSpan]).rounded()
        let top = (area.height * ys[zone.row]).rounded()
        let bottom = (area.height * ys[zone.row + zone.rowSpan]).rounded()
        return CGRect(x: area.minX + left, y: area.maxY - bottom, width: right - left, height: bottom - top)
    }

    public func pad(of zone: Zone, in area: CGRect) -> CGRect {
        let f = frame(of: zone, in: area)
        let inset = (1 - Self.padFraction) / 2
        return f.insetBy(dx: f.width * inset, dy: f.height * inset)
    }

    /// The zone whose drop target contains `point`, if any.
    public func zoneIndex(at point: CGPoint, in area: CGRect) -> Int? {
        zones.firstIndex { pad(of: $0, in: area).contains(point) }
    }

    public func zoneIndex(column: Int, row: Int) -> Int? {
        zones.firstIndex { $0.contains(column: column, row: row) }
    }

    /// The cell under a point of the unit square (y-down), clamped to the grid.
    public func cell(atUnit point: CGPoint) -> (column: Int, row: Int) {
        (Self.track(at: point.x, edges: columnEdges), Self.track(at: point.y, edges: rowEdges))
    }

    // MARK: Editing

    public mutating func setColumnCount(_ count: Int) {
        columns = Self.resized(columns, to: min(max(count, 1), Self.maxColumns))
        refit()
        settle(.width)
    }

    public mutating func setRowCount(_ count: Int) {
        rows = Self.resized(rows, to: min(max(count, 1), Self.maxRows))
        refit()
        settle(.height)
    }

    /// Moves the boundary after column `index` to `position` (a fraction from
    /// the left). Other boundaries move only as far as the mirror switch and
    /// the constraints make them, and the move stops where a track would
    /// become too small. A boundary they pin in place does not move.
    public mutating func moveColumnDivider(_ index: Int, to position: Double) {
        columns = moved(columns, axis: .width, divider: index, to: position) ?? columns
    }

    public mutating func moveRowDivider(_ index: Int, to position: Double) {
        rows = moved(rows, axis: .height, divider: index, to: position) ?? rows
    }

    public mutating func setMirrorColumns(_ on: Bool) {
        mirrorColumns = on
        settle(.width)
    }

    public mutating func setMirrorRows(_ on: Bool) {
        mirrorRows = on
        settle(.height)
    }

    /// Equal tracks, as far as the constraints allow.
    public mutating func equalise() {
        columns = Self.normalised(Array(repeating: 1, count: columns.count))
        rows = Self.normalised(Array(repeating: 1, count: rows.count))
        settle(.width)
        settle(.height)
    }

    /// Merges everything between two cells into one zone. The merged
    /// rectangle grows to take in whole any zone it would otherwise cut.
    public mutating func merge(from a: (column: Int, row: Int), to b: (column: Int, row: Int)) {
        var columnRange = min(a.column, b.column)...max(a.column, b.column)
        var rowRange = min(a.row, b.row)...max(a.row, b.row)
        var grew = true
        while grew {
            grew = false
            for zone in zones where zone.columns.overlaps(columnRange) && zone.rows.overlaps(rowRange) {
                let c = min(columnRange.lowerBound, zone.column)...max(columnRange.upperBound, zone.columns.upperBound - 1)
                let r = min(rowRange.lowerBound, zone.row)...max(rowRange.upperBound, zone.rows.upperBound - 1)
                if c != columnRange || r != rowRange {
                    columnRange = c
                    rowRange = r
                    grew = true
                }
            }
        }
        zones.removeAll { $0.columns.overlaps(columnRange) && $0.rows.overlaps(rowRange) }
        zones.append(Zone(column: columnRange.lowerBound, row: rowRange.lowerBound,
                          columnSpan: columnRange.count, rowSpan: rowRange.count))
        zones = Self.sorted(zones)
        pruneConstraints()
    }

    /// Splits a merged zone back into its cells.
    public mutating func split(_ zone: Zone) {
        guard let index = zones.firstIndex(of: zone) else { return }
        zones.remove(at: index)
        for row in zone.rows {
            for column in zone.columns {
                zones.append(Zone(column: column, row: row))
            }
        }
        zones = Self.sorted(zones)
        pruneConstraints()
    }

    // MARK: Constraints

    /// Holds `zone` to the same width (or height) as `other`, replacing any
    /// zone it was held to before; `nil` frees it. The tracks move the least
    /// they can to make it so. Returns false, changing nothing, when the two
    /// cannot be equal: one lies inside the other, it contradicts another
    /// constraint, or a track would have to become too small.
    @discardableResult
    public mutating func setSameSize(_ zone: Zone, as other: Zone?, axis: Axis) -> Bool {
        guard zones.contains(zone) else { return false }
        var trial = self
        trial.constraints.removeAll { $0.axis == axis && $0.a == zone.span(axis) }
        if let other {
            guard zones.contains(other), other.span(axis) != zone.span(axis) else { return false }
            trial.constraints.append(SizeConstraint(axis: axis, a: zone.span(axis), b: other.span(axis)))
            guard let solved = trial.solved(axis) else { return false }
            trial.setTracks(solved, axis)
        }
        self = trial
        return true
    }

    /// The zone that `zone` was set to match on this axis, if any.
    public func target(of zone: Zone, axis: Axis) -> Zone? {
        guard let constraint = constraints.first(where: { $0.axis == axis && $0.a == zone.span(axis) }) else { return nil }
        return zones.first { $0.span(axis) == constraint.b }
    }

    /// Every zone held to the same size as `zone` on this axis, whichever of
    /// the two the constraint was set from.
    public func linked(to zone: Zone, axis: Axis) -> [Zone] {
        let span = zone.span(axis)
        let spans = constraints.filter { $0.axis == axis }.compactMap { c -> Span? in
            c.a == span ? c.b : (c.b == span ? c.a : nil)
        }
        return zones.filter { spans.contains($0.span(axis)) }
    }

    /// The zones `zone` could be held equal to on this axis: those covering
    /// different tracks, for which the result is possible.
    public func candidates(for zone: Zone, axis: Axis) -> [Zone] {
        var seen = Set<Span>()
        return zones.filter { other in
            let span = other.span(axis)
            guard span != zone.span(axis), seen.insert(span).inserted else { return false }
            var trial = self
            return trial.setSameSize(zone, as: other, axis: axis)
        }
    }

    /// True when the tracks are sane, the zones cover every cell exactly
    /// once, and the constraints name tracks that exist. Checked on anything
    /// read from disk.
    public var isValid: Bool {
        guard (1...Self.maxColumns).contains(columns.count), (1...Self.maxRows).contains(rows.count),
              columns.allSatisfy({ $0 > 0 && $0.isFinite }), rows.allSatisfy({ $0 > 0 && $0.isFinite }),
              abs(columns.reduce(0, +) - 1) < 1e-6, abs(rows.reduce(0, +) - 1) < 1e-6 else { return false }
        var covered = Set<Int>()
        for zone in zones {
            guard zone.columnSpan >= 1, zone.rowSpan >= 1, zone.column >= 0, zone.row >= 0,
                  zone.columns.upperBound <= columns.count, zone.rows.upperBound <= rows.count else { return false }
            for row in zone.rows {
                for column in zone.columns where !covered.insert(row * columns.count + column).inserted {
                    return false
                }
            }
        }
        guard covered.count == columns.count * rows.count else { return false }
        return constraints.allSatisfy { constraint in
            let count = constraint.axis == .width ? columns.count : rows.count
            return [constraint.a, constraint.b].allSatisfy { $0.start >= 0 && $0.length >= 1 && $0.end <= count }
        }
    }

    // MARK: Solving
    //
    // Everything is done on the interior track boundaries x₁ … xₙ₋₁ (the
    // outer two are fixed at 0 and 1). Mirroring and "same size" are linear
    // equations in them, and a change is the smallest move of the boundaries
    // that satisfies the equations: a boundary nothing ties down stays where
    // it is, which is how a splitter is expected to behave.

    private func tracks(_ axis: Axis) -> [Double] { axis == .width ? columns : rows }

    private mutating func setTracks(_ tracks: [Double], _ axis: Axis) {
        if axis == .width { columns = tracks } else { rows = tracks }
    }

    /// The equations the boundaries of one axis must satisfy.
    private func equations(_ axis: Axis) -> [Equation] {
        let n = tracks(axis).count
        var result: [Equation] = []
        if axis == .width ? mirrorColumns : mirrorRows {
            for k in 1..<max(n, 1) where k <= n - k {
                var equation = Equation(unknowns: n - 1) // x_k + x_(n-k) = 1
                equation.add(1, atEdge: k, of: n)
                equation.add(1, atEdge: n - k, of: n)
                equation.constant += 1
                result.append(equation)
            }
        }
        for constraint in constraints where constraint.axis == axis {
            var equation = Equation(unknowns: n - 1) // (a.end - a.start) - (b.end - b.start) = 0
            equation.add(1, atEdge: constraint.a.end, of: n)
            equation.add(-1, atEdge: constraint.a.start, of: n)
            equation.add(-1, atEdge: constraint.b.end, of: n)
            equation.add(1, atEdge: constraint.b.start, of: n)
            result.append(equation)
        }
        return result
    }

    /// The tracks after the smallest move that satisfies the axis's
    /// equations, or nil if they contradict each other or a track would be
    /// smaller than the minimum.
    private func solved(_ axis: Axis) -> [Double]? {
        let current = tracks(axis)
        let interior = Array(Self.edges(current).dropFirst().dropLast())
        guard let moved = Equation.nearest(to: interior, satisfying: equations(axis)) else { return nil }
        let result = Self.widths(interior: moved)
        return result.allSatisfy { $0 >= Self.minTrack - 1e-9 } ? result : nil
    }

    /// Brings one axis back in line after a change. If the constraints can no
    /// longer be met they are dropped, then the mirror switch, and as a last
    /// resort the tracks are made equal: the layout is never left broken.
    private mutating func settle(_ axis: Axis) {
        pruneConstraints()
        if let tracks = solved(axis) { return setTracks(tracks, axis) }
        constraints.removeAll { $0.axis == axis }
        if let tracks = solved(axis) { return setTracks(tracks, axis) }
        setTracks(Self.normalised(Array(repeating: 1, count: tracks(axis).count)), axis)
    }

    private func moved(_ weights: [Double], axis: Axis, divider: Int, to position: Double) -> [Double]? {
        let n = weights.count
        guard (0..<(n - 1)).contains(divider) else { return nil }
        let old = Array(Self.edges(weights).dropFirst().dropLast())

        var pin = Equation(unknowns: n - 1)
        pin.coefficients[divider] = 1
        pin.constant = min(max(position, 0), 1)
        guard let target = Equation.nearest(to: old, satisfying: equations(axis) + [pin]) else { return nil }

        // The boundaries move in a straight line from old to target, so each
        // track's size is linear along the way: stop at the first one to
        // reach the minimum.
        let before = Self.widths(interior: old), after = Self.widths(interior: target)
        var step = 1.0
        for (a, b) in zip(before, after) where b < Self.minTrack && b < a {
            step = min(step, max(0, (a - Self.minTrack) / (a - b)))
        }
        guard step > 0 else { return nil }
        return Self.widths(interior: zip(old, target).map { $0 + step * ($1 - $0) })
    }

    /// Constraints follow zones: one whose tracks no longer match a zone (it
    /// was merged, split or its tracks removed) is dropped rather than left
    /// to act unseen.
    private mutating func pruneConstraints() {
        constraints.removeAll { constraint in
            let spans = Set(zones.map { $0.span(constraint.axis) })
            return constraint.a == constraint.b || !spans.contains(constraint.a) || !spans.contains(constraint.b)
        }
    }

    // MARK: Internals

    /// After the track counts change: clip zones to the grid, drop those now
    /// outside it, and give every uncovered cell its own zone.
    private mutating func refit() {
        var kept: [Zone] = []
        for var zone in zones where zone.column < columns.count && zone.row < rows.count {
            zone.columnSpan = min(zone.columnSpan, columns.count - zone.column)
            zone.rowSpan = min(zone.rowSpan, rows.count - zone.row)
            kept.append(zone)
        }
        for row in 0..<rows.count {
            for column in 0..<columns.count where !kept.contains(where: { $0.contains(column: column, row: row) }) {
                kept.append(Zone(column: column, row: row))
            }
        }
        zones = Self.sorted(kept)
    }

    private static func cells(columns: Int, rows: Int) -> [Zone] {
        (0..<rows).flatMap { row in (0..<columns).map { Zone(column: $0, row: row) } }
    }

    private static func sorted(_ zones: [Zone]) -> [Zone] {
        zones.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
    }

    private static func normalised(_ weights: [Double]) -> [Double] {
        let total = weights.reduce(0, +)
        return weights.map { $0 / total }
    }

    private static func edges(_ weights: [Double]) -> [Double] {
        var edges = [0.0]
        for weight in weights { edges.append(edges[edges.count - 1] + weight) }
        edges[edges.count - 1] = 1
        return edges
    }

    private static func widths(interior: [Double]) -> [Double] {
        let edges = [0.0] + interior + [1.0]
        return (0..<(edges.count - 1)).map { edges[$0 + 1] - edges[$0] }
    }

    private static func track(at position: CGFloat, edges: [Double]) -> Int {
        let index = edges.dropFirst().firstIndex { Double(position) < $0 } ?? edges.count - 1
        return min(max(index - 1, 0), edges.count - 2)
    }

    private static func resized(_ weights: [Double], to count: Int) -> [Double] {
        var result = Array(weights.prefix(count))
        let mean = weights.reduce(0, +) / Double(weights.count)
        while result.count < count { result.append(mean) }
        return normalised(result)
    }
}

/// One linear equation in the interior track boundaries: coefficients · x = constant.
struct Equation {
    var coefficients: [Double]
    var constant = 0.0

    init(unknowns: Int) {
        coefficients = Array(repeating: 0, count: max(unknowns, 0))
    }

    /// Adds `value` × (boundary `edge` of `n` tracks). The outer boundaries
    /// are the constants 0 and 1, not unknowns.
    mutating func add(_ value: Double, atEdge edge: Int, of n: Int) {
        if edge == n {
            constant -= value
        } else if edge > 0 {
            coefficients[edge - 1] += value
        }
    }

    /// The point nearest `x` that satisfies every equation, or nil if they
    /// contradict each other. Equations that repeat others are ignored.
    static func nearest(to x: [Double], satisfying equations: [Equation]) -> [Double]? {
        let tolerance = 1e-9
        // Keep an independent set: reduce each equation by those kept so far.
        var kept: [Equation] = []     // original form
        var reduced: [Equation] = []  // row-echelon form, for the independence test
        var pivots: [Int] = []
        for equation in equations {
            var row = equation
            for (other, pivot) in zip(reduced, pivots) where abs(row.coefficients[pivot]) > 0 {
                let factor = row.coefficients[pivot] / other.coefficients[pivot]
                for i in row.coefficients.indices { row.coefficients[i] -= factor * other.coefficients[i] }
                row.constant -= factor * other.constant
            }
            guard let pivot = row.coefficients.indices.max(by: { abs(row.coefficients[$0]) < abs(row.coefficients[$1]) }),
                  abs(row.coefficients[pivot]) > tolerance else {
                if abs(row.constant) > tolerance { return nil } // 0 = something: contradiction
                continue
            }
            kept.append(equation)
            reduced.append(row)
            pivots.append(pivot)
        }
        guard !kept.isEmpty else { return x }

        // x' = x − Aᵀy, where (A Aᵀ) y = A x − b.
        let m = kept.count
        var matrix = (0..<m).map { i in
            (0..<m).map { j in zip(kept[i].coefficients, kept[j].coefficients).reduce(0) { $0 + $1.0 * $1.1 } }
        }
        var rhs = kept.map { zip($0.coefficients, x).reduce(0) { $0 + $1.0 * $1.1 } - $0.constant }
        for column in 0..<m { // Gaussian elimination with partial pivoting
            let best = (column..<m).max { abs(matrix[$0][column]) < abs(matrix[$1][column]) }!
            guard abs(matrix[best][column]) > 1e-12 else { return nil }
            matrix.swapAt(column, best)
            rhs.swapAt(column, best)
            for row in (column + 1)..<m {
                let factor = matrix[row][column] / matrix[column][column]
                for k in column..<m { matrix[row][k] -= factor * matrix[column][k] }
                rhs[row] -= factor * rhs[column]
            }
        }
        var y = Array(repeating: 0.0, count: m)
        for row in stride(from: m - 1, through: 0, by: -1) {
            var sum = rhs[row]
            for k in (row + 1)..<m { sum -= matrix[row][k] * y[k] }
            y[row] = sum / matrix[row][row]
        }
        var result = x
        for (equation, multiplier) in zip(kept, y) {
            for i in result.indices { result[i] -= equation.coefficients[i] * multiplier }
        }
        return result
    }
}

public extension Layout {
    /// The layouts a new installation starts with.
    static var presets: [Layout] {
        var wide = Layout(name: "Wide Centre", columns: [1, 2, 1], rows: [1, 1], mirrorColumns: true, mirrorRows: true)
        wide.merge(from: (1, 0), to: (1, 1))
        return [
            Layout(name: "Grid 3 × 2", columns: 3, rows: 2),
            wide,
            Layout(name: "Halves", columns: 2, rows: 1),
        ]
    }
}

/// Every saved layout, and which one is in use.
public struct LayoutLibrary: Codable, Equatable {
    public var layouts: [Layout]
    public var activeID: UUID

    public init(layouts: [Layout], activeID: UUID) {
        self.layouts = layouts
        self.activeID = activeID
    }

    public static var standard: LayoutLibrary {
        let presets = Layout.presets
        return LayoutLibrary(layouts: presets, activeID: presets[0].id)
    }

    public var active: Layout {
        layouts.first { $0.id == activeID } ?? layouts[0]
    }

    public struct Invalid: Error {}

    /// Rejects a file with no layouts or with one whose zones do not tile its
    /// grid, rather than load something the app would misdraw.
    public init(data: Data) throws {
        let decoded = try JSONDecoder().decode(LayoutLibrary.self, from: data)
        guard !decoded.layouts.isEmpty, decoded.layouts.allSatisfy(\.isValid),
              Set(decoded.layouts.map(\.id)).count == decoded.layouts.count else { throw Invalid() }
        self = decoded
        if !layouts.contains(where: { $0.id == activeID }) { activeID = layouts[0].id }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Cocoa rects are y-up from the primary display's bottom-left; Quartz events
/// and the Accessibility API are y-down from its top-left.
public func flipY(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
}

public func flipY(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
    CGPoint(x: point.x, y: primaryHeight - point.y)
}
