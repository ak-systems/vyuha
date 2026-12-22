# Vyuha

A menu-bar app for macOS, Windows and Linux that snaps windows to a layout of
zones you arrange.
*Vyuha* (व्यूह) is a formation: an arrangement of troops.

Drag a window by its title bar and the zones of the layout in use appear on
the screen under the cursor, each with a drop target in its centre. Drop the
window on a target and it resizes to fill that zone. Drop it anywhere else and
it moves as usual. Press **Esc** while dragging to dismiss the zones for that
drag.

## Layouts

The menu-bar icon has an entry for each connected display, naming the layout
it uses; choose another there, or **Unassigned**. Every display has its own
layout, and one with none is shown as *Unassigned*: windows do not snap on it.
**Edit Layouts…** opens a window to arrange them:

- Pick the display to arrange along the top. The drawing takes its shape,
  sizes are its pixels, and **Use on** *display* puts the selected layout to
  work there. Every monitor Vyuha has seen is remembered, with when and on
  which Mac it was last connected, and can be arranged while unplugged.
- The **Used on** menu beside a layout's name ticks the displays that use it:
  one layout can serve several. The list marks the layout this display uses,
  and a layout no display uses as *Unassigned*.
- **Suggested for this display** lists layouts that suit its shape (more
  columns on an ultrawide, rows on a portrait screen); **+** adds one to your
  layouts.
- Set the number of columns and rows, then drag the lines between zones to
  resize them.
- Drag from one zone to another to merge them into one, for a zone that spans
  several columns or rows.
- Right-click a zone to split it in two, **Left and Right** or **Top and
  Bottom**. Pointing at either shows the result in place before you choose.
  Only that zone changes: its neighbours keep their size. A merged zone can
  also be split back **Into Cells**. With several zones selected the same
  menu has **Same Width** and **Same Height**, previewed the same way.
- Remove a zone with the Delete key once it is selected, or with **Remove
  Zone** in the right-click menu, which shows the result first. The rest
  still fill the screen: a zone from edge to edge gives its room to all the
  others, and any other is taken over by the zones along one of its sides.
  Several can go at once; the last one stays.
- Click a zone to select it; Command-click (or Shift-click) to select more.
  With two or more selected, **Same Width** or **Same Height**, under the
  drawing or in the right-click menu, holds them equal: they then resize
  together, and a line that would break the constraint does not move. For
  equal sides around a wider middle, select the two sides. Zones held to the
  same width carry an arrow along the bottom with the group's letter, and
  those held to the same height one up the side: same letter, same size. **Remove
  Constraints** lets the selected zones go. A choice that cannot be met (one
  zone inside another, or contradicting another constraint) is greyed out.
- **Aspect Ratio** holds the selected zones to a width-to-height ratio
  (16:9, 4:3, 1:1 and others, or type your own as `5:4` or `1.85`). The ratio
  is in pixels, so the same layout gives the zone a different share of each
  display: it is worked out for the display a window is dropped on. Dragging
  a line of such a zone moves the lines that keep its ratio.
- A choice that conflicts with constraints already set is greyed out and
  says which ones are in the way. If a layout's constraints cannot all hold
  on a particular display (a 16:9 zone at full height on a 16:10 screen), the
  window says so for that display, marks the zones, and the layout is used
  there as it was last arranged.
- Each zone shows its share of the screen and its size in pixels on the
  display being arranged.
- Add, duplicate, rename and delete layouts in the list on the left.

It starts with three: a 3 × 2 grid, *Wide Centre* (a half-width middle at full
height between two stacked quarters) and *Halves*. On a new install each connected display is
given one that suits it; a display connected later starts unassigned. Layouts
are proportions, so one layout can serve several displays. They are saved, with each display's
choice, in `~/Library/Application Support/Vyuha/layouts.json`.

The menu also has **Enabled** and **Launch at Login** switches, and shows the
version. The app looks for a later release on GitHub when it starts and once a
day; **Check for Updates…** looks now. When there is one, **Update to** *x*
installs it and the app restarts into it.

## Account

Layouts can follow you between Macs. Choose **Account…** in the menu, enter
the address of a sync server, and sign in; the browser opens your
organisation's sign-in page and hands the result back to Vyuha on a local
port. Nothing is built in: no server is contacted until you enter one.

Once signed in, Vyuha keeps this Mac's layouts and the account's copy the
same: at launch, after an edit, every five minutes, and on **Sync Now**. Changes made on
different Macs are merged layout by layout; when both changed the same
thing, this Mac's version is kept. A display uses the layout chosen for it
on any Mac, and a display of the same model and resolution counts as the
same monitor until you give it a layout of its own. The history of monitors
from every Mac is kept together. Signing out, or losing the server, leaves the
layouts on this Mac as they are.

The tokens are kept in the Keychain. A sync server is any HTTPS service that
answers:

- `GET /.well-known/vyuha-sync` with `{"issuer", "client_id", "scope",
  "redirect_uris"}`, naming an OpenID Connect issuer and a public client
  that allows the authorization code flow with PKCE (S256) and the redirects
  `http://127.0.0.1:47821/callback` and `http://127.0.0.1:47822/callback`;
- `GET` and `PUT /v1/profile` with the access token as a Bearer token. The
  body is `{"document": …}`; replies carry `{"version", "updatedAt",
  "document"}`. A `PUT` sends `If-Match: "<version>"`, or `If-None-Match: *`
  for the first copy, and gets `412` with the current copy when it has moved.
  Each request also names the computer, so a server can show which ones
  have the latest copy: `X-Vyuha-Device` (an id made once per installation),
  `X-Vyuha-Device-Name` (percent-encoded) and `X-Vyuha-App` (the version).
  A server may ignore them.

## Install

