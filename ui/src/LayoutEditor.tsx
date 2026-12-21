import { useEffect, useMemo, useRef, useState, type WheelEvent } from "react";
import { aspectObstacle, describe, notes, parseRatio, ratioName } from "./engine/constraint-text";
import { canSetSameSize, fitted, isHeld, MAX_COLUMNS, MAX_ROWS, recommended, sameArrangement, sameZone, setAspect, setTrackCount, unmet } from "./engine/layout";
import { addLayout, assign, history, layoutFor, rename, replaceLayout, unassign, type Layout, type Library, type Monitor, type Zone } from "./engine/library";
import { AspectSelect, LayoutCanvas, perform, type Action, type Screen } from "./LayoutCanvas";
import { LayoutPreview } from "./LayoutPreview";
import { Anchor, Notice, TabList } from "./primitives";

/** How long the page waits after the last change of a drag before saving, as the app waits before writing its file. */
export const SAVE_AFTER_MS = 400;

/** Where the editor's links lead and how it moves between them: the host page owns the addresses and the history. */
export interface EditorNav {
  /** The address of the page that lists the layouts; "": there is none, and the editor shows no link back. */
  home: string;
  /** The address of the editor on a layout, drawn for a monitor (none: the editor picks one). */
  href(layoutId: string, monitorId?: string | null): string;
  /** Goes to an address the editor got from `home` or `href`; `replace`: in place of the current history entry. */
  go(href: string, options?: { replace?: boolean }): void;
}

export interface LayoutEditorProps {
  library: Library;
  layoutId: string;
  /** The monitor the drawing stands for, from the address; null: one that uses the layout, else the latest seen. */
  monitorId: string | null;
  /** True while a change is yet to reach the server. */
  unsaved: boolean;
  apply: (change: (library: Library) => Library, deferMs?: number, run?: string | null) => void;
  /** Adds a layout and opens it, drawn for the given monitor. */
  onNew: (monitorId: string | null) => void;
  /** null: nothing to undo (or redo). */
  onUndo: (() => void) | null;
  onRedo: (() => void) | null;
  nav: EditorNav;
  /** The text of the link back to `nav.home`, after its arrow; default "Layouts". */
  homeLabel?: string;
  /**
   * The monitors to offer, by id and in this order: the app passes the screens connected to its computer. Absent,
   * every monitor on record, from every computer (the web page). Ids not on record yet are skipped.
   */
  monitorIds?: readonly string[];
  /**
   * The editor fills its parent, a flex column of a set height, and nothing in it scrolls the page: the drawing takes
   * the room there is, beside an inspector of the full height (the app's window). It needs about 960 by 640. Absent,
   * the editor is as tall as its content and the page scrolls (the web page).
   */
  fill?: boolean;
}

/** The monitors on record that `ids` names, in its order; all of them without it. */
function offered(all: Monitor[], ids: readonly string[] | undefined): Monitor[] {
  return ids ? ids.flatMap((id) => all.filter((m) => m.id === id)) : all;
}

const pixels = (m: Monitor) => `${Math.round(m.width * m.scale)} × ${Math.round(m.height * m.scale)}`;
/** With no monitor on record the drawing stands for an ordinary 16:9 screen. */
const PLAIN: Screen = { width: 1920, height: 1080, scale: 1 };
const typing = (target: EventTarget | null): boolean => {
  const el = target as HTMLElement | null;
  return !!el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.tagName === "SELECT" || el.isContentEditable === true);
};

/**
 * One layout, on a page of its own: the layouts to switch between (and the ones suggested for the screen), the monitor
 * the drawing stands for, the drawing, and beside it an inspector with the layout's name, grid and monitors and what
 * holds the selected zones.
 */
