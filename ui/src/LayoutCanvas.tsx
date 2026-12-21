import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type PointerEvent as ReactPointerEvent } from "react";
import { ASPECT_PRESETS, aspectObstacle, capitalised, groupOf, groups, ratioName, sameSizeObstacle, type SizeGroup } from "./engine/constraint-text";
import {
  aspectOf, canSetAspect, canSetSameSize, cellAt, isHeld, merge, moveDivider, release, removeZones, sameSpan, sameZone, setAspect, setSameSize, sizeOn, split,
  splitIntoCells, unmet, zoneIndexAt, type Axis, type SplitDirection,
} from "./engine/layout";
import { edges, zoneRects, type Layout, type Rect, type Zone } from "./engine/library";

/** What the menu on a zone, and the bar under the drawing, can do to the selected zones. */
export type Action =
  | { kind: "same"; axis: Axis }
  | { kind: "aspect"; ratio: number }
  | { kind: "free" }
  | { kind: "split"; direction: SplitDirection }
  | { kind: "cells" }
  | { kind: "remove" };

/** The layout after an action, or null when it cannot be done. `zone` is the one split; `group` the ones held or removed. */
export function perform(l: Layout, action: Action, zone: Zone, group: Zone[]): Layout | null {
  switch (action.kind) {
    case "same": return canSetSameSize(l, group, action.axis) ? setSameSize(l, group, action.axis) : null;
    case "aspect": return canSetAspect(l, action.ratio, group) ? setAspect(l, action.ratio, group) : null;
    case "free": return isHeld(l, group) ? release(l, group) : null;
    case "split": return split(l, zone, action.direction);
    case "cells": return zone.columnSpan * zone.rowSpan > 1 ? splitIntoCells(l, zone) : null;
    case "remove": return removeZones(l, group);
  }
}

/** Why an action is greyed out. */
function obstacle(l: Layout, action: Action, group: Zone[]): string {
  switch (action.kind) {
    case "same": return capitalised(sameSizeObstacle(l, group, action.axis) ?? "already");
    case "aspect": return capitalised(aspectObstacle(l, action.ratio, group) ?? "");
    case "free": return "";
    case "remove": return group.length >= l.zones.length ? "One zone must stay" : "No neighbour fits its place";
    default: return "No room";
  }
}

export interface Screen {
  /** The area windows may use, in points. */
  width: number;
  height: number;
  /** Pixels per point. */
  scale: number;
}

export interface LayoutCanvasProps {
  /** The layout as it is on this screen (fitted to its shape). */
  layout: Layout;
  screen: Screen;
  /** The zones selected, in the order they were clicked. */
  selected: Zone[];
  onSelect: (zones: Zone[]) => void;
  /** `run`: changes that name the same one in quick succession (the moves of a drag) are one step to undo. */
  edit: (change: (l: Layout) => Layout, run?: string) => void;
}

interface Menu { zone: Zone; x: number; y: number; hovered: Action | null }
interface Handle { vertical: boolean; divider: number; track: number }

const MENU_CHIPS = ["16:9", "16:10", "4:3", "1:1", "9:16"];
const pct = (v: number) => `${v * 100}%`;
const percent = (v: number) => `${Math.round(v * 100)}%`;
const sameAction = (a: Action | null, b: Action): boolean => a !== null && JSON.stringify(a) === JSON.stringify(b);
const sameZones = (a: Zone[], b: Zone[]): boolean => a.length === b.length && a.every((z, i) => sameZone(z, b[i]!));
const box = (r: Rect) => ({ left: pct(r.x), top: pct(r.y), width: pct(r.width), height: pct(r.height) });

/** A draggable piece for every stretch of a track boundary that separates two zones; none where a merged zone lies across it. */
function handlesOf(l: Layout): Handle[] {
  const out: Handle[] = [];
  for (let divider = 0; divider < l.columns.length - 1; divider++) {
    for (let row = 0; row < l.rows.length; row++) {
      if (zoneIndexAt(l, divider, row) !== zoneIndexAt(l, divider + 1, row)) out.push({ vertical: true, divider, track: row });
    }
  }
  for (let divider = 0; divider < l.rows.length - 1; divider++) {
    for (let column = 0; column < l.columns.length; column++) {
      if (zoneIndexAt(l, column, divider) !== zoneIndexAt(l, column, divider + 1)) out.push({ vertical: false, divider, track: column });
    }
  }
  return out;
}

