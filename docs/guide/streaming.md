# Going live

## Destinations

| Platform | Server | Where the key is |
|---|---|---|
| YouTube | filled in | YouTube Studio → Go live → Stream |
| Twitch | filled in (RTMPS) | Creator Dashboard → Settings → Stream |
| Kick | filled in (RTMPS) | Dashboard → Settings → Stream URL & Key |
| Instagram, TikTok, X, Facebook | from the platform | its live producer |
| Custom | any `rtmp://` or `rtmps://` URL | your server |

A destination takes part when it is switched on and has a server and a
key. Each one is sent by its own thread, so a slow destination does not
hold the others back.

## When a destination drops

It reconnects by itself while **Auto reconnect** is on (Settings →
Output). Waits grow from 1 s to 30 s, for up to 60 attempts. On
reconnecting, the metadata and the sequence headers are sent again, and
video resumes at the next keyframe.

## The vertical canvas

Turn on **Vertical canvas** in Settings → Video. A second canvas appears
next to the main one.

- Every source is fitted into it from the main layout until you move it
  there. After that, it keeps its own box and crop.
- Set a destination's canvas to **Vertical** in its card.
- The vertical canvas has its own encoder and bitrate. It runs only while
  a destination uses it.

## Recording

The recording holds the same packets as the main canvas's stream: no
second encode, no extra CPU. Record and stream at the same time, or
record alone. MP4 (fragmented, playable after a crash) is the default;
FLV is in Settings → Output.

## Encoders

| Setting | Linux | Windows |
|---|---|---|
| H.264 (hardware) | VA-API when available, else x264 | Media Foundation |
| H.264 (software) | x264 | x264 |

Audio is AAC at 48 kHz. Linux takes the microphone and system audio from
PulseAudio (or PipeWire's Pulse server). Windows takes the microphone by
its DirectShow name.
