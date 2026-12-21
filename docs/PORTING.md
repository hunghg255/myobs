# Porting Midulive to Zig

myobs ports [Midulive](https://github.com/midudev/midulive) (Rust, GPUI,
macOS only, about 47,000 lines) to Zig 0.17 and
[myzig](https://github.com/hunghg255/myzig). Baseline: Midulive commit
`dfbb683` (2026-12-16).

## How the port is laid out

Midulive puts all native code in `crates/platform` and keeps the app free
of `unsafe`. myobs keeps the same split, with myzig's rules: no C, every
file at most 600 lines, and every feature declared on every platform.

| Layer | Midulive | myobs |
|---|---|---|
| UI | GPUI (`src/ui/`) | myzig native UI (`src/ui/`) |
| Settings | `src/config.rs` (serde) | `src/config/` (`std.json`) |
| Texts | `src/i18n.rs` (es, en) | `src/locales/*.json`, myzig `i18n` (en, es, vi) |
| Wire formats | `src/engine/flv.rs`, `rtmp.rs` | `src/engine/amf.zig`, `flv.zig`, `rtmp_chunk.zig`, `rtmp.zig` |
| Network | `std::net` + rustls | `std.Io.net` + `std.crypto.tls` (`rtmp_net.zig`) |
| Capture, compositing, encoding | ScreenCaptureKit, AVFoundation, Metal, VideoToolbox, AudioToolbox | `src/engine/backend.zig`: to be ported per platform |

## Status

Done means ported and tested; todo means not started.

| Midulive | myobs | Status |
|---|---|---|
| `config.rs`: scenes, sources, destinations, video, output, audio | `config/types.zig`, `profile.zig` | done (accounts, mouse buttons and chat styles: todo) |
| `config.rs`: default boxes, vertical mapping | `config/geometry.zig` | done |
| `i18n.rs` | `i18n.zig`, `locales/` | done, plus Vietnamese |
| `engine/flv.rs`: AMF0, metadata, H.264/HEVC, Enhanced RTMP multitrack, AAC | `engine/amf.zig`, `flv.zig` | done |
| `engine/rtmp.rs`: URL, chunks, handshake, connect/publish, ping, ack, status | `engine/rtmp_chunk.zig`, `rtmp.zig` | done |
| `engine/rtmp.rs`: RTMPS | `engine/rtmp_net.zig` | done (system CA bundle) |
| `engine/output.rs`: fan-out, reconnection | `engine/session.zig` | states and backoff done; sender thread todo |
| `ui/main_view.rs`: canvases, select, drag | `ui/preview.zig` | done (resize handles, crop: todo) |
| `ui/main_view.rs`: dock (scenes, sources, mixer, transition) | `ui/dock.zig` | done (meter levels need audio capture) |
| `ui/live_panel.rs`: destinations | `ui/live_panel.zig` | done |
| `ui/settings.rs` | `ui/settings.zig` | general, video, output done |
| `ui/dialogs.rs`, `ui/about.rs` | `ui/dialogs.zig` | add source, rename, About done |
| `engine/core.rs`: compositing thread, transitions, adaptive bitrate | | todo |
| `engine/compositor.rs` (Metal → NV12) | | todo |
| `engine/devices.rs`, `capture.rs` (ScreenCaptureKit, AVFoundation) | | todo |
| `engine/video_encoder.rs` (VideoToolbox) | | todo |
| `engine/audio.rs` (mixer, AAC) | | todo (myzig's `audio` mixer may serve) |
| `engine/recorder.rs` (MP4/FLV) | | todo |
| `engine/browser.rs` (offscreen WKWebView) | | todo |
| `engine/segment.rs` (Vision background removal) | | todo |
| `engine/enhanced.rs` (Twitch Enhanced Broadcasting) | | todo |
| `twitch/`, `youtube/`, `oauth.rs` (sign-in, APIs, chat) | | todo |
| `obs_import.rs` | | todo |
| `update.rs` | | todo (myzig's `updater` plugin) |

## What is next, in order

1. **macOS capture and encoding**, the shortest path to a real stream.
   Through `src/objc.zig` of myzig and `extern` declarations:
   ScreenCaptureKit and AVFoundation for frames, VideoToolbox for H.264,
   AudioToolbox for AAC. Then a sender thread per destination over
   `rtmp_net.Connection`, fed by `flv.zig` packets.
2. **The compositor.** Midulive composites on Metal into NV12 that the
   encoder takes without a copy. myzig already draws with Metal, Direct3D 11
   and OpenGL, with a CPU twin; the compositor can follow the same pattern:
   a GPU path per platform and the CPU renderer as the reference in tests.
3. **Recording**: the MP4 muxer of `recorder.rs` is platform-free and can
   be ported and tested like `flv.zig`.
4. **Twitch and YouTube**: OAuth, Helix, Data API and chat need only HTTP
   and WebSockets; myzig's `fetch` and `websocket` plugins cover them.
5. **Linux and Windows backends**: PipeWire's screencast portal, V4L2 and
   VA-API through `dlopen` on Linux; Windows.Graphics.Capture and Media
   Foundation through COM on Windows.

Until a backend exists, its sources show a placeholder, and Go live and
Record explain that the platform has no encoder yet.
