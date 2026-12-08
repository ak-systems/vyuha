/** The few controls the editor needs besides the browser's own: a link the host page moves through, a tab strip, a notice. */
import type { KeyboardEvent, MouseEvent, ReactNode } from "react";

interface AnchorProps {
  href: string;
  className?: string;
  /** The link leads to what is on screen: adds the class `active` and aria-current="page". */
  active?: boolean;
  /** Called with `href` on a plain left click, in place of the browser following the link. */
  onGo: (href: string) => void;
  children: ReactNode;
}

/** A link the host page follows itself on a plain click; a modified or middle click opens a tab as usual. */
export function Anchor(props: AnchorProps) {
  const onClick = (e: MouseEvent<HTMLAnchorElement>) => {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    props.onGo(props.href);
  };
  const className = [props.className, props.active ? "active" : ""].filter(Boolean).join(" ");
  return (
    <a href={props.href} className={className || undefined} aria-current={props.active ? "page" : undefined} onClick={onClick}>
      {props.children}
    </a>
  );
}

interface TabListProps {
  tabs: { id: string; label: ReactNode }[];
  /** The selected tab's id; an id not in `tabs` selects the first tab. */
  selected: string;
  onSelect: (id: string) => void;
  /** Names the tab list for assistive tech. */
  label: string;
  /** Each tab's element id is `<idPrefix>-<tab id>`. */
  idPrefix: string;
}

/**
 * A tab strip (WAI-ARIA tabs) with no panels of its own: roving tabindex; ← → Home End move the selection and the
 * focus while a tab has the focus, and stop there, so a document-level handler of the same keys does not fire too.
 */
export function TabList(props: TabListProps) {
  const index = Math.max(0, props.tabs.findIndex((t) => t.id === props.selected));
  const pick = (i: number) => {
    const n = props.tabs.length;
    const t = props.tabs[((i % n) + n) % n];
    if (!t) return;
    props.onSelect(t.id);
    document.getElementById(`${props.idPrefix}-${t.id}`)?.focus();
  };
  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    let to: number;
    switch (e.key) {
      case "ArrowLeft": to = index - 1; break;
      case "ArrowRight": to = index + 1; break;
      case "Home": to = 0; break;
      case "End": to = props.tabs.length - 1; break;
      default: return;
    }
    e.preventDefault();
    e.stopPropagation();
    pick(to);
  };
  if (props.tabs.length === 0) return null;
  return (
    <div className="vy-tabs" role="tablist" aria-label={props.label} onKeyDown={onKeyDown}>
      {props.tabs.map((t, i) => (
        <button key={t.id} type="button" role="tab" id={`${props.idPrefix}-${t.id}`} aria-selected={i === index} tabIndex={i === index ? 0 : -1}
          className={i === index ? "active" : ""} onClick={() => props.onSelect(t.id)}>
          {t.label}
        </button>
      ))}
    </div>
  );
}

interface NoticeProps {
  /** inline: coloured text alone; default: a bordered box. */
  inline?: boolean;
  /** For a notice that appears or changes while the page is open (role="status"). */
  live?: boolean;
  children: ReactNode;
}

/** A warning. */
export function Notice(props: NoticeProps) {
  return <div className={props.inline ? "vy-notice warn inline" : "vy-notice warn"} role={props.live ? "status" : undefined}>{props.children}</div>;
}
