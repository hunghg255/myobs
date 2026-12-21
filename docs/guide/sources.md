# Scenes and sources

A scene is a list of sources, drawn back to front. Switch scenes from the
**Scenes** panel; while live, the change runs the transition.

## Sources

| Source | Linux | Windows | What to fill in |
|---|---|---|---|
| Screen | x11grab | gdigrab | nothing |
| Window | x11grab, by id | gdigrab, by title | the X11 id (`xwininfo`) or the window title |
| Camera | V4L2 | DirectShow | `/dev/video0`, or the device's name |
| Image | ffmpeg | ffmpeg | a file path |
| Video | ffmpeg, looping | ffmpeg, looping | a file path |
| Color | myobs | myobs | `#RRGGBB` |
| Text | ffmpeg drawtext | ffmpeg drawtext | the text |
| Countdown | ffmpeg drawtext | ffmpeg drawtext | minutes |
| Chat | myobs | myobs | nothing: the chat of the side panel |
| Alerts | myobs | myobs | nothing: Twitch's alerts, from the chat |

- A video's sound is mixed into the stream unless the source is muted.
- The chat source draws the latest messages, newest at the bottom, over
  a transparent background.
- Web page sources show in the preview but are not in the stream yet.
  See [the porting status](../PORTING.md).

## Alerts

The **Alerts** source shows Twitch's alerts as a card, one at a time,
for 6 seconds each, fading in and out. Between alerts it is empty.

| Alert | Twitch's event |
|---|---|
| Ada subscribed! | a new sub |
| Ada subscribed for 7 months! | a resub, with the months |
| Bo gifted a sub to Cy! | one gifted sub |
| Bo gifted 5 subs! | a gift bomb, shown once, not once per gift |
| Dee is raiding with 42 viewers! | a raid |
| Eve cheered 100 bits! | a cheer |

- Alerts come from the Twitch chat, so the chat must be connected
  (**Chat** tab of the side panel). Reading anonymously is enough.
- Alerts wait in a queue of 32. Those that come in while one shows wait
  their turn.
- Follows are not alerted: Twitch does not send them in the chat.
- The bell in the source's row sends a test alert, each kind in turn.

## On the canvas

- **Select** a source by clicking it, on the canvas or in the list.
- **Move** it by dragging. It snaps to the canvas's edges and centre.
- **Resize** it from the handle at its bottom-right corner. Its ratio is
  kept.
- **Crop** it from the white bars in the middle of its edges. Drag one
  in to cut that edge; the box shrinks with it. One canvas pixel crops
  one pixel of the source, which is exact when the source is shown at
  its own size.
- **Lock** a source to keep it from moving; **hide** it to take it out of
  the stream.

## Undo and redo

The arrows in the title bar, or the shortcuts below, undo and redo edits
to the scenes: sources added, moved, resized, cropped, removed, and scenes
added, renamed or switched.

- A drag is one step, however long it lasts.
- Up to 100 steps are kept, until the app quits.
- Settings, audio and accounts are not undone.

## Keyboard shortcuts

Ctrl is Command on macOS. Shortcuts are off while a dialog or the
settings are open. Delete and the arrows edit text while a text field
has the keyboard.

| Keys | Action |
|---|---|
| Ctrl+Z | undo |
| Ctrl+Shift+Z, Ctrl+Y | redo |
| Delete, Backspace | remove the selected source |
| Ctrl+D | duplicate the selected source |
| Ctrl+] / Ctrl+[ | bring it forward / send it back |
| Arrows | move it by 1 pixel |
| Shift+arrows | move it by 10 pixels |
| Ctrl+L | lock or unlock it |
| Ctrl+Shift+H | hide or show it |
| Escape | clear the selection |
| Ctrl+1 to Ctrl+9 | switch to scene 1 to 9 |
| Ctrl+, | open the settings |
| Ctrl+Shift+R | start or stop recording |

The arrows move a source on the horizontal canvas.

## Transitions

| Transition | What it does |
|---|---|
| Cut | the new scene at once |
| Fade | the old scene fades into the new one |
| Fade to black | the old scene to black, then black to the new one |

Durations go from 150 ms to 1.5 s.
