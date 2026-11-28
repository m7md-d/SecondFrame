<p align="center">
  <img src="docs/brand/secondframe-icon.png" width="92" alt="">
</p>

<h1 align="center">SecondFrame</h1>

<p align="center">Use an Android tablet as a real extended display for macOS. Everything runs directly between the two devices.</p>

<p align="center">
  <img alt="Version 0.2.0" src="https://img.shields.io/badge/version-0.2.0-1D4ED8">
  <img alt="Swift 5" src="https://img.shields.io/badge/Swift-macOS%2015%2B-F05138?logo=swift&logoColor=white">
  <img alt="Kotlin" src="https://img.shields.io/badge/Kotlin-Android%2012%2B-7F52FF?logo=kotlin&logoColor=white">
  <img alt="HEVC and H.264" src="https://img.shields.io/badge/video-HEVC%20%C2%B7%20H.264-111111">
  <img alt="AES-256-GCM" src="https://img.shields.io/badge/Wi--Fi-AES--256--GCM-2A9D8F">
  <img alt="GPL-3.0" src="https://img.shields.io/badge/licence-GPL--3.0-4F86F7">
</p>

## What it is

SecondFrame turns an Android tablet into an independent extended monitor for
macOS — not screen mirroring. macOS treats the tablet as a real external
display that can be arranged in System Settings and hold its own windows,
while multi-touch and stylus input are forwarded back to the Mac.

All video, input and pairing stay on the local link between the Mac and the
tablet. There is no cloud service, account, or telemetry.

## Status

Pre-release, version 0.2.0.

| Area | State |
|---|---|
| Virtual HiDPI display, hardware HEVC/H.264 capture and decode | Working, up to the tablet's full refresh rate (e.g. 120 Hz). |
| USB (`adb reverse`), encrypted Wi-Fi (LAN) and Direct Hotspot | Working, with automatic Bonjour discovery and QR pairing. |
| Touch gestures, stylus (pressure, tilt, hover, eraser), cursor return | Working via `CGEvent`. |
| Native macOS touch via `CoreHID.HIDVirtualDevice` | Experimental. Requires an Apple-approved `com.apple.developer.hid.virtual.device` provisioning profile; macOS currently restricts external touchscreen routing in `WindowServer`. |

## Features

- **Real extended display** — creates a HiDPI virtual monitor matched to the
  tablet's panel aspect ratio and refresh rate, with selectable logical
  resolutions (`Native / 2`, `1440 × 900`, `1600 × 1000`, `1920 × 1200`).
- **Low-latency hardware pipeline** — captures only changed frames with
  ScreenCaptureKit, encodes in hardware with VideoToolbox (HEVC or H.264, no
  B-frames, low-latency rate control), and decodes on Android with
  `MediaCodec` (`KEY_LOW_LATENCY`).
- **USB, encrypted Wi-Fi and Direct Hotspot** — connect over a USB cable for
  maximum bitrate, over the local Wi-Fi network with AES-256-GCM encryption
  and adaptive bitrate (`10–90 Mbps`), or directly to a local-only hotspot
  hosted by the tablet.
- **Offline QR pairing** — generates a 256-bit pre-shared key on the Mac and
  pairs with the tablet by scanning a QR code using the camera.
- **One-click USB app install** — the Mac app bundles the Android APK, detects
  connected USB tablets, and can install or update the companion app directly.
- **Multi-touch and stylus input** — supports 1-, 2-, 3- and 4-finger
  gestures, palm rejection, and native stylus pressure (4096 levels), tilt,
  hover, side button and eraser.
- **Cursor return and pen cursor hiding** — optionally returns the macOS
  cursor to its previous position after finger or pen input (`Off`,
  `Other Displays Only`, or `Always`), and hides the macOS arrow cursor on the
  tablet while the stylus is in use.
- **Live stats overlay** — hidden by default; individual metrics (FPS,
  capture-to-decode latency, RTT, bitrate, resolution) can be toggled live
  from the Mac app.
- **Screen lock (App Pinning)** — optional Android App Pinning toggle so the
  tablet stays locked inside SecondFrame until unlocked with the device PIN or
  biometrics.

### Controls

| Tablet input | macOS action |
|---|---|
| Stylus hover | Native tablet proximity and pointer tracking (macOS cursor hidden on stream) |
| Stylus draw / eraser | Native tablet pressure and tilt events |
| Stylus + side button | Right click / right drag |
| Tap / double tap / triple tap | Click / double click / triple click |
| One-finger drag | Mouse drag, or scroll (configurable per device) |
| Long press / two-finger tap | Right click |
| Two-finger drag | Continuous trackpad-style scroll with momentum |
| Pinch | Magnify gesture (zoom) |
| Three-finger swipe left / right | Switch Spaces |
| Three-finger swipe up / down | Mission Control / App Exposé |

