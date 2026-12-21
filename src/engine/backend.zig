//! What this platform's backend can do. On Linux and Windows, capture and
//! encoding are ffmpeg processes (`pipeline.zig`): `detect` turns them on
//! when ffmpeg runs. midulive's macOS frameworks (ScreenCaptureKit,
//! VideoToolbox, ...) are not ported, so macOS has none yet.
const std = @import("std");
const builtin = @import("builtin");
const ffmpeg = @import("ffmpeg.zig");

pub const Capabilities = struct {
    screen_capture: bool = false,
    window_capture: bool = false,
    camera: bool = false,
    microphone: bool = false,
    system_audio: bool = false,
    /// H.264 and AAC encoding, which streaming and recording need.
    encoder: bool = false,
    /// ffmpeg has `azmq`: volumes change while streaming or recording.
    live_volume: bool = false,
    browser_source: bool = false,
};

/// Nothing until `detect`: tests and headless checks see none.
pub var capabilities: Capabilities = .{};
/// The ffmpeg `detect` found.
pub var ffmpeg_path: []const u8 = "ffmpeg";
/// Test patterns and silence in place of devices (`MYOBS_FAKE_CAPTURE=1`):
/// for checks on machines without a display, camera or microphone.
pub var fake_capture = false;
/// OBS Studio's settings folder, for importing its scenes; null if unknown.
pub var obs_dir: ?[]const u8 = null;
/// Linux: a VA-API device and ffmpeg's `h264_vaapi`, for the hardware
/// encoder.
pub var vaapi = false;
/// Where recordings go when the settings name no folder.
pub var videos_dir: []const u8 = "";

/// Looks for ffmpeg and the display. `arena` keeps the strings it finds
/// for the life of the process.
pub fn detect(gpa: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) void {
    const home = env.get(if (builtin.os.tag == .windows) "USERPROFILE" else "HOME") orelse "";
    if (home.len > 0) videos_dir = std.fs.path.join(gpa, &.{ home, "Videos" }) catch "";
    obs_dir = @import("../config/obs_files.zig").defaultDir(gpa, env, builtin.os.tag);
    const os = ffmpeg.Os.native();
    if (os == .other) return;
    ffmpeg_path = gpa.dupe(u8, ffmpeg.exe(env)) catch return;
    if (!ffmpeg.available(gpa, io, ffmpeg_path)) return;
    var c: Capabilities = .{ .encoder = true, .camera = true, .microphone = true, .live_volume = ffmpeg.hasFilter(gpa, io, ffmpeg_path, "azmq") };
    switch (os) {
        .linux => {
            // x11grab: X11, or XWayland's windows under Wayland.
            if (env.get("DISPLAY")) |d| if (d.len > 0) {
                ffmpeg.x11_display = gpa.dupe(u8, d) catch d;
                c.screen_capture = true;
                c.window_capture = true;
            };
            c.system_audio = true;
            const dev = if (std.Io.Dir.cwd().access(io, "/dev/dri/renderD128", .{})) true else |_| false;
            vaapi = dev and ffmpeg.hasEncoder(gpa, io, ffmpeg_path, "h264_vaapi");
        },
        .windows => {
            c.screen_capture = true;
            c.window_capture = true;
        },
        .other => {},
    }
    if (env.get("MYOBS_FAKE_CAPTURE")) |v| if (std.mem.eql(u8, v, "1")) {
        fake_capture = true;
        c.screen_capture = true;
        c.window_capture = true;
    };
    capabilities = c;
}
