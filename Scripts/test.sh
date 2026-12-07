#!/bin/sh
# Grid geometry checks; exits non-zero on failure.
set -eu
cd "$(dirname "$0")/.."
Scripts/compile.sh VyuhaCoreTests
build/bin/VyuhaCoreTests
