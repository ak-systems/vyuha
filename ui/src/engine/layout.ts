/**
 * Editing one layout, as the Vyuha app does it: a port of `Layout`'s editing and solving in the app's
 * Sources/VyuhaCore/Layout.swift, operation for operation, so the page and the app arrange the same tracks from the same
 * gesture (`layout.parity.test.ts` replays the app's own answers). Plain data in, plain data out: every change returns a
 * new layout (or null where the app's returns false) and keeps fields this file does not know. `removeZones` is this
 * file's own: layouts are edited only here now, and what it returns is an ordinary layout to every version of the app.
 *
 * Everything is solved on the interior track boundaries: the columns' x1..xn-1 followed by the rows'. "Same size" is a
 * linear equation in one axis's boundaries and a shape is one across both; a change is the smallest move of the
 * boundaries that satisfies the equations, so a boundary nothing ties down stays where it is.
 */
import { edges, type AspectConstraint, type Layout, type SizeConstraint, type Span, type Zone } from "./library";

export type Axis = "width" | "height";
export type SplitDirection = "leftAndRight" | "topAndBottom";
export type Constraint = { kind: "size"; size: SizeConstraint } | { kind: "aspect"; aspect: AspectConstraint };
export interface Cell { column: number; row: number }

export const MAX_COLUMNS = 8;
export const MAX_ROWS = 6;
/** The smallest a track may become, as a fraction of the screen. */
export const MIN_TRACK = 0.05;

const sum = (xs: number[]): number => xs.reduce((a, b) => a + b, 0);
const normalised = (weights: number[]): number[] => {
  const total = sum(weights);
  return weights.map((w) => w / total);
};
const widthsOf = (interior: number[]): number[] => {
  const e = [0, ...interior, 1];
  return e.slice(1).map((x, i) => x - e[i]!);
};
const tracksOf = (l: Layout, axis: Axis): number[] => (axis === "width" ? l.columns : l.rows);
const withTracks = (l: Layout, tracks: number[], axis: Axis): Layout => (axis === "width" ? { ...l, columns: tracks } : { ...l, rows: tracks });

export const sameZone = (a: Zone, b: Zone): boolean => a.column === b.column && a.row === b.row && a.columnSpan === b.columnSpan && a.rowSpan === b.rowSpan;
export const sameSpan = (a: Span, b: Span): boolean => a.start === b.start && a.length === b.length;
const sameSize = (a: SizeConstraint, b: SizeConstraint): boolean => a.axis === b.axis && sameSpan(a.a, b.a) && sameSpan(a.b, b.b);
const sameAspect = (a: AspectConstraint, b: AspectConstraint): boolean => sameZone(a.zone, b.zone) && a.ratio === b.ratio;
const has = (zones: Zone[], z: Zone): boolean => zones.some((x) => sameZone(x, z));
const hasSpan = (spans: Span[], s: Span): boolean => spans.some((x) => sameSpan(x, s));

/** The tracks a zone covers along one axis. */
export const spanOf = (z: Zone, axis: Axis): Span => (axis === "width" ? { start: z.column, length: z.columnSpan } : { start: z.row, length: z.rowSpan });
const withSpan = (z: Zone, s: Span, axis: Axis): Zone =>
  axis === "width" ? { column: s.start, row: z.row, columnSpan: s.length, rowSpan: z.rowSpan } : { column: z.column, row: s.start, columnSpan: z.columnSpan, rowSpan: s.length };
const covers = (z: Zone, column: number, row: number): boolean => column >= z.column && column < z.column + z.columnSpan && row >= z.row && row < z.row + z.rowSpan;
const sorted = (zones: Zone[]): Zone[] => [...zones].sort((a, b) => a.row - b.row || a.column - b.column);
const cells = (columns: number, rows: number): Zone[] =>
  Array.from({ length: rows }, (_, row) => Array.from({ length: columns }, (_, column) => ({ column, row, columnSpan: 1, rowSpan: 1 }))).flat();

/** A layout from track weights; one zone per cell unless zones are given. */
export function newLayout(name: string, columns: number[], rows: number[], zones?: Zone[], id: string = crypto.randomUUID()): Layout {
  return {
    id: id.toUpperCase(), name, columns: normalised(columns), rows: normalised(rows), zones: sorted(zones ?? cells(columns.length, rows.length)),
    constraints: [], aspects: [], screenAspect: 1.6,
  };
}

/** Equal columns and rows, one zone per cell. */
export const grid = (name: string, columns: number, rows: number, id?: string): Layout =>
  newLayout(name, new Array<number>(columns).fill(1), new Array<number>(rows).fill(1), undefined, id);

