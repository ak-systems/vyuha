// A plain executable, not XCTest: the Command Line Tools ship no test
// framework. Run with `Scripts/test.sh`; exits non-zero on failure.
import CoreGraphics
import Foundation
import VyuhaCore

var failures = 0

func check(_ condition: Bool, _ message: @autoclosure () -> String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(message())")
    }
}

func close(_ a: [Double], _ b: [Double]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 }
}

func whole(_ r: CGRect) -> Bool {
    let values: [CGFloat] = [r.minX, r.minY, r.width, r.height]
    return values.allSatisfy { $0 == $0.rounded() }
}

func touchOnly(_ a: CGRect, _ b: CGRect) -> Bool {
    let overlap = a.intersection(b)
    return overlap.isNull || overlap.width == 0 || overlap.height == 0
}

// A 52" display minus a menu bar, a display left of the primary, and one
// whose size divides by neither 3 nor 2.
let areas = [
    CGRect(x: 0, y: 0, width: 6144, height: 2535),
    CGRect(x: -1920, y: 37, width: 1920, height: 1043),
    CGRect(x: 0, y: 0, width: 1000, height: 701),
]

// MARK: Every preset tiles every area exactly

for layout in Layout.presets {
    let name = layout.name
    check(layout.isValid, "\(name) is valid")
    for area in areas {
        let frames = layout.zones.map { layout.frame(of: $0, in: area) }
        let total = frames.reduce(0) { $0 + $1.width * $1.height }
        check(total == area.width * area.height, "\(name): zones cover the area exactly: \(total)")
        for (i, a) in frames.enumerated() {
            check(area.contains(a), "\(name): zone \(i) inside the area")
            check(whole(a), "\(name): zone \(i) on whole points")
            for (j, b) in frames.enumerated() where j > i {
                check(touchOnly(a, b), "\(name): zones \(i) and \(j) do not overlap")
            }
            let centre = CGPoint(x: a.midX, y: a.midY)
            let corner = CGPoint(x: a.minX + 2, y: a.minY + 2)
            check(layout.zoneIndex(at: centre, in: area) == i, "\(name): centre of zone \(i) hits it")
            check(layout.zoneIndex(at: corner, in: area) == nil, "\(name): corner of zone \(i) is free")
            check(a.contains(layout.pad(of: layout.zones[i], in: area)), "\(name): pad \(i) inside its zone")
        }
        let outside = CGPoint(x: area.minX - 10, y: area.midY)
        check(layout.zoneIndex(at: outside, in: area) == nil, "outside the area is free")
    }
}

// MARK: The 3 × 2 grid reads row by row from the top-left

do {
    let grid = Layout(name: "g", columns: 3, rows: 2)
    let area = areas[0]
    let frames = grid.zones.map { grid.frame(of: $0, in: area) }
    check(frames.count == 6, "six zones")
    check(frames[0].minX == area.minX && frames[0].maxY == area.maxY, "zone 0 is top-left")
    check(frames[2].maxX == area.maxX && frames[2].maxY == area.maxY, "zone 2 is top-right")
    check(frames[3].minX == area.minX && frames[3].minY == area.minY, "zone 3 is bottom-left")
    check(frames[5].maxX == area.maxX && frames[5].minY == area.minY, "zone 5 is bottom-right")
    check(frames.allSatisfy { $0.width == 2048 }, "equal widths")
    check(frames.allSatisfy { abs($0.height - area.height / 2) <= 1 }, "equal heights")
}

// MARK: Wide Centre: equal sides, a wider middle spanning both rows

do {
    let wide = Layout.presets[1]
    check(close(wide.columns, [0.25, 0.5, 0.25]), "columns 25/50/25: \(wide.columns)")
    check(wide.zones.count == 5, "five zones: \(wide.zones)")
    let area = CGRect(x: 0, y: 0, width: 4000, height: 2000)
    let middle = wide.zones.first { $0.column == 1 }!
    check(wide.frame(of: middle, in: area) == CGRect(x: 1000, y: 0, width: 2000, height: 2000), "middle is full height")
    check(wide.frame(of: wide.zones[0], in: area) == CGRect(x: 0, y: 1000, width: 1000, height: 1000), "top-left")
    check(wide.unitRect(of: middle) == CGRect(x: 0.25, y: 0, width: 0.5, height: 1), "unit rect of the middle")
    let cell = wide.cell(atUnit: CGPoint(x: 0.9, y: 0.6))
    check(cell.column == 2 && cell.row == 1, "cell under a point: \(cell)")
    let edge = wide.cell(atUnit: CGPoint(x: 1.5, y: -0.2))
    check(edge.column == 2 && edge.row == 0, "a point outside clamps to the grid: \(edge)")
}

// MARK: Dividers

