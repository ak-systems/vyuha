import { expect, test } from "bun:test";
import path from "node:path";

const css = await Bun.file(path.join(import.meta.dir, "styles.css")).text();
const readme = await Bun.file(path.join(import.meta.dir, "../README.md")).text();

test("the stylesheet uses only its own variables, each with a default under .vy-root and a line in the README", () => {
  const used = [...new Set([...css.matchAll(/var\((--[\w-]+)/g)].map((m) => m[1]!))].sort();
  expect(used.filter((v) => !v.startsWith("--vy-"))).toEqual([]);
  const defaults = /:where\(\.vy-root\) \{([^}]*)\}/.exec(css)![1]!;
  const defined = [...defaults.matchAll(/(--vy-[\w-]+):/g)].map((m) => m[1]!).sort();
  expect(used.filter((v) => !defined.includes(v))).toEqual([]);
  expect(defined.filter((v) => !used.includes(v))).toEqual([]);
  expect(defined.filter((v) => !readme.includes(`\`${v}\``))).toEqual([]);
  expect(css).not.toContain("@import");
});
