//! RTMP's wire format: URLs, chunk headers, the incremental chunk reader
//! and the status of commands. No sockets here. Ported from midulive's
//! `src/engine/rtmp.rs`.
const std = @import("std");
const amf = @import("amf.zig");

pub const Url = struct {
    tls: bool,
    host: []const u8,
    port: u16,
    app: []const u8,
    /// `rtmp[s]://host:port/app`, in the buffer given to `parseUrl`.
    tc_url: []const u8,
};

pub const UrlError = error{ BadScheme, MissingServer, InvalidPort, NoSpaceLeft };

/// Parses `rtmp://host[:port]/app` or `rtmps://...`; `tc_buf` holds `tc_url`.
pub fn parseUrl(server: []const u8, tc_buf: []u8) UrlError!Url {
    const s = std.mem.trim(u8, server, " \t\r\n");
    var tls = false;
    var rest: []const u8 = undefined;
    if (std.mem.startsWith(u8, s, "rtmps://")) {
        tls = true;
        rest = s["rtmps://".len..];
    } else if (std.mem.startsWith(u8, s, "rtmp://")) {
        rest = s["rtmp://".len..];
    } else return error.BadScheme;
    const slash = std.mem.indexOfScalar(u8, rest, '/');
    const authority = if (slash) |i| rest[0..i] else rest;
    const path = if (slash) |i| rest[i + 1 ..] else "";
    if (authority.len == 0) return error.MissingServer;
    var host = authority;
    var port: u16 = if (tls) 443 else 1935;
    if (std.mem.lastIndexOfScalar(u8, authority, ':')) |i| {
        const p = authority[i + 1 ..];
        if (i > 0 and p.len > 0 and allDigits(p)) {
            host = authority[0..i];
            port = std.fmt.parseInt(u16, p, 10) catch return error.InvalidPort;
        }
    }
    const app = std.mem.trim(u8, path, "/");
    const tc = std.fmt.bufPrint(tc_buf, "{s}://{s}:{d}/{s}", .{ if (tls) "rtmps" else "rtmp", host, port, app }) catch
        return error.NoSpaceLeft;
    return .{ .tls = tls, .host = host, .port = port, .app = app, .tc_url = tc };
}