do {
    var l = Layout(name: "m", columns: 3, rows: 2)
    l.moveColumnDivider(0, to: 0.2)
    let third = 1.0 / 3
    check(close(l.columns, [0.2, 2 * third - 0.2, third]), "unmirrored: only the two neighbours change: \(l.columns)")

    check(l.setSameSize([l.zones[0], l.zones[2]], axis: .width), "the sides held equal")
    check(abs(l.columns[0] - l.columns[2]) < 1e-9, "which evens them out: \(l.columns)")
    l.moveColumnDivider(0, to: 0.2)
    check(close(l.columns, [0.2, 0.6, 0.2]), "mirrored: the right side follows: \(l.columns)")
    l.moveColumnDivider(1, to: 0.7)
    check(close(l.columns, [0.3, 0.4, 0.3]), "mirrored: dragging the right divider moves the left: \(l.columns)")

    l.moveColumnDivider(0, to: 0.49)
    check(close(l.columns, [0.475, 0.05, 0.475]), "the middle keeps the minimum width: \(l.columns)")
    l.moveColumnDivider(0, to: 0.0)
    check(close(l.columns, [0.05, 0.9, 0.05]), "the sides keep the minimum width: \(l.columns)")

    l.setSameSize([l.zones[0], l.zones[3]], axis: .height)
    let rows = l.rows
    l.moveRowDivider(0, to: 0.3)
    check(l.rows == rows, "the line between two rows held equal does not move")
    l.free([l.zones[0]], axis: .height)
    l.moveRowDivider(0, to: 0.3)
    check(close(l.rows, [0.3, 0.7]), "and moves when not: \(l.rows)")

    var four = Layout(name: "f", columns: 4, rows: 1)
    four.setSameSize([four.zones[0], four.zones[3]], axis: .width)
    four.setSameSize([four.zones[1], four.zones[2]], axis: .width)
    four.moveColumnDivider(0, to: 0.1)
    check(close(four.columns, [0.1, 0.4, 0.4, 0.1]), "four columns mirrored: \(four.columns)")
    four.moveColumnDivider(0, to: 0.9)
    check(close(four.columns, [0.45, 0.05, 0.05, 0.45]), "the outer divider stops before the centre: \(four.columns)")
    four.moveColumnDivider(7, to: 0.5)
    check(close(four.columns, [0.45, 0.05, 0.05, 0.45]), "a divider that does not exist is ignored")
    check(four.isValid, "still valid")

    four.moveColumnDivider(0, to: 0.1)
    check(four.setSameSize(four.zones, axis: .width), "all four held equal")
    check(close(four.columns, [0.25, 0.25, 0.25, 0.25]), "come out equal: \(four.columns)")
}

// MARK: Merging and splitting

do {
    var l = Layout(name: "z", columns: 3, rows: 2)
    l.merge(from: (0, 0), to: (1, 0))
    check(l.zones.count == 5 && l.zones[0] == Zone(column: 0, row: 0, columnSpan: 2), "merge two cells: \(l.zones)")
    check(l.isValid, "valid after a merge")

    // Merging (1,0) with (1,1) would cut the 2-wide zone, so it grows to 2 × 2.
    l.merge(from: (1, 1), to: (1, 0))
    let big = Zone(column: 0, row: 0, columnSpan: 2, rowSpan: 2)
    check(l.zones.count == 3 && l.zones[0] == big, "merge grows to whole zones: \(l.zones)")
    check(l.isValid, "valid after a growing merge")

    let before = l
    l.merge(from: (0, 0), to: (1, 1))
    check(l == before, "merging a zone with itself changes nothing")

    l.splitIntoCells(l.zones[0])
    check(l.zones.count == 6 && l.isValid, "split restores the cells: \(l.zones)")
    check(l.zones.map(\.column) == [0, 1, 2, 0, 1, 2], "zones stay in reading order")

    l.merge(from: (0, 0), to: (2, 1))
    check(l.zones == [Zone(column: 0, row: 0, columnSpan: 3, rowSpan: 2)], "merge everything")
}

// MARK: Changing the number of tracks

do {
    var l = Layout.presets[1] // 25/50/25, middle spans both rows
    l.setRowCount(3)
    check(l.rows.count == 3 && l.isValid, "a row added: \(l.zones)")
    check(l.zones.contains(Zone(column: 1, row: 0, rowSpan: 2)), "the span is kept")
    check(l.zones.contains(Zone(column: 1, row: 2)), "the new row gets its own cells")
    check(abs(l.rows[0] - l.rows[1]) < 1e-9, "the two rows held equal still are: \(l.rows)")

    l.setRowCount(1)
    check(l.rows == [1] && l.isValid && l.zones.count == 3, "rows removed, the span clipped: \(l.zones)")

    l.setColumnCount(2)
    check(l.columns.count == 2 && l.isValid && l.zones.count == 2, "a column removed: \(l.zones)")

    l.setColumnCount(99)
    check(l.columns.count == Layout.maxColumns && l.isValid, "clamped to the maximum")
    l.setColumnCount(0)
    check(l.columns == [1] && l.isValid, "clamped to one")
}

// MARK: Same-size constraints

do {
    // Like mirroring, but chosen zone by zone.
    var l = Layout(name: "c", columns: 3, rows: 2)
    let left = l.zones[0], middle = l.zones[1], right = l.zones[2]
    check(l.canSetSameSize([left, right], axis: .width), "offered while it would change something")
    check(l.setSameSize([left, right], axis: .width), "left as wide as right")
    check(l.constraints.count == 1 && !l.canSetSameSize([right, left], axis: .width), "and not offered twice")
    check(l.linked(to: right, axis: .width).contains(left) && l.linked(to: left, axis: .width).contains(right), "it shows on both")
    check(l.linked(to: middle, axis: .width).isEmpty, "and not on the others")
    l.moveColumnDivider(0, to: 0.2)
    check(close(l.columns, [0.2, 0.6, 0.2]), "the right side follows the left: \(l.columns)")
    l.moveColumnDivider(1, to: 0.7)
    check(close(l.columns, [0.3, 0.4, 0.3]), "and the left follows the right: \(l.columns)")
    l.moveColumnDivider(0, to: 0.6)
    check(close(l.columns, [0.475, 0.05, 0.475]), "stopping at the minimum: \(l.columns)")

    l.free([right], axis: .width)
    check(l.constraints.isEmpty, "no constraints left")
    l.moveColumnDivider(0, to: 0.2)
    check(abs(l.columns[2] - 0.475) < 1e-9, "the right side no longer follows: \(l.columns)")
}