// ── Geometry ─────────────────────────────────────────────────────────────────────────────────────────────────────────

export const zoneIndexAt = (l: Layout, column: number, row: number): number => l.zones.findIndex((z) => covers(z, column, row));

const trackAt = (position: number, e: number[]): number => {
  const found = e.findIndex((x, i) => i > 0 && position < x);
  const index = found < 0 ? e.length - 1 : found;
  return Math.min(Math.max(index - 1, 0), e.length - 2);
};

/** The cell under a point of the unit square (y down), clamped to the grid. */
export const cellAt = (l: Layout, x: number, y: number): Cell => ({ column: trackAt(x, edges(l.columns)), row: trackAt(y, edges(l.rows)) });

/** A zone's size on an area of whole points: track boundaries are rounded from the area's edges, as the app places windows. */
export function sizeOn(l: Layout, z: Zone, width: number, height: number): { width: number; height: number } {
  const [xs, ys] = [edges(l.columns), edges(l.rows)];
  return {
    width: Math.round(width * xs[z.column + z.columnSpan]!) - Math.round(width * xs[z.column]!),
    height: Math.round(height * ys[z.row + z.rowSpan]!) - Math.round(height * ys[z.row]!),
  };
}

// ── Solving ──────────────────────────────────────────────────────────────────────────────────────────────────────────

/** One linear equation in the interior boundaries: c · x = k. */
interface Equation { c: number[]; k: number }
const equation = (unknowns: number): Equation => ({ c: new Array<number>(Math.max(unknowns, 0)).fill(0), k: 0 });
/** Adds value × (boundary `edge` of `n` tracks). The outer boundaries are the constants 0 and 1, not unknowns. */
function add(e: Equation, value: number, edge: number, n: number, offset = 0): void {
  if (edge === n) e.k -= value;
  else if (edge > 0) e.c[offset + edge - 1]! += value;
}
const dot = (a: number[], b: number[]): number => a.reduce((s, x, i) => s + x * b[i]!, 0);
/** The first index of the largest magnitude; -1 for none. */
function largest(count: number, from: number, at: (i: number) => number): number {
  let best = -1;
  for (let i = from; i < count; i++) if (best < 0 || Math.abs(at(best)) < Math.abs(at(i))) best = i;
  return best;
}

/** The point nearest `x` that satisfies every equation, or null if they contradict each other. Repeats are ignored. */
function nearest(x: number[], equations: Equation[]): number[] | null {
  const tolerance = 1e-9;
  const kept: Equation[] = [];
  const reduced: Equation[] = [];
  const pivots: number[] = [];
  for (const eq of equations) {
    const row: Equation = { c: [...eq.c], k: eq.k };
    reduced.forEach((other, i) => {
      const pivot = pivots[i]!;
      if (!(Math.abs(row.c[pivot]!) > 0)) return;
      const factor = row.c[pivot]! / other.c[pivot]!;
      for (let j = 0; j < row.c.length; j++) row.c[j]! -= factor * other.c[j]!;
      row.k -= factor * other.k;
    });
    const pivot = largest(row.c.length, 0, (i) => row.c[i]!);
    if (pivot < 0 || !(Math.abs(row.c[pivot]!) > tolerance)) {
      if (Math.abs(row.k) > tolerance) return null; // 0 = something
      continue;
    }
    kept.push(eq);
    reduced.push(row);
    pivots.push(pivot);
  }
  if (kept.length === 0) return x;

  // x' = x − Aᵀy, where (A Aᵀ) y = A x − b.
  const m = kept.length;
  const matrix = kept.map((a) => kept.map((b) => dot(a.c, b.c)));
  const rhs = kept.map((e) => dot(e.c, x) - e.k);
  for (let column = 0; column < m; column++) {
    const best = largest(m, column, (i) => matrix[i]![column]!);
    if (!(Math.abs(matrix[best]![column]!) > 1e-12)) return null;
    [matrix[column], matrix[best]] = [matrix[best]!, matrix[column]!];
    [rhs[column], rhs[best]] = [rhs[best]!, rhs[column]!];
    for (let row = column + 1; row < m; row++) {
      const factor = matrix[row]![column]! / matrix[column]![column]!;
      for (let k = column; k < m; k++) matrix[row]![k]! -= factor * matrix[column]![k]!;
      rhs[row]! -= factor * rhs[column]!;
    }
  }
  const y = new Array<number>(m).fill(0);
  for (let row = m - 1; row >= 0; row--) {
    let s = rhs[row]!;
    for (let k = row + 1; k < m; k++) s -= matrix[row]![k]! * y[k]!;
    y[row] = s / matrix[row]![row]!;
  }
  const result = [...x];
  kept.forEach((e, i) => {
    for (let j = 0; j < result.length; j++) result[j]! -= e.c[j]! * y[i]!;
  });
  return result;
}

