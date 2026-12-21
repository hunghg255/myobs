# Architecture

myobs is a port of [Midulive](https://github.com/midudev/midulive) to Zig
0.17 and [myzig](https://github.com/hunghg255/myzig). The UI is myzig's
native UI, drawn on the GPU. No C is linked: capture and encoding run in
ffmpeg processes.

## The live pipeline

| Step | Runs in | File |
|---|---|---|
| Capture | one ffmpeg per source, RGBA on its stdout | `src/engine/capture.zig` |
| Compositing | a Zig thread, paced at the frame rate | `src/engine/pipeline.zig`, `compositor.zig` |
| Encoding | one ffmpeg per canvas: RGBA in, FLV out | `src/engine/ffmpeg.zig` |
| Packets | a Zig thread reading the FLV | `src/engine/flv_reader.zig` |
| Sending | a Zig thread per destination, RTMP or RTMPS | `src/engine/output.zig`, `rtmp.zig` |
| Recording | the packet thread: FLV, or fragmented MP4 through `ffmpeg -c copy` | `src/engine/recorder.zig` |

`src/engine/live.zig` starts a canvas's pipeline when Go live or Record
needs it, and stops it when nothing does. Scene edits reach the running
pipeline: captures of sources that stay are kept.

## Performance

| Path | Time per 1080p frame |
|---|---|
| Per-pixel reference | 24 ms |
| myobs's compositor | 0.8 ms |

The compositor copies the rows of opaque captures, fills solid colors
row by row, maps scaled columns once per layer, and skips layers hidden
under a full-frame opaque one. A randomized test checks that every fast
path gives the reference's exact pixels. Time it with `zig build bench`.

Frames are stamped when the encoder receives them, so a late frame is
dropped or repeated rather than drifting from the audio.

## Testing

```sh
zig build test     # unit, view and end-to-end tests, no window shown
zig build lines    # no file over 600 lines
zig build bench    # the compositor at 1080p
```

The end-to-end tests stream through ffmpeg to an RTMP server on the
loopback, on both canvases, and record. They use test patterns and
silence, and skip where ffmpeg is missing.
