# Vyuha

A macOS menu-bar app that snaps windows to a layout of zones you arrange.
*Vyuha* (व्यूह) is a formation: an arrangement of troops.

Drag a window by its title bar and the zones of the layout in use appear on
the screen under the cursor, each with a drop target in its centre. Drop the
window on a target and it resizes to fill that zone. Drop it anywhere else and
it moves as usual. Press **Esc** while dragging to dismiss the zones for that
drag.

## Layouts

The menu-bar icon lists the saved layouts; choose one to use it. **Edit
Layouts…** opens a window to arrange them:

- Set the number of columns and rows, then drag the lines between zones to
  resize them.
- **Mirror left and right** keeps matching columns the same width: drag one
  side and the other follows, so the sides stay equal around a wider or
  narrower middle. **Mirror top and bottom** does the same for rows.
- Drag from one zone to another to merge them into one, for a zone that spans
  several columns or rows. Double-click a merged zone to split it.
- Click a zone to constrain it: under the drawing, set its **Width** or
  **Height** to *Same as* another zone. The two then resize together, and a
  line that would break the constraint does not move. Zones that cannot
  match (one inside the other, or contradicting another constraint) are not
  offered.
- Each zone shows its share of the screen and its size in pixels on the main
  display.
- Add, duplicate, rename and delete layouts in the list on the left.

It starts with three: a 3 × 2 grid, *Wide Centre* (a half-width middle at full
height between two stacked quarters) and *Halves*. One layout is in use at a
time, on every display. They are saved in
`~/Library/Application Support/Vyuha/layouts.json`.

The menu also has **Enabled** and **Launch at Login** switches.

## Install

```sh
brew tap ak-systems/vyuha https://github.com/ak-systems/vyuha
brew trust --cask ak-systems/vyuha/vyuha   # Homebrew asks before using a non-official tap
brew install --cask vyuha
open -a Vyuha
```

Then grant Vyuha access under System Settings → Privacy & Security →
Accessibility. It needs this to see drags and to move other apps' windows.
`brew upgrade` updates it: the running app notices the new copy and restarts
into it, and the grant carries over.

The app is self-signed, not notarized by Apple; the cask clears the quarantine
flag so that Gatekeeper opens it. Releases are universal (Apple silicon and
Intel) and need macOS 13 or later.

## Develop

Needs the Swift toolchain (Xcode or the Command Line Tools). The scripts call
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

## Release

Raise `version` in `Casks/vyuha.rb` and merge that to `main`. The `release`
workflow sees a version with no GitHub release, builds, signs with the
identity in the `SIGNING_P12` and `SIGNING_P12_PASSWORD` secrets, and
publishes release `v<version>`, which is what the cask downloads. Every
release must be signed with the same identity, or macOS drops the
Accessibility grant on upgrade; `Scripts/make-signing-cert.sh` makes a new one
if it is ever lost.
