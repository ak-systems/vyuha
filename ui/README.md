# vyuha-ui

Vyuha's window-layout editor as a React component, and the layout engine it runs on, in TypeScript. The engine is a
port of the app's own (`Sources/VyuhaCore/Layout.swift`), operation for operation, so a page that embeds the editor
arranges the same tracks from the same gesture as the app.

The package is the repository's root `package.json`; it ships TypeScript source, to be bundled by the host (Bun).
React 19 is a peer dependency; there are no others.

```sh
bun add github:ak-systems/vyuha#<ref>
```

## Exports

| Import | What |
| --- | --- |
| `vyuha-ui` | `LayoutEditor`, `SAVE_AFTER_MS`, `LayoutCanvas`, `AspectSelect`, `perform`, `LayoutPreview`; types `LayoutEditorProps`, `EditorNav`, `LayoutCanvasProps`, `Action`, `Screen`, `LayoutPreviewProps` |
| `vyuha-ui/engine` | The library as the app stores it (`Library`, `Layout`, `Monitor`, `Zone`, `readLibrary`, `toDocument`, `addLayout`, `assign`, …), the editing engine (`moveDivider`, `merge`, `split`, `removeZones`, `setSameSize`, `setAspect`, `fitted`, `recommended`, …) and the wording of constraints (`describe`, `notes`, `parseRatio`, …). Plain data in, plain data out; no React. |
| `vyuha-ui/styles.css` | The editor's styles. Import it once. |

## `LayoutEditor`

One layout on a page of its own: the layouts to switch between, the monitor the drawing stands for, the drawing, and
an inspector. The host owns the library, saving, undo and the addresses; the editor asks for changes.

```tsx
import { LayoutEditor } from "vyuha-ui";
import "vyuha-ui/styles.css";

<LayoutEditor
  library={library} layoutId={id} monitorId={monitorId} unsaved={unsaved}
  apply={apply} onNew={onNew} onUndo={undo} onRedo={redo}
  nav={{ home: "/", href: (layout, monitor) => `/layouts/${layout}${monitor ? `?monitor=${monitor}` : ""}`, go: navigate }}
/>
```

| Prop | Type | |
| --- | --- | --- |
| `library` | `Library` | Must contain the layout `layoutId` names. |
| `layoutId` | `string` | The layout being edited. |
| `monitorId` | `string \| null` | The monitor the drawing stands for. `null`: the editor picks one (one that uses the layout, else the latest seen) and calls `nav.go` with its address, `replace: true`. |
| `unsaved` | `boolean` | True while a change is yet to be saved; shown as "Saving…" / "Saved". |
| `apply` | `(change: (library: Library) => Library, deferMs?: number, run?: string \| null) => void` | Apply `change` to the current library. `deferMs`: how long saving may wait for further changes. `run`: changes that name the same run in quick succession (the moves of one drag) are one step to undo. |
| `onNew` | `(monitorId: string \| null) => void` | "+ New layout": add a layout and open it, drawn for this monitor. |
| `onUndo`, `onRedo` | `(() => void) \| null` | `null` disables the button. Also bound to ⌘Z and ⇧⌘Z (Ctrl on other systems) outside text fields. |
| `nav` | `EditorNav` | The host's addresses, below. |
| `homeLabel` | `string?` | The text of the link back, default `"Layouts"`. |
| `fill` | `boolean?` | Fill the parent (a flex column of a set height, at least about 960 × 640) with no page scroll and no scroll bars: the drawing takes the room there is. For a window of its own; without it the editor is as tall as its content. |

```ts
interface EditorNav {
  /** The address of the page that lists the layouts; "": none, and the editor shows no link back. */
  home: string;
  /** The address of the editor on a layout, drawn for a monitor. */
  href(layoutId: string, monitorId?: string | null): string;
  /** Go to an address from `home` or `href`; `replace`: in place of the current history entry. */
  go(href: string, options?: { replace?: boolean }): void;
}
```

Links are real anchors with `nav.href(…)` as their `href`: a plain left click calls `nav.go`, anything else (a
modified or middle click) is the browser's. The monitor tabs call `nav.go(…, { replace: true })`.

`LayoutCanvas` (the drawing alone) and `LayoutPreview` (a small picture of a layout) can be used on their own, inside
any element with class `vy-root`.

## Styles

Every class is prefixed `vy-`. The editor's outermost element is `.vy-root.vy-editor`. `.vy-root` only carries the
variables below; their defaults are light, and dark under `prefers-color-scheme: dark`, so the editor needs no other
stylesheet. The defaults are written in `:where()`, so a host with a design of its own overrides them with a plain
rule, wherever it is written:

