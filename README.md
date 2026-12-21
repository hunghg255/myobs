# myobs

Go live everywhere at once: a streaming studio in Zig, ported from
[Midulive](https://github.com/midudev/midulive) to
[myzig](https://github.com/hunghg255/myzig).

> Based on Midulive by midudev (https://github.com/midudev/midulive)

![The main window: canvases, scenes, sources, audio, transition and destinations](docs/screenshot.png)

## What works

- Scenes and sources: screen, window, camera, image, video, color, text,
  countdown, chat and web page. Select a source on the canvas and drag it.
- A horizontal canvas and an optional vertical one (TikTok, Instagram,
  Shorts), each with its own layout.
- Destinations for YouTube, Twitch, Kick, Instagram, TikTok, X, Facebook or
  any RTMP server, with their ingest servers filled in.
- Settings for video, encoder and output, in English, Spanish and
  Vietnamese. The profile is saved as JSON in the app's settings folder.
- An RTMP and RTMPS publisher in Zig (handshake, AMF0, FLV, Enhanced RTMP
  multitrack), tested against a server on the loopback.

Capture and encoding are not ported yet: captured sources show a
placeholder, and Go live and Record say so. See
[docs/PORTING.md](docs/PORTING.md) for the status and the plan.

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

Check the window without showing it:

```sh
zig-out/bin/myobs --myzig-snapshot=/tmp/myobs.png --myzig-script="click:Add destination;click:Twitch"
```

## License

GPL-3.0 with Midulive's additional terms: see [NOTICE.md](NOTICE.md) and
[LICENSE](LICENSE). myobs is not Midulive and is not endorsed by its author.