/** The shape the zones of a group are held to: a preset, their own, or none. A preset that cannot be met says why. */
export function AspectSelect(props: { layout: Layout; group: Zone[]; label: string; onPick: (ratio: number | null) => void }) {
  const { layout, group } = props;
  const shapes = [...new Set(group.map((z) => aspectOf(layout, z)))];
  const value = shapes.length !== 1 ? "mixed" : shapes[0] === null ? "any" : String(shapes[0]);
  return (
    <select aria-label={props.label} value={value}
      onChange={(e) => {
        const v = e.currentTarget.value;
        if (v === "any") props.onPick(null);
        else if (v !== "mixed") props.onPick(Number(v));
      }}>
      {value === "mixed" && <option value="mixed">Aspect: mixed</option>}
      <option value="any">Any aspect ratio</option>
      {shapes.length === 1 && shapes[0] !== null && !ASPECT_PRESETS.some((p) => String(p.ratio) === value) && <option value={value}>Aspect {ratioName(shapes[0]!)}</option>}
      {ASPECT_PRESETS.map((p) => {
        const reason = aspectObstacle(layout, p.ratio, group);
        const blocked = reason !== null && reason !== "set";
        return <option key={p.name} value={String(p.ratio)} disabled={blocked}>{blocked ? `${p.name} (${reason})` : `Aspect ${p.name}`}</option>;
      })}
    </select>
  );
}

/** Where the quick actions sit: under the selected zones, above them near the drawing's foot, inside when they fill its height. */
function floatStyle(rects: Rect[]): { left: string; top: string; transform: string } {
  const left = Math.min(...rects.map((r) => r.x));
  const right = Math.max(...rects.map((r) => r.x + r.width));
  const top = Math.min(...rects.map((r) => r.y));
  const bottom = Math.max(...rects.map((r) => r.y + r.height));
  // Kept inside the drawing; centred on one too narrow to hold it (a portrait screen's).
  const x = `clamp(min(50%, 190px), ${((left + right) / 2) * 100}%, max(50%, 100% - 190px))`;
  if (bottom <= 0.8) return { left: x, top: pct(bottom), transform: "translate(-50%, 4px)" };
  if (top >= 0.2) return { left: x, top: pct(top), transform: "translate(-50%, calc(-100% - 4px))" };
  return { left: x, top: pct(bottom), transform: "translate(-50%, calc(-100% - 12px))" };
}

/**
 * A scale drawing of the screen: zones to select, merge, split and remove, and the lines between them to drag. Click a zone to
 * select it (Command or Shift adds), drag from one zone to another to merge them, right-click for the menu.
 */