```css
.vy-root { --vy-accent: var(--accent); --vy-sticky-top: 64px; }
```

Rules for plain elements inside the editor (buttons, inputs, headings) are in `:where()` too, and apply only inside
`.vy-editor` and `.vy-canvas`.

| Variable | Default (light / dark) | For | Host token it replaced |
| --- | --- | --- | --- |
| `--vy-bg` | `#f6f7f9` / `#0b0f19` | The editor's and the drawing's background | `--bg` |
| `--vy-panel` | `#ffffff` / `#111827` | Controls, inspector sections, menus | `--panel` |
| `--vy-panel-2` | `#eef0f3` / `#1a2234` | Layout tiles, notices, menu chips | `--panel-2` |
| `--vy-border` | `#d7dbe0` / `#253046` | Borders | `--border` |
| `--vy-text` | `#1f2937` / `#e5e7eb` | Text | `--text` |
| `--vy-muted` | `#5b6472` / `#9aa3b2` | Secondary text, resize handles | `--muted` |
| `--vy-faint` | `#6b7280` / `#5b6473` | Placeholder text | `--faint` |
| `--vy-accent` | `#c2710c` / `#f59e0b` | Zones, selection, hover | `--accent` |
| `--vy-on-accent` | `#111111` | Text on the accent colour | `--on-accent` |
| `--vy-focus` | `#a3480a` / `#f59e0b` | Focus outline | `--focus` |
| `--vy-link` | `#1d4ed8` / `#93c5fd` | The link back | `--link` |
| `--vy-ok` | `#166534` / `#4ade80` | Same-size mark, group 2 | `--ok` |
| `--vy-warn` | `#92400e` / `#fbbf24` | Warnings, broken constraints | `--warn` (and `--warn-border`, now derived from it) |
| `--vy-attention` | `#a3480a` / `#fbbf24` | Same-size mark, group 6 | `--attention` |
| `--vy-c-1`, `--vy-c-2`, `--vy-c-3` | `#3b82f6`, `#d97706`, `#8b5cf6` | Same-size marks, groups 3 to 5 | `--c-1`, `--c-2`, `--c-3` |
| `--vy-shadow` | `0 8px 24px rgb(15 23 42 / 0.16)` / `0 8px 24px rgb(0 0 0 / 0.5)` | Menu and quick-action shadow | `--shadow-3` |
| `--vy-sans` | `system-ui, -apple-system, "Segoe UI", Roboto, sans-serif` | Font | `--sans` |
| `--vy-fs-2xs`, `--vy-fs-xs`, `--vy-fs-sm`, `--vy-fs-base`, `--vy-fs-lg`, `--vy-fs-h1` | `10px`, `11px`, `12px`, `13px`, `15px`, `20px` | Font sizes | `--fs-2xs`, `--fs-xs`, `--fs-sm`, `--fs-base`, `--fs-lg`, `--fs-h1` |
| `--vy-lh` | `1.45` | Line height | `--lh` |
| `--vy-radius-sm`, `--vy-radius`, `--vy-radius-pill` | `4px`, `6px`, `999px` | Corner radii | `--radius-sm`, `--radius`, `--radius-pill` |
| `--vy-control-pad` | `4px 8px` | Padding of buttons, inputs, selects | `--control-pad` |
| `--vy-control-radius` | `var(--vy-radius)` | Their corner radius | `--control-radius` |
| `--vy-gutter` | `14px` | Gap between the drawing and the inspector | `--gutter` |
| `--vy-z-popover` | `50` | The zone menu's `z-index` | `--z-popover` |
| `--vy-sticky-top` | `12px` | How far below the window's top the inspector sticks; a host with a fixed bar sets the bar's height plus a gap | (a literal `64px`) |
| `--vy-gap` | `3px` | The gap between zones in the drawing | (the package's own) |

## Tests

From the repository's root:

```sh
bun install
bun test                # engine, parity fixture, editor (happy-dom), type check
TYPECHECK=0 bun test    # without the type check, for a tight loop
```

`ui/src/engine/layout.parity.test.ts` replays `fixtures/layout-parity.json`: seeded random edits and what the app's
Swift engine answered to each (tracks to 1e-12, zones and constraints exactly). After the engine changes, port the
change and record the fixture again. `removeZones` is the editor's own, with no counterpart in Swift or Rust
(`remove.test.ts`): what it returns is an ordinary layout.
