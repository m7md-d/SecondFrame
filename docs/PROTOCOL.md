# SecondFrame wire protocol (v1)

TCP, `TCP_NODELAY`. Every message:

```
[u8 type][u32 big-endian payload length][payload]
```

| Type | Name | Direction | Payload |
|---|---|---|---|
| `0x01` | HELLO | tablet → Mac | UTF-8 JSON (below) |
| `0x02` | CONFIGURE | Mac → tablet | UTF-8 JSON `{codec, width, height, fps, bitrate}` |
| `0x03` | VIDEO | Mac → tablet | `[u8 flags][u64 ptsMicros][Annex-B bitstream]` |
| `0x04` | REQUEST_KEYFRAME | tablet → Mac | empty |
| `0x05` | OVERLAY_CONFIG | Mac → tablet | UTF-8 JSON `{enabled, showFps, showLatency, showRtt, showBitrate, showResolution}` |
| `0x06` | AUTH_CHALLENGE | Mac → tablet | `[16B serverNonce]` (wireless links only) |
| `0x07` | AUTH_RESPONSE | tablet → Mac | `[16B clientNonce][32B HMAC-SHA256(psk, serverNonce \|\| clientNonce)]` |
| `0x08` | AUTH_OK | Mac → tablet | empty — all subsequent payloads are AES-256-GCM encrypted |
| `0x10` | INPUT | tablet → Mac | pointer event (below) |
| `0x20` | PING | tablet → Mac | `[u64 tabletMicros]` |
| `0x21` | PONG | Mac → tablet | `[u64 tabletMicros][u64 macHostMicros]` |

## HELLO
```json
{"version":1,"name":"Android Tablet","deviceId":"…","width":2560,"height":1600,
 "refreshRate":120.0,"xdpi":274.0,"ydpi":274.0,"codecs":["hevc","avc"],"transport":"usb"}
```
`width/height` are panel pixels in landscape. The Mac creates a virtual display
of that size and starts streaming.

## VIDEO flags
- `0x01` CONFIG: payload is the codec parameter sets (HEVC: VPS+SPS+PPS) → MediaCodec `csd-0`.
- `0x02` KEYFRAME.

`ptsMicros` is the Mac host clock at capture. With the PING/PONG offset the tablet
estimates capture→decode latency.

## INPUT
```
[u8 action][u8 actionIndex][u16 buttonState][u8 pointerCount]
pointerCount × [u8 id][u8 toolType][f32 x][f32 y][f32 pressure][f32 tilt][f32 orientation]
```
`action`, `toolType`, `buttonState` use Android `MotionEvent` values directly.
`x/y` are normalized (0–1) over the video surface. `tilt` and `orientation` are in radians.

## Ports
- `38400`: Mac listens (USB via `adb reverse`, Wi-Fi/LAN via Bonjour `_secondframe._tcp`).
- `38401`: tablet listens (direct hotspot mode; the Mac dials the gateway address).