### Wireless modes

| Mode | Setup | Mac internet |
|---|---|---|
| **Wi-Fi (LAN)** | Scan the pairing QR code once from the tablet, then tap the discovered Mac over Bonjour. | Unchanged |
| **Direct Wi-Fi (Hotspot)** | Start the local hotspot on the tablet, join it from the Mac, and choose **Hotspot** in SecondFrame. | Requires a secondary uplink (e.g. Ethernet) |

macOS does not expose third-party Wi-Fi Direct or simultaneous station + AP
operation on a single Wi-Fi radio. On a Wi-Fi 6/6E router, LAN mode typically
adds ~1–3 ms while keeping internet access intact.

## Built with

| | |
|---|---|
| Virtual display | Private `CGVirtualDisplay` bridged through a small Objective-C wrapper (`CVirtualDisplay`) |
| Capture and encode | ScreenCaptureKit, VideoToolbox (HEVC / H.264), CoreMedia |
| Mac UI and networking | Swift 5, SwiftUI, AppKit, Network.framework (TCP + Bonjour), CryptoKit (AES-256-GCM, HMAC-SHA256) |
| Input injection | CoreGraphics (`CGEvent`) and experimental `CoreHID` (`HIDVirtualDevice`) |
| Android client | Kotlin, `MediaCodec`, `SurfaceView`, `NsdManager`, `LocalOnlyHotspot`, `Camera2` |
| QR scanning | `com.google.zxing:core` 3.5.3 (offline) |

## Layout

```
mac/                          Swift package and macOS menu-bar / Dock app
  Sources/CVirtualDisplay/    Objective-C bridge to CGVirtualDisplay
  Sources/SecondFrame/        Virtual display, capture, encoder, server, crypto, input, UI
  scripts/bundle.sh           Builds, bundles the APK and signs SecondFrame.app
android/                      Kotlin Android client (compileSdk 36, minSdk 31)
  app/src/main/java/          MainActivity, StreamActivity, VideoDecoder, Crypto, QrScanner, Hotspot
docs/                         Wire protocol specification (PROTOCOL.md) and brand assets
scripts/                      Unified icon generator (generate_icons.swift), USB helper, smoke test
```

## Running

```bash
# Build the Android APK (requires JDK 21 and Android SDK platform 36)
cd android && ./gradlew assembleDebug

# Build and bundle the Mac app (includes the Android APK automatically)
cd ../mac && ./scripts/bundle.sh

# Sign with an Apple Development identity so macOS permissions persist across rebuilds
SIGN_IDENTITY="Apple Development: …" ./scripts/bundle.sh

# Optional: build with the experimental Virtual HID entitlement and provisioning profile
HID=1 SIGN_IDENTITY="Apple Development: …" PROFILE=/path/to/profile.provisionprofile ./scripts/bundle.sh

# Launch the Mac app
open mac/build/SecondFrame.app

# Install and launch on a USB-connected tablet (with USB debugging enabled)
./scripts/usb.sh --install

# Regenerate macOS and Android app icons after editing scripts/generate_icons.swift
swift scripts/generate_icons.swift --macos /tmp/SecondFrame.iconset
swift scripts/generate_icons.swift --android android/app/src/main/res
```

On first launch, grant **Screen Recording** and **Accessibility** permissions
in **System Settings → Privacy & Security**, then restart SecondFrame.

`CGVirtualDisplay` is a private CoreGraphics API (the same mechanism used by
Sidecar and similar display tools); it works for direct and personal builds
but is not permitted on the Mac App Store. The wire protocol is documented in
[`docs/PROTOCOL.md`](docs/PROTOCOL.md).

## Licence

```
SecondFrame
Copyright (C) 2026  m7md-d
```

Free software under the **GNU General Public License, version 3** or any later
version, as published by the Free Software Foundation. Distributed in the hope
that it will be useful, but **with no warranty** — without even the implied
warranty of merchantability or fitness for a particular purpose. Full text in
[`LICENSE`](LICENSE).

### Third party

| | Licence |
|---|---|
| **ZXing Core** (`com.google.zxing:core` 3.5.3) — offline QR decoding on Android | Apache-2.0 |
| macOS app | Zero third-party dependencies (Apple system frameworks only) |