do {
    // A single column held to the width of a zone spanning two.
    var l = Layout(name: "s", columns: 3, rows: 2)
    l.merge(from: (1, 0), to: (2, 0))
    let single = l.zones[0], double = l.zones[1]
    check(double.columnSpan == 2, "the merged zone: \(l.zones)")
    check(l.setSameSize([single, double], axis: .width), "one column as wide as two")
    check(close(l.columns, [0.5, 1.0 / 6, 1.0 / 3]), "the nearest sizes that make it so: \(l.columns)")
    l.moveColumnDivider(1, to: 0.8)
    check(close(l.columns, [0.5, 0.3, 0.2]), "a line inside the merged zone moves freely: \(l.columns)")
    let before = l.columns
    l.moveColumnDivider(0, to: 0.3)
    check(l.columns == before, "the line the constraint fixes does not move")

    // A zone cannot be as wide as one that contains it.
    let inner = l.zones.first { $0.column == 1 && $0.row == 1 }!
    let snapshot = l
    check(!l.setSameSize([inner, double], axis: .width), "a zone inside another cannot match it")
    check(l == snapshot, "and a refused constraint changes nothing")
    check(!l.setSameSize([single, single], axis: .width), "a zone cannot be held to itself")
    check(!l.canSetSameSize([inner, double], axis: .width), "so it is not offered")
    check(l.canSetSameSize([inner, l.zones.first { $0.column == 2 && $0.row == 1 }!], axis: .width), "a possible one is")
    let below = l.zones.first { $0.column == 0 && $0.row == 1 }!
    check(!l.canSetSameSize([single, below], axis: .width), "zones on the same tracks have nothing to hold")

    // Splitting the merged zone removes the constraint with it.
    l.splitIntoCells(double)
    check(l.constraints.isEmpty && l.isValid, "a constraint goes when its zone does: \(l.constraints)")
}

do {
    // Heights, and two constraints at once.
    var l = Layout(name: "h", columns: 4, rows: 3)
    check(l.setSameSize([l.zones[0], l.zones[8]], axis: .height), "top row as tall as bottom")
    l.moveRowDivider(0, to: 0.2)
    check(close(l.rows, [0.2, 0.6, 0.2]), "rows follow: \(l.rows)")
    check(close(l.columns, [0.25, 0.25, 0.25, 0.25]), "columns untouched")

    check(l.setSameSize([l.zones[0], l.zones[1]], axis: .width), "columns 1 and 2 equal")
    check(l.setSameSize([l.zones[2], l.zones[3]], axis: .width), "columns 3 and 4 equal")
    l.moveColumnDivider(1, to: 0.6)
    check(close(l.columns, [0.3, 0.3, 0.2, 0.2]), "both pairs stay equal: \(l.columns)")
    l.moveColumnDivider(0, to: 0.2)
    check(close(l.columns, [0.2, 0.2, 0.3, 0.3]), "dragging inside a pair resizes the pair: \(l.columns)")

    check(l.sizeGroups(.width).count == 2 && l.sizeGroups(.width)[0][0].start == 0, "two groups, in order: \(l.sizeGroups(.width))")
    // Joining the two pairs makes every column equal.
    check(l.setSameSize([l.zones[1], l.zones[2]], axis: .width), "the pairs joined")
    check(close(l.columns, [0.25, 0.25, 0.25, 0.25]), "pairs joined means all equal: \(l.columns)")
    check(l.sizeGroups(.width) == [(0..<4).map { Span(start: $0, length: 1) }], "one group of all four: \(l.sizeGroups(.width))")
    check(l.sizeGroups(.height) == [[Span(start: 0, length: 1), Span(start: 2, length: 1)]], "and one of the two rows")
    check(l.linked(to: l.zones[0], axis: .width).contains(l.zones[3]), "linked through the others")
    check(!l.canSetSameSize([l.zones[0], l.zones[3]], axis: .width), "so there is nothing more to hold")
    let fixed = l.columns
    l.moveColumnDivider(0, to: 0.1)
    check(l.columns == fixed, "and then no line can move")

    // Removing tracks removes the constraints that named them.
    l.setColumnCount(2)
    check(l.isValid && l.constraints.allSatisfy { $0.axis == .height || ($0.a.end <= 2 && $0.b.end <= 2) }, "constraints on removed columns are gone: \(l.constraints)")
    l.setRowCount(2)
    check(l.isValid && !l.constraints.contains { $0.axis == .height }, "and on removed rows")

}

do {
    // Two equal halves: the one line between them is fixed.
    var l = Layout(name: "p", columns: 2, rows: 1)
    check(l.setSameSize([l.zones[0], l.zones[1]], axis: .width), "halves equal")
    l.moveColumnDivider(0, to: 0.3)
    check(close(l.columns, [0.5, 0.5]), "the line cannot move: \(l.columns)")

    // An unequal start is evened out by the smallest move.
    var u = Layout(name: "u", columns: [3, 1], rows: [1])
    check(u.setSameSize([u.zones[0], u.zones[1]], axis: .width), "made equal")
    check(close(u.columns, [0.5, 0.5]), "evened out: \(u.columns)")
}

// MARK: The library on disk

