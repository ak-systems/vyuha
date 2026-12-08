/** x, y, width, height as fractions of the area. */
export type Box = [number, number, number, number];
/** `frames`: where a window dropped in each zone goes; `pads`: the same, inset, which is what is drawn; `index`: the zone under the pointer. */
export interface Zones { frames: Box[]; pads: Box[]; index: number | null }

const percent = (n: number) => `${(n * 100).toFixed(4)}%`;

/** Replaces the drawing with these zones; null clears it. */
export function drawZones(root: HTMLElement, zones: Zones | null): void {
  const boxes = (zones?.pads ?? []).map((pad, i) => {
    const el = root.ownerDocument.createElement("div");
    el.className = i === zones!.index ? "zone on" : "zone";
    const [x, y, width, height] = pad;
    Object.assign(el.style, { left: percent(x), top: percent(y), width: percent(width), height: percent(height) });
    return el;
  });
  root.replaceChildren(...boxes);
}
