/**
 * The layout library as the Vyuha app stores it (`document.library`; Sources/VyuhaCore/Layout.swift in this
 * repository is the reference), and the changes the web page makes to it. Plain data in, plain data out, no imports:
 * every change returns a new library and leaves fields this file does not know where they are, so a newer app's
 * additions survive a round trip through the page.
 */
export interface Zone { column: number; row: number; columnSpan: number; rowSpan: number }
export interface Span { start: number; length: number }
export interface SizeConstraint { axis: "width" | "height"; a: Span; b: Span }
export interface AspectConstraint { zone: Zone; ratio: number }

export interface Layout {
  /** A UUID, upper case as the app writes it. */
  id: string;
  name: string;
  /** Track sizes as fractions of the screen; each list sums to 1. */
  columns: number[];
  rows: number[];
  zones: Zone[];
  constraints: SizeConstraint[];
  aspects: AspectConstraint[];
  /** Width over height of the screen it was arranged for. */
  screenAspect: number;
}

export interface Monitor {
  id: string;
  name: string;
  /** The whole screen in points. */
  width: number;
  height: number;
  /** Pixels per point. */
  scale: number;
  /** Seconds since 2001-01-01T00:00:00Z, as the app's encoder writes a date. */
  firstSeen: number;
  lastSeen: number;
  computer?: string;
}

export interface Library {
  layouts: Layout[];
  activeID: string;
  /** A monitor's id, or its `model`, to the id of the layout it uses. */
  assignments: Record<string, string>;
  monitors: Record<string, Monitor>;
}

export const SCHEMA = 1;
export const MAX_TRACKS = 12;
export const MAX_NAME = 80;
const APPLE_EPOCH_MS = Date.UTC(2001, 0, 1);

/** A date the app wrote, as a JS one. */
export const appleDate = (seconds: number): Date => new Date(APPLE_EPOCH_MS + seconds * 1000);

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const isCount = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v);
const isPositive = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v > 0;
const isZone = (v: unknown): v is Zone => isObject(v) && isCount(v.column) && isCount(v.row) && isCount(v.columnSpan) && isCount(v.rowSpan);
const isSpan = (v: unknown): v is Span => isObject(v) && isCount(v.start) && isCount(v.length);
const sameZone = (a: Zone, b: Zone) => a.column === b.column && a.row === b.row && a.columnSpan === b.columnSpan && a.rowSpan === b.rowSpan;

/** The app's `Layout.isValid`: positive tracks summing to 1, zones tiling the grid exactly once, constraints naming tracks that exist. */
export function isValidLayout(v: unknown): v is Layout {
  if (!isObject(v) || typeof v.id !== "string" || typeof v.name !== "string") return false;
  const { columns, rows, zones, constraints, aspects } = v;
  if (!Array.isArray(columns) || !Array.isArray(rows) || !Array.isArray(zones) || !Array.isArray(constraints) || !Array.isArray(aspects)) return false;
  for (const tracks of [columns, rows]) {
    if (tracks.length < 1 || tracks.length > MAX_TRACKS || !tracks.every(isPositive)) return false;
    if (Math.abs((tracks as number[]).reduce((a, b) => a + b, 0) - 1) >= 1e-6) return false;
  }
  const covered = new Set<number>();
  for (const z of zones) {
    if (!isZone(z) || z.columnSpan < 1 || z.rowSpan < 1 || z.column < 0 || z.row < 0) return false;
    if (z.column + z.columnSpan > columns.length || z.row + z.rowSpan > rows.length) return false;
    for (let r = z.row; r < z.row + z.rowSpan; r++) {
      for (let c = z.column; c < z.column + z.columnSpan; c++) {
        const cell = r * columns.length + c;
        if (covered.has(cell)) return false;
        covered.add(cell);
      }
    }
  }
  if (covered.size !== columns.length * rows.length || !isPositive(v.screenAspect)) return false;
  if (!aspects.every((a) => isObject(a) && isZone(a.zone) && isPositive(a.ratio) && (zones as Zone[]).some((z) => sameZone(z, a.zone as Zone)))) return false;
  return constraints.every((c) => {
    if (!isObject(c) || (c.axis !== "width" && c.axis !== "height") || !isSpan(c.a) || !isSpan(c.b)) return false;
    const count = c.axis === "width" ? columns.length : rows.length;
    return [c.a, c.b].every((s) => s.start >= 0 && s.length >= 1 && s.start + s.length <= count);
  });
}

const isMonitor = (v: unknown): v is Monitor =>
  isObject(v) && typeof v.id === "string" && typeof v.name === "string" && isPositive(v.width) && isPositive(v.height) && isPositive(v.scale)
  && typeof v.firstSeen === "number" && typeof v.lastSeen === "number";

export type Read = { ok: true; library: Library } | { ok: false; why: string };

/** The library inside a profile document, checked as the app checks it: an unreadable one is shown as such, never edited. */
export function readLibrary(document: unknown): Read {
  if (!isObject(document)) return { ok: false, why: "The saved profile is not a document." };
  if (document.schema !== SCHEMA) return { ok: false, why: "The profile was saved by a newer Vyuha than this page understands." };
  const lib = document.library;
  if (!isObject(lib) || !Array.isArray(lib.layouts) || lib.layouts.length === 0 || !lib.layouts.every(isValidLayout) || typeof lib.activeID !== "string") {
    return { ok: false, why: "The saved layouts cannot be read." };
  }
  const assignments = lib.assignments ?? {};
  const monitors = lib.monitors ?? {};
  if (!isObject(assignments) || !Object.values(assignments).every((x) => typeof x === "string") || !isObject(monitors) || !Object.values(monitors).every(isMonitor)) {
    return { ok: false, why: "The saved monitors cannot be read." };
  }
  return { ok: true, library: { ...lib, assignments, monitors } as unknown as Library };
}

