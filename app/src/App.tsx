import { useEffect, useRef, useState } from "react";
import { LayoutEditor, SAVE_AFTER_MS } from "vyuha-ui";
import { addLayout, duplicate, grid, readLibrary, remove, SCHEMA, type Library } from "vyuha-ui/engine";
import { Account } from "./Account";
import type { Host, Snapshot } from "./host";
import { ACCOUNT, layoutHref, readRoute, type Route } from "./routes";

type Shown = { kind: "loading" } | { kind: "unreadable"; why: string } | { kind: "ready"; library: Library };

const read = (library: unknown): Shown => {
  const r = readLibrary({ schema: SCHEMA, library });
  return r.ok ? { kind: "ready", library: r.library } : { kind: "unreadable", why: r.why };
};

/**
 * The editor window: one layout in the editor, or the account. The app owns the library; a change shows here at once
 * and is handed to the app at once, or a moment after the last of a run of changes (the moves of a drag). What the app
 * sends (a layout chosen in its menu, a sync, a monitor plugged in) is shown as it arrives, unless a change made here
 * is still waiting to be handed over, which then wins.
 */
export function App(props: { host: Host }) {
  const { host } = props;
  const [shown, setShown] = useState<Shown>({ kind: "loading" });
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
  const [route, setRoute] = useState<Route>(() => readRoute(location.hash));
  const [unsaved, setUnsaved] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirming, setConfirming] = useState(false);
  const [steps, setSteps] = useState({ back: 0, forward: 0 });
  const undone = useRef<{ back: Library[]; forward: Library[]; run: string | null }>({ back: [], forward: [], run: null });
  /** What is on screen, readable from a handler that outlives its render (a drag sends many changes between two renders). */
  const current = useRef<Shown>(shown);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const show = (s: Shown) => { current.current = s; setShown(s); };
  const forgetSteps = () => { undone.current = { back: [], forward: [], run: null }; setSteps({ back: 0, forward: 0 }); };

  const go = (href: string, options?: { replace?: boolean }) => {
    if (options?.replace) history.replaceState(null, "", href); else history.pushState(null, "", href);
    setRoute(readRoute(href));
  };

  useEffect(() => {
    const refresh = () => host.snapshot().then(setSnapshot, (e: unknown) => setError(String(e)));
    host.snapshot().then((s) => { setSnapshot(s); show(read(s.library)); }, (e: unknown) => setError(String(e)));
    const heard = (library: unknown) => {
      if (timer.current !== null) return; // a change made here is on its way and takes its place
      show(read(library));
      forgetSteps();
    };
    const popped = () => setRoute(readRoute(location.hash));
    addEventListener("popstate", popped);
    addEventListener("hashchange", popped);
    const stops = [host.onLibrary(heard), host.onAccount(refresh), host.onNavigate((page) => go(page === "account" ? ACCOUNT : "#/"))];
    return () => {
      removeEventListener("popstate", popped);
      removeEventListener("hashchange", popped);
      for (const stop of stops) stop();
    };
  }, [host]);

  const flush = () => {
    if (timer.current !== null) clearTimeout(timer.current);
    timer.current = null;
    const now = current.current;
    if (now.kind !== "ready") return;
    host.setLibrary(now.library).then(() => { if (timer.current === null) setUnsaved(false); }, (e: unknown) => setError(`Not saved: ${String(e)}`));
  };
  // A change still waiting out its delay is handed over when the window closes.
  useEffect(() => {
    const leaving = () => { if (timer.current !== null) flush(); };
    addEventListener("pagehide", leaving);
    return () => { removeEventListener("pagehide", leaving); leaving(); };
  }, []);

  const commit = (next: Library, deferMs: number) => {
    show({ kind: "ready", library: next });
    setUnsaved(true);
    setError(null);
    if (timer.current !== null) clearTimeout(timer.current);
    timer.current = null;
    if (deferMs > 0) timer.current = setTimeout(flush, deferMs); else flush();
  };
  /** Changes that name the same `run` while its hand-over is still waiting (the moves of one drag) are one step to undo. */
  const apply = (change: (library: Library) => Library, deferMs = 0, run: string | null = null) => {
    const now = current.current;
    if (now.kind !== "ready") return;
    const next = change(now.library);
    if (next === now.library) return;
    const u = undone.current;
    if (!(run !== null && run === u.run && timer.current !== null)) u.back = [...u.back.slice(-99), now.library];
    u.forward = [];
    u.run = run;
    setSteps({ back: u.back.length, forward: 0 });
    commit(next, deferMs);
  };
  const step = (from: "back" | "forward") => {
    const now = current.current;
    const u = undone.current;
    const to = u[from].at(-1);
    if (now.kind !== "ready" || to === undefined) return;
    const other = from === "back" ? "forward" : "back";
    u[from] = u[from].slice(0, -1);
    u[other] = [...u[other], now.library];
    u.run = null;
    setSteps({ back: u.back.length, forward: u.forward.length });
    commit(to, SAVE_AFTER_MS);
  };

  const library = shown.kind === "ready" ? shown.library : null;
  // No layout named, or one that is gone (deleted here or on another computer): the one in use, else the first.
  const layout = route.page === "layout" && library
    ? library.layouts.find((l) => l.id === route.layoutId) ?? library.layouts.find((l) => l.id === library.activeID) ?? library.layouts[0]!
    : null;
  const stray = layout !== null && route.page === "layout" && layout.id !== route.layoutId ? layout.id : null;
  useEffect(() => { if (stray !== null) go(layoutHref(stray, route.page === "layout" ? route.monitorId : null), { replace: true }); }, [stray]);
  // Undo belongs to one stay on a layout.
  useEffect(() => { forgetSteps(); setConfirming(false); }, [layout?.id, route.page]);

  const onNew = (monitorId: string | null = null) => {
    const added = grid("New Layout", 3, 2, crypto.randomUUID().toUpperCase()); // ids are upper case, as the app writes them
    apply((lib) => addLayout(lib, added));
    go(layoutHref(added.id, monitorId));
  };
  const copy = () => {
    if (!layout) return;
    const id = crypto.randomUUID().toUpperCase();
    apply((lib) => duplicate(lib, layout.id, id));
    go(layoutHref(id, route.page === "layout" ? route.monitorId : null));
  };

  return (
    <main className="vy-root app" onContextMenu={(e) => { if (!(e.target as Element).closest("input")) e.preventDefault(); }}>
      <nav className="app-bar" aria-label="Vyuha">
        <a href="#/" aria-current={route.page === "layout" ? "page" : undefined} onClick={(e) => { e.preventDefault(); go("#/"); }}>Layouts</a>
        <a href={ACCOUNT} aria-current={route.page === "account" ? "page" : undefined} onClick={(e) => { e.preventDefault(); go(ACCOUNT); }}>
          {snapshot?.account.signedIn ? "Account (syncing)" : "Account"}
        </a>
        <span className="app-fill" />
        {route.page === "layout" && layout && library && (
          confirming
            ? <>
              <button type="button" className="danger" onClick={() => { setConfirming(false); apply((lib) => remove(lib, layout.id)); }}>Delete {layout.name}</button>
              <button type="button" onClick={() => setConfirming(false)}>Keep</button>
            </>
            : <>
              <button type="button" onClick={copy}>Duplicate</button>
              <button type="button" disabled={library.layouts.length === 1} title={library.layouts.length === 1 ? "The last layout cannot be deleted" : undefined} onClick={() => setConfirming(true)}>Delete…</button>
            </>
        )}
      </nav>
      {error && <p className="app-note error" role="alert">{error}</p>}
      {snapshot?.unsupported && <p className="app-note warn" role="status">{snapshot.unsupported}</p>}
      {snapshot?.needsPermission && !snapshot.unsupported && (
        <p className="app-note warn" role="status">Vyuha cannot see windows being dragged yet. Choose “Grant Accessibility Access…” in its menu, and switch Vyuha on in the list that opens.</p>
      )}
      {shown.kind === "loading" && !error && <p className="app-note">Loading…</p>}
      {shown.kind === "unreadable" && <p className="app-note error" role="alert">{shown.why}</p>}
      {route.page === "account" && snapshot && <Account host={host} snapshot={snapshot} onError={setError} />}
      {route.page === "layout" && library && layout && stray === null && (
        <LayoutEditor library={library} layoutId={layout.id} monitorId={route.monitorId} unsaved={unsaved} apply={apply} onNew={onNew}
          onUndo={steps.back > 0 ? () => step("back") : null} onRedo={steps.forward > 0 ? () => step("forward") : null}
          nav={{ home: "", href: layoutHref, go }} monitorIds={snapshot?.screens.map((s) => s.id) ?? []} fill />
      )}
    </main>
  );
}
