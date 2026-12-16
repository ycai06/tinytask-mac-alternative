#!/bin/bash
# Builds MacroTap.app into ./build. Usage: ./build.sh [--install]  (--install copies it to /Applications)
set -euo pipefail
cd "$(dirname "$0")"

APP=build/MacroTap.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Compiling"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" \
    Sources/*.swift -o "build/MacroTap-$arch"
done
lipo -create build/MacroTap-arm64 build/MacroTap-x86_64 -output "$APP/Contents/MacOS/MacroTap"
rm build/MacroTap-arm64 build/MacroTap-x86_64

echo "→ Icon"
swift make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset

cp Info.plist "$APP/Contents/Info.plist"

echo "→ Signing (ad-hoc, stable requirement)"
# By default an ad-hoc signature's designated requirement is the exact cdhash, so every
# rebuild looks like a *different* app to macOS privacy (TCC) and the Accessibility /
# Input Monitoring grant is lost. Pin the requirement to the bundle identifier instead,
# so a grant survives rebuilds.
codesign --force --sign - --identifier com.local.macrotap \
  -r='designated => identifier "com.local.macrotap"' "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/MacroTap.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/MacroTap.app"
fi
echo "Done: $APP"
