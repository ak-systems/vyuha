/**
 * bun test preload (bunfig.toml): a happy-dom window as the global DOM, so components mount for real. It runs before
 * any test file loads react-dom, which decides on load whether there is a DOM.
 */
import { Window } from "happy-dom";

const win = new Window({ url: "http://localhost/" });
const globals: Record<string, unknown> = {
  window: win,
  document: win.document,
  navigator: win.navigator,
  location: win.location,
  history: win.history,
  HTMLElement: win.HTMLElement,
  Node: win.Node,
  MutationObserver: win.MutationObserver,
  getComputedStyle: win.getComputedStyle.bind(win),
};
for (const [k, v] of Object.entries(globals)) (globalThis as Record<string, unknown>)[k] = v;
