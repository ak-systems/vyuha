import { zoneRects, type Layout } from "./engine/library";

export interface LayoutPreviewProps {
  /** null: an unassigned screen. */
  layout: Layout | null;
  /** Width over height of the screen drawn; default: the one the layout was arranged for. */
  aspect?: number;
  label: string;
}

const W = 240;
const GAP = 3;

/** A layout's zones drawn on a screen of the given shape. */
export function LayoutPreview(props: LayoutPreviewProps) {
  const aspect = Math.min(4, Math.max(0.4, props.aspect ?? props.layout?.screenAspect ?? 16 / 10));
  const h = Math.round(W / aspect);
  return (
    <svg className={props.layout ? "vy-preview" : "vy-preview none"} viewBox={`0 0 ${W} ${h}`} role="img" aria-label={props.label}>
      <rect className="screen" x={0.5} y={0.5} width={W - 1} height={h - 1} rx={4} />
      {props.layout
        ? zoneRects(props.layout).map((r, i) => (
          <rect key={i} className="zone" x={r.x * W + GAP} y={r.y * h + GAP} width={Math.max(1, r.width * W - 2 * GAP)} height={Math.max(1, r.height * h - 2 * GAP)} rx={2} />
        ))
        : <text x={W / 2} y={h / 2} textAnchor="middle" dominantBaseline="middle">No layout</text>}
    </svg>
  );
}
