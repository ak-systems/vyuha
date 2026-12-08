import { expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import path from "node:path";

/**
 * The type checker as a test, so a plain `bun test` gates on it. A type-error backlog is noise nobody reads, and a
 * real bug can sit in it for months; zero is the only threshold that stays meaningful. TYPECHECK=0 skips it for a
 * tight local loop on one file.
 */
const root = path.resolve(import.meta.dir, "../..");

// tsc gets its own budget, well above a normal run: on a loaded machine it can take a minute. The spawn times out
// below the test's cap, so a slow run fails saying so.
const TSC_TIMEOUT_MS = 300_000;

test.skipIf(process.env.TYPECHECK === "0")("the package type-checks with no errors", () => {
  const r = spawnSync("bunx", ["tsc", "--noEmit", "-p", "tsconfig.json"], { cwd: root, encoding: "utf8", timeout: TSC_TIMEOUT_MS });
  expect(r.signal, `tsc did not finish within ${TSC_TIMEOUT_MS / 1000} s`).toBeNull();
  const errors = (r.stdout + r.stderr).split("\n").filter((l) => /error TS\d+/.test(l));
  expect(errors, `\n${errors.join("\n")}\n`).toEqual([]);
  expect(r.status).toBe(0);
}, TSC_TIMEOUT_MS + 30_000);
