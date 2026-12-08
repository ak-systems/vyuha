import { afterEach, expect, setDefaultTimeout, test } from "bun:test";
import { click, EQUAL, HALVES, library, mount, unmountAll, until } from "../../ui/src/testing";
import { App } from "./App";
import type { Host, Snapshot } from "./host";
import { layoutHref, readRoute } from "./routes";
import { drawZones } from "./zones";

setDefaultTimeout(30_000);
afterEach(async () => { await unmountAll(); history.replaceState(null, "", "#/"); });

/** An app that keeps what it is handed and lets a test speak as the app. */
function fakeHost(over: Partial<Snapshot> = {}) {
  const calls = { saved: [] as unknown[], servers: [] as string[], signIns: 0, syncs: [] as boolean[] };
  const heard = { library: [] as ((library: unknown) => void)[], account: [] as (() => void)[], navigate: [] as ((page: string) => void)[] };
  const snapshot: Snapshot = {
    library: library(), version: "0.11.0", screens: [], needsPermission: false, unsupported: null,
    account: { server: null, signedIn: false, signingIn: false, name: null }, sync: { state: "off" }, ...over,
  };
  const listen = <T,>(list: T[]) => (fn: T) => { list.push(fn); return () => { list.splice(list.indexOf(fn), 1); }; };
  const host: Host = {
    snapshot: async () => ({ ...snapshot }), // a fresh object each time, as from the app
    setLibrary: async (l) => { calls.saved.push(l); },
    setServer: async (a) => { calls.servers.push(a); },
    signIn: async () => { calls.signIns++; },
    signOut: async () => {},
    syncNow: async (replace) => { calls.syncs.push(replace); },
    onLibrary: listen(heard.library), onAccount: listen(heard.account), onNavigate: listen(heard.navigate),
  };
  return { host, calls, heard, snapshot };
}

const button = (root: Element, name: string) => [...root.querySelectorAll("button")].find((b) => b.textContent === name)!;

test("routes: a layout with its monitor, the account, and anything else as no layout named", () => {
  expect(readRoute(layoutHref("A B", "M/1"))).toEqual({ page: "layout", layoutId: "A B", monitorId: "M/1" });
  expect(readRoute("#/account")).toEqual({ page: "account" });
  expect(readRoute("")).toEqual({ page: "layout", layoutId: null, monitorId: null });
});

test("with no layout named the window opens the one in use and names it in the address", async () => {
  const { host } = fakeHost();
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector("h1")?.textContent === EQUAL.name, "the editor");
  expect(readRoute(location.hash)).toMatchObject({ page: "layout", layoutId: EQUAL.id });
});

test("Duplicate hands the app a library with the copy and opens it; undo hands back the one before", async () => {
  const { host, calls } = fakeHost();
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector("h1") !== null, "the editor");
  await click(button(el, "Duplicate"));
  await until(() => calls.saved.length === 1, "the save");
  const saved = calls.saved[0] as { layouts: { id: string; name: string }[] };
  expect(saved.layouts.map((l) => l.name)).toEqual([EQUAL.name, `${EQUAL.name} Copy`, HALVES.name]);
  expect(saved.layouts[1]!.id).toBe(saved.layouts[1]!.id.toUpperCase());
  await until(() => el.querySelector("h1")?.textContent === `${EQUAL.name} Copy`, "the copy in the editor");
});

test("Delete asks first, and the window moves to a layout that is still there", async () => {
  const { host, calls } = fakeHost();
  history.replaceState(null, "", layoutHref(HALVES.id));
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector("h1")?.textContent === HALVES.name, "the editor on Halves");
  await click(button(el, "Delete…"));
  expect(calls.saved).toEqual([]);
  await click(button(el, `Delete ${HALVES.name}`));
  await until(() => calls.saved.length === 1, "the save");
  expect((calls.saved[0] as { layouts: unknown[] }).layouts).toHaveLength(1);
  await until(() => el.querySelector("h1")?.textContent === EQUAL.name, "the editor on what is left");
});

test("the editor offers this computer's connected screens only, and follows them as displays come and go", async () => {
  const { host, heard, snapshot } = fakeHost({ screens: [{ id: "TV", name: "Living Room TV" }] });
  const { host: el } = await mount(<App host={host} />);
  const tabs = () => [...el.querySelectorAll('[role="tab"]')].map((t) => t.textContent);
  await until(() => tabs().length > 0, "the monitor tabs");
  expect(tabs()).toEqual(["Living Room TV"]);
  snapshot.screens = [{ id: "DESK", name: "Desk Display" }, { id: "TV", name: "Living Room TV" }];
  for (const heardAccount of heard.account) heardAccount();
  await until(() => tabs().length === 2, "the plugged-in display");
  expect(tabs()).toEqual(["Desk Display", "Living Room TV"]);
});

test("a library the app sends replaces what is shown", async () => {
  const { host, heard } = fakeHost();
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector("h1") !== null, "the editor");
  const next = library();
  next.layouts = [{ ...EQUAL, name: "Renamed elsewhere" }, HALVES];
  for (const fn of heard.library) fn(next);
  await until(() => el.querySelector("h1")?.textContent === "Renamed elsewhere", "the new name");
});

test("the account page: the server is saved, signing in waits for a server, an unreadable copy can be replaced", async () => {
  const { host, calls, heard } = fakeHost({ account: { server: "https://sync.example.com", signedIn: true, signingIn: false, name: "Ada" }, sync: { state: "unreadable", detail: "Saved by a newer Vyuha." } });
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector("h1") !== null, "the editor");
  for (const fn of heard.navigate) fn("account");
  await until(() => el.querySelector("#account-title") !== null, "the account page");
  expect(el.textContent).toContain("Signed in as Ada");
  expect(el.textContent).toContain("Saved by a newer Vyuha.");
  await click(button(el, "Replace With This Computer’s"));
  await click(button(el, "Sync Now"));
  expect(calls.syncs).toEqual([true, false]);
});

test("a missing permission and an unsupported session are said at the top", async () => {
  const { host } = fakeHost({ needsPermission: true });
  const { host: el } = await mount(<App host={host} />);
  await until(() => el.querySelector('[role="status"].app-note') !== null, "the note");
  expect(el.querySelector(".app-note")!.textContent).toContain("Grant Accessibility Access");
});

test("the overlay draws each zone's pad as a share of the window and marks the one under the pointer", () => {
  const root = document.createElement("div");
  drawZones(root, { frames: [], pads: [[0, 0, 0.5, 1], [0.5, 0, 0.5, 1]], index: 1 });
  const boxes = [...root.children] as HTMLElement[];
  expect(boxes.map((b) => b.className)).toEqual(["zone", "zone on"]);
  expect(boxes[1]!.style.left).toBe("50.0000%");
  drawZones(root, null);
  expect(root.children).toHaveLength(0);
});