const interior = (l: Layout): number[] => [...edges(l.columns).slice(1, -1), ...edges(l.rows).slice(1, -1)];

function widths(l: Layout, boundaries: number[]): { columns: number[]; rows: number[] } {
  const split = l.columns.length - 1;
  return { columns: widthsOf(boundaries.slice(0, split)), rows: widthsOf(boundaries.slice(split)) };
}

/** The layout with its boundaries moved. An axis they leave where it was keeps its tracks to the last bit. */
function adopting(l: Layout, boundaries: number[]): Layout {
  const sizes = widths(l, boundaries);
  const moved = (a: number[], b: number[]) => a.some((x, i) => Math.abs(x - b[i]!) > 1e-12);
  return { ...l, columns: moved(sizes.columns, l.columns) ? sizes.columns : l.columns, rows: moved(sizes.rows, l.rows) ? sizes.rows : l.rows };
}

/** The equations the boundaries must satisfy: one per size constraint, then one per shape. */
function equations(l: Layout): Equation[] {
  const [columnCount, rowCount] = [l.columns.length, l.rows.length];
  const unknowns = columnCount - 1 + rowCount - 1;
  const result: Equation[] = [];
  for (const c of l.constraints) {
    const [n, offset] = c.axis === "width" ? [columnCount, 0] : [rowCount, columnCount - 1];
    const e = equation(unknowns); // (a.end − a.start) − (b.end − b.start) = 0
    add(e, 1, c.a.start + c.a.length, n, offset);
    add(e, -1, c.a.start, n, offset);
    add(e, -1, c.b.start + c.b.length, n, offset);
    add(e, 1, c.b.start, n, offset);
    result.push(e);
  }
  for (const a of l.aspects) {
    // width × screen width = ratio × height × screen height
    const [across, down] = [spanOf(a.zone, "width"), spanOf(a.zone, "height")];
    const scale = a.ratio / l.screenAspect;
    const e = equation(unknowns);
    add(e, 1, across.start + across.length, columnCount);
    add(e, -1, across.start, columnCount);
    add(e, -scale, down.start + down.length, rowCount, columnCount - 1);
    add(e, scale, down.start, rowCount, columnCount - 1);
    result.push(e);
  }
  return result;
}

/** The boundaries after the smallest move that satisfies the equations, or null if that cannot be. */
function solved(l: Layout): number[] | null {
  const moved = nearest(interior(l), equations(l));
  if (!moved) return null;
  const sizes = widths(l, moved);
  return [...sizes.columns, ...sizes.rows].every((s) => s >= MIN_TRACK - 1e-9) ? moved : null;
}

const settled = (l: Layout): Layout | null => {
  const s = solved(l);
  return s ? adopting(l, s) : null;
};

/** Constraints follow zones: one whose tracks no longer match a zone is dropped rather than left to act unseen. */
function pruned(l: Layout): Layout {
  return {
    ...l,
    constraints: l.constraints.filter((c) => {
      const spans = l.zones.map((z) => spanOf(z, c.axis));
      return !sameSpan(c.a, c.b) && hasSpan(spans, c.a) && hasSpan(spans, c.b);
    }),
    aspects: l.aspects.filter((a) => has(l.zones, a.zone)),
  };
}

/** Back in line after a change along one axis: shapes go first, then that axis's sizes, and last its tracks are made equal. */
function settle(start: Layout, axis: Axis): Layout {
  let l = pruned(start);
  let s = settled(l);
  if (s) return s;
  l = { ...l, aspects: [] };
  s = settled(l);
  if (s) return s;
  l = { ...l, constraints: l.constraints.filter((c) => c.axis !== axis) };
  s = settled(l);
  if (s) return s;
  return withTracks(l, normalised(new Array<number>(tracksOf(l, axis).length).fill(1)), axis);
}

// ── Editing ──────────────────────────────────────────────────────────────────────────────────────────────────────────

function resized(weights: number[], count: number): number[] {
  const result = weights.slice(0, count);
  const mean = sum(weights) / weights.length;
  while (result.length < count) result.push(mean);
  return normalised(result);
}

