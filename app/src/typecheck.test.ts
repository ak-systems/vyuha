import { expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import path from "node:path";

/** The type checker as a test, as in ui/src/typecheck.test.ts. TYPECHECK=0 skips it. */
const TSC_TIMEOUT_MS = 300_000;

test.skipIf(process.env.TYPECHECK === "0")("the app's page type-checks with no errors", () => {
  const r = spawnSync("bunx", ["tsc", "--noEmit", "-p", "tsconfig.json"], { cwd: path.resolve(import.meta.dir, ".."), encoding: "utf8", timeout: TSC_TIMEOUT_MS });
  expect(r.signal, `tsc did not finish within ${TSC_TIMEOUT_MS / 1000} s`).toBeNull();
  const errors = (r.stdout + r.stderr).split("\n").filter((l) => /error TS\d+/.test(l));
  expect(errors, `\n${errors.join("\n")}\n`).toEqual([]);
  expect(r.status).toBe(0);
}, TSC_TIMEOUT_MS + 30_000);
