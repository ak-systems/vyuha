#!/bin/sh
# Builds build/Vyuha.app: a release binary in a minimal bundle, signed with
# the "Vyuha Local Signing" identity if a keychain has it, else ad-hoc.
set -eu
cd "$(dirname "$0")/.."

Scripts/compile.sh Vyuha
bin=build/bin/Vyuha

app=build/Vyuha.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Vyuha"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

version="${VERSION:-0.0.0}" # the release workflow passes the cask's
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>systems.ak.vyuha</string>
  <key>CFBundleName</key><string>Vyuha</string>
  <key>CFBundleExecutable</key><string>Vyuha</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

identity="Vyuha Local Signing"
security find-certificate -c "$identity" >/dev/null 2>&1 || identity=-
codesign --force --sign "$identity" "$app"
echo "built $app"