/** After the track counts change: clip zones to the grid, drop those outside it, give every uncovered cell its own zone. */
function refit(l: Layout): Layout {
  const kept: Zone[] = [];
  for (const z of l.zones) {
    if (z.column >= l.columns.length || z.row >= l.rows.length) continue;
    kept.push({ ...z, columnSpan: Math.min(z.columnSpan, l.columns.length - z.column), rowSpan: Math.min(z.rowSpan, l.rows.length - z.row) });
  }
  for (let row = 0; row < l.rows.length; row++) {
    for (let column = 0; column < l.columns.length; column++) {
      if (!kept.some((z) => covers(z, column, row))) kept.push({ column, row, columnSpan: 1, rowSpan: 1 });
    }
  }
  return { ...l, zones: sorted(kept) };
}

export function setTrackCount(l: Layout, axis: Axis, count: number): Layout {
  const limit = axis === "width" ? MAX_COLUMNS : MAX_ROWS;
  return settle(refit(withTracks(l, resized(tracksOf(l, axis), Math.min(Math.max(count, 1), limit)), axis)), axis);
}

/**
 * Moves the boundary after track `divider` to `position` (a fraction from the left or top). Other boundaries move only
 * as far as the constraints make them, and the move stops where a track would become too small. One they pin does not move.
 */
export function moveDivider(l: Layout, axis: Axis, divider: number, position: number): Layout {
  if (!Number.isInteger(divider) || divider < 0 || divider >= tracksOf(l, axis).length - 1 || !Number.isFinite(position)) return l;
  const old = interior(l);
  const pin = equation(old.length);
  pin.c[(axis === "width" ? 0 : l.columns.length - 1) + divider] = 1;
  pin.k = Math.min(Math.max(position, 0), 1);
  const target = nearest(old, [...equations(l), pin]);
  if (!target) return l;
  // The boundaries move in a straight line from old to target, so each track's size is linear along the way: stop at
  // the first one to reach the minimum.
  const [before, after] = [widths(l, old), widths(l, target)];
  const [from, to] = [[...before.columns, ...before.rows], [...after.columns, ...after.rows]];
  let step = 1;
  from.forEach((a, i) => {
    const b = to[i]!;
    if (b < MIN_TRACK && b < a) step = Math.min(step, Math.max(0, (a - MIN_TRACK) / (a - b)));
  });
  if (!(step > 0)) return l;
  return adopting(l, old.map((o, i) => o + step * (target[i]! - o)));
}

/** Merges everything between two cells into one zone; the rectangle grows to take in whole any zone it would cut. */
export function merge(l: Layout, a: Cell, b: Cell): Layout {
  let [c0, c1, r0, r1] = [Math.min(a.column, b.column), Math.max(a.column, b.column), Math.min(a.row, b.row), Math.max(a.row, b.row)];
  const overlaps = (z: Zone) => z.column <= c1 && z.column + z.columnSpan > c0 && z.row <= r1 && z.row + z.rowSpan > r0;
  let grew = true;
  while (grew) {
    grew = false;
    for (const z of l.zones) {
      if (!overlaps(z)) continue;
      const [nc0, nc1, nr0, nr1] = [Math.min(c0, z.column), Math.max(c1, z.column + z.columnSpan - 1), Math.min(r0, z.row), Math.max(r1, z.row + z.rowSpan - 1)];
      if (nc0 !== c0 || nc1 !== c1 || nr0 !== r0 || nr1 !== r1) {
        [c0, c1, r0, r1] = [nc0, nc1, nr0, nr1];
        grew = true;
      }
    }
  }
  const zones = l.zones.filter((z) => !overlaps(z));
  zones.push({ column: c0, row: r0, columnSpan: c1 - c0 + 1, rowSpan: r1 - r0 + 1 });
  return pruned({ ...l, zones: sorted(zones) });
}

/**
 * Splits one zone in two, leaving every other zone as it is. A zone of several tracks divides along the boundary
 * nearest its middle; a zone one track wide gets a new boundary through its middle, and the other zones on that track
 * now span both halves. null when there is no room: the track limit is reached or a half would be below the minimum.
 */
