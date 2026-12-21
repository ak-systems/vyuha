import { afterEach, expect, setDefaultTimeout, test } from "bun:test";
import type { Library } from "./engine";
import { LayoutEditor, SAVE_AFTER_MS, type EditorNav, type LayoutEditorProps } from "./index";
import { click, DESK, EQUAL, HALVES, keydown, library, mount, unmountAll, until } from "./testing";

setDefaultTimeout(30_000);
afterEach(unmountAll);

type Change = (library: Library) => Library;

/** The editor on a layout, with a host that records where it is sent and what it is asked to change. */
async function opened(over: Partial<LayoutEditorProps> = {}, home = "/home") {
  const went: { href: string; replace: boolean }[] = [];
  const applied: { change: Change; deferMs: number | undefined; run: string | null | undefined }[] = [];
  const calls = { created: [] as (string | null)[], undone: 0, redone: 0 };
  const nav: EditorNav = {
    home,
    href: (layoutId, monitorId) => `/edit/${layoutId}${monitorId ? `@${monitorId}` : ""}`,
    go: (href, options) => { went.push({ href, replace: options?.replace === true }); },
  };
  const props: LayoutEditorProps = {
    library: library(), layoutId: EQUAL.id, monitorId: DESK.id, unsaved: false, nav,
    apply: (change, deferMs, run) => { applied.push({ change, deferMs, run }); },
    onNew: (monitorId) => { calls.created.push(monitorId); },
    onUndo: () => { calls.undone++; }, onRedo: null,
    ...over,
  };
  const { host } = await mount(<LayoutEditor {...props} />);
  return { host, root: host.firstElementChild as HTMLElement, went, applied, calls, props };
}

const tab = (root: Element, name: string) => [...root.querySelectorAll<HTMLButtonElement>('[role="tab"]')].find((t) => t.textContent === name)!;

test("the editor shows the layout it is given, drawn for the monitor, inside .vy-root", async () => {
  const { root } = await opened();
  expect(root.classList.contains("vy-root")).toBe(true);
  expect(root.classList.contains("vy-editor")).toBe(true);
  expect(root.querySelector("h1")!.textContent).toBe("3×2 Equal");
  expect(root.querySelector('[role="status"]')!.textContent).toBe("Saved");
  expect(root.querySelector<HTMLInputElement>('input[aria-label="Layout name"]')!.value).toBe("3×2 Equal");
  const zones = [...root.querySelectorAll(".vy-zone")];
  expect(zones.length).toBe(6);
  expect(zones[0]!.textContent).toContain("1707 × 1080 px");
  const selected = root.querySelector('[role="tablist"] [role="tab"][aria-selected="true"]')!;
  expect(selected.textContent).toBe("Desk Display");
  expect(selected.id).toBe("vy-monitor-DESK");
  expect(root.querySelector('[role="tablist"]')!.getAttribute("aria-label")).toBe("The monitor the drawing is for");
});

test("a monitor tab sends the host to the same layout on that monitor, replacing the history entry; the arrow keys too", async () => {
  const { root, went } = await opened();
  expect(went).toEqual([]);
  await click(tab(root, "Living Room TV"));
  expect(went).toEqual([{ href: `/edit/${EQUAL.id}@TV`, replace: true }]);
  await keydown(tab(root, "Desk Display"), "ArrowRight");
  expect(went.length).toBe(2);
  expect(went[1]).toEqual({ href: `/edit/${EQUAL.id}@TV`, replace: true });
  await keydown(tab(root, "Desk Display"), "ArrowLeft"); // wraps round to the last
  expect(went[2]).toEqual({ href: `/edit/${EQUAL.id}@TV`, replace: true });
});

test("given monitorIds (the app: its connected screens) the editor offers only those, in that order; absent, every one", async () => {
  const names = (root: Element, selector: string) => [...root.querySelectorAll(selector)].map((e) => e.textContent);
  const only = await opened({ monitorIds: ["TV", "NOT-ON-RECORD", "DESK"], monitorId: null });
  expect(names(only.root, '[role="tab"]')).toEqual(["Living Room TV", "Desk Display"]);
  expect(names(only.root, ".vy-used label")).toEqual(["Living Room TV", "Desk Display"]);
  await unmountAll();
  const one = await opened({ monitorIds: ["TV"], monitorId: "DESK" });
  expect(names(one.root, '[role="tab"]')).toEqual(["Living Room TV"]);
  expect(names(one.root, ".vy-used label")).toEqual(["Living Room TV"]);
  await unmountAll();
  const all = await opened();
  expect(names(all.root, '[role="tab"]').length).toBeGreaterThan(1);
});

test("with no monitor in the address the editor picks one and tells the host, in place", async () => {
  const { root, went } = await opened({ monitorId: null });
  await until(() => went.length === 1, "the address to name the monitor");
  expect(went[0]).toEqual({ href: `/edit/${EQUAL.id}@DESK`, replace: true });
  expect(root.querySelector('[role="tab"][aria-selected="true"]')!.textContent).toBe("Desk Display");
});

test("the strip's links are the host's addresses; a plain click goes through the host, a Command-click is the browser's", async () => {
  const { root, went } = await opened();
  const tiles = [...root.querySelectorAll<HTMLAnchorElement>('nav[aria-label="Layouts"] a.vy-tile')];
  expect(tiles.map((a) => a.getAttribute("href"))).toEqual([`/edit/${EQUAL.id}@DESK`, `/edit/${HALVES.id}@DESK`]);
  expect(tiles.map((a) => a.getAttribute("aria-current"))).toEqual(["page", null]);
  expect(tiles.map((a) => a.classList.contains("active"))).toEqual([true, false]);
  expect(await click(tiles[1]!, { metaKey: true })).toBe(true); // not prevented: the browser opens a tab
  expect(went).toEqual([]);
  expect(await click(tiles[1]!)).toBe(false);
  expect(went).toEqual([{ href: `/edit/${HALVES.id}@DESK`, replace: false }]);
});

