# Vyuha

A macOS menu-bar app that snaps windows to a 3×2 grid. *Vyuha* (व्यूह) is a
formation: an arrangement of troops.

Drag a window by its title bar and six drop targets appear on the screen under
the cursor, one in the centre of each cell. Drop the window on a target and it
resizes to fill that cell. Drop it anywhere else and it moves as usual. Press
**Esc** while dragging to dismiss the grid for that drag.

The menu-bar icon has **Enabled** and **Launch at Login** switches.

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
Scripts/test.sh             # grid geometry checks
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

## Tuning

The grid is `Grid(columns: 3, rows: 2, padFraction: 0.5)` in
`Sources/VyuhaCore/Grid.swift`. `padFraction` is how much of each cell is drop
target.
