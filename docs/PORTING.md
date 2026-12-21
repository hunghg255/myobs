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
| Capture, compositing, encoding | ScreenCaptureKit, AVFoundation, Metal, VideoToolbox, AudioToolbox | Linux, Windows: ffmpeg processes and a CPU compositor (`src/engine/pipeline.zig`); macOS: todo |

## Status

Done means ported and tested; todo means not started.

| Midulive | myobs | Status |
|---|---|---|
| `config.rs`: scenes, sources, destinations, video, output, audio | `config/types.zig`, `profile.zig` | done (accounts; mouse buttons and chat styles: todo) |
| `config.rs`: default boxes, vertical mapping | `config/geometry.zig` | done |
| `i18n.rs` | `i18n.zig`, `locales/` | done, plus Vietnamese |
| `engine/flv.rs`: AMF0, metadata, H.264/HEVC, Enhanced RTMP multitrack, AAC | `engine/amf.zig`, `flv.zig` | done |
| `engine/rtmp.rs`: URL, chunks, handshake, connect/publish, ping, ack, status | `engine/rtmp_chunk.zig`, `rtmp.zig` | done |
| `engine/rtmp.rs`: RTMPS | `engine/rtmp_net.zig` | done (system CA bundle) |
| `engine/output.rs`: fan-out, reconnection | `engine/output.zig`, `session.zig` | done (a thread per destination, backoff, headers resent on reconnect) |
| `ui/main_view.rs`: canvases, select, drag, resize | `ui/preview.zig`, `canvas_drag.zig` | done, with snapping and crop handles |
| `ui/main_view.rs`: dock (scenes, sources, mixer, transition) | `ui/dock.zig` | done |
| `ui/live_panel.rs`: destinations | `ui/live_panel.zig` | done |
| `ui/settings.rs` | `ui/settings.zig` | general, video, output done |
| `ui/dialogs.rs`, `ui/about.rs` | `ui/dialogs.zig` | add source, rename, About done |
| `engine/core.rs`: compositing thread | `engine/pipeline.zig`, `plan.zig`, `live.zig` | Linux, Windows: done, both canvases (each with its own encoder), fade and fade-to-black transitions; a lagging destination skips to the next keyframe (ffmpeg cannot change the bitrate live) |
| `engine/compositor.rs` (Metal → NV12) | `engine/compositor.zig` (CPU, RGBA) | done on the CPU; a GPU path: todo |
| `engine/devices.rs`, `capture.rs` | `engine/capture.zig`, `ffmpeg.zig` | Linux: x11grab, v4l2; Windows: gdigrab, dshow; macOS: todo |
| `engine/video_encoder.rs` (VideoToolbox) | `engine/ffmpeg.zig` | libx264, h264_vaapi (Linux), h264_mf (Windows); recording quality and codec (`rec_encoder.zig`: H.264 or HEVC, x264/x265, VA-API, MF); HEVC streaming: todo (ffmpeg 6's FLV cannot carry it) |
| `engine/audio.rs` (mixer, AAC) | `engine/ffmpeg.zig` | PulseAudio mic and system audio (Linux), DirectShow mic (Windows), mixed by ffmpeg; meters from ffmpeg's `astats` (`engine/levels.zig`, `audio_args.zig`, `audio_monitor.zig`); volume and mute change while live through ffmpeg's `azmq` (`zmq.zig`, `volume_control.zig`) |
| `engine/recorder.rs` (MP4/FLV) | `engine/recorder.zig` | done: the stream's packets into fragmented MP4 or FLV; a separate recording quality: todo |
| chat source | `ui/chat_feed_view.zig`, `engine/chat_feed.zig` | done: drawn by `ui.Tester` on a thread, alpha from a black and a white pass |
| video sources' sound | `engine/aux_audio.zig` | done: each video's ffmpeg sends PCM over loopback TCP, summed and paced into the encoder |
| `engine/voice.rs` (high-pass, compressor, limiter, clip warning) | `engine/voice.zig` | done: ffmpeg filters, switched while live through `azmq`; the clip warning on the meters |
| `history.rs` (undo, redo), keyboard shortcuts | `config/history.zig`, `ui/shortcuts.zig` | done: scene snapshots as JSON, a drag as one step; 21 shortcuts |
| `logging.rs`, `selftest.rs` | `logging.zig`, `selftest.zig` | done: a bounded queue written by a thread, rotated at 2 MB; `--selftest` streams and records through the chosen encoder |
| Twitch alerts source | `chat/alerts.zig`, `ui/alert_view.zig` | done: subs, gifts, gift bombs, raids and cheers from USERNOTICE and bits, queued, drawn in the preview and the stream; follows (EventSub): todo |
| `engine/browser.rs` (offscreen WKWebView) | | todo |
| `engine/segment.rs` (Vision background removal) | | todo |
| `engine/enhanced.rs` (Twitch Enhanced Broadcasting) | | todo |
| `oauth.rs` | `accounts/oauth.zig` | done: one renewal per token generation |
| `twitch/api.rs` (device flow, Helix) | `accounts/twitch.zig`, `jobs.zig` | sign-in, stream key, title and category, badge pictures, moderation through Helix (raids included) |
| `twitch/chat.rs` (IRC) | `chat/irc.zig` | read (anonymous or signed in), send, reconnect, emotes and badges (`chat/emotes.zig`, `pictures.zig`, `badges.zig`), deleted messages (CLEARCHAT, CLEARMSG); animated emotes and 7TV/BTTV: todo |
| `twitch/commands.rs`, `run_command` | `chat/commands.zig`, `accounts/twitch_mod.zig`, `chat/moderation.zig` | every command, suggestions with Tab, a message's menu (delete, timeout, ban); on the channel read, as its moderator |
| `youtube/api.rs`, `pkce.rs` | `accounts/youtube.zig` | PKCE sign-in on 127.0.0.1, channel, stream key, live broadcast; viewer counts: todo |
| `youtube/chat.rs` | `chat/youtube_chat.zig` | polling at YouTube's interval, Super Chats, YouTube's own emojis, author badges, send; quota budget and bans: todo |
| `ui/accounts.rs`, `ui/chat.rs` | `ui/accounts_view.zig`, `ui/chat_view.zig`, `chat/hub.zig` | Settings → Accounts and the chat tab of the side panel |
| `obs_import.rs` | `config/obs_import.zig`, `obs_files.zig` | scenes and sources with their placement, from OBS on Linux, Windows and macOS; profile, encoder, destinations and audio levels: todo |
| `update.rs`, `ui/update.rs` | `update.zig`, `update_manifest.zig`, `ui/update_view.zig`, `tools/release.zig` | done: myzig's `updater` plugin, GitHub releases, Ed25519 signatures in place of Apple's Developer ID |

## Linux and Windows

There, ffmpeg does what Midulive's macOS frameworks do, as child processes
(no C is linked):

| Step | Runs in | What |
|---|---|---|
| Capture | one ffmpeg per source (`capture.zig`) | RGBA frames at the source's box size, on its stdout |
| Compositing | a Zig thread (`pipeline.zig`) | the scene's layers, back to front, paced at the frame rate |
| Encoding | one ffmpeg (`ffmpeg.encoderArgs`) | RGBA on stdin plus audio inputs, FLV (H.264, AAC) on stdout |
| Packets | a Zig thread (`flv_reader.zig`) | metadata replaced with myobs's, headers kept for late joiners |
| Sending | a Zig thread per destination (`output.zig`) | RTMP or RTMPS, reconnecting with backoff |
| Recording | the packet thread (`recorder.zig`) | the same packets into fragmented MP4 (remuxed by ffmpeg) or FLV, no second encode |

`backend.detect` turns the sources on at startup when `ffmpeg -version`
runs (`MYOBS_FFMPEG` names another ffmpeg). `MYOBS_FAKE_CAPTURE=1` replaces
devices with test patterns and silence, for machines without a display.
Limits:

- Linux captures X11 only. Under Wayland, x11grab sees XWayland windows;
  the PipeWire screencast portal is todo.
- Windows needs the microphone's DirectShow name (`ffmpeg -list_devices
  true -f dshow -i dummy`); system audio is todo.
- Web page sources are drawn in the preview but not in the stream yet.
- The vertical canvas runs a second encoder and its own captures: about
  twice the CPU while both are live. On Windows, two encoders may not
  both open the same DirectShow microphone.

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
4. **Twitch and YouTube, the rest**: viewer counts,
   YouTube's quota budget, animated emotes.
5. **Native Linux and Windows backends** in place of ffmpeg, one piece at a
   time behind the same interfaces: PipeWire's screencast portal and
   VA-API through `dlopen` on Linux; Windows.Graphics.Capture and Media
   Foundation through COM on Windows.

On macOS, until its backend exists, captured sources show a placeholder,
and Go live and Record explain that there is no encoder yet.