export function split(l: Layout, zone: Zone, direction: SplitDirection): Layout | null {
  const index = l.zones.findIndex((z) => sameZone(z, zone));
  if (index < 0) return null;
  const axis: Axis = direction === "leftAndRight" ? "width" : "height";
  const span = spanOf(zone, axis);
  const others = l.zones.filter((_, i) => i !== index);

  if (span.length >= 2) {
    const e = edges(tracksOf(l, axis));
    const middle = (e[span.start]! + e[span.start + span.length]!) / 2;
    let cut = 1;
    for (let i = 2; i < span.length; i++) if (Math.abs(e[span.start + i]! - middle) < Math.abs(e[span.start + cut]! - middle)) cut = i;
    const zones = [...others, withSpan(zone, { start: span.start, length: cut }, axis), withSpan(zone, { start: span.start + cut, length: span.length - cut }, axis)];
    return pruned({ ...l, zones: sorted(zones) });
  }

  const sizes = [...tracksOf(l, axis)];
  const track = span.start;
  if (sizes.length >= (axis === "width" ? MAX_COLUMNS : MAX_ROWS) || !(sizes[track]! / 2 >= MIN_TRACK - 1e-9)) return null;
  sizes[track]! /= 2;
  sizes.splice(track, 0, sizes[track]!);
  // Everything after the new boundary moves along by one track, and whatever lay across the old track covers both halves.
  const widened = (s: Span): Span => {
    if (s.start > track) return { start: s.start + 1, length: s.length };
    return s.start + s.length > track ? { start: s.start, length: s.length + 1 } : s;
  };
  const zones = [
    ...others.map((z) => withSpan(z, widened(spanOf(z, axis)), axis)),
    withSpan(zone, { start: track, length: 1 }, axis), withSpan(zone, { start: track + 1, length: 1 }, axis),
  ];
  return pruned(withTracks({
    ...l,
    zones: sorted(zones),
    constraints: l.constraints.map((c) => (c.axis === axis ? { ...c, a: widened(c.a), b: widened(c.b) } : c)),
    aspects: l.aspects.map((a) => ({ ...a, zone: withSpan(a.zone, widened(spanOf(a.zone, axis)), axis) })),
  }, sizes, axis));
}

/** Splits a merged zone back into its cells. */
export function splitIntoCells(l: Layout, zone: Zone): Layout {
  const index = l.zones.findIndex((z) => sameZone(z, zone));
  if (index < 0) return l;
  const zones = l.zones.filter((_, i) => i !== index);
  for (let row = zone.row; row < zone.row + zone.rowSpan; row++) {
    for (let column = zone.column; column < zone.column + zone.columnSpan; column++) zones.push({ column, row, columnSpan: 1, rowSpan: 1 });
  }
  return pruned({ ...l, zones: sorted(zones) });
}

// ── Removing ─────────────────────────────────────────────────────────────────────────────────────────────────────────

const endOf = (s: Span): number => s.start + s.length;
const within = (inner: Span, outer: Span): boolean => inner.start >= outer.start && endOf(inner) <= endOf(outer);
const overlap = (a: Span, b: Span): boolean => a.start < endOf(b) && b.start < endOf(a);

/** The layout on new tracks along one axis: `edge` gives each old boundary's new number. What is left with no track is for `pruned`. */
function renumbered(l: Layout, axis: Axis, tracks: number[], edge: (old: number) => number): Layout {
  const moved = (s: Span): Span => ({ start: edge(s.start), length: edge(endOf(s)) - edge(s.start) });
  const placed = (z: Zone): Zone => withSpan(z, moved(spanOf(z, axis)), axis);
  return withTracks({
    ...l,
    zones: l.zones.map(placed),
    constraints: l.constraints.map((c) => (c.axis === axis ? { ...c, a: moved(c.a), b: moved(c.b) } : c)),
    aspects: l.aspects.map((a) => ({ ...a, zone: placed(a.zone) })),
  }, tracks, axis);
}

/** Without the zone and its tracks along `axis`; the other tracks share the room in proportion. null when another zone has no other track. */
function closedUp(l: Layout, zone: Zone, others: Zone[], axis: Axis): Layout | null {
  const gone = spanOf(zone, axis);
  if (others.some((z) => within(spanOf(z, axis), gone))) return null;
  const tracks = tracksOf(l, axis).filter((_, i) => i < gone.start || i >= endOf(gone));
  return settle(renumbered({ ...l, zones: others }, axis, normalised(tracks), (e) => (e <= gone.start ? e : Math.max(gone.start, e - gone.length))), axis);
}

