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

    /// The zone moved to other tracks along one axis.
    func with(_ span: Span, _ axis: Axis) -> Zone {
        axis == .width
            ? Zone(column: span.start, row: row, columnSpan: span.length, rowSpan: rowSpan)
            : Zone(column: column, row: span.start, columnSpan: columnSpan, rowSpan: span.length)
    }
}

public enum Axis: String, Codable, Hashable {
    case width, height
}

/// Which two halves a zone is split into.
public enum SplitDirection {
    case leftAndRight, topAndBottom

    var axis: Axis { self == .leftAndRight ? .width : .height }
}

/// A run of adjacent columns or rows.
public struct Span: Codable, Equatable, Hashable {
    public var start: Int
    public var length: Int
    public var end: Int { start + length }

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }
}

/// "These tracks together are as wide (or tall) as those": the tracks of one
/// zone and of another. Holds both ways.
public struct SizeConstraint: Codable, Equatable, Hashable {
    public var axis: Axis
    public var a: Span
    public var b: Span

    public init(axis: Axis, a: Span, b: Span) {
        self.axis = axis
        self.a = a
        self.b = b
    }

    /// The same whichever of the two it was set from.
    var unordered: SizeConstraint {
        a.start <= b.start ? self : SizeConstraint(axis: axis, a: b, b: a)
    }
}

/// "This zone is this shape": its width over its height, in pixels on the
/// screen. What that asks of the tracks depends on the screen's own shape.
public struct AspectConstraint: Codable, Equatable, Hashable {
    public var zone: Zone
    public var ratio: Double

    public init(zone: Zone, ratio: Double) {
        self.zone = zone
        self.ratio = ratio
    }
}

/// Either kind of constraint.
public enum Constraint: Hashable {
    case size(SizeConstraint)
    case aspect(AspectConstraint)
}

/// A named arrangement of zones: column and row tracks with relative sizes,
/// and zones that each cover one cell or a rectangle of merged cells.
/// Rows are numbered from the top.
public struct Layout: Codable, Equatable, Identifiable {
    public static let maxColumns = 8
    public static let maxRows = 6
    /// The smallest a track may become, as a fraction of the screen.
    public static let minTrack = 0.05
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
    /// Zones held to the same width or height as another.
    public private(set) var constraints: [SizeConstraint]
    /// Zones held to a shape.
    public private(set) var aspects: [AspectConstraint]
    /// The shape (width over height) of the screen area the tracks were last
    /// fitted to. On that screen they satisfy every constraint; for another,
    /// see `fitted(toAspect:)`.
    public private(set) var screenAspect: Double

    public init(id: UUID = UUID(), name: String, columns: [Double], rows: [Double], zones: [Zone]? = nil) {
        self.id = id
        self.name = name
        self.columns = Self.normalised(columns)
        self.rows = Self.normalised(rows)
        self.zones = Self.sorted(zones ?? Self.cells(columns: columns.count, rows: rows.count))
        self.constraints = []
        self.aspects = []
        self.screenAspect = 1.6
    }

    /// Equal columns and rows, one zone per cell.
    public init(name: String, columns: Int, rows: Int) {
        self.init(name: name, columns: Array(repeating: 1, count: columns), rows: Array(repeating: 1, count: rows))
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, columns, rows, zones, constraints, aspects, screenAspect
        /// Read only: see `init(from:)`.
        case mirrorColumns, mirrorRows
    }

