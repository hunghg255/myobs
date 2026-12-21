//! FLV tag bodies for RTMP and recordings: metadata, H.264/HEVC and AAC
//! packets, and Enhanced RTMP's multitrack video. Ported from midulive's
//! `src/engine/flv.rs`.
const std = @import("std");
const amf = @import("amf.zig");

pub const PacketKind = enum(u8) {
    audio = 8,
    video = 9,
    script = 18,

    pub fn tagType(k: PacketKind) u8 {
        return @intFromEnum(k);
    }
};

/// An encoded packet, sent as it is to every destination.
pub const MediaPacket = struct {
    kind: PacketKind,
    ts_ms: u32,
    /// The FLV tag body, the same bytes as the RTMP message's payload.
    data: []const u8,
    keyframe: bool = false,
    /// A sequence header (SPS/PPS, AudioSpecificConfig) or metadata.
    header: bool = false,
    /// The video track (Enhanced RTMP multitrack); 0 is the usual one. For
    /// audio, its rate (see `audioTrack`).
    track: u8 = 0,
};

pub const StreamInfo = struct {
    width: u32,
    height: u32,
    fps: u32,
    video_kbps: u32,
    audio_kbps: u32,
    hevc: bool = false,
};

pub const encoder_name = "myobs";

/// `@setDataFrame` + `onMetaData`, for RTMP.
pub fn metadataPacket(gpa: std.mem.Allocator, info: StreamInfo) !MediaPacket {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try amf.Value.str("@setDataFrame").encode(gpa, &body);
    try appendMetadata(gpa, &body, info);
    return .{ .kind = .script, .ts_ms = 0, .data = try body.toOwnedSlice(gpa), .header = true };
}

/// `onMetaData` and its array, without `@setDataFrame` (the FLV file form).
pub fn metadataBody(gpa: std.mem.Allocator, info: StreamInfo) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    try appendMetadata(gpa, &body, info);
    return body.toOwnedSlice(gpa);
}

fn appendMetadata(gpa: std.mem.Allocator, body: *std.ArrayList(u8), info: StreamInfo) !void {
    try amf.Value.str("onMetaData").encode(gpa, body);
    // HEVC is the FourCC 'hvc1' as a number (Enhanced RTMP).
    const codec: amf.Value = if (info.hevc) .num(std.mem.readInt(u32, "hvc1", .big)) else .num(7);
    const props = [_]amf.Prop{
        .{ .key = "duration", .value = .num(0) },
        .{ .key = "width", .value = .num(info.width) },
        .{ .key = "height", .value = .num(info.height) },
        .{ .key = "videodatarate", .value = .num(info.video_kbps) },
        .{ .key = "framerate", .value = .num(info.fps) },
        .{ .key = "videocodecid", .value = codec },
        .{ .key = "audiodatarate", .value = .num(info.audio_kbps) },
        .{ .key = "audiosamplerate", .value = .num(48000) },
        .{ .key = "audiosamplesize", .value = .num(16) },
        .{ .key = "stereo", .value = .{ .boolean = true } },
        .{ .key = "audiocodecid", .value = .num(10) },
        .{ .key = "encoder", .value = .str(encoder_name) },
    };
    try (amf.Value{ .ecma_array = &props }).encode(gpa, body);
}

// Enhanced RTMP's extended video header.
const ex_header: u8 = 0x80;
const keyframe_bits: u8 = 1 << 4;
const inter_frame_bits: u8 = 2 << 4;
const packet_sequence_start: u8 = 0;
const packet_coded_frames: u8 = 1;
/// Frames without a composition offset (no 3 bytes of CTS).
const packet_coded_frames_x: u8 = 3;
const packet_multitrack: u8 = 6;
const one_track: u8 = 0x00;

fn fourcc(hevc: bool) *const [4]u8 {
    return if (hevc) "hvc1" else "avc1";
}

