#!/bin/zsh
# Builds "Lid Awake.app" from main.swift + helper.sh into ./build. Run: zsh build.sh  (then zsh install.sh)
set -euo pipefail
SRC=${0:A:h}
OUT="$SRC/build/Lid Awake.app"
rm -rf "$SRC/build"; mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources/source"

# Embed helper.sh into the binary as a raw string (so root never runs a separate, editable script file).
{ print -r -- 'let helperScript = #"""'; cat "$SRC/helper.sh"; print -r -- '"""#'; } > "$SRC/build/HelperScript.swift"

swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -o "$OUT/Contents/MacOS/LidAwake" "$SRC/main.swift" "$SRC/build/HelperScript.swift" -framework AppKit

cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.lidawake</string>
  <key>CFBundleName</key><string>Lid Awake</string>
  <key>CFBundleDisplayName</key><string>Lid Awake</string>
  <key>CFBundleExecutable</key><string>LidAwake</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

cp "$SRC/main.swift" "$SRC/helper.sh" "$SRC/build.sh" "$SRC/install.sh" "$SRC/README.md" "$OUT/Contents/Resources/source/"
cp -R "$SRC/tests" "$OUT/Contents/Resources/source/"
codesign --force --sign - "$OUT"
codesign --verify --strict "$OUT" && echo "built and signed: $OUT"