    /// Files written before a kind of constraint existed have no key for it. Older
    /// files have "mirror" switches instead, which kept the tracks the same
    /// size left and right (top and bottom): they become constraints between
    /// the zones on those tracks.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        columns = try container.decode([Double].self, forKey: .columns)
        rows = try container.decode([Double].self, forKey: .rows)
        zones = try container.decode([Zone].self, forKey: .zones)
        constraints = try container.decodeIfPresent([SizeConstraint].self, forKey: .constraints) ?? []
        aspects = try container.decodeIfPresent([AspectConstraint].self, forKey: .aspects) ?? []
        screenAspect = try container.decodeIfPresent(Double.self, forKey: .screenAspect) ?? 1.6
        for (key, axis) in [(CodingKeys.mirrorColumns, Axis.width), (.mirrorRows, .height)]
        where try container.decodeIfPresent(Bool.self, forKey: key) == true {
            let count = tracks(axis).count
            for track in 0..<(count / 2) {
                let pair = SizeConstraint(axis: axis, a: Span(start: track, length: 1), b: Span(start: count - 1 - track, length: 1))
                if !constraints.contains(pair) { constraints.append(pair) }
            }
            pruneConstraints()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(columns, forKey: .columns)
        try container.encode(rows, forKey: .rows)
        try container.encode(zones, forKey: .zones)
        try container.encode(constraints, forKey: .constraints)
        try container.encode(aspects, forKey: .aspects)
        try container.encode(screenAspect, forKey: .screenAspect)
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
    /// the left). Other boundaries move only as far as the constraints make
    /// them, and the move stops where a track would
    /// become too small. A boundary they pin in place does not move.
    public mutating func moveColumnDivider(_ index: Int, to position: Double) {
        self = moved(axis: .width, divider: index, to: position) ?? self
    }

    public mutating func moveRowDivider(_ index: Int, to position: Double) {
        self = moved(axis: .height, divider: index, to: position) ?? self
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

    public func canSplit(_ zone: Zone, _ direction: SplitDirection) -> Bool {
        var trial = self
        return trial.split(zone, direction)
    }

    /// Splits one zone in two, leaving every other zone as it is. A zone
    /// already made of several tracks divides along the track boundary
    /// nearest its middle. A zone one track wide gets a new boundary through
    /// its middle: the track becomes two halves, and the other zones on it
    /// now span both. Returns false, changing nothing, when there is no room:
    /// the track limit is reached or a half would be below the minimum.
    @discardableResult
    public mutating func split(_ zone: Zone, _ direction: SplitDirection) -> Bool {
        guard let index = zones.firstIndex(of: zone) else { return false }
        let axis = direction.axis
        let span = zone.span(axis)

        if span.length >= 2 {
            let edges = axis == .width ? columnEdges : rowEdges
            let middle = (edges[span.start] + edges[span.end]) / 2
            let cut = (1..<span.length).min { abs(edges[span.start + $0] - middle) < abs(edges[span.start + $1] - middle) }!
            zones.remove(at: index)
            zones.append(zone.with(Span(start: span.start, length: cut), axis))
            zones.append(zone.with(Span(start: span.start + cut, length: span.length - cut), axis))
        } else {
            var sizes = tracks(axis)
            let track = span.start
            guard sizes.count < (axis == .width ? Self.maxColumns : Self.maxRows),
                  sizes[track] / 2 >= Self.minTrack - 1e-9 else { return false }
            sizes[track] /= 2
            sizes.insert(sizes[track], at: track)

            // Everything after the new boundary moves along by one track, and
            // whatever lay across the old track now covers both halves.
            func widened(_ s: Span) -> Span {
                if s.start > track { return Span(start: s.start + 1, length: s.length) }
                return s.end > track ? Span(start: s.start, length: s.length + 1) : s
            }
            zones.remove(at: index)
            zones = zones.map { $0.with(widened($0.span(axis)), axis) }
            zones.append(zone.with(Span(start: track, length: 1), axis))
            zones.append(zone.with(Span(start: track + 1, length: 1), axis))
            constraints = constraints.map { constraint in
                guard constraint.axis == axis else { return constraint }
                return SizeConstraint(axis: axis, a: widened(constraint.a), b: widened(constraint.b))
            }
            aspects = aspects.map { AspectConstraint(zone: $0.zone.with(widened($0.zone.span(axis)), axis), ratio: $0.ratio) }
            setTracks(sizes, axis)
        }
        zones = Self.sorted(zones)
        pruneConstraints()
        return true
    }

    /// Splits a merged zone back into its cells.
    public mutating func splitIntoCells(_ zone: Zone) {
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

    /// Holds the zones to the same width (or height) as each other. The
    /// tracks move the least they can to make it so. Returns false, changing
    /// nothing, when they cannot be equal: fewer than two of them differ in
    /// their tracks, one lies inside another, it contradicts another
    /// constraint, or a track would have to become too small.
    @discardableResult
    public mutating func setSameSize(_ group: [Zone], axis: Axis) -> Bool {
        guard let trial = tying(group, axis: axis) else { return false }
        guard trial.constraints != constraints else { return true } // held equal already
        guard let settled = trial.settled() else { return false }
        self = settled
        return true
    }

    /// True when holding them equal is possible and not so already.
    public func canSetSameSize(_ group: [Zone], axis: Axis) -> Bool {
        guard let trial = tying(group, axis: axis) else { return false }
        return trial.constraints != constraints && trial.solved() != nil
    }

    /// The constraints that stand in the way of holding them equal: with any
    /// one of these gone it could be done. Empty when it can be done already,
    /// and when it cannot be done whatever else is removed.
    public func obstacles(toSameSize group: [Zone], axis: Axis) -> [Constraint] {
        tying(group, axis: axis)?.obstacles(among: self) ?? []
    }

    /// The layout with the zones tied together and the tracks not yet moved,
    /// or nil when fewer than two of the zones differ in their tracks.
    private func tying(_ group: [Zone], axis: Axis) -> Layout? {
        var spans: [Span] = []
        for zone in group {
            guard zones.contains(zone) else { return nil }
            if !spans.contains(zone.span(axis)) { spans.append(zone.span(axis)) }
        }
        guard spans.count >= 2 else { return nil }
        var trial = self
        for span in spans.dropFirst() where !trial.linkedSpans(spans[0], axis).contains(span) {
            trial.constraints.append(SizeConstraint(axis: axis, a: spans[0], b: span))
        }
        return trial
    }

    /// The shape a zone is held to, if any.
    public func aspect(of zone: Zone) -> Double? {
        aspects.first { $0.zone == zone }?.ratio
    }

    /// Holds each of the zones to a shape (width over height, on the screen
    /// the layout is fitted to); `nil` lets them go. Returns false, changing
    /// nothing, when the tracks cannot be made to give that shape.
    @discardableResult
    public mutating func setAspect(_ ratio: Double?, for group: [Zone]) -> Bool {
        guard let ratio else {
            aspects.removeAll { group.contains($0.zone) }
            return true
        }
        guard let settled = shaping(group, ratio: ratio)?.settled() else { return false }
        self = settled
        return true
    }

    /// True when it is possible and not so already.
    public func canSetAspect(_ ratio: Double, for group: [Zone]) -> Bool {
        guard let trial = shaping(group, ratio: ratio) else { return false }
        return Set(trial.aspects) != Set(aspects) && trial.solved() != nil
    }

    /// As `obstacles(toSameSize:axis:)`, for a shape.
    public func obstacles(toAspect ratio: Double, for group: [Zone]) -> [Constraint] {
        shaping(group, ratio: ratio)?.obstacles(among: self) ?? []
    }

    private func shaping(_ group: [Zone], ratio: Double) -> Layout? {
        guard ratio.isFinite, ratio > 0, !group.isEmpty, group.allSatisfy(zones.contains) else { return nil }
        var trial = self
        trial.aspects.removeAll { group.contains($0.zone) }
        for zone in group where !trial.aspects.contains(where: { $0.zone == zone }) {
            trial.aspects.append(AspectConstraint(zone: zone, ratio: ratio))
        }
        return trial
    }

    /// For a layout that cannot be solved: the constraints it shares with
    /// `original` any one of which, taken away, would let it be.
    private func obstacles(among original: Layout) -> [Constraint] {
        guard solved() == nil else { return [] }
        var found: [Constraint] = []
        for constraint in original.constraints {
            var trial = self
            trial.constraints.removeAll { $0 == constraint }
            if trial.solved() != nil { found.append(.size(constraint)) }
        }
        for aspect in original.aspects where aspects.contains(aspect) {
            var trial = self
            trial.aspects.removeAll { $0 == aspect }
            if trial.solved() != nil { found.append(.aspect(aspect)) }
        }
        return found
    }

    /// Fits the tracks to a screen of this shape (width over height), which
    /// matters only to zones held to a shape. Returns false when the
    /// constraints cannot all be met on such a screen; the tracks then stay
    /// as they were, and `unmet` says which constraints they break.
    @discardableResult
    public mutating func fit(toAspect aspect: Double) -> Bool {
        guard aspect.isFinite, aspect > 0 else { return false }
        screenAspect = aspect
        guard !aspects.isEmpty else { return true }
        guard let settled = settled() else { return false }
        self = settled
        return true
    }

    public func fitted(toAspect aspect: Double) -> Layout {
        var copy = self
        copy.fit(toAspect: aspect)
        return copy
    }

    /// The constraints the tracks do not meet on the screen they were last
    /// fitted to. Empty except after a `fit` that failed.
    public var unmet: [Constraint] {
        let x = interior
        let all = constraints.map(Constraint.size) + aspects.map(Constraint.aspect)
        return zip(all, equations()).filter { _, equation in
            abs(zip(equation.coefficients, x).reduce(0) { $0 + $1.0 * $1.1 } - equation.constant) > 1e-6
        }.map(\.0)
    }

    /// Drops every constraint on the zones' widths (or heights). The tracks
    /// stay where they are.
    public mutating func free(_ group: [Zone], axis: Axis) {
        let spans = Set(group.map { $0.span(axis) })
        constraints.removeAll { $0.axis == axis && (spans.contains($0.a) || spans.contains($0.b)) }
    }

    /// Every zone held to the same size as `zone` on this axis, directly or
    /// through others.
    public func linked(to zone: Zone, axis: Axis) -> [Zone] {
        let span = zone.span(axis)
        let spans = linkedSpans(span, axis).subtracting([span])
        return zones.filter { spans.contains($0.span(axis)) }
    }

    /// The sets of tracks held to the same size on this axis, each set in
    /// order, the sets in order of their first tracks.
    public func sizeGroups(_ axis: Axis) -> [[Span]] {
        var groups: [[Span]] = []
        for constraint in constraints where constraint.axis == axis && !groups.contains(where: { $0.contains(constraint.a) }) {
            groups.append(linkedSpans(constraint.a, axis).sorted { ($0.start, $0.length) < ($1.start, $1.length) })
        }
        return groups.sorted { ($0[0].start, $0[0].length) < ($1[0].start, $1[0].length) }
    }

    /// The tracks held equal to `span`, itself included.
    private func linkedSpans(_ span: Span, _ axis: Axis) -> Set<Span> {
        var group: Set<Span> = [span]
        var grew = true
        while grew {
            grew = false
            for constraint in constraints where constraint.axis == axis
                && group.contains(constraint.a) != group.contains(constraint.b) {
                group.formUnion([constraint.a, constraint.b])
                grew = true
            }
        }
        return group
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
        guard screenAspect.isFinite, screenAspect > 0,
              aspects.allSatisfy({ zones.contains($0.zone) && $0.ratio.isFinite && $0.ratio > 0 }) else { return false }
        return constraints.allSatisfy { constraint in
            let count = constraint.axis == .width ? columns.count : rows.count
            return [constraint.a, constraint.b].allSatisfy { $0.start >= 0 && $0.length >= 1 && $0.end <= count }
        }
    }

    // MARK: Solving
    //
    // Everything is done on the interior track boundaries: the columns'
    // x₁ … xₙ₋₁ followed by the rows' (the outer two of each are fixed at 0
    // and 1). "Same size" is a linear equation in one axis's boundaries and a
    // shape is one across both, and a change is the smallest move of the
    // boundaries that satisfies the equations: a boundary nothing ties down
    // stays where it is, which is how a splitter is expected to behave.

    private func tracks(_ axis: Axis) -> [Double] { axis == .width ? columns : rows }

    private mutating func setTracks(_ tracks: [Double], _ axis: Axis) {
        if axis == .width { columns = tracks } else { rows = tracks }
    }

    private var interior: [Double] {
        Array(Self.edges(columns).dropFirst().dropLast()) + Array(Self.edges(rows).dropFirst().dropLast())
    }

    private func widths(_ boundaries: [Double]) -> (columns: [Double], rows: [Double]) {
        let split = columns.count - 1
        return (Self.widths(interior: Array(boundaries[..<split])), Self.widths(interior: Array(boundaries[split...])))
    }

    /// The layout with its boundaries moved. An axis they leave where it was
    /// keeps its tracks to the last bit.
    private func adopting(_ boundaries: [Double]) -> Layout {
        let sizes = widths(boundaries)
        var copy = self
        if zip(sizes.columns, columns).contains(where: { abs($0 - $1) > 1e-12 }) { copy.columns = sizes.columns }
        if zip(sizes.rows, rows).contains(where: { abs($0 - $1) > 1e-12 }) { copy.rows = sizes.rows }
        return copy
    }

    /// The equations the boundaries must satisfy: one per size constraint,
    /// then one per shape.
    private func equations() -> [Equation] {
        let columnCount = columns.count, rowCount = rows.count
        let unknowns = columnCount - 1 + rowCount - 1
        var result: [Equation] = []
        for constraint in constraints {
            let (n, offset) = constraint.axis == .width ? (columnCount, 0) : (rowCount, columnCount - 1)
            var equation = Equation(unknowns: unknowns) // (a.end - a.start) - (b.end - b.start) = 0
            equation.add(1, atEdge: constraint.a.end, of: n, offset: offset)
            equation.add(-1, atEdge: constraint.a.start, of: n, offset: offset)
            equation.add(-1, atEdge: constraint.b.end, of: n, offset: offset)
            equation.add(1, atEdge: constraint.b.start, of: n, offset: offset)
            result.append(equation)
        }
        for aspect in aspects {
            // width × screen width = ratio × height × screen height
            let across = aspect.zone.span(.width), down = aspect.zone.span(.height)
            let scale = aspect.ratio / screenAspect
            var equation = Equation(unknowns: unknowns)
            equation.add(1, atEdge: across.end, of: columnCount)
            equation.add(-1, atEdge: across.start, of: columnCount)
            equation.add(-scale, atEdge: down.end, of: rowCount, offset: columnCount - 1)
            equation.add(scale, atEdge: down.start, of: rowCount, offset: columnCount - 1)
            result.append(equation)
        }
        return result
    }

    /// The boundaries after the smallest move that satisfies the equations,
    /// or nil if they contradict each other or a track would be smaller than
    /// the minimum.
    private func solved() -> [Double]? {
        guard let moved = Equation.nearest(to: interior, satisfying: equations()) else { return nil }
        let sizes = widths(moved)
        return (sizes.columns + sizes.rows).allSatisfy { $0 >= Self.minTrack - 1e-9 } ? moved : nil
    }

    /// The layout with every constraint met, or nil if that cannot be.
    private func settled() -> Layout? {
        solved().map(adopting)
    }

    /// Brings the layout back in line after a change along one axis. If the
    /// constraints can no longer be met the shapes are dropped, then that
    /// axis's size constraints, and as a last resort its tracks are made
    /// equal: the layout is never left broken.
    private mutating func settle(_ axis: Axis) {
        pruneConstraints()
        if let settled = settled() { return self = settled }
        aspects.removeAll()
        if let settled = settled() { return self = settled }
        constraints.removeAll { $0.axis == axis }
        if let settled = settled() { return self = settled }
        setTracks(Self.normalised(Array(repeating: 1, count: tracks(axis).count)), axis)
    }

    private func moved(axis: Axis, divider: Int, to position: Double) -> Layout? {
        guard (0..<(tracks(axis).count - 1)).contains(divider) else { return nil }
        let old = interior

        var pin = Equation(unknowns: old.count)
        pin.coefficients[(axis == .width ? 0 : columns.count - 1) + divider] = 1
        pin.constant = min(max(position, 0), 1)
        guard let target = Equation.nearest(to: old, satisfying: equations() + [pin]) else { return nil }

        // The boundaries move in a straight line from old to target, so each
        // track's size is linear along the way: stop at the first one to
        // reach the minimum.
        let before = widths(old), after = widths(target)
        var step = 1.0
        for (a, b) in zip(before.columns + before.rows, after.columns + after.rows) where b < Self.minTrack && b < a {
            step = min(step, max(0, (a - Self.minTrack) / (a - b)))
        }
        guard step > 0 else { return nil }
        return adopting(zip(old, target).map { $0 + step * ($1 - $0) })
    }

    /// Constraints follow zones: one whose tracks no longer match a zone (it
    /// was merged, split or its tracks removed) is dropped rather than left
    /// to act unseen.
    private mutating func pruneConstraints() {
        constraints.removeAll { constraint in
            let spans = Set(zones.map { $0.span(constraint.axis) })
            return constraint.a == constraint.b || !spans.contains(constraint.a) || !spans.contains(constraint.b)
        }
        aspects.removeAll { !zones.contains($0.zone) }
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
    /// are the constants 0 and 1, not unknowns. `offset` is where that
    /// axis's boundaries start among the unknowns.
    mutating func add(_ value: Double, atEdge edge: Int, of n: Int, offset: Int = 0) {
        if edge == n {
            constant -= value
        } else if edge > 0 {
            coefficients[offset + edge - 1] += value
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
        [grid(3, 2), wideCentre, grid(2, 1, name: "Halves")]
    }

    private static func grid(_ columns: Int, _ rows: Int, name: String? = nil) -> Layout {
        Layout(name: name ?? "Grid \(columns) × \(rows)", columns: columns, rows: rows)
    }

    /// A half-width middle at full height between two stacked quarters.
    private static var wideCentre: Layout {
        var wide = Layout(name: "Wide Centre", columns: [1, 2, 1], rows: [1, 1])
        wide.merge(from: (1, 0), to: (1, 1))
        let corner = { (column: Int, row: Int) in wide.zones.first { $0.column == column && $0.row == row }! }
        wide.setSameSize([corner(0, 0), corner(2, 0)], axis: .width)
        wide.setSameSize([corner(0, 0), corner(0, 1)], axis: .height)
        return wide
    }

    /// Layouts that suit a screen of this size in points, best first. What
    /// suits it is mostly its shape: an ultrawide has room for three or four
    /// columns that would be slivers on a laptop, and a portrait screen wants
    /// rows.
    static func recommended(width: Double, height: Double) -> [Layout] {
        let aspect = width / max(height, 1)
        if aspect < 1 {
            return [grid(1, 2, name: "Two Rows"), grid(1, 3, name: "Three Rows"),
                    Layout(name: "Tall Top", columns: [1], rows: [2, 1])]
        }
        if aspect >= 3 {
            return [grid(4, 1, name: "Four Columns"), grid(4, 2), wideCentre,
                    grid(5, 1, name: "Five Columns"), grid(3, 1, name: "Thirds")]
        }
        if aspect >= 1.9 {
            return [wideCentre, grid(3, 2), grid(3, 1, name: "Thirds"),
                    grid(4, 1, name: "Four Columns"), grid(4, 2)]
        }
        let wideLeft = Layout(name: "Wide Left", columns: [2, 1], rows: [1])
        if width < 1800 {
            return [grid(2, 1, name: "Halves"), wideLeft, grid(2, 2, name: "Quarters")]
        }
        return [grid(2, 1, name: "Halves"), grid(3, 1, name: "Thirds"), grid(2, 2, name: "Quarters"),
                wideLeft, grid(3, 2)]
    }

    /// True when the two divide the screen the same way, whatever they are
    /// called.
    func sameArrangement(as other: Layout) -> Bool {
        zones == other.zones && Set(constraints.map(\.unordered)) == Set(other.constraints.map(\.unordered))
            && Set(aspects) == Set(other.aspects)
            && columns.count == other.columns.count && rows.count == other.rows.count
            && zip(columns, other.columns).allSatisfy { abs($0 - $1) < 1e-6 }
            && zip(rows, other.rows).allSatisfy { abs($0 - $1) < 1e-6 }
    }
}

/// Every saved layout, and which one each display uses.
/// A monitor the app has seen, on this computer or (through the account) on
/// another. Kept after it is unplugged, so it can still be given a layout.
public struct Monitor: Codable, Equatable, Identifiable {
    /// The system's name for this very monitor; what a layout is assigned to.
    public var id: String
    public var name: String
    /// The whole screen in points.
    public var width: Double
    public var height: Double
    /// Pixels per point.
    public var scale: Double
    public var firstSeen: Date
    public var lastSeen: Date
    /// The computer it was last seen on.
    public var computer: String?

    public init(id: String, name: String, width: Double, height: Double, scale: Double,
                firstSeen: Date, lastSeen: Date, computer: String? = nil) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.scale = scale
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.computer = computer
    }

    /// Its make and resolution. Monitors that share this count as the same
    /// monitor wherever they are plugged in, until one is given its own
    /// layout.
    public var model: String {
        "model:\(name)@\(Int((width * scale).rounded()))x\(Int((height * scale).rounded()))"
    }
}

public struct LayoutLibrary: Codable, Equatable {
    public var layouts: [Layout]
    /// The layout chosen most recently. No display falls back to it.
    public var activeID: UUID
    /// Monitor id, or a monitor's `model`, to the layout it uses.
    public internal(set) var assignments: [String: UUID]
    /// Every monitor seen, by id.
    public internal(set) var monitors: [String: Monitor]

    public init(layouts: [Layout], activeID: UUID) {
        self.layouts = layouts
        self.activeID = activeID
        self.assignments = [:]
        self.monitors = [:]
    }

    /// Older files have no assignments, or no monitors.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layouts = try container.decode([Layout].self, forKey: .layouts)
        activeID = try container.decode(UUID.self, forKey: .activeID)
        assignments = try container.decodeIfPresent([String: UUID].self, forKey: .assignments) ?? [:]
        monitors = try container.decodeIfPresent([String: Monitor].self, forKey: .monitors) ?? [:]
    }

    public static var standard: LayoutLibrary {
        let presets = Layout.presets
        return LayoutLibrary(layouts: presets, activeID: presets[0].id)
    }

    public var active: Layout {
        layouts.first { $0.id == activeID } ?? layouts[0]
    }

    /// The layout a display uses, or nil when it has been given none. `key`
    /// names the very monitor; `model`, if given, its make and resolution,
    /// which stands in when this monitor has no choice of its own: the same
    /// kind of screen on another computer uses the same layout.
    public func layout(forDisplay key: String, model: String? = nil) -> Layout? {
        let id = assignments[key] ?? (model ?? monitors[key]?.model).flatMap { assignments[$0] }
        return layouts.first { $0.id == id }
    }

    /// A layout may be given to any number of displays; a display has one.
    public mutating func assign(_ id: UUID, toDisplay key: String, model: String? = nil) {
        guard layouts.contains(where: { $0.id == id }) else { return }
        assignments[key] = id
        if let model = model ?? monitors[key]?.model { assignments[model] = id }
        activeID = id
    }

    /// Leaves a display with no layout: windows do not snap on it.
    public mutating func unassign(display key: String, model: String? = nil) {
        assignments[key] = nil
        if let model = model ?? monitors[key]?.model { assignments[model] = nil }
    }

    /// The monitors seen that use this layout, most recently seen first.
    public func monitors(using id: UUID) -> [Monitor] {
        history.filter { layout(forDisplay: $0.id)?.id == id }
    }

    /// Every monitor seen, most recently seen first.
    public var history: [Monitor] {
        monitors.values.sorted { ($0.lastSeen, $0.id) > ($1.lastSeen, $1.id) }
    }

    /// Notes that a monitor is connected now. Its last-seen time moves only
    /// when it is half a day old, so a library is not rewritten (and synced)
    /// every time a screen wakes. Returns whether anything changed.
    @discardableResult
    public mutating func see(id: String, name: String, width: Double, height: Double, scale: Double,
                             computer: String? = nil, at now: Date = Date()) -> Bool {
        guard var known = monitors[id] else {
            monitors[id] = Monitor(id: id, name: name, width: width, height: height, scale: scale,
                                   firstSeen: now, lastSeen: now, computer: computer)
            return true
        }
        let before = known
        known.name = name
        known.width = width
        known.height = height
        known.scale = scale
        if known != before || known.computer != computer || now.timeIntervalSince(known.lastSeen) > 12 * 60 * 60 {
            known.computer = computer
            known.lastSeen = now
        }
        monitors[id] = known
        return known != before
    }

    /// Removes a layout; displays that used it are left unassigned. The last
    /// layout cannot be removed. Returns the layout now in its place in the
    /// list.
    @discardableResult
    public mutating func remove(_ id: UUID) -> UUID? {
        guard layouts.count > 1, let index = layouts.firstIndex(where: { $0.id == id }) else { return nil }
        layouts.remove(at: index)
        let next = layouts[min(index, layouts.count - 1)].id
        assignments = assignments.filter { $0.value != id }
        if activeID == id { activeID = next }
        return next
    }

    public struct Invalid: Error {}

    /// Rejects a file with no layouts or with one whose zones do not tile its
    /// grid, rather than load something the app would misdraw.
    public init(data: Data) throws {
        let decoded = try JSONDecoder().decode(LayoutLibrary.self, from: data)
        guard !decoded.layouts.isEmpty, decoded.layouts.allSatisfy(\.isValid),
              Set(decoded.layouts.map(\.id)).count == decoded.layouts.count else { throw Invalid() }
        self = decoded
        let known = Set(layouts.map(\.id))
        if !known.contains(activeID) { activeID = layouts[0].id }
        assignments = assignments.filter { known.contains($0.value) }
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
