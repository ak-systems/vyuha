import { useEffect, useState } from "react";
import type { Host, Snapshot } from "./host";

const when = (at: number) => new Date(at * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });

function status(sync: Snapshot["sync"]): string {
  switch (sync.state) {
    case "off": return "Not synced yet";
    case "syncing": return "Syncing…";
    case "synced": return `Synced ${sync.at === undefined ? "" : when(sync.at)}`.trim();
    case "failed": return `Could not sync: ${sync.detail ?? "unknown reason"}`;
    case "unreadable": return sync.detail ?? "The account's layouts cannot be read by this version.";
  }
}

/** The sync server, signing in and out, and how the last sync went. */
export function Account(props: { host: Host; snapshot: Snapshot; onError: (message: string | null) => void }) {
  const { host, snapshot, onError } = props;
  const { account, sync } = snapshot;
  const [server, setServer] = useState(account.server ?? "");
  useEffect(() => { setServer(account.server ?? ""); }, [account.server]);
  const run = (work: Promise<void>) => { onError(null); work.catch((e: unknown) => onError(String(e))); };
  const save = () => run(host.setServer(server.trim()));
  return (
    <section className="app-account" aria-labelledby="account-title">
      <h1 id="account-title">Account</h1>
      <p className="app-muted">Keep your layouts, and the layout each display uses, with your account, and the same on every computer you sign in on.</p>
      <form onSubmit={(e) => { e.preventDefault(); save(); }}>
        <label htmlFor="server">Sync server</label>
        <div className="app-row">
          <input id="server" type="url" inputMode="url" placeholder="https://sync.example.com" autoComplete="off" spellCheck={false}
            value={server} onChange={(e) => setServer(e.currentTarget.value)} />
          <button type="submit" disabled={server.trim() === (account.server ?? "")}>Save</button>
        </div>
      </form>
      <div className="app-row">
        {account.signedIn
          ? <>
            <span>Signed in{account.name ? ` as ${account.name}` : ""}</span>
            <button type="button" onClick={() => run(host.signOut())}>Sign Out</button>
          </>
          : account.signingIn
            ? <span className="app-muted">Finish signing in in your browser…</span>
            : <>
              <span className="app-muted">Not signed in</span>
              <button type="button" disabled={!account.server} onClick={() => run(host.signIn())}>Sign In…</button>
            </>}
      </div>
      {account.signedIn && (
        <div className="app-row">
          <span className={sync.state === "failed" || sync.state === "unreadable" ? "app-bad" : "app-muted"} role="status">{status(sync)}</span>
          {sync.state === "unreadable" && <button type="button" onClick={() => run(host.syncNow(true))}>Replace With This Computer’s</button>}
          <button type="button" disabled={sync.state === "syncing"} onClick={() => run(host.syncNow(false))}>Sync Now</button>
        </div>
      )}
      <p className="app-muted">Vyuha {snapshot.version}</p>
    </section>
  );
}
