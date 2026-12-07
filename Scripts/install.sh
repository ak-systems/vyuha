#!/bin/sh
# Builds Vyuha, replaces /Applications/Vyuha.app with it and launches it.
set -eu
cd "$(dirname "$0")/.."

Scripts/build-app.sh
dest=/Applications/Vyuha.app
pkill -x Vyuha || true
rm -rf "$dest"
ditto build/Vyuha.app "$dest"
open "$dest"
echo "installed $dest"
