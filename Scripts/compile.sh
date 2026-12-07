#!/bin/sh
# Compiles with swiftc directly, so it works where SwiftPM does not (a
# Command Line Tools install whose swift-package fails to load).
# Usage: compile.sh <Vyuha|VyuhaCoreTests> — writes build/bin/<name>.
set -eu
cd "$(dirname "$0")/.."
obj=build/obj
mkdir -p "$obj" build/bin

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

swiftc -O -parse-as-library -module-name VyuhaCore \
  -emit-module -emit-module-path "$obj/VyuhaCore.swiftmodule" \
  -emit-library -static -o "$obj/libVyuhaCore.a" Sources/VyuhaCore/*.swift

case "$1" in
  Vyuha) src=Sources/Vyuha ;;
  VyuhaCoreTests) src=Tests/VyuhaCoreTests ;;
  *) echo "unknown target $1" >&2; exit 2 ;;
esac
swiftc -O -module-name "$1" -I "$obj" -L "$obj" -lVyuhaCore "$src"/*.swift -o "build/bin/$1"
