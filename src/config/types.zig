//! The saved profile: scenes and sources, destinations, video, audio and
//! output settings. Ported from midulive's `src/config.rs`; field names are
//! the JSON keys, and every field has a default so older profiles load.
const std = @import("std");

pub const Platform = enum {
    youtube,
    twitch,
    kick,
    instagram,
    tiktok,
    x,
    facebook,
    custom,

    pub fn label(p: Platform) []const u8 {
        return switch (p) {
            .youtube => "YouTube",
            .twitch => "Twitch",
            .kick => "Kick",
            .instagram => "Instagram",
            .tiktok => "TikTok",
            .x => "X",
            .facebook => "Facebook",
            .custom => "RTMP",
        };
    }

    /// The default ingest server; empty when the user must paste one.
    pub fn defaultServer(p: Platform) []const u8 {
        return switch (p) {
            .youtube => "rtmps://a.rtmps.youtube.com:443/live2",
            .twitch => "rtmps://live.twitch.tv:443/app",
            .kick => "rtmps://fa723fc1b171.global-contribute.live-video.net:443/app",
            .instagram => "rtmps://live-upload.instagram.com:443/rtmp",
            .tiktok => "",
            .x => "rtmps://va.pscp.tv:443/x",
            // It takes RTMPS only.
            .facebook => "rtmps://live-api-s.facebook.com:443/rtmp",
            .custom => "",
        };
    }

    /// Where the stream key is found.
    pub fn hint(p: Platform) []const u8 {
        return switch (p) {
            .youtube => "YouTube Studio → Go live → Stream key",
            .twitch => "Creator Dashboard → Settings → Stream",
            .kick => "Dashboard → Settings → Stream URL & Key",
            .instagram => "Instagram web → Create → Live video → Stream key",
            .tiktok => "TikTok LIVE Studio / LIVE Producer → Server URL and key",
            .x => "Media Studio → Producer → Sources → RTMP",
            .facebook => "Live Producer → Streaming software → Stream key",
            .custom => "Any RTMP or RTMPS server",
        };
    }

    /// The highest video bitrate the platform recommends (kbps).
    pub fn maxBitrateKbps(p: Platform) u32 {
        return switch (p) {
            .youtube => 51_000,
            .twitch => 8_500,
            .kick => 8_000,
            .instagram, .tiktok => 6_000,
            .x => 12_000,
            .facebook => 9_000,
            .custom => std.math.maxInt(u32),
        };
    }

    /// The audio rate the platform expects; Instagram documents 44.1 kHz.
    pub fn audioRate(p: Platform) u32 {
        return if (p == .instagram) 44_100 else 48_000;
    }

    pub fn supportsHevc(p: Platform) bool {
        return p == .youtube or p == .custom;
    }

    /// Platforms made for vertical video.
    pub fn isVertical(p: Platform) bool {
        return p == .instagram or p == .tiktok;
    }
};

/// The output canvas: the main (horizontal) one or the optional vertical
/// one, composited and encoded apart with its own source positions.
pub const Canvas = enum { main, vertical };

pub const Destination = struct {
    id: u64 = 0,
    platform: Platform = .custom,
    name: []const u8 = "",
    enabled: bool = true,
    server: []const u8 = "",
    key: []const u8 = "",
    canvas: Canvas = .main,
    /// Twitch Enhanced Broadcasting (multitrack).
    enhanced: bool = false,
};

pub const EncoderKind = enum { h264_hardware, hevc_hardware, h264_software };
pub const H264Profile = enum { baseline, main, high };
pub const RateControl = enum { cbr, vbr };
pub const RecordQuality = enum { same_as_stream, high, very_high, lossless };
pub const RecordCodec = enum { h264, hevc };
pub const TransitionKind = enum { cut, fade, fade_to_black };

pub const VideoSettings = struct {
    width: u32 = 1920,
    height: u32 = 1080,
    fps: u32 = 30,
    eco_preview: bool = true,
};

pub const Resolution = struct { w: u32, h: u32, label: []const u8 };