/** Without the zone, the zones along one of its sides grown over it; null when on every side one reaches past its corners. */
function grownOver(l: Layout, zone: Zone, others: Zone[]): Layout | null {
  const [xs, ys] = [edges(l.columns), edges(l.rows)];
  const width = (z: Zone) => (xs[z.column + z.columnSpan]! - xs[z.column]!) * l.screenAspect;
  const height = (z: Zone) => ys[z.row + z.rowSpan]! - ys[z.row]!;
  let best: { axis: Axis; beside: Zone[]; order: number[] } | null = null;
  for (const axis of ["height", "width"] as const) {
    const [gone, along] = [spanOf(zone, axis), axis === "width" ? "height" as const : "width" as const];
    for (const before of [true, false]) {
      const beside = others.filter((z) => {
        const s = spanOf(z, axis);
        return (before ? endOf(s) === gone.start : s.start === endOf(gone)) && overlap(spanOf(z, along), spanOf(zone, along));
      });
      if (beside.length === 0 || !beside.every((z) => within(spanOf(z, along), spanOf(zone, along)))) continue;
      // The side that changes the fewest zones, then the zone's longer side as seen on the screen, then the zones with
      // the least room of their own (half of a split zone goes back to its other half).
      const order = [beside.length, -(axis === "width" ? height(zone) : width(zone)), sum(beside.map((z) => width(z) * height(z)))];
      const differs = best ? order.findIndex((v, i) => Math.abs(v - best!.order[i]!) > 1e-9) : 0;
      if (!best || (differs >= 0 && order[differs]! < best.order[differs]!)) best = { axis, beside, order };
    }
  }
  if (!best) return null;
  const { axis, beside } = best;
  const gone = spanOf(zone, axis);
  let next: Layout = {
    ...l,
    zones: others.map((z) => {
      const s = spanOf(z, axis);
      return beside.includes(z) ? withSpan(z, { start: Math.min(s.start, gone.start), length: s.length + gone.length }, axis) : z;
    }),
  };
  next = pruned(next);
  // A boundary that only the zone needed goes with it, so splitting a zone and removing a half leaves what was there.
  for (let e = endOf(gone); e >= gone.start; e--) {
    const tracks = tracksOf(next, axis);
    if (e <= 0 || e >= tracks.length || next.zones.some((z) => spanOf(z, axis).start === e || endOf(spanOf(z, axis)) === e)) continue;
    next = renumbered(next, axis, [...tracks.slice(0, e - 1), tracks[e - 1]! + tracks[e]!, ...tracks.slice(e + 1)], (old) => (old < e ? old : old - 1));
  }
  return next;
}

/** The layout without one zone, the others in the order they were; null when it is the last, or nothing can take its place. */
function without(l: Layout, index: number): Layout | null {
  const zone = l.zones[index]!;
  const others = l.zones.filter((_, i) => i !== index);
  if (others.length === 0) return null;
  // A zone from edge to edge of the screen: everything beside it shares its room.
  if (zone.rowSpan === l.rows.length) return closedUp(l, zone, others, "width");
  if (zone.columnSpan === l.columns.length) return closedUp(l, zone, others, "height");
  return grownOver(l, zone, others) ?? closedUp(l, zone, others, "width") ?? closedUp(l, zone, others, "height");
}

/**
 * Removes zones; what is left still fills the screen. A zone that reaches from edge to edge gives its room to all the
 * others in proportion; any other is grown over by the zones along one of its sides, and the rest stay as they are.
 * null when no zone would be left, or (rare: every neighbour reaches past its corners) nothing can take a zone's place.
 */
export function removeZones(l: Layout, group: Zone[]): Layout | null {
  let going = l.zones.flatMap((z, i) => (has(group, z) ? [i] : []));
  if (going.length === 0 || going.length === l.zones.length) return null;
  let left = l;
  while (going.length > 0) {
    let next: Layout | null = null;
    // One that cannot go yet may once another has.
    const index = going.find((i) => (next = without(left, i)) !== null);
    if (index === undefined || next === null) return null;
    left = next;
    going = going.filter((i) => i !== index).map((i) => (i > index ? i - 1 : i));
  }
  return { ...left, zones: sorted(left.zones) };
}

// ── Constraints ──────────────────────────────────────────────────────────────────────────────────────────────────────

/** The tracks held equal to `span`, itself included. */
function linkedSpans(l: Layout, span: Span, axis: Axis): Span[] {
  const group = [span];
  let grew = true;
  while (grew) {
    grew = false;
    for (const c of l.constraints) {
      if (c.axis !== axis || hasSpan(group, c.a) === hasSpan(group, c.b)) continue;
      for (const s of [c.a, c.b]) if (!hasSpan(group, s)) group.push(s);
      grew = true;
    }
  }
  return group;
}

/** The layout with the zones tied together and the tracks not yet moved, or null when fewer than two differ in their tracks. */
function tying(l: Layout, group: Zone[], axis: Axis): Layout | null {
  const spans: Span[] = [];
  for (const z of group) {
    if (!has(l.zones, z)) return null;
    if (!hasSpan(spans, spanOf(z, axis))) spans.push(spanOf(z, axis));
  }
  if (spans.length < 2) return null;
  let trial = l;
  for (const s of spans.slice(1)) {
    if (!hasSpan(linkedSpans(trial, spans[0]!, axis), s)) trial = { ...trial, constraints: [...trial.constraints, { axis, a: spans[0]!, b: s }] };
  }
  return trial;
}

