---
layout: home

hero:
  name: myobs
  text: Go live everywhere at once
  tagline: A streaming studio in Zig. One stream, sent to YouTube, Twitch, Kick, TikTok and any RTMP server, horizontal and vertical at the same time. About 2 MB, on Linux and Windows.
  image:
    src: /logo.svg
    alt: The myobs logo
  actions:
    - theme: brand
      text: Get started
      link: /guide/getting-started
    - theme: alt
      text: How it works
      link: /architecture
    - theme: alt
      text: GitHub
      link: https://github.com/hunghg255/myobs

features:
  - icon: 📡
    title: Multistream
    details: Encoded once, sent to every destination by its own thread. A destination that drops reconnects by itself, with backoff.
    link: /guide/streaming
  - icon: 📱
    title: Horizontal and vertical
    details: A second 9:16 canvas with its own layout and bitrate, for TikTok, Instagram and Shorts, live at the same time as the 16:9 one.
    link: /guide/streaming#the-vertical-canvas
  - icon: 🎬
    title: Scenes, sources, transitions
    details: Screen, window, camera, image, video, color, text and countdown. Drag, resize and snap them on the canvas; fade between scenes.
    link: /guide/sources
  - icon: ⚡
    title: Light by design
    details: A 1080p frame composites in under a millisecond on the CPU. Nothing is redrawn when nothing changes, and the app is one small binary.
    link: /architecture#performance
  - icon: 🎨
    title: Six themes, three icon weights
    details: Studio, Ocean, Ember, Forest, Graphite and Daylight, all checked for contrast. Change them live in Settings.
    link: /guide/appearance
  - icon: 🧪
    title: Tested end to end
    details: Tests stream through ffmpeg to an RTMP server on the loopback and record, with test patterns in place of devices. No window is shown.
    link: /architecture#testing
---

<div class="screenshot">

![myobs: the canvas, scenes, sources, audio, transition and destinations](./images/main.png)

</div>