do {
    // Constraints are saved, and a file from before they existed still loads.
    var library = LayoutLibrary.standard
    let zones = library.layouts[0].zones
    library.layouts[0].setSameSize([zones[0], zones[2]], axis: .width)
    let data = try! library.encoded()
    check((try? LayoutLibrary(data: data)) == library, "constraints round trip")

    var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    var layouts = json["layouts"] as! [[String: Any]]
    layouts = layouts.map { var copy = $0; copy.removeValue(forKey: "constraints"); return copy }
    json["layouts"] = layouts
    let old = try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: json))
    check(old?.layouts.count == 3 && old?.layouts[0].constraints.isEmpty == true, "a file without constraints loads")

    var bad = (json["layouts"] as! [[String: Any]])
    bad[0]["constraints"] = [["axis": "width", "a": ["start": 0, "length": 1], "b": ["start": 5, "length": 1]]]
    json["layouts"] = bad
    check((try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: json))) == nil, "a constraint on a missing track is rejected")
}

do {
    var library = LayoutLibrary.standard
    library.layouts[0].moveColumnDivider(0, to: 0.2)
    library.activeID = library.layouts[1].id
    let data = try! library.encoded()
    let back = try! LayoutLibrary(data: data)
    check(back == library, "round trip")
    check(back.active.name == "Wide Centre", "the active layout survives")

    func rejected(_ edit: (inout [String: Any]) -> Void) -> Bool {
        var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        edit(&json)
        let edited = try! JSONSerialization.data(withJSONObject: json)
        return (try? LayoutLibrary(data: edited)) == nil
    }
    check(rejected { $0["layouts"] = [Any]() }, "no layouts is rejected")
    check(rejected {
        var layouts = $0["layouts"] as! [[String: Any]]
        var zones = layouts[0]["zones"] as! [[String: Any]]
        zones.removeLast()
        layouts[0]["zones"] = zones
        $0["layouts"] = layouts
    }, "a layout with an uncovered cell is rejected")
    check(rejected {
        var layouts = $0["layouts"] as! [[String: Any]]
        layouts[0]["columns"] = [0.5, 0.6, -0.1]
        $0["layouts"] = layouts
    }, "a negative track is rejected")
    check((try? LayoutLibrary(data: Data("not json".utf8))) == nil, "garbage is rejected")

    var orphan = library
    orphan.activeID = UUID()
    check(orphan.active == library.layouts[0], "an unknown active id falls back to the first layout")
    let repaired = try! LayoutLibrary(data: orphan.encoded())
    check(repaired.activeID == library.layouts[0].id, "and is repaired on load")
}

// MARK: Shapes

/// A zone's width over its height on a screen of the layout's shape.
func shape(_ l: Layout, _ zone: Zone) -> Double {
    let rect = l.unitRect(of: zone)
    return Double(rect.width) * l.screenAspect / Double(rect.height)
}

do {
    // Three columns on a 2.4 : 1 screen; the middle held to 16 : 9.
    var l = Layout(name: "a", columns: 3, rows: 1)
    check(l.fit(toAspect: 2.4), "fitted")
    let middle = l.zones[1]
    check(l.canSetAspect(16.0 / 9, for: [middle]), "a shape is offered")
    check(l.setAspect(16.0 / 9, for: [middle]), "and set")
    check(abs(shape(l, middle) - 16.0 / 9) < 1e-9, "the zone has the shape: \(l.columns)")
    check(abs(l.columns[0] - l.columns[2]) < 1e-9, "the sides give way equally: \(l.columns)")
    check(l.aspect(of: middle) == 16.0 / 9 && l.aspect(of: l.zones[0]) == nil, "and it is recorded on that zone only")
    check(!l.canSetAspect(16.0 / 9, for: [middle]), "not offered twice")
    check(l.unmet.isEmpty && l.isValid, "nothing unmet")

    // The same layout on other screens.
    let wider = l.fitted(toAspect: 3.2)
    check(abs(shape(wider, middle) - 16.0 / 9) < 1e-9 && wider.unmet.isEmpty, "a wider screen gives it a narrower share: \(wider.columns)")
    check(wider.columns[1] < l.columns[1], "narrower indeed")
    var narrow = l
    check(!narrow.fit(toAspect: 16.0 / 9), "on a 16 : 9 screen it would need the whole width")
    check(narrow.columns == l.columns, "so the tracks stay")
    check(narrow.unmet == [.aspect(AspectConstraint(zone: middle, ratio: 16.0 / 9))], "and the shape is reported unmet: \(narrow.unmet)")

    // Dragging a side keeps the shape: the height is fixed, so the width is.
    let before = l.columns
    l.moveColumnDivider(0, to: 0.2)
    check(abs(shape(l, middle) - 16.0 / 9) < 1e-9, "still 16 : 9 after a drag")
    check(abs(l.columns[1] - before[1]) < 1e-9 && abs(l.columns[0] - 0.2) < 1e-9, "the zone slides instead: \(l.columns)")
    l.moveColumnDivider(0, to: 0.5)
    check(abs(l.columns[2] - Layout.minTrack) < 1e-9 && abs(l.columns[1] - before[1]) < 1e-9, "as far as the last column allows: \(l.columns)")

    check(l.setAspect(nil, for: [middle]) && l.aspects.isEmpty, "freed")
}

