#!/bin/zsh
# One-shot USB setup: forwards the port over the cable, installs (optional) and launches the tablet app.
#   ./scripts/usb.sh            # reverse port + launch app
#   ./scripts/usb.sh --install  # also (re)install the debug APK
set -euo pipefail
cd "${0:A:h}/.."
ADB=${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}
TARGET=(${ADB_SERIAL:+-s "$ADB_SERIAL"})
if (( ${#TARGET} == 0 )); then
  TARGET=(-d)
fi

"$ADB" "${TARGET[@]}" wait-for-device
if [[ "${1:-}" == "--install" ]]; then
  "$ADB" "${TARGET[@]}" install -r android/app/build/outputs/apk/debug/app-debug.apk
fi
"$ADB" "${TARGET[@]}" reverse tcp:38400 tcp:38400
echo "USB tunnel ready: tablet 127.0.0.1:38400 -> Mac :38400"
"$ADB" "${TARGET[@]}" shell am start -n com.secondframe.client/.StreamActivity --es mode usb --ez stats false >/dev/null
echo "Tablet app launched in USB mode."