const sameConstraints = (a: SizeConstraint[], b: SizeConstraint[]): boolean => a.length === b.length && a.every((c, i) => sameSize(c, b[i]!));

/** For a layout that cannot be solved: the constraints it shares with `original` any one of which, taken away, would let it be. */
function obstacles(l: Layout, original: Layout): Constraint[] {
  if (solved(l)) return [];
  const found: Constraint[] = [];
  for (const c of original.constraints) {
    if (solved({ ...l, constraints: l.constraints.filter((x) => !sameSize(x, c)) })) found.push({ kind: "size", size: c });
  }
  for (const a of original.aspects) {
    if (!l.aspects.some((x) => sameAspect(x, a))) continue;
    if (solved({ ...l, aspects: l.aspects.filter((x) => !sameAspect(x, a)) })) found.push({ kind: "aspect", aspect: a });
  }
  return found;
}

/**
 * Holds the zones to the same width (or height) as each other; the tracks move the least they can to make it so. null,
 * when they cannot be equal: fewer than two differ in their tracks, it contradicts another constraint, or a track
 * would become too small. The layout itself when they are held equal already.
 */
export function setSameSize(l: Layout, group: Zone[], axis: Axis): Layout | null {
  const trial = tying(l, group, axis);
  if (!trial) return null;
  return sameConstraints(trial.constraints, l.constraints) ? l : settled(trial);
}

/** True when holding them equal is possible and not so already. */
export function canSetSameSize(l: Layout, group: Zone[], axis: Axis): boolean {
  const trial = tying(l, group, axis);
  return trial !== null && !sameConstraints(trial.constraints, l.constraints) && solved(trial) !== null;
}

/** The constraints in the way of holding them equal: with any one gone it could be done. Empty when it can be done, or never can. */
export function obstaclesToSameSize(l: Layout, group: Zone[], axis: Axis): Constraint[] {
  const trial = tying(l, group, axis);
  return trial ? obstacles(trial, l) : [];
}

/** The shape a zone is held to, if any. */
export const aspectOf = (l: Layout, zone: Zone): number | null => l.aspects.find((a) => sameZone(a.zone, zone))?.ratio ?? null;

function shaping(l: Layout, group: Zone[], ratio: number): Layout | null {
  if (!Number.isFinite(ratio) || ratio <= 0 || group.length === 0 || !group.every((z) => has(l.zones, z))) return null;
  const aspects = l.aspects.filter((a) => !has(group, a.zone));
  for (const zone of group) if (!aspects.some((a) => sameZone(a.zone, zone))) aspects.push({ zone, ratio });
  return { ...l, aspects };
}

/** Holds each zone to a shape (width over height, on the screen the layout is fitted to); a null ratio lets them go. null when the tracks cannot give it. */
export function setAspect(l: Layout, ratio: number | null, group: Zone[]): Layout | null {
  if (ratio === null) return { ...l, aspects: l.aspects.filter((a) => !has(group, a.zone)) };
  const trial = shaping(l, group, ratio);
  return trial ? settled(trial) : null;
}

const sameAspectSet = (a: AspectConstraint[], b: AspectConstraint[]): boolean =>
  a.every((x) => b.some((y) => sameAspect(x, y))) && b.every((x) => a.some((y) => sameAspect(x, y)));

/** True when it is possible and not so already. */
export function canSetAspect(l: Layout, ratio: number, group: Zone[]): boolean {
  const trial = shaping(l, group, ratio);
  return trial !== null && !sameAspectSet(trial.aspects, l.aspects) && solved(trial) !== null;
}

export function obstaclesToAspect(l: Layout, ratio: number, group: Zone[]): Constraint[] {
  const trial = shaping(l, group, ratio);
  return trial ? obstacles(trial, l) : [];
}

/**
 * Fits the tracks to a screen of this shape (width over height), which matters only to zones held to a shape. When the
 * constraints cannot all be met there, the tracks stay as they were and `unmet` says which constraints they break.
 */
export function fitted(l: Layout, aspect: number): Layout {
  if (!Number.isFinite(aspect) || aspect <= 0) return l;
  const on = l.screenAspect === aspect ? l : { ...l, screenAspect: aspect };
  if (on.aspects.length === 0) return on;
  return settled(on) ?? on;
}

/** The constraints the tracks do not meet on the screen they were last fitted to. */
export function unmet(l: Layout): Constraint[] {
  const x = interior(l);
  const all: Constraint[] = [...l.constraints.map((size) => ({ kind: "size" as const, size })), ...l.aspects.map((aspect) => ({ kind: "aspect" as const, aspect }))];
  const eqs = equations(l);
  return all.filter((_, i) => Math.abs(dot(eqs[i]!.c, x) - eqs[i]!.k) > 1e-6);
}