pub const resolutions = [_]Resolution{
    .{ .w = 1280, .h = 720, .label = "1280×720 (720p)" },
    .{ .w = 1920, .h = 1080, .label = "1920×1080 (1080p)" },
    .{ .w = 2560, .h = 1440, .label = "2560×1440 (1440p)" },
    .{ .w = 3840, .h = 2160, .label = "3840×2160 (4K)" },
    .{ .w = 720, .h = 1280, .label = "720×1280 (vertical 720p)" },
    .{ .w = 1080, .h = 1920, .label = "1080×1920 (vertical 1080p)" },
    .{ .w = 1080, .h = 1080, .label = "1080×1080" },
};

pub const vertical_resolutions = [_]Resolution{
    .{ .w = 720, .h = 1280, .label = "720×1280 (720p)" },
    .{ .w = 1080, .h = 1920, .label = "1080×1920 (1080p)" },
    .{ .w = 1080, .h = 1350, .label = "1080×1350 (4:5)" },
};

pub const frame_rates = [_]u32{ 24, 25, 30, 50, 60 };
pub const audio_bitrates = [_]u32{ 96, 128, 160, 192, 256 };
pub const transition_durations = [_]u32{ 150, 300, 500, 750, 1000, 1500 };

pub const VerticalSettings = struct {
    enabled: bool = false,
    width: u32 = 1080,
    height: u32 = 1920,
    bitrate_kbps: u32 = 6000,
};

pub const TransitionSettings = struct {
    kind: TransitionKind = .fade,
    duration_ms: u32 = 300,

    /// 0 for a cut; otherwise between 50 ms and 5 s.
    pub fn durationMs(t: TransitionSettings) u32 {
        return if (t.kind == .cut) 0 else std.math.clamp(t.duration_ms, 50, 5000);
    }
};

/// The recording's container: fragmented MP4 (playable after a crash) or FLV.
pub const RecordFormat = enum { mp4, flv };

pub const OutputSettings = struct {
    encoder: EncoderKind = .h264_hardware,
    rate_control: RateControl = .cbr,
    profile: H264Profile = .high,
    video_bitrate_kbps: u32 = 6000,
    keyframe_interval_sec: u32 = 2,
    audio_bitrate_kbps: u32 = 160,
    /// Empty: the user's videos folder.
    record_dir: []const u8 = "",
    record_format: RecordFormat = .mp4,
    record_quality: RecordQuality = .same_as_stream,
    record_codec: RecordCodec = .hevc,
    auto_reconnect: bool = true,
    max_reconnect_attempts: u32 = 60,
    dynamic_bitrate: bool = true,
};

pub const AudioSettings = struct {
    mic_enabled: bool = true,
    mic_device: ?[]const u8 = null,
    mic_volume: f32 = 1,
    mic_muted: bool = false,
    voice_processing: bool = false,
    system_enabled: bool = true,
    system_volume: f32 = 1,
    system_muted: bool = false,
};

pub const Crop = struct {
    left: f32 = 0,
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
};

/// A source's box on the vertical canvas, when it differs from the main one.
pub const Layout = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    crop: Crop = .{},
    visible: bool = true,
};

pub const Mask = enum { none, rounded, circle };

pub const Effects = struct {
    remove_background: bool = false,
    mask: Mask = .none,
    radius: f32 = 0,
    border_width: f32 = 0,
    border_rgb: u32 = 0xFFFFFF,
    shadow: bool = false,
};

pub const CountdownStyle = struct {
    size: f32 = 96,
    rgb: u32 = 0xFFFFFF,
    prefix: []const u8 = "",
    end_text: []const u8 = "",
    background: bool = false,
    bg_rgb: u32 = 0x000000,
    bg_opacity: f32 = 0.6,
    bg_radius: f32 = 16,
    bg_padding: f32 = 24,
};

pub const Countdown = struct {
    duration_secs: u64 = 300,
    style: CountdownStyle = .{},
    auto_start: bool = false,
    auto_reset: bool = false,
};

pub const BrowserSource = struct {
    /// An http(s) URL or a local HTML file.
    url: []const u8 = "",
    width: u32 = 1920,
    height: u32 = 1080,
    fps: u32 = 30,
    css: []const u8 = "",
};

