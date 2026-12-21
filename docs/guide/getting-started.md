# Getting started

myobs runs on Linux and Windows today. On macOS it builds and shows its
window, but captures and encoding are not ported yet.

## What you need

| | Linux | Windows |
|---|---|---|
| Zig | 0.17.0 | 0.17.0 |
| ffmpeg | `sudo apt install ffmpeg` | `winget install ffmpeg` |
| At run time | GTK 3, X11 (or XWayland) | Windows 10 or later |

ffmpeg must be on the `PATH`. Set `MYOBS_FFMPEG` to use another one.

## Build and run

```sh
git clone --recursive https://github.com/hunghg255/myobs
cd myobs
zig build run -Doptimize=ReleaseFast
```

Build Windows binaries from any machine:

```sh
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall
```

The status bar shows **Encoder ready (ffmpeg)** in green when myobs found
ffmpeg. If it shows **No encoder**, install ffmpeg and start myobs again.

## Your first stream

1. In **Destinations**, choose **Add destination** and a platform. The
   server is filled in.
2. Paste the stream key. The hint under it says where the platform shows it.
3. Press **Go live**. Each destination shows its state: connecting, live
   or reconnecting.

## Your first recording

Press **Record**. The file goes to `~/Videos` (`%USERPROFILE%\Videos` on
Windows), or to the folder set in **Settings → Output**. It is named
`myobs-<date>_<time>.mp4`. MP4 is fragmented: the file stays playable if
the machine stops mid-recording. Settings → Output also offers FLV.

## Try it without devices

On a machine with no display, camera or microphone, test patterns and
silence stand in for them:

```sh
MYOBS_FAKE_CAPTURE=1 zig-out/bin/myobs
```

The same works headlessly, without a window:

```sh
MYOBS_FAKE_CAPTURE=1 zig-out/bin/myobs --myzig-snapshot=/tmp/rec.png \
  --myzig-script="click:Record;live:4;click:Stop recording;live:1"
```
