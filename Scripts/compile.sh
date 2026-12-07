#!/bin/sh
# Compiles with swiftc directly, so it works where SwiftPM does not (a
# Command Line Tools install whose swift-package fails to load).
# Usage: compile.sh <Vyuha|VyuhaCoreTests> — writes build/bin/<name>.
# ARCHS="arm64 x86_64" builds a universal binary; the default is this Mac's.
set -eu
cd "$(dirname "$0")/.."

case "$1" in
  Vyuha) src=Sources/Vyuha ;;
  VyuhaCoreTests) src=Tests/VyuhaCoreTests ;;
  *) echo "unknown target $1" >&2; exit 2 ;;
esac

# The Command Line Tools can default to an SDK newer than their compiler
# ("this SDK is not supported by the compiler"). Unless SDKROOT is set, take
# the default if it compiles, else the newest installed SDK that does.
if [ -z "${SDKROOT:-}" ]; then
  for sdk in "$(xcrun --show-sdk-path)" $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.[0-9]*.sdk 2>/dev/null | sort -t X -k 2 -rn); do
    if echo 'print(1)' | swiftc -sdk "$sdk" -typecheck - 2>/dev/null; then
      export SDKROOT="$sdk"
      break
    fi
  done
  [ -n "${SDKROOT:-}" ] || { echo "no installed macOS SDK works with this swiftc" >&2; exit 1; }
fi

thin=""
for arch in ${ARCHS:-$(uname -m)}; do
  obj="build/obj/$arch"
  target="$arch-apple-macos13.0" # LSMinimumSystemVersion in build-app.sh
  mkdir -p "$obj"
  swiftc -O -target "$target" -parse-as-library -module-name VyuhaCore \
    -emit-module -emit-module-path "$obj/VyuhaCore.swiftmodule" \
    -emit-library -static -o "$obj/libVyuhaCore.a" Sources/VyuhaCore/*.swift
  swiftc -O -target "$target" -module-name "$1" -I "$obj" -L "$obj" -lVyuhaCore "$src"/*.swift -o "$obj/$1"
  thin="$thin $obj/$1"
done
mkdir -p build/bin
lipo -create $thin -output "build/bin/$1"
