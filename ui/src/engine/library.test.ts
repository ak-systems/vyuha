import { describe, expect, test } from "bun:test";
import { addLayout, appleDate, assign, cleanName, duplicate, history, isValidLayout, layoutFor, modelOf, monitorsUsing, readLibrary, remove, rename, replaceLayout, toDocument, unassign, zoneRects, type Layout, type Library, type Monitor } from "./library";

// A profile exactly as Vyuha 0.9.0 saved it (keys and number forms included), so the page reads what the app writes.
const WIDE: Layout = {
  aspects: [], columns: [0.3008564666238768, 0.39828706675224645, 0.3008564666238768],
  constraints: [{ a: { length: 1, start: 0 }, axis: "width", b: { length: 1, start: 2 } }, { a: { length: 1, start: 0 }, axis: "height", b: { length: 1, start: 1 } }],
  id: "FCDD881E-E678-468E-B2CD-B71214A5D30F", name: "3x2 Wide Center", rows: [0.5, 0.5], screenAspect: 2.4284584980237156,
  zones: [0, 1, 2].flatMap((column) => [{ column, columnSpan: 1, row: 0, rowSpan: 1 }]).concat([0, 1, 2].map((column) => ({ column, columnSpan: 1, row: 1, rowSpan: 1 }))),
};
const EQUAL: Layout = { ...WIDE, id: "1893F5E5-9DC7-4D9A-BD96-6F74F4AB5CA4", name: "3×2 Equal", columns: [1 / 3, 1 / 3, 1 / 3], constraints: [] };
const BUILT_IN: Monitor = { id: "37D8832A-2D66-02CA-B9F7-8F30A301B230", name: "Built-in Retina Display", width: 1800, height: 1169, scale: 2, firstSeen: 818311292.09958, lastSeen: 818311292.09958, computer: "Desk" };
const TV: Monitor = { id: "748ED332-4508-4FE6-B312-5ACA5A5A45E7", name: "DENON-AVR", width: 4096, height: 2160, scale: 1, firstSeen: 818311292.099593, lastSeen: 818311300 };
const lib = (): Library => ({ activeID: EQUAL.id, layouts: [EQUAL, WIDE], assignments: {}, monitors: { [BUILT_IN.id]: BUILT_IN, [TV.id]: TV } });

describe("reading a profile", () => {
  test("the app's document reads; an unknown field at any level survives a round trip", () => {
    const document = { schema: 1, library: { ...lib(), future: { a: 1 }, layouts: [{ ...EQUAL, hint: "x" }, WIDE] } };
    const read = readLibrary(document);
    if (!read.ok) throw new Error(read.why);
    const saved = toDocument(assign(read.library, TV.id, WIDE.id)) as { library: { future: unknown; layouts: { hint?: string }[] } };
    expect(saved.library.future).toEqual({ a: 1 });
    expect(saved.library.layouts[0]!.hint).toBe("x");
  });
  test("a profile from before monitors existed reads with none", () => {
    const read = readLibrary({ schema: 1, library: { activeID: EQUAL.id, layouts: [EQUAL] } });
    expect(read.ok && history(read.library)).toEqual([]);
  });
  test("what the app would refuse is refused, with the reason: a newer schema, no layouts, a layout that does not tile, a bad monitor", () => {
    expect(readLibrary({ schema: 2, library: lib() })).toMatchObject({ ok: false, why: expect.stringContaining("newer") });
    expect(readLibrary({ schema: 1, library: { ...lib(), layouts: [] } }).ok).toBe(false);
    expect(readLibrary({ schema: 1, library: { ...lib(), layouts: [{ ...EQUAL, zones: EQUAL.zones.slice(1) }] } }).ok).toBe(false);
    expect(readLibrary({ schema: 1, library: { ...lib(), monitors: { x: { ...TV, width: 0 } } } }).ok).toBe(false);
    expect(readLibrary(null).ok).toBe(false);
  });
  test("isValidLayout is the app's rule", () => {
    expect(isValidLayout(WIDE)).toBe(true);
    expect(isValidLayout({ ...WIDE, columns: [0.5, 0.4, 0.2] })).toBe(false);
    expect(isValidLayout({ ...WIDE, zones: [...WIDE.zones, WIDE.zones[0]] })).toBe(false);
    expect(isValidLayout({ ...WIDE, constraints: [{ axis: "width", a: { start: 0, length: 1 }, b: { start: 3, length: 1 } }] })).toBe(false);
    expect(isValidLayout({ ...WIDE, aspects: [{ zone: { column: 0, row: 0, columnSpan: 2, rowSpan: 1 }, ratio: 1.5 }] })).toBe(false);
    expect(isValidLayout({ ...WIDE, aspects: [{ zone: WIDE.zones[0], ratio: 1.5 }] })).toBe(true);
    expect(isValidLayout({ ...WIDE, screenAspect: 0 })).toBe(false);
  });
});