/** Drops every constraint on the zones' widths (or heights). The tracks stay where they are. */
export function free(l: Layout, group: Zone[], axis: Axis): Layout {
  const spans = group.map((z) => spanOf(z, axis));
  return { ...l, constraints: l.constraints.filter((c) => !(c.axis === axis && (hasSpan(spans, c.a) || hasSpan(spans, c.b)))) };
}

/** Every zone held to the same size as `zone` on this axis, directly or through others. */
export function linked(l: Layout, zone: Zone, axis: Axis): Zone[] {
  const span = spanOf(zone, axis);
  const spans = linkedSpans(l, span, axis).filter((s) => !sameSpan(s, span));
  return l.zones.filter((z) => hasSpan(spans, spanOf(z, axis)));
}

const bySpan = (a: Span, b: Span): number => a.start - b.start || a.length - b.length;

/** The sets of tracks held to the same size on this axis, each set in order, the sets in order of their first tracks. */
export function sizeGroups(l: Layout, axis: Axis): Span[][] {
  const groups: Span[][] = [];
  for (const c of l.constraints) {
    if (c.axis !== axis || groups.some((g) => hasSpan(g, c.a))) continue;
    groups.push(linkedSpans(l, c.a, axis).sort(bySpan));
  }
  return groups.sort((a, b) => bySpan(a[0]!, b[0]!));
}

/** True when any of the zones is held to another's width or height, or to a shape. */
export const isHeld = (l: Layout, group: Zone[]): boolean =>
  group.some((z) => linked(l, z, "width").length > 0 || linked(l, z, "height").length > 0 || aspectOf(l, z) !== null);

/** Lets the zones go: no same-size constraint and no shape. */
export const release = (l: Layout, group: Zone[]): Layout => setAspect(free(free(l, group, "width"), group, "height"), null, group)!;

// ── Suggestions ──────────────────────────────────────────────────────────────────────────────────────────────────────

/** A half-width middle at full height between two stacked quarters. */
function wideCentre(): Layout {
  let wide = merge(newLayout("Wide Centre", [1, 2, 1], [1, 1]), { column: 1, row: 0 }, { column: 1, row: 1 });
  const corner = (column: number, row: number) => wide.zones.find((z) => z.column === column && z.row === row)!;
  wide = setSameSize(wide, [corner(0, 0), corner(2, 0)], "width") ?? wide;
  return setSameSize(wide, [corner(0, 0), corner(0, 1)], "height") ?? wide;
}

/** Layouts that suit a screen of this size in points, best first: mostly a matter of its shape. */
export function recommended(width: number, height: number): Layout[] {
  const aspect = width / Math.max(height, 1);
  const named = (columns: number, rows: number, name?: string) => grid(name ?? `Grid ${columns} × ${rows}`, columns, rows);
  if (aspect < 1) return [named(1, 2, "Two Rows"), named(1, 3, "Three Rows"), newLayout("Tall Top", [1], [2, 1])];
  if (aspect >= 3) return [named(4, 1, "Four Columns"), named(4, 2), wideCentre(), named(5, 1, "Five Columns"), named(3, 1, "Thirds")];
  if (aspect >= 1.9) return [wideCentre(), named(3, 2), named(3, 1, "Thirds"), named(4, 1, "Four Columns"), named(4, 2)];
  const wideLeft = newLayout("Wide Left", [2, 1], [1]);
  if (width < 1800) return [named(2, 1, "Halves"), wideLeft, named(2, 2, "Quarters")];
  return [named(2, 1, "Halves"), named(3, 1, "Thirds"), named(2, 2, "Quarters"), wideLeft, named(3, 2)];
}

/** True when the two divide the screen the same way, whatever they are called. */
export function sameArrangement(a: Layout, b: Layout): boolean {
  const unordered = (c: SizeConstraint): SizeConstraint => (c.a.start <= c.b.start ? c : { axis: c.axis, a: c.b, b: c.a });
  const [ca, cb] = [a.constraints.map(unordered), b.constraints.map(unordered)];
  const close = (x: number[], y: number[]) => x.length === y.length && x.every((v, i) => Math.abs(v - y[i]!) < 1e-6);
  return a.zones.length === b.zones.length && a.zones.every((z, i) => sameZone(z, b.zones[i]!))
    && ca.every((x) => cb.some((y) => sameSize(x, y))) && cb.every((x) => ca.some((y) => sameSize(x, y)))
    && sameAspectSet(a.aspects, b.aspects) && close(a.columns, b.columns) && close(a.rows, b.rows);
}
