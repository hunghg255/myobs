# myobs

Go live everywhere at once: a streaming studio in Zig, ported from
[Midulive](https://github.com/midudev/midulive) to
[myzig](https://github.com/hunghg255/myzig).

> Based on Midulive by midudev (https://github.com/midudev/midulive)

![The main window: canvases, scenes, sources, audio, transition and destinations](docs/images/main.png)

## What works

- Scenes and sources: screen, window, camera, image, video, color, text,
  countdown, chat and web page. Drag, resize and snap them on the canvas;
  fade between scenes while live.
- A horizontal canvas and an optional vertical one (TikTok, Instagram,
  Shorts), each with its own layout.
- Destinations for YouTube, Twitch, Kick, Instagram, TikTok, X, Facebook or
  any RTMP server, with their ingest servers filled in.
- Six color themes and three icon weights, switched live. Settings for
  video, encoder and output, in English, Spanish and Vietnamese. The profile is saved as JSON in the app's settings folder.
- An RTMP and RTMPS publisher in Zig (handshake, AMF0, FLV, Enhanced RTMP
  multitrack), tested against a server on the loopback.

- Sign in to Twitch and YouTube: fetch the stream key into a destination,
  set the Twitch title and category, and read and send chat from both in
  one panel.
- Import the scenes of OBS Studio, with their sources' placement.
- On Linux and Windows: go live and record. ffmpeg captures the screen,
  windows and cameras and encodes H.264 and AAC; myobs composites the
  scene, sends to every destination at once (reconnecting when one drops)
  and records the same stream to MP4 or FLV.

macOS capture and encoding are not ported yet: there, captured sources
show a placeholder. See [docs/PORTING.md](docs/PORTING.md) for the status,
the limits and the plan.

## Documentation

The guide, in English and Vietnamese, is in [docs/](docs/) and builds into
a site:

```sh
cd docs && npm install && npm run dev
```

## Build

You need Zig 0.17.0. myzig is a git submodule.

```sh
git clone --recursive https://github.com/hunghg255/myobs
cd myobs
zig build run          # the app
zig build test         # unit and view tests, no window shown
zig build lines        # no file over 600 lines
zig build -Dtarget=x86_64-windows-gnu   # Windows, from any machine
```

On Linux the app needs GTK 3 at run time. macOS builds need the macOS SDK.

To stream or record, install ffmpeg (on the `PATH`, or set
`MYOBS_FFMPEG` to its path):

| System | Install | Captures |
|---|---|---|
| Linux | `sudo apt install ffmpeg` | X11 screen and windows, V4L2 cameras, PulseAudio or PipeWire-Pulse audio |
| Windows | `winget install ffmpeg` | the desktop and windows by title, DirectShow cameras and microphones |

Try the pipeline without a display or devices:

```sh
MYOBS_FAKE_CAPTURE=1 zig-out/bin/myobs --myzig-snapshot=/tmp/rec.png --myzig-script="click:Record;live:4;click:Stop recording;live:1"
```

The recording lands in `~/Videos` (or the folder in Settings).

Check the window without showing it:

```sh
zig-out/bin/myobs --myzig-snapshot=/tmp/myobs.png --myzig-script="click:Add destination;click:Twitch"
```

## License

GPL-3.0 with Midulive's additional terms: see [NOTICE.md](NOTICE.md) and
[LICENSE](LICENSE). myobs is not Midulive and is not endorsed by its author.