export function LayoutEditor(props: LayoutEditorProps) {
  const { library, apply, nav } = props;
  const saved = library.layouts.find((l) => l.id === props.layoutId)!;
  const monitors = offered(history(library), props.monitorIds);
  const monitor = monitors.find((m) => m.id === props.monitorId)
    ?? monitors.find((m) => layoutFor(library, m)?.layout.id === saved.id)
    ?? monitors[0] ?? null;
  // The address names the monitor once one is chosen, so giving the layout to another monitor does not redraw it for that one.
  const pinned = monitor !== null && monitor.id !== props.monitorId ? monitor.id : null;
  useEffect(() => { if (pinned !== null) nav.go(nav.href(props.layoutId, pinned), { replace: true }); }, [pinned, props.layoutId]);
  // With the monitor unplugged the menu bar and Dock are unknown: the whole screen stands for the usable area, as in the app.
  const screen: Screen = monitor ? { width: monitor.width, height: monitor.height, scale: monitor.scale } : PLAIN;
  const aspect = screen.width / Math.max(screen.height, 1);
  // Zones held to a shape depend on the screen's own: show the layout as it is on this one, and make every change on that footing.
  const layout = fitted(saved, aspect);

  const [chosen, setChosen] = useState<Zone[]>([]);
  const [name, setName] = useState(saved.name);
  const [custom, setCustom] = useState("");
  const [customNote, setCustomNote] = useState<string | null>(null);
  useEffect(() => { setName(saved.name); }, [saved.name]);
  useEffect(() => { setChosen([]); }, [props.layoutId]);
  const group = chosen.filter((z) => layout.zones.some((x) => sameZone(x, z)));
  useEffect(() => { setCustomNote(null); }, [group.map((z) => `${z.column},${z.row},${z.columnSpan},${z.rowSpan}`).join(" ")]);

  const { onUndo, onRedo } = props;
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey) || e.altKey || typing(e.target)) return;
      const k = e.key.toLowerCase();
      const redo = (k === "z" && e.shiftKey) || (k === "y" && !e.shiftKey);
      if (!redo && k !== "z") return;
      e.preventDefault();
      (redo ? onRedo : onUndo)?.();
    };
    document.addEventListener("keydown", key);
    return () => document.removeEventListener("keydown", key);
  }, [onUndo, onRedo]);

  const edit = (change: (l: Layout) => Layout, run?: string) => apply((lib) => {
    const current = lib.layouts.find((l) => l.id === props.layoutId);
    if (!current) return lib;
    const next = change(fitted(current, aspect));
    return JSON.stringify(next) === JSON.stringify(current) ? lib : replaceLayout(lib, next);
  }, SAVE_AFTER_MS, run ?? null);
  const act = (action: Action, zone: Zone) => edit((l) => perform(l, action, zone, group) ?? l);
  const removable = perform(layout, { kind: "remove" }, group[0]!, group) !== null;
  const removeSelected = () => {
    act({ kind: "remove" }, group[0]!);
    setChosen([]); // zones are known by their place, which another may now have
  };
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if ((e.key !== "Delete" && e.key !== "Backspace") || e.metaKey || e.ctrlKey || e.altKey || typing(e.target) || !removable) return;
      e.preventDefault();
      removeSelected();
    };
    document.addEventListener("keydown", key);
    return () => document.removeEventListener("keydown", key);
  });

  // Filling its parent the strip shows no scroll bar: the layout on screen is brought into view, and an ordinary wheel moves it too.
  const strip = useRef<HTMLElement>(null);
  useEffect(() => { if (props.fill) strip.current?.querySelector(".active")?.scrollIntoView({ block: "nearest", inline: "nearest" }); }, [props.fill, props.layoutId, library.layouts.length]);
  const turnWheel = (e: WheelEvent<HTMLElement>) => { if (props.fill && Math.abs(e.deltaY) > Math.abs(e.deltaX)) e.currentTarget.scrollLeft += e.deltaY; };

  const suggestions = useMemo(
    () => recommended(screen.width, screen.height).filter((s) => !library.layouts.some((l) => sameArrangement(l, s))),
    [screen.width, screen.height, library.layouts],
  );
  const used = monitor ? layoutFor(library, monitor) : null;
  const numbers = group.map((z) => layout.zones.findIndex((x) => sameZone(x, z)) + 1).join(", ");
  const broken = unmet(layout);
  const barNotes = [...notes(layout, group), ...(customNote ? [customNote] : [])];
  const one = group.length === 1 ? group[0]! : null;

  const setCustomRatio = () => {
    const ratio = parseRatio(custom);
    if (ratio === null) return setCustomNote("Enter an aspect ratio like 5:4 or 1.85");
    const reason = aspectObstacle(layout, ratio, group);
    if (reason !== null && reason !== "set") return setCustomNote(`${ratioName(ratio)} ${reason}`);
    setCustomNote(null);
    setCustom("");
    edit((l) => perform(l, { kind: "aspect", ratio }, group[0]!, group) ?? l);
  };
  const stepper = (label: string, axis: "width" | "height", count: number, max: number) => (
    <div className="vy-stepper" role="group" aria-label={label}>
      <span>{label}</span>
      <button type="button" aria-label={`Fewer ${label.toLowerCase()}`} disabled={count <= 1} onClick={() => edit((l) => setTrackCount(l, axis, count - 1))}>−</button>
      <output>{count}</output>
      <button type="button" aria-label={`More ${label.toLowerCase()}`} disabled={count >= max} onClick={() => edit((l) => setTrackCount(l, axis, count + 1))}>+</button>
    </div>
  );

  return (
    <div className={props.fill ? "vy-root vy-editor vy-fill" : "vy-root vy-editor"}>
      <div className="vy-head">
        {nav.home !== "" && <Anchor href={nav.home} className="vy-back" onGo={nav.go}>← {props.homeLabel ?? "Layouts"}</Anchor>}
        <h1>{saved.name}</h1>
        <span className="meta" role="status">{props.unsaved ? "Saving…" : "Saved"}</span>
        <button type="button" title="Undo (⌘Z)" disabled={!onUndo} onClick={() => onUndo?.()}>Undo</button>
        <button type="button" title="Redo (⇧⌘Z)" disabled={!onRedo} onClick={() => onRedo?.()}>Redo</button>
      </div>

      <nav ref={strip} className="vy-strip" aria-label="Layouts" onWheel={turnWheel}>
        {library.layouts.map((l) => (
          <Anchor key={l.id} href={nav.href(l.id, monitor?.id)} className="vy-tile" active={l.id === saved.id} onGo={nav.go}>
            <LayoutPreview layout={l} aspect={aspect} label={`${l.name}: ${l.zones.length} zones`} />
            <span className="name">{l.name}</span>
          </Anchor>
        ))}
        {suggestions.map((s) => (
          <button key={s.name} type="button" className="vy-tile suggested" aria-label={`Add ${s.name} to my layouts`} title={`Suggested for ${monitor?.name ?? "this screen"}: add it to your layouts`}
            onClick={() => { apply((lib) => addLayout(lib, s)); nav.go(nav.href(s.id, monitor?.id)); }}>
            <LayoutPreview layout={s} aspect={aspect} label={`${s.name}: ${s.zones.length} zones`} />
            <span className="name">+ {s.name}</span>
          </button>
        ))}
        <button type="button" className="vy-tile new" onClick={() => props.onNew(monitor?.id ?? null)}>+ New layout</button>
      </nav>

      {monitor
        ? <>
          <TabList label="The monitor the drawing is for" idPrefix="vy-monitor" selected={monitor.id}
            onSelect={(id) => nav.go(nav.href(saved.id, id), { replace: true })}
            tabs={monitors.map((m) => ({ id: m.id, label: m.name }))} />
          <div className="vy-bar">
            <span className="meta">{pixels(monitor)} pixels.</span>
            {used?.layout.id === saved.id
              ? <span className="meta">{monitor.name} uses this layout.</span>
              : <>
                <span className={used ? "meta" : "meta vy-unassigned"}>{used ? `Uses ${used.layout.name}.` : "Unassigned: windows do not snap here."}</span>
                <button type="button" onClick={() => apply((lib) => assign(lib, monitor.id, saved.id))}>Use {saved.name} here</button>
              </>}
          </div>
        </>
        : <p className="meta">No monitor has been recorded yet: drawn for a 16:9 screen.</p>}

      <div className="vy-edit">
        <div className="vy-stage">
          <div className="vy-drawing">
            <LayoutCanvas layout={layout} screen={screen} selected={group} onSelect={setChosen} edit={edit} />
          </div>
          {broken.length > 0 && (
            <Notice>
              On {monitor?.name ?? "this screen"} these cannot all hold: {broken.map((c) => describe(c, layout)).join(", ")}. The layout is shown, and used there, without them.
            </Notice>
          )}
          <p className="meta">Drag a line to resize. Drag from one zone to another to merge them. Click a zone to select it, Command- or Shift-click for more; Delete removes it, and its neighbours fill the space; right-click for everything a zone can do.</p>
        </div>

        <aside className="vy-inspector" aria-label="Inspector">
          <section>
            <h2>Layout</h2>
            <label className="vy-field">
              <span>Name</span>
              <input type="text" aria-label="Layout name" value={name} maxLength={80} onChange={(e) => setName(e.currentTarget.value)}
                onBlur={() => { if (name.trim() !== saved.name) apply((lib) => rename(lib, saved.id, name)); }}
                onKeyDown={(e) => { if (e.key === "Enter") e.currentTarget.blur(); if (e.key === "Escape") setName(saved.name); }} />
            </label>
            {stepper("Columns", "width", layout.columns.length, MAX_COLUMNS)}
            {stepper("Rows", "height", layout.rows.length, MAX_ROWS)}
            {monitors.length > 0 && (
              <fieldset className="vy-used">
                <legend>Used on</legend>
                {monitors.map((m) => {
                  const on = layoutFor(library, m)?.layout.id === saved.id;
                  return (
                    <label key={m.id}>
                      <input type="checkbox" checked={on} onChange={() => apply((lib) => (on ? unassign(lib, m.id) : assign(lib, m.id, saved.id)))} />
                      {m.name}
                    </label>
                  );
                })}
              </fieldset>
            )}
          </section>

          <section>
            <h2>{group.length === 0 ? "Zones" : group.length === 1 ? `Zone ${numbers}` : `Zones ${numbers}`}</h2>
            {group.length === 0
              ? <p className="meta">Select zones in the drawing to keep them the same width or height, hold them to an aspect ratio, split one, or remove them.</p>
              : (
                <div className="vy-constraints" role="group" aria-label="Selected zones">
                  <div className="vy-pair">
                    <button type="button" disabled={!canSetSameSize(layout, group, "width")} onClick={() => act({ kind: "same", axis: "width" }, group[0]!)}>Same Width</button>
                    <button type="button" disabled={!canSetSameSize(layout, group, "height")} onClick={() => act({ kind: "same", axis: "height" }, group[0]!)}>Same Height</button>
                  </div>
                  <div className="vy-pair">
                    <AspectSelect layout={layout} group={group} label="Aspect ratio"
                      onPick={(ratio) => (ratio === null ? edit((l) => setAspect(l, null, group) ?? l) : act({ kind: "aspect", ratio }, group[0]!))} />
                    <input type="text" className="vy-ratio" aria-label="An aspect ratio of your own, such as 5:4 or 1.85" placeholder="W:H" value={custom}
                      onChange={(e) => setCustom(e.currentTarget.value)} onKeyDown={(e) => { if (e.key === "Enter") setCustomRatio(); }} />
                  </div>
                  {one && (
                    <div className="vy-pair">
                      <button type="button" disabled={perform(layout, { kind: "split", direction: "leftAndRight" }, one, group) === null} onClick={() => act({ kind: "split", direction: "leftAndRight" }, one)} title="Split Left and Right">Split Left/Right</button>
                      <button type="button" disabled={perform(layout, { kind: "split", direction: "topAndBottom" }, one, group) === null} onClick={() => act({ kind: "split", direction: "topAndBottom" }, one)} title="Split Top and Bottom">Split Top/Bottom</button>
                      {one.columnSpan * one.rowSpan > 1 && <button type="button" onClick={() => act({ kind: "cells" }, one)}>Split Into Cells</button>}
                    </div>
                  )}
                  <button type="button" disabled={!isHeld(layout, group)} onClick={() => act({ kind: "free" }, group[0]!)}>Remove Constraints</button>
                  <button type="button" disabled={!removable} onClick={removeSelected}>{one ? "Remove Zone" : "Remove Zones"}</button>
                  {barNotes.length > 0 && <Notice inline live>{barNotes.join("  ·  ")}</Notice>}
                </div>
              )}
          </section>
        </aside>
      </div>
    </div>
  );
}
