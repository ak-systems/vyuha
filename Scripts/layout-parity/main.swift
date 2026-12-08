// Records what the Swift layout engine answers to seeded random edits: fixtures/layout-parity.json, which the Rust
// engine (crates/vyuha-core/tests/parity.rs) and the TypeScript one (ui/src/engine/layout.parity.test.ts) replay.
// After the engine changes, port the change to both and record again:
//   swiftc -O -o build/layout-parity Sources/VyuhaCore/*.swift Scripts/layout-parity/main.swift
//   build/layout-parity > fixtures/layout-parity.json
import Foundation

struct LCG { var s: UInt64
  mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
  mutating func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
  mutating func unit() -> Double { Double(next() % 10000) / 10000 }
}
func z(_ zone: Zone) -> [Int] { [zone.column, zone.row, zone.columnSpan, zone.rowSpan] }
func sp(_ s: Span) -> [Int] { [s.start, s.length] }
func con(_ c: Constraint) -> Any {
  switch c {
  case .size(let s): return ["size", s.axis.rawValue, sp(s.a), sp(s.b)] as [Any]
  case .aspect(let a): return ["aspect", z(a.zone), a.ratio] as [Any]
  }
}
func snap(_ l: Layout) -> [String: Any] {
  ["columns": l.columns, "rows": l.rows, "zones": l.zones.map(z),
   "constraints": l.constraints.map { [$0.axis.rawValue, sp($0.a), sp($0.b)] as [Any] },
   "aspects": l.aspects.map { [z($0.zone), $0.ratio] as [Any] }, "screenAspect": l.screenAspect,
   "valid": l.isValid, "unmet": l.unmet.map(con),
   "groupsW": l.sizeGroups(.width).map { $0.map(sp) }, "groupsH": l.sizeGroups(.height).map { $0.map(sp) }]
}
let ratios: [Double] = [16.0/9, 1.6, 1.5, 4.0/3, 1, 21.0/9, 0.75, 9.0/16]
let screens: [Double] = [1.6, 16.0/9, 2.37, 3.55, 0.5625, 1.25]
var cases: [Any] = []
for seed in 1...24 {
  var r = LCG(s: UInt64(seed) &* 7919)
  var l: Layout
  switch seed % 4 {
  case 0: l = Layout(name: "s", columns: 3, rows: 2)
  case 1: l = Layout.presets[1]
  case 2: l = Layout(name: "s", columns: [1, 2, 1, 1], rows: [2, 1, 1])
  default: l = Layout.recommended(width: 3440, height: 1440)[r.int(5)]
  }
  var steps: [Any] = []
  func pick(_ n: Int) -> [Int] { var out: [Int] = []; for _ in 0..<n { out.append(r.int(l.zones.count)) }; return out }
  for _ in 0..<22 {
    var step: [String: Any] = [:]
    let axis: Axis = r.int(2) == 0 ? .width : .height
    switch r.int(12) {
    case 0: let n = 1 + r.int(9); step = ["op": "count", "axis": axis.rawValue, "n": n]
      if axis == .width { l.setColumnCount(n) } else { l.setRowCount(n) }
    case 1, 2, 3: let i = r.int(8) - 1; let p = r.unit() * 1.1 - 0.05; step = ["op": "move", "axis": axis.rawValue, "i": i, "p": p]
      if axis == .width { l.moveColumnDivider(i, to: p) } else { l.moveRowDivider(i, to: p) }
    case 4: let a = (r.int(l.columns.count), r.int(l.rows.count)), b = (r.int(l.columns.count), r.int(l.rows.count))
      step = ["op": "merge", "a": [a.0, a.1], "b": [b.0, b.1]]; l.merge(from: a, to: b)
    case 5, 6: let i = r.int(l.zones.count); let d: SplitDirection = axis == .width ? .leftAndRight : .topAndBottom
      let zone = l.zones[i]; let can = l.canSplit(zone, d); let ok = l.split(zone, d)
      step = ["op": "split", "zone": z(zone), "axis": axis.rawValue, "ok": ok, "can": can]
    case 7: let zone = l.zones[r.int(l.zones.count)]; step = ["op": "cells", "zone": z(zone)]; l.splitIntoCells(zone)
    case 8, 9: let g = pick(2 + r.int(2)).map { l.zones[$0] }
      let can = l.canSetSameSize(g, axis: axis); let obs = l.obstacles(toSameSize: g, axis: axis).map(con)
      let linked = l.linked(to: g[0], axis: axis).map(z)
      let ok = l.setSameSize(g, axis: axis)
      step = ["op": "same", "group": g.map(z), "axis": axis.rawValue, "ok": ok, "can": can, "obstacles": obs, "linked": linked]
    case 10: let g = pick(1 + r.int(2)).map { l.zones[$0] }
      if r.int(5) == 0 { step = ["op": "aspect", "group": g.map(z), "ok": l.setAspect(nil, for: g)] }
      else { let ratio = ratios[r.int(ratios.count)]
        let can = l.canSetAspect(ratio, for: g); let obs = l.obstacles(toAspect: ratio, for: g).map(con)
        let ok = l.setAspect(ratio, for: g)
        step = ["op": "aspect", "group": g.map(z), "ratio": ratio, "ok": ok, "can": can, "obstacles": obs] }
    default:
      if r.int(3) == 0 { let g = pick(1 + r.int(2)).map { l.zones[$0] }; step = ["op": "free", "group": g.map(z), "axis": axis.rawValue]; l.free(g, axis: axis) }
      else { let a = screens[r.int(screens.count)]; step = ["op": "fit", "aspect": a, "ok": l.fit(toAspect: a)] }
    }
    step["after"] = snap(l)
    steps.append(step)
  }
  cases.append(["seed": seed, "steps": steps])
}
// The start of each case is rebuilt by the test from the same recipe; record it too so nothing is assumed.
var starts: [Any] = []
for seed in 1...24 {
  var r = LCG(s: UInt64(seed) &* 7919)
  let l: Layout
  switch seed % 4 {
  case 0: l = Layout(name: "s", columns: 3, rows: 2)
  case 1: l = Layout.presets[1]
  case 2: l = Layout(name: "s", columns: [1, 2, 1, 1], rows: [2, 1, 1])
  default: l = Layout.recommended(width: 3440, height: 1440)[r.int(5)]
  }
  starts.append(snap(l))
}
let sizes: [[Double]] = [[1512, 982], [1920, 1080], [2560, 1440], [3440, 1440], [5120, 1440], [5120, 2160], [1080, 1920], [1728, 1117], [3840, 1080]]
let rec = sizes.map { s in ["width": s[0], "height": s[1], "layouts": Layout.recommended(width: s[0], height: s[1]).map { l -> [String: Any] in var x = snap(l); x["name"] = l.name; return x }] as [String: Any] }
let presets = Layout.presets.map { l -> [String: Any] in var x = snap(l); x["name"] = l.name; return x }
let out: [String: Any] = ["cases": cases, "starts": starts, "recommended": rec, "presets": presets]
FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]))
