/** The editor window's pages, named in the address's fragment so they need no server. */
export type Route = { page: "account" } | { page: "layout"; layoutId: string | null; monitorId: string | null };

export const ACCOUNT = "#/account";
export const layoutHref = (layoutId: string, monitorId?: string | null): string =>
  `#/layouts/${encodeURIComponent(layoutId)}${monitorId ? `?monitor=${encodeURIComponent(monitorId)}` : ""}`;

export function readRoute(hash: string): Route {
  const [path = "", query = ""] = hash.replace(/^#/, "").split("?");
  if (path === "/account") return { page: "account" };
  const id = /^\/layouts\/([^/]+)$/.exec(path)?.[1];
  return { page: "layout", layoutId: id ? decodeURIComponent(id) : null, monitorId: new URLSearchParams(query).get("monitor") };
}