test("the link back leads to the host's home, under the host's name for it, and is absent when there is none", async () => {
  const first = await opened();
  const back = first.root.querySelector<HTMLAnchorElement>("a.vy-back")!;
  expect(back.getAttribute("href")).toBe("/home");
  expect(back.textContent).toBe("← Layouts");
  await click(back);
  expect(first.went).toEqual([{ href: "/home", replace: false }]);
  await unmountAll();

  const named = await opened({ homeLabel: "All layouts" });
  expect(named.root.querySelector("a.vy-back")!.textContent).toBe("← All layouts");
  await unmountAll();

  const none = await opened({}, "");
  expect(none.root.querySelector("a.vy-back")).toBeNull();
  expect(none.root.querySelector("h1")!.textContent).toBe("3×2 Equal");
});

test("the Columns stepper asks the host to apply a change that adds a column to this layout", async () => {
  const { root, applied, props } = await opened();
  expect(root.querySelector('[role="group"][aria-label="Columns"] output')!.textContent).toBe("3");
  await click(root.querySelector('button[aria-label="More columns"]')!);
  expect(applied.length).toBe(1);
  expect(applied[0]!.deferMs).toBe(SAVE_AFTER_MS);
  expect(applied[0]!.run).toBeNull();
  const next = applied[0]!.change(props.library);
  expect(next).not.toBe(props.library);
  const changed = next.layouts.find((l) => l.id === EQUAL.id)!;
  expect(changed.columns.length).toBe(4);
  expect(changed.zones.length).toBe(8);
  expect(next.layouts.find((l) => l.id === HALVES.id)).toEqual(HALVES);
  expect(props.library.layouts[0]!.columns.length).toBe(3); // the host's library is not touched
});

test("a suggested layout is added and opened; New layout, Undo and its shortcut are the host's", async () => {
  const { root, went, applied, calls, props } = await opened();
  const suggestion = root.querySelector<HTMLButtonElement>("button.vy-tile.suggested")!;
  await click(suggestion);
  expect(applied.length).toBe(1);
  const added = applied[0]!.change(props.library).layouts.at(-1)!;
  expect(suggestion.getAttribute("aria-label")).toBe(`Add ${added.name} to my layouts`);
  expect(went).toEqual([{ href: `/edit/${added.id}@DESK`, replace: false }]);
  await click(root.querySelector("button.vy-tile.new")!);
  expect(calls.created).toEqual(["DESK"]);
  await keydown(document.body, "z", { metaKey: true });
  expect(calls.undone).toBe(1);
  const redo = [...root.querySelectorAll("button")].find((b) => b.textContent === "Redo")!;
  expect(redo.disabled).toBe(true);
});

test("a selected zone is removed by the Delete key, the inspector, the quick actions or the menu, and nothing stays selected", async () => {
  const button = (root: Element, within: string, name: string) => [...root.querySelectorAll<HTMLButtonElement>(`${within} button`)].find((b) => (b.getAttribute("aria-label") ?? b.textContent) === name)!;
  const zones = (root: Element) => [...root.querySelectorAll<HTMLButtonElement>(".vy-zone")];
  const pressed = (root: Element) => zones(root).filter((z) => z.getAttribute("aria-pressed") === "true").length;
  const ways: Record<string, (root: Element) => Promise<unknown>> = {
    Delete: () => keydown(document.body, "Delete"),
    Backspace: () => keydown(document.body, "Backspace"),
    inspector: (root) => click(button(root, ".vy-inspector", "Remove Zone")),
    "quick actions": (root) => click(button(root, ".vy-float", "Remove Zone")),
    menu: async (root) => {
      zones(root)[1]!.dispatchEvent(new window.MouseEvent("contextmenu", { bubbles: true, cancelable: true }) as Event);
      await until(() => root.querySelector(".vy-menu") !== null, "the menu");
      await click(button(root, ".vy-menu", "Remove Zone"));
    },
  };
  for (const [way, remove] of Object.entries(ways)) {
    const { root, applied, props } = await opened();
    await click(zones(root)[1]!);
    await until(() => pressed(root) === 1, `a zone selected (${way})`);
    await remove(root);
    expect({ way, asked: applied.length }).toEqual({ way, asked: 1 });
    const changed = applied[0]!.change(props.library).layouts[0]!;
    expect({ way, zones: changed.zones.length }).toEqual({ way, zones: 5 });
    await until(() => pressed(root) === 0, `nothing selected (${way})`);
    await unmountAll();
  }
});

test("Delete leaves the layout alone with nothing selected, while typing, with a modifier, or on the last zone", async () => {
  const { root, applied } = await opened();
  await keydown(document.body, "Delete");
  await click(root.querySelectorAll(".vy-zone")[0]!);
  await keydown(root.querySelector('input[aria-label="Layout name"]')!, "Backspace");
  await keydown(document.body, "Backspace", { metaKey: true });
  expect(applied).toEqual([]);
  await unmountAll();
  const one = { ...HALVES, columns: [1], zones: [HALVES.zones[0]!] };
  const last = await opened({ library: { ...library(), layouts: [one] }, layoutId: one.id });
  await click(last.root.querySelector(".vy-zone")!);
  await keydown(document.body, "Delete");
  expect(last.applied).toEqual([]);
  const quick = last.root.querySelector<HTMLButtonElement>('.vy-float button[aria-label="Remove Zone"]')!;
  expect(quick.disabled).toBe(true);
  expect(quick.title).toBe("Remove Zone: one zone must stay");
});
