/** What the page asks of the app, and hears from it. The real one talks to the Rust side; tests pass a fake. */
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

export interface Snapshot {
  /** The library as the app keeps it in layouts.json. */
  library: unknown;
  version: string;
  screens: { id: string; name: string }[];
  account: { server: string | null; signedIn: boolean; signingIn: boolean; name: string | null };
  sync: { state: "off" | "syncing" | "synced" | "failed" | "unreadable"; at?: number; detail?: string };
  /** macOS: Accessibility access is yet to be granted, so no drag is seen. */
  needsPermission: boolean;
  /** Why windows cannot be snapped on this system at all (a Wayland session), else null. */
  unsupported: string | null;
}

export interface Host {
  snapshot(): Promise<Snapshot>;
  setLibrary(library: unknown): Promise<void>;
  setServer(address: string): Promise<void>;
  signIn(): Promise<void>;
  signOut(): Promise<void>;
  /** `replace`: put this computer's layouts in place of whatever the account holds, readable or not. */
  syncNow(replace: boolean): Promise<void>;
  /** Each returns what stops the listening. */
  onLibrary(heard: (library: unknown) => void): () => void;
  onAccount(heard: () => void): () => void;
  onNavigate(heard: (page: string) => void): () => void;
}

function on<T>(event: string, heard: (payload: T) => void): () => void {
  let stopped = false;
  let stop: (() => void) | null = null;
  void listen<T>(event, (e) => heard(e.payload)).then((unlisten) => { if (stopped) unlisten(); else stop = unlisten; });
  return () => { stopped = true; stop?.(); };
}

export const tauriHost: Host = {
  snapshot: () => invoke<Snapshot>("snapshot"),
  setLibrary: (library) => invoke("set_library", { library }),
  setServer: (address) => invoke("set_server", { address }),
  signIn: () => invoke("sign_in"),
  signOut: () => invoke("sign_out"),
  syncNow: (replace) => invoke("sync_now", { replace }),
  onLibrary: (heard) => on("library", heard),
  onAccount: (heard) => on<null>("account", () => heard()),
  onNavigate: (heard) => on("navigate", heard),
};
