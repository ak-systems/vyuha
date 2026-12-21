/** Removing zones: what is left always fills the screen, and only what must change does. */
import { expect, test } from "bun:test";
import fixture from "../../../fixtures/layout-parity.json";
import { grid, merge, newLayout, recommended, removeZones, sameArrangement, setAspect, setSameSize, split, unmet } from "./layout";
import { isValidLayout, zoneRects, type Layout, type Zone } from "./library";

const at = (l: Layout, column: number, row: number): Zone => l.zones.find((z) => z.column === column && z.row === row)!;
const rects = (l: Layout) => zoneRects(l).map((r) => [r.x, r.y, r.width, r.height].map((v) => Math.round(v * 1e6) / 1e6));
const removed = (l: Layout, ...zones: Zone[]): Layout => {
  const next = removeZones(l, zones)!;
  expect(next).not.toBeNull();
  expect(isValidLayout(next)).toBe(true);
  expect(next.zones.length).toBe(l.zones.length - zones.length);
  return next;
};

test("a zone from edge to edge gives its room to the others in proportion", () => {
  const thirds = grid("Thirds", 3, 1);
  expect(removed(thirds, at(thirds, 1, 0)).columns).toEqual([0.5, 0.5]);
  const uneven = newLayout("Uneven", [2, 1, 1], [1]);
  expect(rects(removed(uneven, at(uneven, 2, 0)))).toEqual([[0, 0, 0.666667, 1], [0.666667, 0, 0.333333, 1]]);
  const rows = grid("Rows", 1, 4);
  expect(removed(rows, at(rows, 0, 3)).rows.length).toBe(3);
});

test("any other is grown over by the neighbour that fits its side, and the rest stay", () => {
  const six = grid("Six", 3, 2);
  // The one below, not the ones beside: the zone is wider than it is tall.
  expect(rects(removed(six, at(six, 1, 0)))).toEqual([[0, 0, 0.333333, 0.5], [0.333333, 0, 0.333333, 1], [0.666667, 0, 0.333333, 0.5], [0, 0.5, 0.333333, 0.5], [0.666667, 0.5, 0.333333, 0.5]]);
  // One wide zone over two: the top grows over neither half, the other half does.
  const nested = merge(grid("Nested", 2, 2), { column: 0, row: 0 }, { column: 1, row: 0 });
  const without = removed(nested, at(nested, 0, 1));
  expect(rects(without)).toEqual([[0, 0, 1, 0.5], [0, 0.5, 1, 0.5]]);
  expect(without.columns).toEqual([1]); // the line between the halves went with it
});

test("removing half of a split zone gives back what was there", () => {
  for (const l of [grid("Halves", 2, 1), grid("Six", 3, 2), recommended(3440, 1440)[0]!]) {
    for (const zone of l.zones) {
      for (const direction of ["leftAndRight", "topAndBottom"] as const) {
        const two = split(l, zone, direction)!;
        const halves = two.zones.filter((z) => !rects(l).some((r) => JSON.stringify(r) === JSON.stringify(rects({ ...two, zones: [z] })[0])));
        expect(halves.length).toBe(2);
        for (const half of halves) {
          const back = removed(two, half);
          // Edge to edge, a half's room is everyone's; anywhere else it goes back to its other half.
          if (half.rowSpan !== two.rows.length && half.columnSpan !== two.columns.length) expect(rects(back)).toEqual(rects(l));
          expect(back.columns.length).toBe(l.columns.length);
          expect(back.rows.length).toBe(l.rows.length);
        }
      }
    }
  }
});

test("several go at once, the last one stays, and one not in the layout is no zone to remove", () => {
  const six = grid("Six", 3, 2);
  expect(rects(removed(six, at(six, 1, 0), at(six, 1, 1)))).toEqual([[0, 0, 0.5, 0.5], [0.5, 0, 0.5, 0.5], [0, 0.5, 0.5, 0.5], [0.5, 0.5, 0.5, 0.5]]);
  expect(rects(removed(six, ...six.zones.slice(1)))).toEqual([[0, 0, 1, 1]]);
  expect(removeZones(six, six.zones)).toBeNull();
  expect(removeZones(grid("One", 1, 1), grid("One", 1, 1).zones)).toBeNull();
  expect(removeZones(six, [])).toBeNull();
  expect(removeZones(six, [{ column: 0, row: 0, columnSpan: 2, rowSpan: 1 }])).toBeNull();
});

