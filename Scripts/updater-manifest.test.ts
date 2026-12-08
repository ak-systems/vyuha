import { expect, test } from "bun:test";
import { manifest, platformsOf } from "./updater-manifest";

const SIGNED = { "Vyuha_1.2.3_universal.app.tar.gz": "mac\n", "Vyuha_1.2.3_x64-setup.exe": "win\n", "Vyuha_1.2.3_amd64.AppImage": "linux\n" };

test("each signed file is the update for its system, the universal Mac build for both kinds of Mac", () => {
  const m = manifest("1.2.3", "https://example.com/download/v1.2.3/", SIGNED, new Date("2026-01-02T03:04:05Z"));
  expect(m.version).toBe("1.2.3");
  expect(m.pub_date).toBe("2026-01-02T03:04:05.000Z");
  expect(m.platforms["darwin-aarch64"]).toEqual({ signature: "mac", url: "https://example.com/download/v1.2.3/Vyuha_1.2.3_universal.app.tar.gz" });
  expect(m.platforms["darwin-x86_64"]).toEqual(m.platforms["darwin-aarch64"]!);
  expect(m.platforms["windows-x86_64"]!.url).toEndWith("/Vyuha_1.2.3_x64-setup.exe");
  expect(m.platforms["linux-x86_64"]!.signature).toBe("linux");
});

test("a release missing a system's update, or carrying two, is refused", () => {
  const { "Vyuha_1.2.3_x64-setup.exe": _, ...rest } = SIGNED;
  expect(() => manifest("1.2.3", "https://example.com", rest, new Date())).toThrow("windows-x86_64");
  expect(() => manifest("1.2.3", "https://example.com", { ...SIGNED, "Other.AppImage": "x" }, new Date())).toThrow("two updates");
});

test("installers that are not updates are left out", () => {
  expect(platformsOf("Vyuha_1.2.3_universal.dmg")).toEqual([]);
  expect(platformsOf("Vyuha_1.2.3_amd64.deb")).toEqual([]);
});
