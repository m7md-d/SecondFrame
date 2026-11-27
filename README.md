# SecondFrame

Use an Android tablet as a **real extended display** for macOS — not screen mirroring.
macOS treats the tablet as an independent external monitor you can arrange and drag windows onto, while multi-touch and stylus input are forwarded back to the Mac.

```
Mac:     CGVirtualDisplay (HiDPI, full panel refresh rate) → ScreenCaptureKit → VideoToolbox HEVC
           ↓ TCP (USB via adb / Wi-Fi)                         ↑ multi-touch + stylus
Android: MediaCodec (low-latency) → SurfaceView             MotionEvent → CGEvent / Virtual HID
```

## Features

- **True extended display:** creates an independent virtual monitor with HiDPI scaling modes and full refresh rate support (e.g. 120 Hz).
- **Low-latency hardware pipeline:** ScreenCaptureKit + hardware HEVC (`EnableLowLatencyRateControl`, no B-frames) on macOS, paired with hardware `MediaCodec` (`KEY_LOW_LATENCY`) on Android.
- **Minimal Mac overhead:** only changed frames are encoded, and encoding runs on Apple's hardware Media Engine.
- **Flexible connectivity:**
  - **USB cable** (`adb reverse`) for the lowest latency and highest bitrate.
  - **Wi-Fi (LAN)** with automatic Bonjour (`_secondframe._tcp`) discovery.
  - **Direct Wi-Fi** where the tablet hosts a local-only hotspot and the Mac connects directly.
- **Touch & stylus input:** pressure, tilt, hover, barrel button, eraser, palm rejection, smooth trackpad-style scrolling with momentum, and pinch-to-zoom.
- **Experimental native macOS touch (`--hid-digitizer`):** exposes a virtual 10-point HID touch screen and pen via `CoreHID.HIDVirtualDevice` so macOS 27's native touch stack can consume input directly.

## Requirements

- **Mac:** macOS 15+ (Apple Silicon recommended; macOS 27+ for native touch experimentation), Xcode command-line tools.
- **Tablet:** Android 12+ (API 31+) with hardware HEVC or H.264 decoding.
- **Build tools (Android):** JDK 21 and Android SDK (platform 36).

## Quick Start (USB)

1. On the tablet, enable **Developer options → USB debugging**, connect it via USB, and accept the authorization prompt.
2. Build both apps:
   ```sh
   cd mac && ./scripts/bundle.sh
   cd ../android && ./gradlew assembleDebug
   ```
3. Launch the Mac menu-bar app:
   ```sh
   mac/build/SecondFrame.app/Contents/MacOS/SecondFrame
   ```
   On first launch, grant **Screen Recording** and **Accessibility** permissions in **System Settings → Privacy & Security**, then restart the app.
4. Install and launch the Android client over USB:
   ```sh
   ./scripts/usb.sh --install
   ```
   The tablet now appears as an independent monitor in **System Settings → Displays**.

## Wireless Modes

| Mode | Setup | Mac Internet |
|---|---|---|
| **Wi-Fi (same network)** | Open SecondFrame on the tablet. It discovers the Mac automatically over Bonjour — tap the discovered Mac, then **Connect**. | Unchanged |
| **Direct Wi-Fi (tablet hotspot)** | Tap **Start direct hotspot** on the tablet, join that network on the Mac, tap **Connect** (Direct Wi-Fi mode), then choose **Connect to Tablet Hotspot** from the Mac menu bar. | Requires a secondary uplink (e.g. Ethernet / USB tethering) |

> macOS does not support standard Wi-Fi Direct, and a single Wi-Fi radio can join only one network at a time. On a modern Wi-Fi 6/6E router, LAN mode typically adds only ~1–3 ms while keeping internet access intact.

## Touch & Stylus Controls

| Tablet Input | macOS Action |
|---|---|
| Stylus hover | Moves cursor + native tablet proximity events |
| Stylus draw | Native tablet events (pressure & tilt) for drawing apps |
| Stylus + side button | Right click / right drag |
| Stylus eraser | Eraser pointer type |
| Tap / double tap / triple tap | Click / double click / triple click |
| One-finger drag | Mouse drag (or scroll with `--touch-drag scroll`) |
| Long press / two-finger tap | Right click |
| Two-finger drag | Continuous trackpad-style scroll with momentum |
| Pinch | Magnify gesture (zoom) |

Palm rejection automatically ignores finger touches while a stylus is in proximity.

### Experimental: Native Touch via Virtual HID (`--hid-digitizer`)

Requires an Apple Developer account with the **`com.apple.developer.hid.virtual.device`** managed entitlement approved for your Bundle ID (`com.secondframe.mac`) and an embedded provisioning profile:

```sh
HID=1 SIGN_IDENTITY="Apple Development: …" PROFILE=/path/to/profile.provisionprofile mac/scripts/bundle.sh
mac/build/SecondFrame.app/Contents/MacOS/SecondFrame --hid-digitizer
```

If virtual HID creation is unavailable, SecondFrame falls back automatically to `CGEvent` input. Set `SF_HID_MAP=desktop` if absolute coordinates need to span the combined desktop bounds.

## Mac CLI Options

```
--port N                TCP listen port (default: 38400)
--connect HOST|gateway  Connect out to a tablet hosting a hotspot (port 38401)
--bitrate MBPS          Override video bitrate (default: 150 USB / 60 Wi-Fi)
--codec hevc|avc        Video codec (default: hevc)
--fps N                 Override frame rate (default: tablet panel refresh rate)
--looks-like WxH        HiDPI logical resolution in points (default: native/2)
--touch-drag mouse|scroll  One-finger drag behavior (default: mouse)
--hid-digitizer         Experimental: expose touch/stylus as virtual HID devices
```

## Project Layout

```
mac/       Swift package & macOS menu-bar app (virtual display, capture, encoder, server, input)
android/   Kotlin Android client (hardware decoder, renderer, input, Bonjour discovery, hotspot)
docs/      Wire protocol specification (PROTOCOL.md)
scripts/   Helper scripts (usb.sh, fake_tablet.py)
```

## Notes & Limitations

- `CGVirtualDisplay` is a private CoreGraphics API (the same mechanism used by Sidecar and similar display utilities). It works for personal and direct builds, is not permitted on the Mac App Store, and may change in future macOS releases.
- Ad-hoc signed builds reset Screen Recording and Accessibility permissions on rebuild; sign with an Apple Development identity (`SIGN_IDENTITY=…`) to keep permissions persistent.
- Pinch-to-magnify uses undocumented gesture event fields and is best-effort.

## License

This project is licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see the [LICENSE](LICENSE) file for details.
