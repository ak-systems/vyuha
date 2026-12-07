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
}

/// A named arrangement of zones: column and row tracks with relative sizes,
/// and zones that each cover one cell or a rectangle of merged cells.
/// Rows are numbered from the top.
public struct Layout: Codable, Equatable, Identifiable {
    public static let maxColumns = 6
    public static let maxRows = 4
    /// The smallest a track may be dragged to, as a fraction of the screen.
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

    public init(id: UUID = UUID(), name: String, columns: [Double], rows: [Double], zones: [Zone]? = nil,
                mirrorColumns: Bool = false, mirrorRows: Bool = false) {
        self.id = id
        self.name = name
        self.columns = Self.normalised(columns)
        self.rows = Self.normalised(rows)
        self.zones = []
        self.mirrorColumns = mirrorColumns
        self.mirrorRows = mirrorRows
        self.zones = Self.sorted(zones ?? Self.cells(columns: columns.count, rows: rows.count))
    }

    /// Equal columns and rows, one zone per cell.
    public init(name: String, columns: Int, rows: Int) {
        self.init(name: name, columns: Array(repeating: 1, count: columns), rows: Array(repeating: 1, count: rows))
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
        let count = min(max(count, 1), Self.maxColumns)
        columns = Self.resized(columns, to: count, mirrored: mirrorColumns)
        refit()
    }

    public mutating func setRowCount(_ count: Int) {
        let count = min(max(count, 1), Self.maxRows)
        rows = Self.resized(rows, to: count, mirrored: mirrorRows)
        refit()
    }

    /// Moves the boundary after column `index` to `position` (a fraction from
    /// the left). When mirrored, the opposite boundary moves the same distance
    /// the other way, and a boundary on the centre line stays put.
    public mutating func moveColumnDivider(_ index: Int, to position: Double) {
        columns = Self.moved(columns, divider: index, to: position, mirrored: mirrorColumns) ?? columns
    }

    public mutating func moveRowDivider(_ index: Int, to position: Double) {
        rows = Self.moved(rows, divider: index, to: position, mirrored: mirrorRows) ?? rows
    }

    public mutating func setMirrorColumns(_ on: Bool) {
        mirrorColumns = on
        if on { columns = Self.symmetrised(columns) }
    }

    public mutating func setMirrorRows(_ on: Bool) {
        mirrorRows = on
        if on { rows = Self.symmetrised(rows) }
    }

    public mutating func equalise() {
        columns = Self.normalised(Array(repeating: 1, count: columns.count))
        rows = Self.normalised(Array(repeating: 1, count: rows.count))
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
    }

    /// True when the tracks are sane and the zones cover every cell exactly
    /// once. Checked on anything read from disk.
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
        return covered.count == columns.count * rows.count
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

    private static func track(at position: CGFloat, edges: [Double]) -> Int {
        let index = edges.dropFirst().firstIndex { Double(position) < $0 } ?? edges.count - 1
        return min(max(index - 1, 0), edges.count - 2)
    }

    private static func symmetrised(_ weights: [Double]) -> [Double] {
        let n = weights.count
        return normalised((0..<n).map { (weights[$0] + weights[n - 1 - $0]) / 2 })
    }

    private static func resized(_ weights: [Double], to count: Int, mirrored: Bool) -> [Double] {
        var result = Array(weights.prefix(count))
        let mean = weights.reduce(0, +) / Double(weights.count)
        while result.count < count { result.append(mean) }
        result = normalised(result)
        return mirrored ? symmetrised(result) : result
    }

    private static func moved(_ weights: [Double], divider: Int, to position: Double, mirrored: Bool) -> [Double]? {
        let n = weights.count
        var edge = divider + 1
        guard (1..<n).contains(edge) else { return nil }
        var edges = Self.edges(weights)
        var target = position
        var partner: Int?

        if mirrored {
            let opposite = n - edge
            if opposite == edge { return nil } // on the centre line
            if edge > opposite { // work on the left one of the pair
                edge = opposite
                target = 1 - position
            }
            partner = n - edge
        }

        let lower = edges[edge - 1] + minTrack
        let upper: Double
        if let partner, partner == edge + 1 {
            upper = (1 - minTrack) / 2 // the track between the pair shrinks from both sides
        } else {
            upper = edges[edge + 1] - minTrack
        }
        guard lower <= upper else { return nil }
        edges[edge] = min(max(target, lower), upper)
        if let partner { edges[partner] = 1 - edges[edge] }
        return (0..<n).map { edges[$0 + 1] - edges[$0] }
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
