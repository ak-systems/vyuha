// A plain executable, not XCTest: the Command Line Tools ship no test
// framework. Run with `Scripts/test.sh`; exits non-zero on failure.
import CoreGraphics
import Foundation
import VyuhaCore

var failures = 0

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(message)")
    }
}

let grid = Grid()

// The user's display, minus a menu bar, at an offset origin.
let areas = [
    CGRect(x: 0, y: 0, width: 6144, height: 2535),
    CGRect(x: -1920, y: 37, width: 1920, height: 1043),
    CGRect(x: 0, y: 0, width: 1000, height: 701), // not divisible by 3 or 2
]

for area in areas {
    let cells = (0..<grid.count).map { grid.cell($0, in: area) }

    check(cells.count == 6, "six cells")
    let total = cells.reduce(0) { $0 + $1.width * $1.height }
    check(total == area.width * area.height, "cells cover the area exactly: \(total)")
    for (i, a) in cells.enumerated() {
        check(area.contains(a), "cell \(i) inside the area")
        check(a.minX == a.minX.rounded() && a.width == a.width.rounded(), "cell \(i) on whole points")
        for (j, b) in cells.enumerated() where j > i {
            check(a.intersection(b).isEmpty || a.intersection(b).width == 0 || a.intersection(b).height == 0,
                  "cells \(i) and \(j) do not overlap")
        }
    }

    // Row-major from the top-left.
    check(cells[0].minX == area.minX && cells[0].maxY == area.maxY, "cell 0 is top-left")
    check(cells[2].maxX == area.maxX && cells[2].maxY == area.maxY, "cell 2 is top-right")
    check(cells[3].minX == area.minX && cells[3].minY == area.minY, "cell 3 is bottom-left")
    check(cells[5].maxX == area.maxX && cells[5].minY == area.minY, "cell 5 is bottom-right")
    check(abs(cells[1].midX - area.midX) <= 1, "cell 1 is centred")

    // Equal sizes, to within the one point rounding can move an edge.
    for c in cells {
        check(abs(c.width - area.width / 3) <= 1, "equal widths")
        check(abs(c.height - area.height / 2) <= 1, "equal heights")
    }

    for i in 0..<grid.count {
        let c = cells[i]
        check(grid.index(at: CGPoint(x: c.midX, y: c.midY), in: area) == i, "centre of cell \(i) hits it")
        // Just inside a cell's corner is outside its drop target.
        check(grid.index(at: CGPoint(x: c.minX + 2, y: c.minY + 2), in: area) == nil, "corner of cell \(i) is free")
        check(c.contains(grid.pad(i, in: area)), "pad \(i) inside its cell")
    }
    check(grid.index(at: CGPoint(x: area.minX - 10, y: area.midY), in: area) == nil, "outside the area is free")
}

// Coordinate flip: a 100-high rect at the top of a 1000-high primary display.
let flipped = flipY(CGRect(x: 5, y: 900, width: 50, height: 100), primaryHeight: 1000)
check(flipped == CGRect(x: 5, y: 0, width: 50, height: 100), "rect flips to the top: \(flipped)")
check(flipY(flipY(CGPoint(x: 3, y: 7), primaryHeight: 1000), primaryHeight: 1000) == CGPoint(x: 3, y: 7), "flip is its own inverse")
// A display below the primary one has negative Cocoa y and Quartz y beyond the primary height.
check(flipY(CGRect(x: 0, y: -500, width: 10, height: 500), primaryHeight: 1000).minY == 1000, "display below the primary")

if failures > 0 {
    print("\(failures) check(s) failed")
    exit(1)
}
print("all checks passed")