fn allDigits(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

pub const Message = struct {
    type_id: u8,
    stream_id: u32,
    timestamp: u32,
    /// Owned by the reader's allocator; the caller frees it.
    payload: []u8,
};

/// The header of a message's first chunk (type 0).
pub fn messageHeader(buf: *[16]u8, csid: u8, type_id: u8, stream_id: u32, timestamp: u32, len: usize) []const u8 {
    const extended = timestamp >= 0xFF_FFFF;
    const ts_field: u32 = if (extended) 0xFF_FFFF else timestamp;
    buf[0] = csid & 0x3F;
    std.mem.writeInt(u24, buf[1..4], @intCast(ts_field), .big);
    std.mem.writeInt(u24, buf[4..7], @intCast(len), .big);
    buf[7] = type_id;
    std.mem.writeInt(u32, buf[8..12], stream_id, .little);
    if (!extended) return buf[0..12];
    std.mem.writeInt(u32, buf[12..16], timestamp, .big);
    return buf[0..16];
}

/// The header of a continuation chunk (type 3).
pub fn continuationHeader(buf: *[5]u8, csid: u8, timestamp: u32) []const u8 {
    buf[0] = 0xC0 | (csid & 0x3F);
    if (timestamp < 0xFF_FFFF) return buf[0..1];
    std.mem.writeInt(u32, buf[1..5], timestamp, .big);
    return buf[0..5];
}

/// Writes a message as chunks of `chunk_size`, always with a type 0 header.
pub fn writeChunks(w: *std.Io.Writer, csid: u8, type_id: u8, stream_id: u32, timestamp: u32, payload: []const u8, chunk_size: usize) std.Io.Writer.Error!void {
    var hb: [16]u8 = undefined;
    try w.writeAll(messageHeader(&hb, csid, type_id, stream_id, timestamp, payload.len));
    var rest = payload;
    var first = true;
    while (first or rest.len > 0) {
        if (!first) {
            var cb: [5]u8 = undefined;
            try w.writeAll(continuationHeader(&cb, csid, timestamp));
        }
        first = false;
        const n = @min(rest.len, chunk_size);
        try w.writeAll(rest[0..n]);
        rest = rest[n..];
    }
}

const ChunkState = struct {
    ts_field: u32 = 0,
    timestamp: u32 = 0,
    length: usize = 0,
    type_id: u8 = 0,
    stream_id: u32 = 0,
    buf: std.ArrayList(u8) = .empty,
};

/// Incremental parser: feed it bytes, take complete messages.
pub const ChunkReader = struct {
    gpa: std.mem.Allocator,
    inbuf: std.ArrayList(u8) = .empty,
    pos: usize = 0,
    chunk_size: usize = 128,
    states: std.AutoHashMapUnmanaged(u32, ChunkState) = .empty,

    pub const Error = error{ TooManyChannels, MessageTooLarge, OutOfMemory };

    pub fn init(gpa: std.mem.Allocator) ChunkReader {
        return .{ .gpa = gpa };
    }

    pub fn deinit(r: *ChunkReader) void {
        var it = r.states.valueIterator();
        while (it.next()) |s| s.buf.deinit(r.gpa);
        r.states.deinit(r.gpa);
        r.inbuf.deinit(r.gpa);
    }

    pub fn feed(r: *ChunkReader, bytes: []const u8) error{OutOfMemory}!void {
        if (r.pos > 0) {
            const left = r.inbuf.items.len - r.pos;
            std.mem.copyForwards(u8, r.inbuf.items[0..left], r.inbuf.items[r.pos..]);
            r.inbuf.shrinkRetainingCapacity(left);
            r.pos = 0;
        }
        try r.inbuf.appendSlice(r.gpa, bytes);
    }

    /// The next complete message, or null until more bytes come.
    pub fn next(r: *ChunkReader) Error!?Message {
        while (true) {
            const step = try r.parseChunk(r.inbuf.items[r.pos..]) orelse return null;
            r.pos += step.used;
            if (step.msg) |msg| {
                if (msg.type_id == 1 and msg.payload.len >= 4) {
                    const size = std.mem.readInt(u32, msg.payload[0..4], .big) & 0x7FFF_FFFF;
                    r.chunk_size = @max(size, 1);
                }
                return msg;
            }
        }
    }

    const Step = struct { used: usize, msg: ?Message };

    fn parseChunk(r: *ChunkReader, data: []const u8) Error!?Step {
        if (data.len == 0) return null;
        const fmt: u2 = @intCast(data[0] >> 6);
        var csid: u32 = data[0] & 0x3F;
        var pos: usize = 1;
        if (csid == 0) {
            if (data.len < 2) return null;
            csid = 64 + @as(u32, data[1]);
            pos = 2;
        } else if (csid == 1) {
            if (data.len < 3) return null;
            csid = 64 + @as(u32, data[1]) + (@as(u32, data[2]) << 8);
            pos = 3;
        }
        const header_lens = [4]usize{ 11, 7, 3, 0 };
        const header_len = header_lens[fmt];
        if (data.len < pos + header_len) return null;
        const hdr = data[pos .. pos + header_len];
        pos += header_len;

        const prev = r.states.get(csid);
        if (prev == null and r.states.count() >= 64) return error.TooManyChannels;
        const p = prev orelse ChunkState{};
        var ts_field = p.ts_field;
        var length = p.length;
        var type_id = p.type_id;
        var stream_id = p.stream_id;
        var buffered = p.buf.items.len;
        if (fmt <= 2) ts_field = std.mem.readInt(u24, hdr[0..3], .big);
        if (fmt <= 1) {
            length = std.mem.readInt(u24, hdr[3..6], .big);
            type_id = hdr[6];
        }
        if (fmt == 0) {
            stream_id = std.mem.readInt(u32, hdr[7..11], .little);
            buffered = 0;
        }
        var ts_value = ts_field;
        if (ts_field == 0xFF_FFFF) {
            if (data.len < pos + 4) return null;
            ts_value = std.mem.readInt(u32, data[pos..][0..4], .big);
            pos += 4;
        }
        if (length > 4 * 1024 * 1024) return error.MessageTooLarge;
        const timestamp = switch (fmt) {
            0 => ts_value,
            1, 2 => p.timestamp +% ts_value,
            3 => p.timestamp,
        };
        const remaining = length -| buffered;
        const take = @min(remaining, r.chunk_size);
        if (data.len < pos + take) return null;
        const payload = data[pos .. pos + take];
        pos += take;

        const gop = try r.states.getOrPut(r.gpa, csid);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const st = gop.value_ptr;
        if (fmt == 0) st.buf.clearRetainingCapacity();
        st.ts_field = ts_field;
        st.timestamp = timestamp;
        st.length = length;
        st.type_id = type_id;
        st.stream_id = stream_id;
        try st.buf.appendSlice(r.gpa, payload);
        if (st.buf.items.len < length) return .{ .used = pos, .msg = null };
        const owned = try st.buf.toOwnedSlice(r.gpa);
        return .{ .used = pos, .msg = .{ .type_id = type_id, .stream_id = stream_id, .timestamp = timestamp, .payload = owned } };
    }
};

// ---------- Command status ----------

pub fn statusInfo(cmd: []const amf.Value) ?amf.Value {
    if (cmd.len == 0) return null;
    const name = cmd[0].asStr() orelse return null;
    if (!std.mem.eql(u8, name, "onStatus") and !std.mem.eql(u8, name, "_error")) return null;
    if (cmd.len <= 2) return null;
    for (cmd[2..]) |v| if (v == .object or v == .ecma_array) return v;
    return null;
}

pub fn statusCode(cmd: []const amf.Value) ?[]const u8 {
    const info = statusInfo(cmd) orelse return null;
    return (info.get("code") orelse return null).asStr();
}

/// "code: description", or "code", into `buf`.
pub fn describeStatus(cmd: []const amf.Value, buf: []u8) []const u8 {
    const info = statusInfo(cmd);
    const code = if (info) |i| (if (i.get("code")) |c| c.asStr() else null) else null;
    const desc = if (info) |i| (if (i.get("description")) |d| d.asStr() else null) else null;
    const d = desc orelse "";
    if (d.len == 0) return std.fmt.bufPrint(buf, "{s}", .{code orelse "error"}) catch buf;
    return std.fmt.bufPrint(buf, "{s}: {s}", .{ code orelse "error", d }) catch buf;
}

pub const StatusError = error{ ServerClosedStream, PublishRejected };

/// Whether a status (or `close`) means the server ended the stream.
pub fn checkFatalStatus(cmd: []const amf.Value) StatusError!void {
    if (cmd.len > 0) if (cmd[0].asStr()) |n| if (std.mem.eql(u8, n, "close")) return error.ServerClosedStream;
    const info = statusInfo(cmd) orelse return;
    const level = if (info.get("level")) |l| l.asStr() orelse "" else "";
    const code = if (info.get("code")) |c| c.asStr() orelse "" else "";
    if (std.mem.eql(u8, level, "error")) return error.PublishRejected;
    for ([_][]const u8{ "BadName", "Failed", "Rejected", "Denied", "Closed", "InvalidApp" }) |needle|
        if (std.mem.indexOf(u8, code, needle) != null) return error.PublishRejected;
}

const testing = std.testing;

test "parses URLs" {
    var buf: [256]u8 = undefined;
    const u = try parseUrl("rtmps://a.rtmps.youtube.com:443/live2", &buf);
    try testing.expect(u.tls);
    try testing.expectEqualStrings("a.rtmps.youtube.com", u.host);
    try testing.expectEqual(@as(u16, 443), u.port);
    try testing.expectEqualStrings("live2", u.app);
    const t = try parseUrl("rtmp://live.twitch.tv/app/", &buf);
    try testing.expect(!t.tls);
    try testing.expectEqual(@as(u16, 1935), t.port);
    try testing.expectEqualStrings("app", t.app);
    try testing.expectEqualStrings("rtmp://live.twitch.tv:1935/app", t.tc_url);
    try testing.expectEqualStrings("live/extra", (try parseUrl("rtmp://127.0.0.1:1936/live/extra", &buf)).app);
    try testing.expectError(error.BadScheme, parseUrl("http://example.com/x", &buf));
    try testing.expectError(error.MissingServer, parseUrl("rtmp:///app", &buf));
}

fn roundtrip(ts: u32, len: usize, out_chunk: usize, feed_step: usize) !void {
    const a = testing.allocator;
    const payload = try a.alloc(u8, len);
    defer a.free(payload);
    for (payload, 0..) |*b, i| b.* = @truncate(i * 7);
    var wire: std.Io.Writer.Allocating = .init(a);
    defer wire.deinit();
    var size: [4]u8 = undefined;
    std.mem.writeInt(u32, &size, @intCast(out_chunk), .big);
    try writeChunks(&wire.writer, 2, 1, 0, 0, &size, 128);
    try writeChunks(&wire.writer, 6, 9, 1, ts, payload, out_chunk);
    var r = ChunkReader.init(a);
    defer r.deinit();
    var got: usize = 0;
    const bytes = wire.written();
    var i: usize = 0;
    while (i < bytes.len) : (i += feed_step) {
        try r.feed(bytes[i..@min(bytes.len, i + feed_step)]);
        while (try r.next()) |m| {
            defer a.free(m.payload);
            got += 1;
            if (got == 2) {
                try testing.expectEqual(@as(u8, 9), m.type_id);
                try testing.expectEqual(@as(u32, 1), m.stream_id);
                try testing.expectEqual(ts, m.timestamp);
                try testing.expectEqualSlices(u8, payload, m.payload);
            }
        }
    }
    try testing.expectEqual(@as(usize, 2), got);
}

test "chunk round trip" {
    try roundtrip(40, 10_000, 4096, 1);
    try roundtrip(40, 10_000, 4096, 777);
    try roundtrip(0, 0, 4096, 5);
    try roundtrip(5, 4096, 4096, 4096);
}

test "chunk round trip with extended timestamps" {
    // Over 4.6 hours of streaming: extended timestamps in every chunk.
    try roundtrip(0x0100_0000 + 123, 9_000, 4096, 13);
    try roundtrip(0xFF_FFFF, 300, 128, 3);
}

test "detects fatal status" {
    const bad = [_]amf.Value{ .str("onStatus"), .num(0), .null, .{ .object = &.{
        .{ .key = "level", .value = .str("error") },
        .{ .key = "code", .value = .str("NetStream.Publish.BadName") },
        .{ .key = "description", .value = .str("bad key") },
    } } };
    try testing.expectError(error.PublishRejected, checkFatalStatus(&bad));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("NetStream.Publish.BadName: bad key", describeStatus(&bad, &buf));
    const ok = [_]amf.Value{ .str("onStatus"), .num(0), .null, .{ .object = &.{
        .{ .key = "level", .value = .str("status") },
        .{ .key = "code", .value = .str("NetStream.Publish.Start") },
    } } };
    try checkFatalStatus(&ok);
    try testing.expectEqualStrings("NetStream.Publish.Start", statusCode(&ok).?);
}
