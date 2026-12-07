# Vyuha

A macOS menu-bar app that snaps windows to a 3×2 grid. *Vyuha* (व्यूह) is a
formation: an arrangement of troops.

Drag a window by its title bar and six drop targets appear on the screen under
the cursor, one in the centre of each cell. Drop the window on a target and it
resizes to fill that cell. Drop it anywhere else and it moves as usual. Press
**Esc** while dragging to dismiss the grid for that drag.

## Build

Needs the Swift toolchain (Xcode or the Command Line Tools), macOS 13 or later.
The scripts call `swiftc` directly; `Package.swift` is there for editors and
`swift build`.

```sh
Scripts/build-app.sh        # writes build/Vyuha.app
open build/Vyuha.app
Scripts/test.sh             # grid geometry checks
```

On first launch, grant Vyuha access under System Settings → Privacy & Security
→ Accessibility. It needs this to see drags and to move other apps' windows.
The build is ad-hoc signed, so macOS may ask again after a rebuild: remove the
old Vyuha entry from the list and add the new one.

## Tuning

The grid is `Grid(columns: 3, rows: 2, padFraction: 0.5)` in
`Sources/VyuhaCore/Grid.swift`. `padFraction` is how much of each cell is drop
target.