pub const ChatFeed = struct {
    size: f32 = 28,
    rgb: u32 = 0xFFFFFF,
    logos: bool = true,
    shadow: bool = true,
    bg_rgb: u32 = 0x000000,
    bg_opacity: f32 = 0.5,
    gap: f32 = 8,
};

/// The "Alerts" source: Twitch's subs, gifts, raids and cheers, one at a
/// time, as a card in the middle of its box.
pub const Alerts = struct {
    size: f32 = 36,
    rgb: u32 = 0xFFFFFF,
    accent_rgb: u32 = 0x9146FF,
    bg_rgb: u32 = 0x18181B,
    bg_opacity: f32 = 0.9,
};

pub const SourceKind = union(enum) {
    display: struct { display_id: u32 = 0, show_cursor: bool = true, uuid: ?[]const u8 = null },
    window: struct { window_id: u32 = 0, title: []const u8 = "" },
    camera: struct { device_id: []const u8 = "" },
    image: struct { path: []const u8 = "" },
    /// A video file; its audio is mixed in unless muted.
    video: struct { path: []const u8 = "", looping: bool = true, muted: bool = false },
    color: struct { rgb: u32 = 0x202020 },
    text: struct { text: []const u8 = "", size: f32 = 64, rgb: u32 = 0xFFFFFF },
    countdown: Countdown,
    /// The latest messages of the chats.
    chat_feed: ChatFeed,
    /// A web page (overlays, alerts), loaded only while seen.
    browser: BrowserSource,
    /// Twitch's alerts (`chat/alerts.zig`).
    alerts: Alerts,

    pub const Tag = std.meta.Tag(SourceKind);
};

pub const Source = struct {
    id: u64 = 0,
    name: []const u8 = "",
    kind: SourceKind = .{ .color = .{} },
    visible: bool = true,
    locked: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    opacity: f32 = 1,
    crop: Crop = .{},
    /// Its own box on the vertical canvas; null maps the main one.
    vertical: ?Layout = null,
    effects: Effects = .{},
};

pub const Scene = struct {
    id: u64 = 0,
    name: []const u8 = "",
    /// Paint order: the first is at the back.
    sources: []Source = &.{},
};

pub const Language = enum { en, es, vi };

/// myobs's color themes (`ui/theme.zig`).
pub const ThemeName = enum { studio, ocean, ember, forest, graphite, daylight };
/// The icons' stroke weight (`ui/icons.zig`).
pub const IconStyle = enum { light, regular, bold };

pub const UiSettings = struct {
    theme: ThemeName = .studio,
    icons: IconStyle = .regular,
    /// Null follows the system's languages.
    language: ?Language = null,
    hidden_canvases: []const Canvas = &.{},
};

/// The apps' client ids for signing in (not secrets: Twitch's is a public
/// client, Google's desktop secret is not confidential). Empty falls back
/// to the environment (`MYOBS_TWITCH_CLIENT_ID`, `MYOBS_YOUTUBE_CLIENT_ID`,
/// `MYOBS_YOUTUBE_CLIENT_SECRET`). The tokens are kept apart, in
/// `accounts.json`.
pub const AccountSettings = struct {
    twitch_client_id: []const u8 = "",
    youtube_client_id: []const u8 = "",
    youtube_client_secret: []const u8 = "",
    /// The Twitch channel whose chat is read; empty: the signed-in user's.
    twitch_channel: []const u8 = "",
    /// Connects the chat when a stream starts.
    chat_on_live: bool = true,
};

pub const Config = struct {
    video: VideoSettings = .{},
    vertical: VerticalSettings = .{},
    transition: TransitionSettings = .{},
    output: OutputSettings = .{},
    audio: AudioSettings = .{},
    destinations: []Destination = &.{},
    scenes: []Scene = &.{},
    active_scene: u64 = 0,
    ui: UiSettings = .{},
    accounts: AccountSettings = .{},
    check_updates: bool = true,
    last_version: []const u8 = "",
};
