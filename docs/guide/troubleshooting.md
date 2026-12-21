# Troubleshooting

## The selftest

Run myobs with `--selftest` to check that this machine can stream and
record. No window opens.

```bash
myobs --selftest
```

Each check prints one line:

| Check | What it does |
|---|---|
| ffmpeg | runs `ffmpeg -version` |
| live volume | looks for ffmpeg's `azmq` filter |
| hardware encoder | Linux, with the hardware encoder chosen: looks for a VA-API device and `h264_vaapi` |
| stream | streams test patterns and tones to an RTMP server on `127.0.0.1`, with the encoder from your settings |
| recording | records the same stream to a file, then deletes it |
| certificates | loads the system's certificates, which RTMPS needs |
| settings folder | writes and deletes a file there |

A line starts with `ok`, `warn` or `FAIL`. The exit code is 1 when a check
failed, else 0. Warnings do not fail the run. Each line also goes to the
log.

On Windows, myobs is a windowed app, so the console shows no output. Read
the results in the log instead.

## The log

myobs writes what it does and what goes wrong to `myobs.log`:

| System | Folder |
|---|---|
| Linux | `~/.local/state/myobs/logs` |
| Windows | `%LOCALAPPDATA%\myobs\Logs` |
| macOS | `~/Library/Logs/myobs` |

- Each line starts with the time, in UTC.
- ffmpeg's errors are there, marked `(ffmpeg)`.
- At 2 MB, the file becomes `myobs.log.1` and a new one starts. Only one
  older file is kept.
- Lines are written by a background thread. If more than 256 lines wait
  at once, the newest are dropped, and the log says how many.

Attach the log when you report a problem. It holds no stream keys or
tokens.
