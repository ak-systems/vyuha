/** Bundles the editor window's page and the snap overlay's into dist/, which Tauri embeds in the binary. */
import { rm } from "node:fs/promises";

await rm("dist", { recursive: true, force: true });
const result = await Bun.build({
  entrypoints: ["index.html", "overlay.html"],
  outdir: "dist",
  minify: true,
  define: { "process.env.NODE_ENV": '"production"' },
});
for (const log of result.logs) console.error(log);
if (!result.success) process.exit(1);
console.log(`built ${result.outputs.length} files into dist/`);
