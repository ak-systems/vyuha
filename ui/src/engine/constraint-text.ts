/** How constraints are written out for the user, in the app's words (`ConstraintText` in its LayoutEditor.swift). */
import {
  aspectOf, canSetAspect, canSetSameSize, obstaclesToAspect, obstaclesToSameSize, sameSpan, sameZone, setSameSize, sizeGroups, spanOf,
  type Axis, type Constraint,
} from "./layout";
import type { Layout, Span, Zone } from "./library";

export const ASPECT_PRESETS: { name: string; ratio: number }[] = [
  { name: "16:9", ratio: 16 / 9 }, { name: "16:10", ratio: 1.6 }, { name: "3:2", ratio: 1.5 }, { name: "4:3", ratio: 4 / 3 }, { name: "1:1", ratio: 1 },
  { name: "21:9", ratio: 21 / 9 }, { name: "3:4", ratio: 0.75 }, { name: "9:16", ratio: 9 / 16 },
];

export function ratioName(ratio: number): string {
  const preset = ASPECT_PRESETS.find((p) => Math.abs(p.ratio - ratio) < 1e-6);
  if (preset) return preset.name;
  for (let height = 1; height <= 20; height++) {
    const width = ratio * height;
    if (Math.abs(width - Math.round(width)) < 1e-6) return `${Math.round(width)}:${height}`;
  }
  return `${ratio.toFixed(2)}:1`;
}

/** "16:9", "16/9", "16 x 9" or "1.78"; null for anything else. */
export function parseRatio(text: string): number | null {
  const parts = text.split(/[:/x×]/).filter((p) => p !== "").map((p) => (/^(\d+\.?\d*|\.\d+)$/.test(p.trim()) ? Number(p.trim()) : NaN));
  const ratio = parts.length === 1 ? parts[0]! : parts.length === 2 ? parts[0]! / parts[1]! : NaN;
  return Number.isFinite(ratio) && ratio > 0 ? ratio : null;
}

/** Tracks held to the same size, and the letter they go by in the drawing. Letters run on from widths to heights. */
export interface SizeGroup { axis: Axis; spans: Span[]; letter: string; index: number }

export function groups(l: Layout): SizeGroup[] {
  const all = (["width", "height"] as const).flatMap((axis) => sizeGroups(l, axis).map((spans) => ({ axis, spans })));
  return all.map((g, index) => ({ ...g, letter: String.fromCharCode(65 + (index % 26)), index }));
}

/** The group a zone's width (or height) belongs to, if it is held. */
export const groupOf = (all: SizeGroup[], zone: Zone, axis: Axis): SizeGroup | undefined =>
  all.find((g) => g.axis === axis && g.spans.some((s) => sameSpan(s, spanOf(zone, axis))));

/** "width A" or "zone 2 at 16:9". */
export function describe(c: Constraint, l: Layout): string {
  if (c.kind === "size") {
    const letter = groups(l).find((g) => g.axis === c.size.axis && g.spans.some((s) => sameSpan(s, c.size.a)))?.letter ?? "?";
    return `${c.size.axis} ${letter}`;
  }
  const index = l.zones.findIndex((z) => sameZone(z, c.aspect.zone));
  return `zone ${index < 0 ? "?" : index + 1} at ${ratioName(c.aspect.ratio)}`;
}

const blame = (found: Constraint[], l: Layout): string => (found.length === 0 ? "not possible here" : `conflicts with ${found.map((c) => describe(c, l)).join(", ")}`);

/** Why the zones cannot be given this shape: null when they can, "set" when they have it. */
export function aspectObstacle(l: Layout, ratio: number, group: Zone[]): string | null {
  if (canSetAspect(l, ratio, group)) return null;
  if (group.every((z) => { const a = aspectOf(l, z); return a !== null && Math.abs(a - ratio) < 1e-9; })) return "set";
  return blame(obstaclesToAspect(l, ratio, group), l);
}

/** Why the zones cannot be held to the same size: null when they can or there is nothing to hold, "already" when they are. */
export function sameSizeObstacle(l: Layout, group: Zone[], axis: Axis): string | null {
  const distinct = group.map((z) => spanOf(z, axis)).filter((s, i, all) => all.findIndex((x) => sameSpan(x, s)) === i);
  if (canSetSameSize(l, group, axis) || distinct.length < 2) return null;
  if (setSameSize(l, group, axis)) return "already";
  return blame(obstaclesToSameSize(l, group, axis), l);
}

/** What to say under the buttons about the ones greyed out by a conflict. */
export function notes(l: Layout, group: Zone[]): string[] {
  return ([["Same width", "width"], ["Same height", "height"]] as const).flatMap(([title, axis]) => {
    const reason = sameSizeObstacle(l, group, axis);
    return reason === null || reason === "already" ? [] : [`${title} ${reason}`];
  });
}

export const capitalised = (s: string): string => s.slice(0, 1).toUpperCase() + s.slice(1);