do {
    // A shape ties the two axes together.
    var l = Layout(name: "g", columns: 3, rows: 2)
    l.fit(toAspect: 2.4)
    let corner = l.zones[0]
    check(l.setAspect(1, for: [corner]), "a square corner")
    check(abs(shape(l, corner) - 1) < 1e-9 && l.isValid, "square: \(l.columns) \(l.rows)")
    l.moveRowDivider(0, to: 0.7)
    check(abs(shape(l, corner) - 1) < 1e-9, "taller means wider: \(l.columns) \(l.rows)")
    check(abs(l.rows[0] - 0.7) < 1e-9 && abs(l.columns[0] - 0.7 / 2.4) < 1e-9, "by exactly as much")

    // With the corner's column held equal to the next, that one follows too.
    check(l.setSameSize([l.zones[0], l.zones[1]], axis: .width), "columns 1 and 2 equal")
    l.moveRowDivider(0, to: 0.6)
    check(abs(l.columns[0] - 0.25) < 1e-9 && abs(l.columns[1] - 0.25) < 1e-9, "both follow the row: \(l.columns)")

    // Splitting a neighbour leaves the shape; splitting the zone drops it.
    let below = l.zones.first { $0.column == 0 && $0.row == 1 }!
    check(l.split(below, .leftAndRight), "the zone below splits")
    let wide = l.zones.first { $0.row == 0 && $0.column == 0 }!
    check(wide.columnSpan == 2 && l.aspect(of: wide) == 1 && abs(shape(l, wide) - 1) < 1e-9, "the corner keeps its shape across both halves")
    check(l.split(wide, .topAndBottom) && l.aspects.isEmpty && l.isValid, "and loses it when split itself")
}

do {
    // Constraints that cannot hold together, and what is in the way.
    var l = Layout(name: "x", columns: 3, rows: 1)
    l.fit(toAspect: 3)
    let (a, b, c) = (l.zones[0], l.zones[1], l.zones[2])
    check(l.setAspect(1, for: [a]) && abs(l.columns[0] - 1.0 / 3) < 1e-9, "a square third")
    check(l.setAspect(1.5, for: [b]) && abs(l.columns[1] - 0.5) < 1e-9, "next to a 3 : 2 half: \(l.columns)")
    let snapshot = l
    check(!l.canSetSameSize([a, b], axis: .width) && !l.setSameSize([a, b], axis: .width), "they cannot be the same width")
    check(l == snapshot, "refused without a change")
    // Without the half's shape both could be thirds; without the square's
    // they would be halves, leaving the last column nothing.
    check(l.obstacles(toSameSize: [a, b], axis: .width) == [.aspect(l.aspects[1])],
          "the half's shape is in the way: \(l.obstacles(toSameSize: [a, b], axis: .width))")
    check(!l.setAspect(1, for: [c]), "the last sixth cannot be square")
    check(l.obstacles(toAspect: 1, for: [c]).count == 2, "for the same two reasons")
    check(l.obstacles(toAspect: 0.5, for: [c]).isEmpty && l.canSetAspect(0.5, for: [c]), "but the sixth can be 1 : 2, which it is")

    var plain = Layout(name: "p", columns: 3, rows: 2)
    plain.merge(from: (1, 0), to: (2, 0))
    let inner = plain.zones.first { $0.column == 1 && $0.row == 1 }!
    check(plain.obstacles(toSameSize: [inner, plain.zones[1]], axis: .width).isEmpty, "nothing to blame when it is impossible in itself")
    check(!plain.setAspect(40, for: [plain.zones[0]]), "a shape no track could give is refused")
    check(!plain.setAspect(0, for: [plain.zones[0]]) && !plain.setAspect(.nan, for: [plain.zones[0]]), "as is nonsense")
}

do {
    var library = LayoutLibrary.standard
    library.layouts[0].fit(toAspect: 2.4)
    library.layouts[0].setAspect(4.0 / 3, for: [library.layouts[0].zones[4]])
    let loaded = try? LayoutLibrary(data: library.encoded())
    check(loaded == library && loaded?.layouts[0].aspects.count == 1, "shapes round trip")

    var old = try! JSONSerialization.jsonObject(with: LayoutLibrary.standard.encoded()) as! [String: Any]
    var layouts = old["layouts"] as! [[String: Any]]
    layouts[0]["aspects"] = nil
    layouts[0]["screenAspect"] = nil
    old["layouts"] = layouts
    check((try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: old)))?.layouts[0].aspects.isEmpty == true, "a file without shapes loads")

    var broken = try! JSONSerialization.jsonObject(with: library.encoded()) as! [String: Any]
    layouts = broken["layouts"] as! [[String: Any]]
    var aspects = layouts[0]["aspects"] as! [[String: Any]]
    aspects[0]["ratio"] = -1
    layouts[0]["aspects"] = aspects
    broken["layouts"] = layouts
    check((try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: broken))) == nil, "a negative shape is rejected")
}

// MARK: Splitting one zone

do {
    // A one-track zone gets a new boundary; its neighbours span both halves.
    var l = Layout(name: "s", columns: 3, rows: 2)
    let corner = l.zones.first { $0.column == 0 && $0.row == 0 }!
    check(l.split(corner, .leftAndRight), "a cell splits left and right")
    check(close(l.columns, [1.0 / 6, 1.0 / 6, 1.0 / 3, 1.0 / 3]), "the track is halved: \(l.columns)")
    check(l.zones.count == 7 && l.isValid, "one more zone, still a tiling")
    check(l.zones.contains(Zone(column: 0, row: 1, columnSpan: 2, rowSpan: 1)), "the zone below spans both halves")
    check(l.zones.contains(Zone(column: 2, row: 0, columnSpan: 1, rowSpan: 1)), "later zones move along")

    let below = l.zones.first { $0.row == 1 && $0.column == 0 }!
    check(l.split(below, .leftAndRight), "a two-track zone splits")
    check(l.columns.count == 4 && l.zones.count == 8 && l.isValid, "along the boundary already there")

    check(l.split(l.zones.first { $0.column == 3 && $0.row == 0 }!, .topAndBottom), "top and bottom")
    check(l.rows.count == 3 && close(l.rows, [0.25, 0.25, 0.5]) && l.isValid, "rows halve too: \(l.rows)")
}