test("a zone every neighbour reaches past (a pinwheel's middle) closes up", () => {
  const zones: Zone[] = [[0, 0, 2, 1], [2, 0, 1, 2], [1, 2, 2, 1], [0, 1, 1, 2], [1, 1, 1, 1]].map(([column, row, columnSpan, rowSpan]) => ({ column: column!, row: row!, columnSpan: columnSpan!, rowSpan: rowSpan! }));
  const wheel = newLayout("Wheel", [1, 1, 1], [1, 1, 1], zones);
  expect(removed(wheel, at(wheel, 1, 1)).columns).toEqual([0.5, 0.5]);
});

test("constraints on the zones that stay go on holding; those of the one removed go", () => {
  let four = grid("Four", 4, 1);
  four = setSameSize(newLayout("Four", [3, 1, 2, 2], [1]), [four.zones[0]!, four.zones[1]!], "width")!;
  const less = removed(four, at(four, 3, 0));
  expect(less.constraints.length).toBe(1);
  expect(Math.abs(less.columns[0]! - less.columns[1]!)).toBeLessThan(1e-9);
  expect(removed(four, at(four, 0, 0)).constraints).toEqual([]);
  const six = grid("Six", 3, 2);
  const shaped = setAspect({ ...six, screenAspect: 1.6 }, 1, [at(six, 0, 0)])!;
  expect(removed(shaped, at(shaped, 0, 0)).aspects).toEqual([]);
  const kept = removed(shaped, at(shaped, 2, 1));
  expect(kept.aspects.length).toBe(1);
  expect(unmet(kept)).toEqual([]);
});

test("from any arrangement: a valid layout, one zone fewer, no gap", () => {
  type Snap = { columns: number[]; rows: number[]; zones: number[][]; constraints: [string, number[], number[]][]; aspects: [number[], number][]; screenAspect: number };
  const zone = ([column, row, columnSpan, rowSpan]: number[]): Zone => ({ column: column!, row: row!, columnSpan: columnSpan!, rowSpan: rowSpan! });
  const span = ([start, length]: number[]) => ({ start: start!, length: length! });
  const data = fixture as unknown as { cases: { steps: { after: Snap }[] }[] };
  let tried = 0;
  for (const s of data.cases.flatMap((c) => c.steps.map((x) => x.after))) {
    const l: Layout = {
      id: "0", name: "s", columns: s.columns, rows: s.rows, zones: s.zones.map(zone), screenAspect: s.screenAspect,
      constraints: s.constraints.map(([axis, a, b]) => ({ axis: axis as "width", a: span(a), b: span(b) })), aspects: s.aspects.map(([z, ratio]) => ({ zone: zone(z), ratio })),
    };
    if (l.zones.length < 2) continue;
    l.zones.forEach((z, i) => {
      tried++;
      const next = removed(l, z);
      expect(sameArrangement(next, l)).toBe(false);
      // The room of the one removed is all taken, by zones that changed for it.
      const [before, after] = [rects(l), rects(next)];
      const moved = after.filter((r) => !before.some((b) => b.every((v, k) => Math.abs(v - r[k]!) < 2e-6)));
      const room = before[i]![2]! * before[i]![3]!;
      const total = after.reduce((a, r) => a + r[2]! * r[3]!, 0);
      expect(Math.abs(total - 1)).toBeLessThan(1e-3);
      expect(moved.length).toBeGreaterThan(0);
      expect(moved.reduce((a, r) => a + r[2]! * r[3]!, 0)).toBeGreaterThan(room - 1e-3);
      // Another half of the zones, taken together, leaves a layout too.
      const some = l.zones.filter((_, k) => (k + i) % 2 === 0);
      const fewer = removeZones(l, some);
      if (fewer) { expect(isValidLayout(fewer)).toBe(true); expect(fewer.zones.length).toBe(l.zones.length - some.length); }
    });
  }
  expect(tried).toBeGreaterThan(1000);
});
