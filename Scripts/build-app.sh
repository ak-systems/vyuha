#!/bin/sh
# Builds build/Vyuha.app: a release binary in a minimal bundle, ad-hoc signed.
set -eu
cd "$(dirname "$0")/.."

Scripts/compile.sh Vyuha
bin=build/bin/Vyuha

app=build/Vyuha.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/Vyuha"

cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>systems.ak.vyuha</string>
  <key>CFBundleName</key><string>Vyuha</string>
  <key>CFBundleExecutable</key><string>Vyuha</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$app"
echo "built $app"
