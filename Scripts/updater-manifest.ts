#!/usr/bin/env bun
/**
 * Writes latest.json, which a running Vyuha reads to learn of an update: for each system, where the update is and
 * its signature. Run in a folder holding a release's files; every `<file>.sig` beside its file is an update.
 *
 *   bun Scripts/updater-manifest.ts <folder> <version> <download base URL>
 */
import { readdir } from "node:fs/promises";
import path from "node:path";

export interface Manifest {
  version: string;
  pub_date: string;
  platforms: Record<string, { signature: string; url: string }>;
}

/** The systems a signed file updates, by its name; none for a file that is no update. */
export function platformsOf(file: string): string[] {
  if (file.endsWith(".app.tar.gz")) return ["darwin-aarch64", "darwin-x86_64"]; // one universal build
  if (file.endsWith("-setup.exe")) return ["windows-x86_64"];
  if (file.endsWith(".AppImage")) return ["linux-x86_64"];
  return [];
}

export function manifest(version: string, base: string, signatures: Record<string, string>, now: Date): Manifest {
  const platforms: Manifest["platforms"] = {};
  for (const [file, signature] of Object.entries(signatures).sort(([a], [b]) => a.localeCompare(b))) {
    for (const platform of platformsOf(file)) {
      if (platforms[platform]) throw new Error(`two updates for ${platform}: ${file} and another`);
      platforms[platform] = { signature: signature.trim(), url: `${base.replace(/\/$/, "")}/${encodeURIComponent(file)}` };
    }
  }
  for (const needed of ["darwin-aarch64", "darwin-x86_64", "windows-x86_64", "linux-x86_64"]) {
    if (!platforms[needed]) throw new Error(`no signed update for ${needed}`);
  }
  return { version, pub_date: now.toISOString(), platforms };
}

if (import.meta.main) {
  const [folder, version, base] = process.argv.slice(2);
  if (!folder || !version || !base) {
    console.error("usage: updater-manifest.ts <folder> <version> <download base URL>");
    process.exit(2);
  }
  const signatures: Record<string, string> = {};
  for (const name of await readdir(folder)) {
    if (name.endsWith(".sig")) signatures[name.slice(0, -4)] = await Bun.file(path.join(folder, name)).text();
  }
  await Bun.write(path.join(folder, "latest.json"), `${JSON.stringify(manifest(version, base, signatures, new Date()), null, 2)}\n`);
  console.log(`latest.json for ${version}: ${Object.keys(signatures).join(", ")}`);
}
