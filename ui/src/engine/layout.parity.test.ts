/**
 * The TypeScript layout engine against the app's own: `fixtures/layout-parity.json` (at the repository's root, so other
 * ports replay the same file) holds what Sources/VyuhaCore/Layout.swift answered to seeded random edits, and this
 * replays the same edits through `layout.ts`. After the app's engine changes, port the change and record the fixture
 * again.
 */
import { expect, test } from "bun:test";
import fixture from "../../../fixtures/layout-parity.json";
import {
  canSetAspect, canSetSameSize, fitted, free, isHeld, linked, merge, moveDivider, obstaclesToAspect, obstaclesToSameSize, recommended, setAspect,
  setSameSize, setTrackCount, sizeGroups, split, splitIntoCells, unmet, type Axis, type Constraint,
} from "./layout";
import { isValidLayout, type Layout, type Zone } from "./library";

type Z = [number, number, number, number];
type S = [number, number];
interface Snap {
  columns: number[]; rows: number[]; zones: Z[]; constraints: [Axis, S, S][]; aspects: [Z, number][]; screenAspect: number;
  valid: boolean; unmet: unknown[]; groupsW: S[][]; groupsH: S[][]; name?: string;
}
interface Step {
  op: string; axis?: Axis; n?: number; i?: number; p?: number; a?: [number, number]; b?: [number, number]; zone?: Z; group?: Z[]; ratio?: number;
  aspect?: number; ok?: boolean; can?: boolean; obstacles?: unknown[]; linked?: Z[]; after: Snap;
}
const data = fixture as unknown as { cases: { seed: number; steps: Step[] }[]; starts: Snap[]; recommended: { width: number; height: number; layouts: Snap[] }[]; presets: Snap[] };

const zone = (z: Z): Zone => ({ column: z[0], row: z[1], columnSpan: z[2], rowSpan: z[3] });
const unzone = (z: Zone): Z => [z.column, z.row, z.columnSpan, z.rowSpan];
const constraint = (c: Constraint): unknown =>
  c.kind === "size" ? ["size", c.size.axis, [c.size.a.start, c.size.a.length], [c.size.b.start, c.size.b.length]] : ["aspect", unzone(c.aspect.zone), c.aspect.ratio];
const layout = (s: Snap): Layout => ({
  id: "0", name: s.name ?? "s", columns: s.columns, rows: s.rows, zones: s.zones.map(zone), screenAspect: s.screenAspect,
  constraints: s.constraints.map(([axis, a, b]) => ({ axis, a: { start: a[0], length: a[1] }, b: { start: b[0], length: b[1] } })),
  aspects: s.aspects.map(([z, ratio]) => ({ zone: zone(z), ratio })),
});
const snap = (l: Layout) => ({
  zones: l.zones.map(unzone),
  constraints: l.constraints.map((c) => [c.axis, [c.a.start, c.a.length], [c.b.start, c.b.length]]),
  aspects: l.aspects.map((a) => [unzone(a.zone), a.ratio]),
  screenAspect: l.screenAspect, valid: isValidLayout(l), unmet: unmet(l).map(constraint),
  groupsW: sizeGroups(l, "width").map((g) => g.map((s) => [s.start, s.length])),
  groupsH: sizeGroups(l, "height").map((g) => g.map((s) => [s.start, s.length])),
});
const expected = (s: Snap) => ({ zones: s.zones, constraints: s.constraints, aspects: s.aspects, screenAspect: s.screenAspect, valid: s.valid, unmet: s.unmet, groupsW: s.groupsW, groupsH: s.groupsH });
function same(l: Layout, s: Snap, where: string): void {
  expect({ where, ...snap(l) }).toEqual({ where, ...expected(s) });
  for (const [mine, theirs] of [[l.columns, s.columns], [l.rows, s.rows]] as const) {
    expect({ where, n: mine.length }).toEqual({ where, n: theirs.length });
    mine.forEach((v, i) => expect(Math.abs(v - theirs[i]!) < 1e-12 ? where : `${where}: track ${i} is ${v}, the app's ${theirs[i]}`).toBe(where));
  }
}

test("every edit gives the tracks, zones and constraints the app gives", () => {
  let steps = 0;
  for (const [index, c] of data.cases.entries()) {
    let l = layout(data.starts[index]!);
    c.steps.forEach((s, n) => {
      const where = `seed ${c.seed} step ${n} (${s.op})`;
      const group = (s.group ?? []).map(zone);
      const answers: Record<string, unknown> = {};
      if (s.op === "count") l = setTrackCount(l, s.axis!, s.n!);
      else if (s.op === "move") l = moveDivider(l, s.axis!, s.i!, s.p!);
      else if (s.op === "merge") l = merge(l, { column: s.a![0], row: s.a![1] }, { column: s.b![0], row: s.b![1] });
      else if (s.op === "cells") l = splitIntoCells(l, zone(s.zone!));
      else if (s.op === "free") l = free(l, group, s.axis!);
      else if (s.op === "fit") {
        l = fitted(l, s.aspect!);
        answers.ok = unmet(l).length === 0;
      } else if (s.op === "split") {
        const next = split(l, zone(s.zone!), s.axis === "width" ? "leftAndRight" : "topAndBottom");
        Object.assign(answers, { ok: next !== null, can: next !== null });
        l = next ?? l;
      } else if (s.op === "same") {
        Object.assign(answers, { can: canSetSameSize(l, group, s.axis!), obstacles: obstaclesToSameSize(l, group, s.axis!).map(constraint), linked: linked(l, group[0]!, s.axis!).map(unzone) });
        const next = setSameSize(l, group, s.axis!);
        answers.ok = next !== null;
        l = next ?? l;
      } else if (s.op === "aspect") {
        if (s.ratio !== undefined) Object.assign(answers, { can: canSetAspect(l, s.ratio, group), obstacles: obstaclesToAspect(l, s.ratio, group).map(constraint) });
        const next = setAspect(l, s.ratio ?? null, group);
        answers.ok = next !== null;
        l = next ?? l;
      } else throw new Error(`unknown op ${s.op}`);
      for (const [key, mine] of Object.entries(answers)) expect({ where, [key]: mine }).toEqual({ where, [key]: (s as unknown as Record<string, unknown>)[key] });
      same(l, s.after, where);
      steps++;
    });
  }
  expect(steps).toBeGreaterThan(400);
});

test("a screen is suggested the layouts the app suggests", () => {
  for (const r of data.recommended) {
    const mine = recommended(r.width, r.height);
    expect(mine.map((l) => l.name)).toEqual(r.layouts.map((l) => l.name!));
    mine.forEach((l, i) => same(l, r.layouts[i]!, `${r.width}x${r.height} ${l.name}`));
  }
});

test("held zones are reported held", () => {
  const wide = recommended(3440, 1440)[0]!;
  expect(isHeld(wide, [wide.zones[0]!])).toBe(true);
  expect(isHeld(wide, [wide.zones.find((z) => z.rowSpan === 2)!])).toBe(false);
});