do {
    // Splitting one side of a pair held equal: the two halves together stay equal to the other side.
    var l = Layout.presets[1]
    let before = l.columns
    check(l.split(l.zones.first { $0.column == 0 && $0.row == 0 }!, .leftAndRight), "split one side")
    check(l.constraints.contains { $0.axis == .width && $0.a == Span(start: 0, length: 2) && $0.b == Span(start: 3, length: 1) },
          "the constraint now covers both halves: \(l.constraints)")
    check(close(l.columns, [before[0] / 2, before[0] / 2, before[1], before[2]]), "nothing else moves: \(l.columns)")

    var m = Layout.presets[1]
    let centre = m.zones.first { $0.rowSpan == 2 }!
    check(m.split(centre, .topAndBottom), "the full-height centre splits")
    check(m.rows.count == 2 && m.zones.count == 6 && m.isValid, "into the two rows")
}

do {
    var full = Layout(name: "f", columns: Layout.maxColumns, rows: 1)
    let copy = full
    check(!full.canSplit(full.zones[0], .leftAndRight), "no room for another column")
    check(!full.split(full.zones[0], .leftAndRight) && full == copy, "a refused split changes nothing")
    check(full.canSplit(full.zones[0], .topAndBottom), "but rows are free")

    var thin = Layout(name: "t", columns: [0.08, 0.92], rows: [1])
    check(!thin.split(thin.zones[0], .leftAndRight), "halves below the minimum are refused")
}

// MARK: Suggestions and displays

do {
    let shapes: [(Double, Double)] = [(3072, 1280), (5120, 1440), (1512, 982), (2560, 1440), (1440, 2560)]
    for (w, h) in shapes {
        let found = Layout.recommended(width: w, height: h)
        check(!found.isEmpty && found.allSatisfy(\.isValid), "suggestions for \(w) × \(h) are valid")
        check(Set(found.map(\.name)).count == found.count, "and distinctly named")
    }
    check(Layout.recommended(width: 3072, height: 1280)[0].name == "Wide Centre", "an ultrawide leads with a wide centre")
    check(Layout.recommended(width: 5120, height: 1440)[0].columns.count == 4, "a super-ultrawide with four columns")
    check(Layout.recommended(width: 1512, height: 982)[0].name == "Halves", "a laptop with halves")
    check(Layout.recommended(width: 1440, height: 2560).allSatisfy { $0.columns.count == 1 }, "portrait gets rows")

    var renamed = Layout(name: "Mine", columns: 3, rows: 2)
    check(renamed.sameArrangement(as: Layout.presets[0]), "the same grid under another name")
    renamed.moveColumnDivider(0, to: 0.4)
    check(!renamed.sameArrangement(as: Layout.presets[0]), "but not once a divider moves")
}

do {
    var library = LayoutLibrary.standard
    let (a, b, c) = (library.layouts[0], library.layouts[1], library.layouts[2])
    check(library.layout(forDisplay: "x") == nil, "a display given no layout has none")
    library.assign(b.id, toDisplay: "x")
    library.assign(c.id, toDisplay: "y")
    check(library.layout(forDisplay: "x") == b && library.layout(forDisplay: "y") == c, "each display keeps its own")
    check(library.layout(forDisplay: "new") == nil, "a new display does not take another's choice")
    library.assign(b.id, toDisplay: "y")
    check(library.layout(forDisplay: "x") == b && library.layout(forDisplay: "y") == b, "one layout serves several displays")
    library.unassign(display: "y")
    check(library.layout(forDisplay: "y") == nil && library.layout(forDisplay: "x") == b, "and one of them can be left with none")
    library.assign(UUID(), toDisplay: "x")
    check(library.layout(forDisplay: "x") == b, "an unknown layout is not assigned")

    let loaded = try! LayoutLibrary(data: library.encoded())
    check(loaded == library, "assignments survive a round trip")

    check(library.remove(b.id) == c.id, "removing returns the next layout")
    check(library.assignments["x"] == nil && library.layout(forDisplay: "x") == nil, "its display is left unassigned")
    library.remove(a.id)
    check(library.remove(c.id) == nil && library.layouts.count == 1, "the last layout stays")

    // A file from before displays had their own layouts.
    var old = try! JSONSerialization.jsonObject(with: LayoutLibrary.standard.encoded()) as! [String: Any]
    old["assignments"] = nil
    let upgraded = try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: old))
    check(upgraded?.assignments.isEmpty == true && upgraded?.layouts.count == 3, "an older file still loads")

    // A file from when "mirror" was a switch: it becomes a constraint.
    var mirrored = try! JSONSerialization.jsonObject(with: LayoutLibrary.standard.encoded()) as! [String: Any]
    var layouts = mirrored["layouts"] as! [[String: Any]]
    check(layouts[0]["mirrorColumns"] == nil, "the switches are no longer written")
    layouts[0]["mirrorColumns"] = true
    layouts[0]["mirrorRows"] = false
    mirrored["layouts"] = layouts
    let converted = try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: mirrored))
    check(converted?.layouts[0].constraints == [SizeConstraint(axis: .width, a: Span(start: 0, length: 1), b: Span(start: 2, length: 1))],
          "a mirror switch loads as a constraint: \(String(describing: converted?.layouts[0].constraints))")
    var wideOld = Layout(name: "Wide Centre", columns: [1, 2, 1], rows: [1, 1])
    wideOld.merge(from: (1, 0), to: (1, 1))
    check(!wideOld.sameArrangement(as: Layout.presets[1]), "constraints are part of the arrangement")

    var stale = try! JSONSerialization.jsonObject(with: LayoutLibrary.standard.encoded()) as! [String: Any]
    stale["assignments"] = ["x": UUID().uuidString]
    check((try? LayoutLibrary(data: JSONSerialization.data(withJSONObject: stale)))?.assignments.isEmpty == true,
          "an assignment to a missing layout is dropped on load")
}