/** The document to save for a library. */
export const toDocument = (library: Library): Record<string, unknown> => ({ schema: SCHEMA, library });

/** A monitor's make and resolution in pixels: monitors that share it count as the same one until one is given its own layout. */
export const modelOf = (m: Monitor): string => `model:${m.name}@${Math.round(m.width * m.scale)}x${Math.round(m.height * m.scale)}`;

/** Every monitor seen, most recently first. */
export const history = (lib: Library): Monitor[] =>
  Object.values(lib.monitors).sort((a, b) => b.lastSeen - a.lastSeen || a.name.localeCompare(b.name) || a.id.localeCompare(b.id));

export interface Assigned {
  layout: Layout;
  /** "own": chosen for this very monitor; "model": taken from another of the same make and resolution. */
  by: "own" | "model";
}

/** The layout a monitor uses, or null when it has none: windows do not snap there. */
export function layoutFor(lib: Library, m: Monitor): Assigned | null {
  const own = lib.assignments[m.id];
  const id = own ?? lib.assignments[modelOf(m)];
  const layout = lib.layouts.find((l) => l.id === id);
  return layout ? { layout, by: own !== undefined ? "own" : "model" } : null;
}

/** The monitors that use a layout, most recently seen first. */
export const monitorsUsing = (lib: Library, layoutId: string): Monitor[] => history(lib).filter((m) => layoutFor(lib, m)?.layout.id === layoutId);

/** Gives a monitor a layout, as the app does: for the monitor itself and for its model. */
export function assign(lib: Library, monitorId: string, layoutId: string): Library {
  const m = lib.monitors[monitorId];
  if (!m || !lib.layouts.some((l) => l.id === layoutId)) return lib;
  return { ...lib, activeID: layoutId, assignments: { ...lib.assignments, [m.id]: layoutId, [modelOf(m)]: layoutId } };
}

/** Leaves a monitor with no layout. */
export function unassign(lib: Library, monitorId: string): Library {
  const m = lib.monitors[monitorId];
  if (!m) return lib;
  const assignments = { ...lib.assignments };
  delete assignments[m.id];
  delete assignments[modelOf(m)];
  return { ...lib, assignments };
}

const change = (lib: Library, id: string, f: (l: Layout) => Layout): Library => {
  const next = lib.layouts.map((l) => (l.id === id ? f(l) : l));
  return next.every(isValidLayout) ? { ...lib, layouts: next } : lib;
};

/** A name as the page accepts it: trimmed, bounded, never empty (null). */
export function cleanName(raw: string): string | null {
  const name = [...raw.replace(/\s+/g, " ").trim()].slice(0, MAX_NAME).join("");
  return name === "" ? null : name;
}

export function rename(lib: Library, id: string, raw: string): Library {
  const name = cleanName(raw);
  return name === null ? lib : change(lib, id, (l) => ({ ...l, name }));
}

/** Replaces a layout's arrangement (the zone editor's save). An invalid one is refused: the library comes back unchanged. */
export const replaceLayout = (lib: Library, layout: Layout): Library => change(lib, layout.id, () => layout);

/** A copy of a layout, placed after it. `newId` is injected so a test can name it. */
export function duplicate(lib: Library, id: string, newId: string = crypto.randomUUID()): Library {
  const at = lib.layouts.findIndex((l) => l.id === id);
  if (at < 0) return lib;
  const source = lib.layouts[at]!;
  const copy: Layout = { ...structuredClone(source), id: newId.toUpperCase(), name: cleanName(`${source.name} Copy`) ?? "Copy" };
  return { ...lib, layouts: [...lib.layouts.slice(0, at + 1), copy, ...lib.layouts.slice(at + 1)] };
}

/** Adds a layout: after the layout `afterId`, or at the end. One whose id is taken, or that is not valid, is refused. */
export function addLayout(lib: Library, layout: Layout, afterId?: string): Library {
  if (!isValidLayout(layout) || lib.layouts.some((l) => l.id === layout.id)) return lib;
  const at = lib.layouts.findIndex((l) => l.id === afterId);
  const index = at < 0 ? lib.layouts.length : at + 1;
  return { ...lib, layouts: [...lib.layouts.slice(0, index), layout, ...lib.layouts.slice(index)] };
}

/** Removes a layout; the monitors that used it become unassigned. The last layout stays. */
export function remove(lib: Library, id: string): Library {
  const at = lib.layouts.findIndex((l) => l.id === id);
  if (at < 0 || lib.layouts.length === 1) return lib;
  const layouts = lib.layouts.filter((l) => l.id !== id);
  const assignments = Object.fromEntries(Object.entries(lib.assignments).filter(([, v]) => v !== id));
  const activeID = lib.activeID === id ? layouts[Math.min(at, layouts.length - 1)]!.id : lib.activeID;
  return { ...lib, layouts, assignments, activeID };
}

export interface Rect { x: number; y: number; width: number; height: number }

/** Track boundaries as fractions from the left (or top): 0, …, 1. */
export const edges = (tracks: number[]): number[] => {
  const out = [0];
  for (const t of tracks) out.push(out[out.length - 1]! + t);
  out[out.length - 1] = 1;
  return out;
};

/** Each zone as a rectangle in the unit square, in the layout's zone order. */
export function zoneRects(layout: Layout): Rect[] {
  const [xs, ys] = [edges(layout.columns), edges(layout.rows)];
  return layout.zones.map((z) => ({
    x: xs[z.column]!, y: ys[z.row]!, width: xs[z.column + z.columnSpan]! - xs[z.column]!, height: ys[z.row + z.rowSpan]! - ys[z.row]!,
  }));
}
