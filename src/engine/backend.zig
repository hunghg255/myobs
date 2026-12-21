//! What this platform's backend can do. midulive's capture, compositing and
//! encoding are macOS frameworks (ScreenCaptureKit, AVFoundation, Metal,
//! VideoToolbox, AudioToolbox); their ports land here one by one, and a
//! platform without one says so, as myzig's features do.
const builtin = @import("builtin");

pub const Capabilities = struct {
    screen_capture: bool = false,
    window_capture: bool = false,
    camera: bool = false,
    microphone: bool = false,
    system_audio: bool = false,
    /// H.264/HEVC and AAC encoding, which streaming and recording need.
    encoder: bool = false,
    browser_source: bool = false,
};

/// Nothing is ported yet on any platform: see docs/PORTING.md.
pub const capabilities: Capabilities = switch (builtin.os.tag) {
    else => .{},
};