// MARK: Merging libraries

do {
    let base = LayoutLibrary.standard
    let (a, b, c) = (base.layouts[0], base.layouts[1], base.layouts[2])

    check(LayoutLibrary.merged(base: base, local: base, remote: base) == base, "nothing changed, nothing changes")

    // Each side changes a different layout: both changes are kept.
    var local = base, remote = base
    local.layouts[0].name = "Mine"
    remote.layouts[1].name = "Theirs"
    var merged = LayoutLibrary.merged(base: base, local: local, remote: remote)
    check(merged.layouts.map(\.name) == ["Mine", "Theirs", c.name], "changes on both sides: \(merged.layouts.map(\.name))")

    // Both change the same one: this computer's wins.
    remote.layouts[0].name = "Other"
    merged = LayoutLibrary.merged(base: base, local: local, remote: remote)
    check(merged.layouts[0].name == "Mine", "a clash goes to this computer")

    // Added on each side.
    local = base; remote = base
    local.layouts.append(Layout(name: "L", columns: 2, rows: 2))
    remote.layouts.append(Layout(name: "R", columns: 5, rows: 1))
    merged = LayoutLibrary.merged(base: base, local: local, remote: remote)
    check(merged.layouts.map(\.name) == [a.name, b.name, c.name, "L", "R"], "additions from both: \(merged.layouts.map(\.name))")

    // Removed elsewhere, untouched here: gone. Removed elsewhere but edited here: kept.
    local = base; remote = base
    remote.remove(b.id)
    check(!LayoutLibrary.merged(base: base, local: local, remote: remote).layouts.contains { $0.id == b.id }, "a removal elsewhere is honoured")
    local.layouts[1].name = "Edited"
    check(LayoutLibrary.merged(base: base, local: local, remote: remote).layouts.contains { $0.name == "Edited" }, "unless it was edited here")
    // Removed here: stays gone, even if it was edited elsewhere meanwhile (a clash, and this computer's side wins).
    local = base; remote = base
    local.remove(b.id)
    check(!LayoutLibrary.merged(base: base, local: local, remote: remote).layouts.contains { $0.id == b.id }, "a removal here holds")
    remote.layouts[1].name = "Edited there"
    check(!LayoutLibrary.merged(base: base, local: local, remote: remote).layouts.contains { $0.id == b.id }, "even against an edit elsewhere")

    // Displays: each side's choices are kept; a clash goes to this computer.
    local = base; remote = base
    local.assign(b.id, toDisplay: "here")
    remote.assign(c.id, toDisplay: "there")
    merged = LayoutLibrary.merged(base: base, local: local, remote: remote)
    check(merged.assignments == ["here": b.id, "there": c.id] && merged.activeID == b.id, "both displays keep their layouts: \(merged.assignments)")
    remote.assign(c.id, toDisplay: "here")
    check(LayoutLibrary.merged(base: base, local: local, remote: remote).assignments["here"] == b.id, "this computer's choice for a display wins")
    // A display whose layout was removed elsewhere falls back.
    local = base; remote = base
    local.assign(b.id, toDisplay: "here")
    let agreed = local
    remote = agreed
    remote.remove(b.id)
    merged = LayoutLibrary.merged(base: agreed, local: local, remote: remote)
    check(merged.assignments["here"] == nil && merged.layouts.contains { $0.id == merged.activeID }, "no display is left pointing at nothing")

    // First time: two computers that both started with the standard layouts.
    var other = LayoutLibrary.standard // same layouts under other ids
    other.layouts.append(Layout(name: "Extra", columns: 4, rows: 1))
    var mine = base
    mine.assign(b.id, toDisplay: "here")
    mine.layouts[2].name = "Halves, mine"
    merged = LayoutLibrary.merged(base: nil, local: mine, remote: other)
    check(merged.layouts.map(\.name).sorted() == ["Extra", "Grid 3 × 2", "Halves", "Halves, mine", "Wide Centre"],
          "standard layouts are not doubled: \(merged.layouts.map(\.name))")
    check(merged.assignments["here"] == other.layouts[1].id && merged.activeID == other.layouts[1].id, "and choices follow to the kept copy")
    check((try? LayoutLibrary(data: merged.encoded())) == merged, "the result is a valid library")

    // The same kind of screen elsewhere starts with the same layout.
    var library = base
    library.assign(c.id, toDisplay: "uuid-1", model: "model:Dell@6144x2560")
    check(library.layout(forDisplay: "uuid-2", model: "model:Dell@6144x2560") == c, "a model stands in for an unknown monitor")
    library.assign(a.id, toDisplay: "uuid-9")
    check(library.layout(forDisplay: "uuid-1", model: "model:Other") == c && library.layout(forDisplay: "x") == nil, "its own choice first; no other falls to it")
    library.unassign(display: "uuid-2", model: "model:Dell@6144x2560")
    check(library.layout(forDisplay: "uuid-2", model: "model:Dell@6144x2560") == nil
          && library.layout(forDisplay: "uuid-1", model: "model:Dell@6144x2560") == c, "unassigning one leaves its twin's own choice")
}

