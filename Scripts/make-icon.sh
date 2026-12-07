#!/bin/sh
# Regenerates Resources/AppIcon.icns from Scripts/make-icon.swift.
set -eu
cd "$(dirname "$0")/.."
set_dir=build/AppIcon.iconset
rm -rf "$set_dir"
mkdir -p "$set_dir" Resources
# Same SDK choice as compile.sh, for a toolchain whose default SDK is too new.
sdk="${SDKROOT:-$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk 2>/dev/null || xcrun --show-sdk-path)}"
swiftc -sdk "$sdk" -O Scripts/make-icon.swift -o build/make-icon
build/make-icon "$set_dir"
iconutil -c icns "$set_dir" -o Resources/AppIcon.icns
echo "wrote Resources/AppIcon.icns"
