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

## Audio meters

The **Audio** panel shows a meter for the microphone and for system audio.

- Each meter shows the peak of the last 50 ms. It falls back slowly.
- It moves with the volume slider and empties when muted.
- While live, it shows what is sent.
- The scale runs from −60 dB to 0 dB:

| Color | Peak |
|---|---|
| green | below −18 dB |
| yellow | −18 dB to −6 dB |
| red | above −6 dB |

ffmpeg measures the audio. While live or recording, the encoder measures
what it captures. Otherwise a small ffmpeg runs only to measure, and stops
before going live, so the devices are free for the encoder.

Outside live, a muted or disabled input is not captured, so its meter
stays empty.

**CLIP** lights in red next to an input's name when its peak reaches
−0.5 dBFS, before the volume. It stays lit for 1.5 s. Lower the level
at the source: the device's own gain, or the app that plays the sound.

## Voice processing and the limiter

| Step | Applies to | What it does |
|---|---|---|
| High-pass | microphone, with **Voice processing** on | cuts rumble below 80 Hz |
| Compressor | microphone, with **Voice processing** on | 3:1 above −20 dBFS, then +6 dB, so the voice stays even |
| Limiter | the whole mix, always | holds peaks at −1 dBFS, so the stream never clips |

**Voice processing** is off by default. While live, turning it on or off
applies at once, like the volume.

## Volume while live

Volume and mute change the stream and the recording at once, while you
are live.

| Change while live | When it applies |
|---|---|
| Volume slider | at once |
| Mute, unmute | at once |
| Voice processing | at once |
| Turn an input on or off, pick another microphone | the next time you go live or record |

How it works:

- The encoder's ffmpeg listens for commands on a loopback port
  (`127.0.0.1`), through its `azmq` filter.
- myobs sends each new volume from a background thread. The app never
  waits on ffmpeg.
- While live, a muted input stays captured at volume 0, so you can unmute
  it.

`azmq` needs an ffmpeg built with libzmq. Most full builds have it. If your
ffmpeg lacks it, volume changes apply the next time you go live or record,
and the panel says so.
