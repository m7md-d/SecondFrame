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
  if [[ -z "${PROFILE:-}" ]]; then
    for candidate in *.provisionprofile; do
      [[ -f "$candidate" ]] && PROFILE="$candidate" && break
    done
  fi
  if [[ -z "${PROFILE:-}" || ! -f "$PROFILE" ]]; then
    echo "ERROR: HID=1 requires PROFILE=/path/to/SecondFrame.provisionprofile" >&2
    exit 1
  fi
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"

  # Merge application-identifier & team-identifier from the provisioning profile so AMFI validates the HID entitlement.
  PROF_PLIST=$(mktemp /tmp/sf-prof.XXXXXX.plist)
  ENT_PLIST=$(mktemp /tmp/sf-ent.XXXXXX.plist)
  trap 'rm -f "$PROF_PLIST" "$ENT_PLIST"' EXIT
  security cms -D -i "$PROFILE" > "$PROF_PLIST" 2>/dev/null
  cp SecondFrame-HID.entitlements "$ENT_PLIST"
  APP_ID=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$PROF_PLIST" 2>/dev/null || true)
  TEAM_ID=$(/usr/libexec/PlistBuddy -c "Print :TeamIdentifier:0" "$PROF_PLIST" 2>/dev/null || true)
  [[ -n "$APP_ID" ]] && /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $APP_ID" "$ENT_PLIST" 2>/dev/null || true
  [[ -n "$TEAM_ID" ]] && /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM_ID" "$ENT_PLIST" 2>/dev/null || true

  codesign --force --options runtime --entitlements "$ENT_PLIST" -s "$IDENTITY" "$APP"
  echo "Signed with Virtual HID entitlement (profile: $(basename "$PROFILE"))"
else
  codesign --force --options runtime --entitlements SecondFrame.entitlements -s "$IDENTITY" "$APP"
fi
echo "Built $APP"
echo "Run:  $APP/Contents/MacOS/SecondFrame [options]   (or: open $APP --args [options])"
