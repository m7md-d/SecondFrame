#!/bin/zsh
# Builds SecondFrame.app (menu bar app) so macOS permissions (Screen Recording,
# Accessibility) stick to a stable bundle instead of your terminal.
#
#   ./scripts/bundle.sh                 # ad-hoc signed (permissions reset on every rebuild)
#   SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" ./scripts/bundle.sh
#   HID=1 SIGN_IDENTITY=... PROFILE=path/to.provisionprofile ./scripts/bundle.sh   # Level-B HID digitizer
set -euo pipefail
cd "${0:A:h}/.."

export CLANG_MODULE_CACHE_PATH=${CLANG_MODULE_CACHE_PATH:-/tmp/sf-mcache}
swift build -c release --disable-sandbox

APP=build/SecondFrame.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SecondFrame "$APP/Contents/MacOS/SecondFrame"

ICONSET=/tmp/SecondFrame.iconset
rm -rf "$ICONSET"
swift ../scripts/generate_icons.swift --macos "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# Bundle the Android companion APK so the Mac app can install it directly onto a USB tablet.
APK_SRC=../android/app/build/outputs/apk/debug/app-debug.apk
if [[ -f "$APK_SRC" ]]; then
  cp "$APK_SRC" "$APP/Contents/Resources/SecondFrame.apk"
  echo "Bundled SecondFrame.apk"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.secondframe.mac</string>
  <key>CFBundleName</key><string>SecondFrame</string>
  <key>CFBundleExecutable</key><string>SecondFrame</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSLocalNetworkUsageDescription</key><string>SecondFrame streams your extended display to your tablet over the local network.</string>
  <key>NSBonjourServices</key><array><string>_secondframe._tcp</string><string>_secondframe-tab._tcp</string></array>
</dict>
</plist>
PLIST

IDENTITY=${SIGN_IDENTITY:--}
if [[ "${HID:-0}" == "1" ]]; then
  [[ -n "${PROFILE:-}" ]] && cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  codesign --force --options runtime --entitlements SecondFrame-HID.entitlements -s "$IDENTITY" "$APP"
else
  codesign --force --options runtime --entitlements SecondFrame.entitlements -s "$IDENTITY" "$APP"
fi
echo "Built $APP"
echo "Run:  $APP/Contents/MacOS/SecondFrame [options]   (or: open $APP --args [options])"
