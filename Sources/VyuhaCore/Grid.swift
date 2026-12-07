import CoreGraphics

/// A grid of equal cells over a screen area. All rects are y-up (Cocoa), and
/// cells are numbered row by row from the top-left.
public struct Grid: Equatable {
    public let columns: Int
    public let rows: Int
    /// The drop target is the centre of each cell: this fraction of its width
    /// and height. Dropping outside every target moves the window normally.
    public let padFraction: CGFloat

    public init(columns: Int = 3, rows: Int = 2, padFraction: CGFloat = 0.5) {
        self.columns = columns
        self.rows = rows
        self.padFraction = padFraction
    }

    public var count: Int { columns * rows }

    /// Cell edges are rounded to whole points from the area's edges, so the
    /// cells tile the area exactly with no gap or overlap.
    public func cell(_ index: Int, in area: CGRect) -> CGRect {
        let column = index % columns
        let row = index / columns
        let left = edge(column, of: columns, from: area.minX, length: area.width)
        let right = edge(column + 1, of: columns, from: area.minX, length: area.width)
        let fromTop = edge(row, of: rows, from: 0, length: area.height)
        let fromTopEnd = edge(row + 1, of: rows, from: 0, length: area.height)
        return CGRect(x: left, y: area.maxY - fromTopEnd, width: right - left, height: fromTopEnd - fromTop)
    }

    public func pad(_ index: Int, in area: CGRect) -> CGRect {
        let c = cell(index, in: area)
        let inset = (1 - padFraction) / 2
        return c.insetBy(dx: c.width * inset, dy: c.height * inset)
    }

    /// The cell whose drop target contains `point`, if any.
    public func index(at point: CGPoint, in area: CGRect) -> Int? {
        (0..<count).first { pad($0, in: area).contains(point) }
    }

    private func edge(_ i: Int, of n: Int, from origin: CGFloat, length: CGFloat) -> CGFloat {
        origin + (length * CGFloat(i) / CGFloat(n)).rounded()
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