```sh
brew tap ak-systems/vyuha https://github.com/ak-systems/vyuha
brew trust --cask ak-systems/vyuha/vyuha   # Homebrew asks before using a non-official tap
brew install --cask vyuha
open -a Vyuha
```

Then grant Vyuha access under System Settings → Privacy & Security →
Accessibility. It needs this to see drags and to move other apps' windows.
The app updates itself (**Update to** in the menu), so `brew upgrade` leaves it
alone, and the grant carries over.

The app is self-signed, not notarized by Apple; the cask clears the quarantine
flag so that Gatekeeper opens it. Releases are universal (Apple silicon and
Intel) and need macOS 13 or later.

Coming from the Swift app (0.10 and earlier): its **Update to** installs this
one through Homebrew and restarts into it. The layouts, the sign-in, the
Accessibility grant and Launch at Login carry over.

On Windows and Linux, install from the [latest release](https://github.com/ak-systems/vyuha/releases/latest):
the `-setup.exe`, the `.deb` or the `.AppImage`. They update themselves the
same way.

## Develop

The app for macOS, Windows and Linux:

| Where | What |
| --- | --- |
| `crates/vyuha-core` | The layout engine, the library and the merge of two copies, in Rust: a port of `Sources/VyuhaCore`. |
| `crates/vyuha-platform` | Screens, windows and the mouse on each system (Accessibility on macOS, Win32, X11), behind one trait, and the tracker that turns a drag into a snap. |
| `app/src-tauri` | The app ([Tauri 2](https://tauri.app)): the tray menu, the zones shown during a drag, the account and sync, launch at login, updates. |
| `app/src` | The app's pages (React): the editor window and the zones overlay. |
| `ui` | `vyuha-ui`: the layout editor and its TypeScript engine, the package at the repository's root, shared with web pages that edit the same layouts. See [`ui/README.md`](ui/README.md). |
| `fixtures/layout-parity.json` | Gestures and their results recorded from the Swift engine. The Rust and TypeScript engines both replay it, which is what keeps the three in step. |

It reads and writes the same files as the Swift app (`layouts.json`,
`sync.json`, the sign-in in the system's keychain), under the same bundle
identifier, so on a Mac one can replace the other.

Needs [Bun](https://bun.sh) and Rust (`rust-toolchain.toml` names the
version); on Linux also the packages the `app` job in
`.github/workflows/ci.yml` installs.

```sh
bun install
bun test                              # the editor, the app's pages, the type checker
cargo test --workspace                # the engine against the fixture, sync, sign-in, the drag tracker
(cd app && bun run tauri dev)         # runs the app
(cd app && bun run tauri build)       # bundles it; needs the updater's key, below
```

What has been checked, and what has not:

- The Rust and TypeScript engines give the Swift engine's results on the
  recorded fixture. The macOS backend reads the same displays the Swift app
  recorded.
- The app builds and bundles on macOS, Windows and Linux in CI, and is in
  use on macOS. On Windows and Linux it has not yet been used: snapping a real
  window, the overlay, the tray and sign-in are untested there. The built-in
  updater has not yet updated a real install on any system.
- Windows: windows of programs run as administrator cannot be moved unless
  Vyuha is too. Linux: X11 only; under Wayland a program cannot see or move
  other programs' windows, and the app says so instead of snapping.

## Release

Raise the version in `Cargo.toml` in a pull request: merging it releases that
version. On every merge to `main`, `release-app` looks for a version with no
release yet, builds all three systems, signs the update files, and publishes
release `v<version>` with a `latest.json`. If a build fails nothing is
published: re-run the failed jobs. Installed copies look at the latest
release's `latest.json` when they start and once a day, and install the
update themselves. The workflow then opens a pull request that raises
`version` in `Casks/vyuha.rb`. Press **Approve workflows to run** on it, and
merge it once the checks pass, so a new Homebrew install starts from the
release.

A merge that raises the version in `package.json` also tags the editor
package `ui-v<version>`, for the web pages that install it.

To try a build first, run `release-app` from the Actions tab on the pull
request's branch. Started by hand it always makes a pre-release, which is never
offered to installed copies. It uses up its version, so raise the version
again before merging; the workflow fails on `main` if you forget.

Update files are signed with the updater's key: its public half is
`plugins.updater.pubkey` in `app/src-tauri/tauri.conf.json`, and the private
key and its password are the repository's `TAURI_SIGNING_PRIVATE_KEY` and
`TAURI_SIGNING_PRIVATE_KEY_PASSWORD` secrets. Installed copies accept only
updates signed with it, so if the key is lost they can no longer be updated
(`bun run tauri signer generate` makes a new pair, for new installs only).
Every macOS release is signed with the same
identity, the one in the `SIGNING_P12` and `SIGNING_P12_PASSWORD` secrets
(the Swift app's too), or macOS drops the Accessibility grant on update;
`Scripts/make-signing-cert.sh` makes a new one if it is ever lost. Windows
builds are not code-signed: SmartScreen warns on first run.

## The Swift app

The app was first written in Swift for macOS (`Sources/`) and released that
way up to 0.10.0. It is kept here but no longer released. Building it needs
the Swift toolchain (Xcode or the Command Line Tools). The scripts call
`swiftc` directly; `Package.swift` is there for editors and `swift build`.

```sh
Scripts/test.sh             # layout model checks
Scripts/build-app.sh        # writes build/Vyuha.app
Scripts/install.sh          # builds, replaces /Applications/Vyuha.app, launches
Scripts/make-icon.sh        # redraws Resources/AppIcon.icns (committed)
```

A local build is ad-hoc signed, which macOS treats as a different app from the
released one: it needs its own Accessibility grant, and takes over the
released one's place in `/Applications`.