describe("monitors and their layouts", () => {
  test("the model is the app's: name and resolution in pixels", () => {
    expect(modelOf(BUILT_IN)).toBe("model:Built-in Retina Display@3600x2338");
    expect(modelOf(TV)).toBe("model:DENON-AVR@4096x2160");
  });
  test("history is most recently seen first; dates are seconds since 2001", () => {
    expect(history(lib()).map((m) => m.name)).toEqual(["DENON-AVR", "Built-in Retina Display"]);
    expect(appleDate(818311292.09958).toISOString()).toBe("2026-12-07T04:41:32.099Z");
  });
  test("a monitor with nothing assigned has no layout; the active layout is not a fallback", () => {
    expect(layoutFor(lib(), TV)).toBeNull();
  });
  test("assign writes the monitor's key and its model's, as the app does; a twin of the same model then uses it too", () => {
    const twin: Monitor = { ...TV, id: "TWIN", lastSeen: 1 };
    const next = assign({ ...lib(), monitors: { ...lib().monitors, TWIN: twin } }, TV.id, WIDE.id);
    expect(next.assignments).toEqual({ [TV.id]: WIDE.id, [modelOf(TV)]: WIDE.id });
    expect(next.activeID).toBe(WIDE.id);
    expect(layoutFor(next, TV)).toMatchObject({ by: "own", layout: { id: WIDE.id } });
    expect(layoutFor(next, twin)).toMatchObject({ by: "model", layout: { id: WIDE.id } });
    expect(monitorsUsing(next, WIDE.id).map((m) => m.id)).toEqual([TV.id, "TWIN"]);
    const own = assign(next, "TWIN", EQUAL.id);
    expect(layoutFor(own, twin)!.layout.id).toBe(EQUAL.id);
  });
  test("a layout is added at the end or after another; a taken id or an invalid layout is refused", () => {
    const fresh: Layout = { ...EQUAL, id: "AAAAAAAA-0000-4000-8000-000000000000", name: "Fresh" };
    const base = lib();
    expect(addLayout(base, fresh).layouts.at(-1)).toEqual(fresh);
    expect(addLayout(base, fresh, base.layouts[0]!.id).layouts[1]).toEqual(fresh);
    expect(addLayout(base, { ...fresh, id: EQUAL.id })).toBe(base);
    expect(addLayout(base, { ...fresh, columns: [0.5, 0.6] })).toBe(base);
  });
  test("one layout on several monitors; unassign removes both keys; an unknown monitor or layout changes nothing", () => {
    let next = assign(assign(lib(), TV.id, EQUAL.id), BUILT_IN.id, EQUAL.id);
    expect(monitorsUsing(next, EQUAL.id).length).toBe(2);
    next = unassign(next, TV.id);
    expect(layoutFor(next, TV)).toBeNull();
    expect(Object.keys(next.assignments).sort()).toEqual([BUILT_IN.id, modelOf(BUILT_IN)].sort());
    const base = lib();
    expect(assign(base, "nope", EQUAL.id)).toBe(base);
    expect(assign(base, TV.id, "nope")).toBe(base);
    expect(unassign(base, "nope")).toBe(base);
  });
});

describe("layouts", () => {
  test("rename trims and bounds; an empty name changes nothing", () => {
    expect(rename(lib(), WIDE.id, "  Desk   wide ").layouts[1]!.name).toBe("Desk wide");
    const base = lib();
    expect(rename(base, WIDE.id, "   ")).toBe(base);
    expect(cleanName("x".repeat(200))!.length).toBe(80);
  });
  test("duplicate places an independent copy after its source with a new upper-case id", () => {
    const next = duplicate(lib(), EQUAL.id, "aaaaaaaa-0000-4000-8000-000000000001");
    expect(next.layouts.map((l) => l.name)).toEqual(["3×2 Equal", "3×2 Equal Copy", "3x2 Wide Center"]);
    expect(next.layouts[1]!.id).toBe("AAAAAAAA-0000-4000-8000-000000000001");
    expect(next.layouts[1]!.columns).not.toBe(EQUAL.columns);
    expect(isValidLayout(next.layouts[1])).toBe(true);
  });
  test("remove unassigns its monitors and moves the active id; the last layout stays", () => {
    const next = remove(assign(lib(), TV.id, EQUAL.id), EQUAL.id);
    expect(next.layouts.map((l) => l.id)).toEqual([WIDE.id]);
    expect(next.assignments).toEqual({});
    expect(next.activeID).toBe(WIDE.id);
    expect(remove(next, WIDE.id)).toBe(next);
  });
  test("replaceLayout takes a valid arrangement and refuses an invalid one", () => {
    const base = lib();
    expect(replaceLayout(base, { ...WIDE, columns: [0.25, 0.5, 0.25] }).layouts[1]!.columns).toEqual([0.25, 0.5, 0.25]);
    expect(replaceLayout(base, { ...WIDE, columns: [0.25, 0.5, 0.5] })).toBe(base);
  });
  test("zoneRects: each zone in the unit square, the last edge exactly 1", () => {
    const rects = zoneRects({ ...WIDE, zones: [{ column: 0, row: 0, columnSpan: 2, rowSpan: 2 }, { column: 2, row: 0, columnSpan: 1, rowSpan: 1 }, { column: 2, row: 1, columnSpan: 1, rowSpan: 1 }] });
    expect(rects[0]).toEqual({ x: 0, y: 0, width: WIDE.columns[0]! + WIDE.columns[1]!, height: 1 });
    expect(rects[2]!.x + rects[2]!.width).toBe(1);
    expect(rects[2]!.y + rects[2]!.height).toBe(1);
  });
});