/// The video sequence header. `config` is an AVCDecoderConfigurationRecord
/// or an HEVCDecoderConfigurationRecord.
pub fn videoSequenceHeader(gpa: std.mem.Allocator, config: []const u8, hevc: bool, track: u8) !MediaPacket {
    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(gpa);
    if (track > 0) {
        try body.appendSlice(gpa, &.{ ex_header | keyframe_bits | packet_multitrack, one_track | packet_sequence_start });
        try body.appendSlice(gpa, fourcc(hevc));
        try body.append(gpa, track);
    } else if (hevc) {
        try body.append(gpa, ex_header | keyframe_bits | packet_sequence_start);
        try body.appendSlice(gpa, "hvc1");
    } else {
        try body.appendSlice(gpa, &.{ 0x17, 0x00, 0, 0, 0 });
    }
    try body.appendSlice(gpa, config);
    return .{ .kind = .video, .ts_ms = 0, .data = try body.toOwnedSlice(gpa), .keyframe = true, .header = true, .track = track };
}

/// A video frame. `nalus` is AVCC/HVCC (4-byte length prefixes).
pub fn videoFrame(gpa: std.mem.Allocator, nalus: []const u8, keyframe: bool, ts_ms: u32, cts_ms: i32, hevc: bool, track: u8) !MediaPacket {
    if (nalus.len + 10 > 0xFF_FFFF) return error.FrameTooLarge;
    var body: std.ArrayList(u8) = try .initCapacity(gpa, nalus.len + 10);
    errdefer body.deinit(gpa);
    const frame_type = if (keyframe) keyframe_bits else inter_frame_bits;
    var cts: [4]u8 = undefined;
    std.mem.writeInt(i32, &cts, std.math.clamp(cts_ms, -0x80_0000, 0x7F_FFFF), .big);
    if (track > 0) {
        const packet = if (cts_ms == 0) packet_coded_frames_x else packet_coded_frames;
        try body.appendSlice(gpa, &.{ ex_header | frame_type | packet_multitrack, one_track | packet });
        try body.appendSlice(gpa, fourcc(hevc));
        try body.append(gpa, track);
        if (packet == packet_coded_frames) try body.appendSlice(gpa, cts[1..4]);
    } else if (hevc) {
        try body.append(gpa, ex_header | frame_type | packet_coded_frames);
        try body.appendSlice(gpa, "hvc1");
        try body.appendSlice(gpa, cts[1..4]);
    } else {
        try body.appendSlice(gpa, &.{ frame_type | 7, 0x01 });
        try body.appendSlice(gpa, cts[1..4]);
    }
    try body.appendSlice(gpa, nalus);
    return .{ .kind = .video, .ts_ms = ts_ms, .data = try body.toOwnedSlice(gpa), .keyframe = keyframe, .track = track };
}

/// AudioSpecificConfig of AAC-LC, 48 kHz, stereo.
pub const aac_lc_48k_stereo_asc = [2]u8{ 0x11, 0x90 };
const aac_lc_44k_stereo_asc = [2]u8{ 0x12, 0x10 };
const audio_header_48k = [_]u8{ 0xAF, 0x00 } ++ aac_lc_48k_stereo_asc;
const audio_header_44k = [_]u8{ 0xAF, 0x00 } ++ aac_lc_44k_stereo_asc;

pub fn audioSequenceHeader() MediaPacket {
    return .{ .kind = .audio, .ts_ms = 0, .data = &audio_header_48k, .header = true };
}

/// The mark (in `MediaPacket.track`) of audio packets at `rate` Hz: 0 at
/// 48 kHz, which nearly every destination and the recording take.
pub fn audioTrack(rate: u32) u8 {
    return @intFromBool(rate == 44_100);
}

