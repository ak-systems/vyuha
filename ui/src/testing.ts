/** What the component tests share: a library, and ways to mount a component under happy-dom and work its controls. */
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import type { Layout, Library, Monitor } from "./engine";

export const EQUAL: Layout = {
  id: "1893F5E5-9DC7-4D9A-BD96-6F74F4AB5CA4", name: "3×2 Equal", columns: [1 / 3, 1 / 3, 1 / 3], rows: [0.5, 0.5], constraints: [], aspects: [], screenAspect: 1.6,
  zones: [0, 1].flatMap((row) => [0, 1, 2].map((column) => ({ column, row, columnSpan: 1, rowSpan: 1 }))),
};
export const HALVES: Layout = { ...EQUAL, id: "FCDD881E-E678-468E-B2CD-B71214A5D30F", name: "Halves", columns: [0.5, 0.5], rows: [1], zones: [0, 1].map((column) => ({ column, row: 0, columnSpan: 1, rowSpan: 1 })) };
export const DESK: Monitor = { id: "DESK", name: "Desk Display", width: 5120, height: 2160, scale: 1, firstSeen: 1, lastSeen: 818311292, computer: "Desk Mac" };
export const TV: Monitor = { id: "TV", name: "Living Room TV", width: 4096, height: 2160, scale: 1, firstSeen: 1, lastSeen: 818000000 };
export const library = (): Library => ({ activeID: EQUAL.id, layouts: [EQUAL, HALVES], assignments: {}, monitors: { DESK, TV } });

/** One turn of the event loop: timers and React's scheduler (production React has no `act`) get to run. */
export const turn = () => new Promise<void>((r) => setTimeout(r, 0));

/**
 * Waits for a condition React or a timer will make true: polls, and throws naming `what` at the deadline. The deadline
 * is a give-up point, not a duration: a passing wait never reaches it.
 */
export async function until(cond: () => boolean, what = "a condition", ms = 10_000): Promise<void> {
  const deadline = Date.now() + ms;
  while (!cond()) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
}

const live = new Set<() => Promise<void>>();

/** Renders a node into the document and waits for it to show. */
export async function mount(node: ReactNode): Promise<{ host: HTMLElement; render(next: ReactNode): void; unmount(): Promise<void> }> {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  const unmount = async () => { live.delete(unmount); root.unmount(); await turn(); host.remove(); };
  live.add(unmount);
  root.render(node);
  await until(() => host.firstChild !== null, "the first render");
  // The effects of the first render (the editor's key listener, its first `nav.go`) run in a later task.
  for (let i = 0; i < 3; i++) await turn();
  return { host, render: (next) => root.render(next), unmount };
}

/** Takes down whatever a test left mounted (`afterEach(unmountAll)`), so a failed test leaves no live tree to the next. */
export async function unmountAll(): Promise<void> {
  for (const unmount of [...live]) await unmount();
}

interface Ctors { MouseEvent: typeof MouseEvent; KeyboardEvent: typeof KeyboardEvent }
const ctors = () => window as unknown as Ctors;

export interface KeyInit { metaKey?: boolean; ctrlKey?: boolean; shiftKey?: boolean; altKey?: boolean }

/** A click, then a turn of the event loop: production React handles back-to-back events only with a task between them. */
export async function click(el: Element, init: KeyInit & { button?: number } = {}): Promise<boolean> {
  const went = el.dispatchEvent(new (ctors().MouseEvent)("click", { bubbles: true, cancelable: true, button: 0, ...init }) as Event);
  await turn();
  return went;
}

/** A key pressed on an element (the document's body for a shortcut), then a turn of the event loop. */
export async function keydown(el: Element, key: string, init: KeyInit = {}): Promise<void> {
  el.dispatchEvent(new (ctors().KeyboardEvent)("keydown", { key, bubbles: true, cancelable: true, ...init }) as Event);
  await turn();
}