export function LayoutCanvas(props: LayoutCanvasProps) {
  const { layout, screen, selected } = props;
  const root = useRef<HTMLDivElement>(null);
  const drag = useRef<{ x: number; y: number; from: { x: number; y: number }; merging: boolean } | null>(null);
  const swallowClick = useRef(false);
  /** While dragging across zones: the layout as it would be after the merge. */
  const [merged, setMerged] = useState<Layout | null>(null);
  const [menu, setMenu] = useState<Menu | null>(null);
  /** One drag of a line, or one burst of arrow keys on it, is one step to undo. */
  const gesture = useRef(0);

  const unit = (e: { clientX: number; clientY: number }) => {
    const r = root.current!.getBoundingClientRect();
    return { x: (e.clientX - r.left) / Math.max(r.width, 1), y: (e.clientY - r.top) / Math.max(r.height, 1) };
  };

  // The menu belongs to the arrangement it was opened on (not to the object: a save hands back an equal copy).
  const arrangement = JSON.stringify([layout.columns, layout.rows, layout.zones, layout.constraints, layout.aspects]);
  useEffect(() => { setMenu(null); }, [arrangement]);
  useEffect(() => {
    if (!menu) return;
    const away = (e: Event) => { if (!(e.target as Element | null)?.closest?.(".vy-menu")) setMenu(null); };
    const key = (e: KeyboardEvent) => { if (e.key === "Escape") setMenu(null); };
    document.addEventListener("pointerdown", away);
    document.addEventListener("keydown", key);
    return () => { document.removeEventListener("pointerdown", away); document.removeEventListener("keydown", key); };
  }, [menu !== null]);
  // It opens where there is room for it, as the system's menus do: moved left or up where it would pass the window's edge.
  const menuBox = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const r = menuBox.current?.getBoundingClientRect();
    if (!r) return;
    const [right, below] = [Math.max(0, r.right + 8 - window.innerWidth), Math.max(0, r.bottom + 8 - window.innerHeight)];
    if (right > 0 || below > 0) setMenu((m) => (m ? { ...m, x: m.x - right, y: m.y - below } : m));
  }, [menu !== null]);

  const shape = screen.width / Math.max(screen.height, 1);
  const rects = zoneRects(layout);
  const all = groups(layout);
  const broken = unmet(layout);
  const groupBroken = (g: SizeGroup) => broken.some((c) => c.kind === "size" && c.size.axis === g.axis && g.spans.some((s) => sameSpan(s, c.size.a)));
  const [xs, ys] = [edges(layout.columns), edges(layout.rows)];

  const hovered = menu?.hovered ? perform(layout, menu.hovered, menu.zone, selected) : null;
  const preview = merged ?? hovered;
  const changes = preview
    ? zoneRects(preview).filter((r) => !rects.some((e) => Math.abs(e.x - r.x) + Math.abs(e.y - r.y) + Math.abs(e.x + e.width - r.x - r.width) + Math.abs(e.y + e.height - r.y - r.height) < 1e-6))
    : [];

  const zoneDown = (e: ReactPointerEvent<HTMLButtonElement>) => {
    if (e.button !== 0) return;
    drag.current = { x: e.clientX, y: e.clientY, from: unit(e), merging: false };
    e.currentTarget.setPointerCapture?.(e.pointerId);
  };
  const zoneMove = (e: ReactPointerEvent<HTMLButtonElement>) => {
    const d = drag.current;
    if (!d) return;
    if (!d.merging && Math.hypot(e.clientX - d.x, e.clientY - d.y) < 6) return;
    d.merging = true;
    const to = unit(e);
    const next = merge(layout, cellAt(layout, d.from.x, d.from.y), cellAt(layout, to.x, to.y));
    setMerged(sameZones(next.zones, layout.zones) ? null : next);
  };
  const zoneUp = (e: ReactPointerEvent<HTMLButtonElement>) => {
    const d = drag.current;
    drag.current = null;
    if (!d?.merging) return;
    setMerged(null);
    swallowClick.current = true;
    const to = unit(e);
    props.edit((l) => merge(l, cellAt(l, d.from.x, d.from.y), cellAt(l, to.x, to.y)));
  };
  const zoneClick = (zone: Zone, more: boolean) => {
    if (swallowClick.current) { swallowClick.current = false; return; }
    if (!more) return props.onSelect(selected.length === 1 && sameZone(selected[0]!, zone) ? [] : [zone]);
    props.onSelect(selected.some((z) => sameZone(z, zone)) ? selected.filter((z) => !sameZone(z, zone)) : [...selected, zone]);
  };

  const handleMove = (h: Handle) => (e: ReactPointerEvent<HTMLDivElement>) => {
    if (!e.currentTarget.hasPointerCapture?.(e.pointerId) && e.buttons !== 1) return;
    const at = unit(e);
    props.edit((l) => moveDivider(l, h.vertical ? "width" : "height", h.divider, h.vertical ? at.x : at.y), `drag ${gesture.current}`);
  };
  const handleKey = (h: Handle) => (e: ReactKeyboardEvent<HTMLDivElement>) => {
    const step = (h.vertical ? { ArrowLeft: -0.01, ArrowRight: 0.01 } : { ArrowUp: -0.01, ArrowDown: 0.01 } as Record<string, number>)[e.key];
    if (step === undefined) return;
    e.preventDefault();
    props.edit((l) => {
      const at = edges(h.vertical ? l.columns : l.rows)[h.divider + 1];
      return at === undefined ? l : moveDivider(l, h.vertical ? "width" : "height", h.divider, at + step);
    }, `keys ${h.vertical ? "v" : "h"}${h.divider}`);
  };

  const openMenu = (e: { clientX: number; clientY: number; preventDefault(): void }) => {
    e.preventDefault();
    const at = unit(e);
    const cell = cellAt(layout, at.x, at.y);
    const zone = layout.zones[zoneIndexAt(layout, cell.column, cell.row)];
    if (!zone) return;
    // As in Finder: a right-click outside the selection moves it.
    if (!selected.some((z) => sameZone(z, zone))) props.onSelect([zone]);
    const r = root.current!.getBoundingClientRect();
    setMenu({ zone, x: e.clientX - r.left, y: e.clientY - r.top, hovered: null });
  };

  const act = (action: Action, zone: Zone, group: Zone[]) => {
    props.edit((l) => perform(l, action, zone, group) ?? l);
    // Zones are known by their place, which another may now have.
    if (action.kind === "remove") props.onSelect([]);
  };
  const menuGroup = menu && selected.some((z) => sameZone(z, menu.zone)) ? selected : menu ? [menu.zone] : [];
  const item = (action: Action, title: string) => {
    const possible = menu !== null && perform(layout, action, menu.zone, menuGroup) !== null;
    const why = possible || !menu ? "" : obstacle(layout, action, menuGroup);
    return (
      <button type="button" role="menuitem" className="vy-menu-row" aria-disabled={!possible} title={why || undefined}
        onPointerEnter={() => setMenu((m) => (m ? { ...m, hovered: action } : m))}
        onPointerLeave={() => setMenu((m) => (m && sameAction(m.hovered, action) ? { ...m, hovered: null } : m))}
        onClick={() => {
          if (!possible || !menu) return;
          const [zone, group] = [menu.zone, menuGroup];
          setMenu(null);
          act(action, zone, group);
        }}>
        <span>{title}</span>
        {why && <span className="why">{why}</span>}
      </button>
    );
  };
  const chip = (name: string) => {
    const ratio = ASPECT_PRESETS.find((p) => p.name === name)!.ratio;
    const action: Action = { kind: "aspect", ratio };
    const possible = menu !== null && perform(layout, action, menu.zone, menuGroup) !== null;
    const current = menuGroup.length > 0 && menuGroup.every((z) => { const a = aspectOf(layout, z); return a !== null && Math.abs(a - ratio) < 1e-9; });
    return (
      <button key={name} type="button" role="menuitem" className={current ? "vy-menu-chip active" : "vy-menu-chip"} aria-disabled={!possible}
        title={possible || current || !menu ? undefined : obstacle(layout, action, menuGroup)}
        onPointerEnter={() => setMenu((m) => (m ? { ...m, hovered: action } : m))}
        onPointerLeave={() => setMenu((m) => (m && sameAction(m.hovered, action) ? { ...m, hovered: null } : m))}
        onClick={() => {
          if (!possible || !menu) return;
          const group = menuGroup;
          setMenu(null);
          props.edit((l) => setAspect(l, ratio, group) ?? l);
        }}>
        {name}
      </button>
    );
  };

  const chosen = selected.map((z) => rects[layout.zones.findIndex((x) => sameZone(x, z))]).filter((r): r is Rect => r !== undefined);
  const quick = (action: Action, text: string, label: string) => {
    const possible = perform(layout, action, selected[0]!, selected) !== null;
    return (
      <button type="button" aria-label={label} title={possible ? label : `${label}: ${obstacle(layout, action, selected).toLowerCase() || "not possible"}`} disabled={!possible}
        onClick={() => act(action, selected[0]!, selected)}>
        {text}
      </button>
    );
  };

  return (
    <div ref={root} className="vy-canvas" style={{ aspectRatio: String(shape), maxWidth: `calc(max(var(--vy-drawing-min, 260px), var(--vy-drawing-height, 100vh - 330px)) * ${shape})` }} onContextMenu={openMenu}>
      {layout.zones.map((zone, index) => {
        const r = rects[index]!;
        const size = sizeOn(layout, zone, screen.width, screen.height);
        const held = aspectOf(layout, zone);
        const shapeBroken = broken.some((c) => c.kind === "aspect" && sameZone(c.aspect.zone, zone));
        const [across, down] = [groupOf(all, zone, "width"), groupOf(all, zone, "height")];
        const on = selected.some((z) => sameZone(z, zone)) || (menu !== null && sameZone(menu.zone, zone));
        return (
          <button key={`${zone.column},${zone.row},${zone.columnSpan},${zone.rowSpan}`} type="button" className="vy-zone" style={box(r)} aria-pressed={on}
            aria-label={`Zone ${index + 1}, ${percent(r.width)} wide, ${percent(r.height)} tall`}
            onPointerDown={zoneDown} onPointerMove={zoneMove} onPointerUp={zoneUp} onPointerCancel={() => { drag.current = null; setMerged(null); }}
            onClick={(e) => zoneClick(zone, e.metaKey || e.shiftKey)}>
            <span className="n">{index + 1}</span>
            <span className="share">{percent(r.width)} × {percent(r.height)}</span>
            <span className="px">{Math.round(size.width * screen.scale)} × {Math.round(size.height * screen.scale)} px</span>
            {held !== null && <span className={shapeBroken ? "shape broken" : "shape"}>{shapeBroken ? "⚠ " : ""}▭ {ratioName(held)}</span>}
            {across && <span className={`vy-mark across g${across.index % 6}${groupBroken(across) ? " broken" : ""}`} title={`Width ${across.letter}: zones with this mark are the same width`}>↔ {across.letter}</span>}
            {down && <span className={`vy-mark down g${down.index % 6}${groupBroken(down) ? " broken" : ""}`} title={`Height ${down.letter}: zones with this mark are the same height`}>↕ {down.letter}</span>}
          </button>
        );
      })}
      {handlesOf(layout).map((h) => {
        const style = h.vertical
          ? { left: pct(xs[h.divider + 1]!), top: pct(ys[h.track]!), height: pct(ys[h.track + 1]! - ys[h.track]!) }
          : { top: pct(ys[h.divider + 1]!), left: pct(xs[h.track]!), width: pct(xs[h.track + 1]! - xs[h.track]!) };
        const position = (h.vertical ? xs : ys)[h.divider + 1]!;
        return (
          <div key={`${h.vertical ? "v" : "h"}${h.divider}:${h.track}`} className={h.vertical ? "vy-handle v" : "vy-handle h"} style={style}
            role="separator" tabIndex={0} aria-orientation={h.vertical ? "vertical" : "horizontal"} aria-valuenow={Math.round(position * 100)} aria-valuemin={0} aria-valuemax={100}
            aria-label={h.vertical ? `Line between columns ${h.divider + 1} and ${h.divider + 2}` : `Line between rows ${h.divider + 1} and ${h.divider + 2}`}
            onPointerDown={(e) => { if (e.button === 0) { gesture.current++; e.currentTarget.setPointerCapture?.(e.pointerId); } }}
            onPointerMove={handleMove(h)} onKeyDown={handleKey(h)} />
        );
      })}
      {changes.map((r) => <div key={`${r.x},${r.y},${r.width},${r.height}`} className="vy-would" style={box(r)} />)}
      {chosen.length > 0 && chosen.length === selected.length && !menu && !merged && (
        <div className="vy-float" role="toolbar" aria-label="Quick actions for the selected zones" style={floatStyle(chosen)}
          onContextMenu={(e) => { e.preventDefault(); e.stopPropagation(); }}>
          {selected.length >= 2 && quick({ kind: "same", axis: "width" }, "↔ Same", "Same Width")}
          {selected.length >= 2 && quick({ kind: "same", axis: "height" }, "↕ Same", "Same Height")}
          {selected.length === 1 && quick({ kind: "split", direction: "leftAndRight" }, "Split ◫", "Split Left and Right")}
          {selected.length === 1 && quick({ kind: "split", direction: "topAndBottom" }, "Split ⊟", "Split Top and Bottom")}
          <AspectSelect layout={layout} group={selected} label="Aspect ratio of the selected zones"
            onPick={(ratio) => { const group = selected; props.edit((l) => (ratio === null || canSetAspect(l, ratio, group) ? setAspect(l, ratio, group) ?? l : l)); }} />
          {isHeld(layout, selected) && quick({ kind: "free" }, "Release", "Remove Constraints")}
          {quick({ kind: "remove" }, "Remove", selected.length === 1 ? "Remove Zone" : "Remove Zones")}
        </div>
      )}
      {menu && (
        <div ref={menuBox} className="vy-menu" role="menu" aria-label={`Zone ${layout.zones.findIndex((z) => sameZone(z, menu.zone)) + 1}`}
          style={{ left: menu.x + 6, top: menu.y + 6 }}
          onContextMenu={(e) => { e.preventDefault(); e.stopPropagation(); }}>
          {menuGroup.length >= 2 && item({ kind: "same", axis: "width" }, "Same Width")}
          {menuGroup.length >= 2 && item({ kind: "same", axis: "height" }, "Same Height")}
          <div className="vy-menu-chips"><span>Aspect</span>{MENU_CHIPS.map(chip)}</div>
          {isHeld(layout, menuGroup) && item({ kind: "free" }, "Remove Constraints")}
          <hr />
          {item({ kind: "split", direction: "leftAndRight" }, "Split Left and Right")}
          {item({ kind: "split", direction: "topAndBottom" }, "Split Top and Bottom")}
          {menu.zone.columnSpan * menu.zone.rowSpan > 1 && item({ kind: "cells" }, "Split Into Cells")}
          <hr />
          {item({ kind: "remove" }, menuGroup.length === 1 ? "Remove Zone" : "Remove Zones")}
        </div>
      )}
    </div>
  );
}