/// Adapts a header (AAC or `onMetaData`, always at 48 kHz) to a destination
/// taking audio at `rate` Hz. A new body is allocated in `arena`.
pub fn headerAtRate(arena: std.mem.Allocator, pkt: MediaPacket, rate: u32) !MediaPacket {
    if (audioTrack(rate) == 0 or !pkt.header) return pkt;
    var out = pkt;
    switch (pkt.kind) {
        .video => {},
        .audio => out.data = &audio_header_44k,
        .script => {
            const values = try amf.decodeAll(arena, pkt.data);
            var body: std.ArrayList(u8) = .empty;
            for (values) |v| {
                var value = v;
                if (value == .ecma_array) {
                    const props = try arena.dupe(amf.Prop, value.ecma_array);
                    for (props) |*p| if (std.mem.eql(u8, p.key, "audiosamplerate")) {
                        p.value = .num(rate);
                    };
                    value = .{ .ecma_array = props };
                }
                try value.encode(arena, &body);
            }
            out.data = body.items;
        },
    }
    return out;
}

pub fn audioFrame(gpa: std.mem.Allocator, aac: []const u8, ts_ms: u32, track: u8) !MediaPacket {
    const body = try gpa.alloc(u8, aac.len + 2);
    body[0] = 0xAF;
    body[1] = 0x01;
    @memcpy(body[2..], aac);
    return .{ .kind = .audio, .ts_ms = ts_ms, .data = body, .track = track };
}

const testing = std.testing;

test "H.264 frame layout" {
    const a = testing.allocator;
    const k = try videoFrame(a, &.{ 0, 0, 0, 1, 0x65 }, true, 40, 0, false, 0);
    defer a.free(k.data);
    try testing.expectEqualSlices(u8, &.{ 0x17, 1, 0, 0, 0 }, k.data[0..5]);
    const p = try videoFrame(a, &.{ 0, 0, 0, 1, 0x41 }, false, 80, 33, false, 0);
    defer a.free(p.data);
    try testing.expectEqualSlices(u8, &.{ 0x27, 1, 0, 0, 33 }, p.data[0..5]);
}

test "Enhanced RTMP multitrack layout" {
    const a = testing.allocator;
    const config = [_]u8{ 1, 2, 3 };
    const h0 = try videoSequenceHeader(a, &config, false, 0);
    defer a.free(h0.data);
    try testing.expectEqualSlices(u8, &.{ 0x17, 0, 0, 0, 0 }, h0.data[0..5]);
    const h1 = try videoSequenceHeader(a, &config, true, 0);
    defer a.free(h1.data);
    try testing.expectEqualSlices(u8, &.{ 0x90, 'h', 'v', 'c', '1' }, h1.data[0..5]);
    const h2 = try videoSequenceHeader(a, &config, true, 2);
    defer a.free(h2.data);
    try testing.expectEqualSlices(u8, &.{ 0x96, 0x00, 'h', 'v', 'c', '1', 2, 1, 2, 3 }, h2.data);
    const fx = try videoFrame(a, &.{ 9, 9 }, false, 40, 0, false, 1);
    defer a.free(fx.data);
    try testing.expectEqualSlices(u8, &.{ 0xA6, 0x03, 'a', 'v', 'c', '1', 1, 9, 9 }, fx.data);
    const fc = try videoFrame(a, &.{7}, true, 40, 33, true, 3);
    defer a.free(fc.data);
    try testing.expectEqualSlices(u8, &.{ 0x96, 0x01, 'h', 'v', 'c', '1', 3, 0, 0, 33, 7 }, fc.data);
}

test "headers follow a 44.1 kHz destination" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = try metadataPacket(a, .{ .width = 1280, .height = 720, .fps = 30, .video_kbps = 4000, .audio_kbps = 160 });
    const at44 = try headerAtRate(a, meta, 44_100);
    const values = try amf.decodeAll(a, at44.data);
    try testing.expectEqualStrings("@setDataFrame", values[0].asStr().?);
    try testing.expectEqual(@as(f64, 44_100), values[2].get("audiosamplerate").?.asF64().?);
    try testing.expectEqualSlices(u8, &audio_header_44k, (try headerAtRate(a, audioSequenceHeader(), 44_100)).data);
    try testing.expectEqual(meta.data.ptr, (try headerAtRate(a, meta, 48_000)).data.ptr);
}