// MARK: Monitor history

do {
    var library = LayoutLibrary.standard
    let (a, b) = (library.layouts[0], library.layouts[1])
    let day0 = Date(timeIntervalSince1970: 1_800_000_000)
    check(library.see(id: "u1", name: "Dell", width: 3072, height: 1280, scale: 2, computer: "Desk", at: day0), "a new monitor is recorded")
    check(library.monitors["u1"]?.model == "model:Dell@6144x2560", "with its make and resolution")
    check(!library.see(id: "u1", name: "Dell", width: 3072, height: 1280, scale: 2, computer: "Desk", at: day0 + 3600), "seen again soon after: nothing to write")
    check(library.see(id: "u1", name: "Dell", width: 3072, height: 1280, scale: 2, computer: "Desk", at: day0 + 86_400)
          && library.monitors["u1"]?.firstSeen == day0 && library.monitors["u1"]?.lastSeen == day0 + 86_400, "a day later the last-seen time moves, the first stays")
    check(library.see(id: "u1", name: "Dell", width: 3072, height: 1280, scale: 2, computer: "Laptop", at: day0 + 86_500)
          && library.monitors["u1"]?.computer == "Laptop", "another computer is noted at once")
    library.see(id: "u2", name: "Built-in", width: 1512, height: 982, scale: 2, at: day0)
    check(library.history.map(\.id) == ["u1", "u2"], "history runs latest first")

    // The recorded model does the standing in.
    library.assign(b.id, toDisplay: "u1")
    library.see(id: "u3", name: "Dell", width: 3072, height: 1280, scale: 2, at: day0)
    check(library.layout(forDisplay: "u3") == b && library.layout(forDisplay: "u2") == nil, "a second monitor of the model takes its layout, another does not")
    check(Set(library.monitors(using: b.id).map(\.id)) == ["u1", "u3"] && library.monitors(using: a.id).isEmpty, "who uses a layout, and that nobody uses another")
    check((try? LayoutLibrary(data: library.encoded())) == library, "history survives a round trip")

    // Histories add up; neither side can erase the other's.
    var other = LayoutLibrary.standard
    other.layouts = library.layouts
    other.see(id: "u1", name: "Dell", width: 3072, height: 1280, scale: 2, computer: "Old", at: day0 - 500)
    other.see(id: "u9", name: "LG", width: 2560, height: 1440, scale: 1, at: day0)
    let merged = LayoutLibrary.merged(base: library, local: library, remote: other)
    check(Set(merged.monitors.keys) == ["u1", "u2", "u3", "u9"], "both histories are kept, even when one side dropped some")
    check(merged.monitors["u1"]?.computer == "Laptop" && merged.monitors["u1"]?.firstSeen == day0 - 500, "the later sighting, the earliest first sighting")
    // A new computer picks something for its monitor, then signs in.
    var fresh = LayoutLibrary.standard
    fresh.layouts = library.layouts
    fresh.see(id: "u7", name: "Dell", width: 3072, height: 1280, scale: 2, at: day0)
    fresh.see(id: "u8", name: "Odd", width: 1000, height: 1000, scale: 1, at: day0)
    fresh.assign(a.id, toDisplay: "u7")
    fresh.assign(a.id, toDisplay: "u8")
    let joined = LayoutLibrary.merged(base: nil, local: fresh, remote: library)
    check(joined.layout(forDisplay: "u7") == b, "the account's layout for that model wins over the first pick")
    check(joined.layout(forDisplay: "u8") == a && joined.layout(forDisplay: "u1") == b, "a monitor the account does not know keeps its own")
    let back = LayoutLibrary.merged(base: library, local: other, remote: library)
    check(back.monitors == merged.monitors, "whichever side merges")
}

// MARK: Versions

do {
    check(isVersion("0.10.0", newerThan: "0.9.2"), "numbers, not text")
    check(isVersion("v0.6.1", newerThan: "0.6.0") && isVersion("1.0", newerThan: "v0.99.99"), "a leading v is ignored")
    check(!isVersion("0.6.0", newerThan: "0.6.0") && !isVersion("0.6", newerThan: "0.6.0"), "the same version is not newer")
    check(!isVersion("0.5.9", newerThan: "0.6.0") && !isVersion("junk", newerThan: "0.0.1"), "older and nonsense are not newer")
    check(isVersion("0.6.0.1", newerThan: "0.6.0"), "a missing part counts as zero")
}

// MARK: Coordinate flip

do {
    // A 100-high rect at the top of a 1000-high primary display.
    let flipped = flipY(CGRect(x: 5, y: 900, width: 50, height: 100), primaryHeight: 1000)
    check(flipped == CGRect(x: 5, y: 0, width: 50, height: 100), "rect flips to the top: \(flipped)")
    let twice = flipY(flipY(CGPoint(x: 3, y: 7), primaryHeight: 1000), primaryHeight: 1000)
    check(twice == CGPoint(x: 3, y: 7), "flip is its own inverse")
    // A display below the primary one has negative Cocoa y and Quartz y beyond the primary height.
    check(flipY(CGRect(x: 0, y: -500, width: 10, height: 500), primaryHeight: 1000).minY == 1000, "display below the primary")
}

if failures > 0 {
    print("\(failures) check(s) failed")
    exit(1)
}
print("all checks passed")
