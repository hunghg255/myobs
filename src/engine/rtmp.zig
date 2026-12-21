//! The RTMP publisher: handshake, connect, createStream, publish, media,
//! and an orderly close. It talks through a `std.Io.Reader` and
//! `std.Io.Writer`, so the same code runs over TCP, TLS (`rtmp_net.zig`)
//! or memory in tests. Ported from midulive's `src/engine/rtmp.rs`.
const std = @import("std");
const amf = @import("amf.zig");
const flv = @import("flv.zig");
const chunk = @import("rtmp_chunk.zig");

pub const out_chunk_size: u32 = 4096;

const connect_txn = 1;
const release_stream_txn = 2;
const fc_publish_txn = 3;
const create_stream_txn = 4;
const publish_txn = 5;

pub const Error = error{
    MissingKey,
    UnsupportedVersion,
    ServerClosed,
    Rejected,
    ServerClosedStream,
    PublishRejected,
    TooManyChannels,
    MessageTooLarge,
    OutOfMemory,
    ReadFailed,
    WriteFailed,
    EndOfStream,
};

pub const Client = struct {
    gpa: std.mem.Allocator,
    in: *std.Io.Reader,
    out: *std.Io.Writer,
    reader: chunk.ChunkReader,
    stream_id: u32 = 0,
    key: []const u8 = "",
    window: u32 = 2_500_000,
    bytes_in: u64 = 0,
    bytes_acked: u64 = 0,
    bytes_sent: u64 = 0,
    /// The last server status that ended a call, "code: description".
    last_status: [256]u8 = undefined,
    last_status_len: usize = 0,

    pub fn init(gpa: std.mem.Allocator, in: *std.Io.Reader, out: *std.Io.Writer) Client {
        return .{ .gpa = gpa, .in = in, .out = out, .reader = .init(gpa) };
    }

    pub fn deinit(c: *Client) void {
        c.reader.deinit();
    }

    pub fn lastStatus(c: *const Client) []const u8 {
        return c.last_status[0..c.last_status_len];
    }

    /// Handshake and publish: afterwards media may be sent. `seed` fills C1's
    /// random bytes (they have no cryptographic value in plain RTMP).
    pub fn publish(c: *Client, url: chunk.Url, key: []const u8, hevc: bool, seed: u64) Error!void {
        const k = std.mem.trim(u8, key, " \t\r\n");
        if (k.len == 0) return error.MissingKey;
        c.key = k;
        try c.handshake(seed);
        var size: [4]u8 = undefined;
        std.mem.writeInt(u32, &size, out_chunk_size, .big);
        try c.sendRaw(2, 1, 0, 0, &size);

        var props_buf: [5]amf.Prop = undefined;
        props_buf[0] = .{ .key = "app", .value = .str(url.app) };
        props_buf[1] = .{ .key = "type", .value = .str("nonprivate") };
        props_buf[2] = .{ .key = "flashVer", .value = .str("FMLE/3.0 (compatible; myobs)") };
        props_buf[3] = .{ .key = "tcUrl", .value = .str(url.tc_url) };
        props_buf[4] = .{ .key = "fourCcList", .value = .{ .strict_array = &.{.str("hvc1")} } };
        const props = props_buf[0..if (hevc) 5 else 4];
        try c.sendCommand(0, &.{ .str("connect"), .num(connect_txn), .{ .object = props } });
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        _ = try c.waitResult(arena.allocator(), connect_txn);

        try c.sendCommand(0, &.{ .str("releaseStream"), .num(release_stream_txn), .null, .str(k) });
        try c.sendCommand(0, &.{ .str("FCPublish"), .num(fc_publish_txn), .null, .str(k) });
        try c.sendCommand(0, &.{ .str("createStream"), .num(create_stream_txn), .null });
        const result = try c.waitResult(arena.allocator(), create_stream_txn);
        c.stream_id = if (result.len > 3) if (result[3].asF64()) |n| @intFromFloat(n) else 1 else 1;

        try c.sendCommand(c.stream_id, &.{ .str("publish"), .num(publish_txn), .null, .str(k), .str("live") });
        _ = try c.waitCommand(arena.allocator(), .publish_start, 0);
    }

    fn handshake(c: *Client, seed0: u64) Error!void {
        var c0c1: [1537]u8 = undefined;
        c0c1[0] = 3;
        @memset(c0c1[1..9], 0);
        var seed = seed0 | 1;
        for (c0c1[9..]) |*b| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            b.* = @truncate(seed);
        }
        try c.out.writeAll(&c0c1);
        try c.out.flush();
        const s0 = (try c.in.takeArray(1))[0];
        if (s0 != 3) return error.UnsupportedVersion;
        const s1 = try c.in.takeArray(1536);
        // C2 echoes S1.
        try c.out.writeAll(s1);
        try c.out.flush();
        _ = try c.in.take(1536); // S2
        c.bytes_in += 1 + 1536 * 2;
    }

    /// Sends a control message or command.
    fn sendRaw(c: *Client, csid: u8, type_id: u8, stream_id: u32, ts: u32, payload: []const u8) Error!void {
        try chunk.writeChunks(c.out, csid, type_id, stream_id, ts, payload, out_chunk_size);
        try c.out.flush();
        c.bytes_sent += payload.len;
    }

    fn sendCommand(c: *Client, stream_id: u32, values: []const amf.Value) Error!void {
        const body = try amf.encodeAll(c.gpa, values);
        defer c.gpa.free(body);
        try c.sendRaw(3, 20, stream_id, 0, body);
    }

    /// Sends one audio, video or metadata packet (buffered until `flush`).
    pub fn sendMedia(c: *Client, pkt: flv.MediaPacket) Error!void {
        const csid: u8 = switch (pkt.kind) {
            .audio => 4,
            .video => 6,
            .script => 5,
        };
        try chunk.writeChunks(c.out, csid, pkt.kind.tagType(), c.stream_id, pkt.ts_ms, pkt.data, out_chunk_size);
        c.bytes_sent += pkt.data.len;
    }

    pub fn flush(c: *Client) Error!void {
        try c.out.flush();
    }

    /// Answers a control message; returns a command's values, if it is one.
    fn handleControl(c: *Client, arena: std.mem.Allocator, msg: chunk.Message) Error!?[]amf.Value {
        switch (msg.type_id) {
            5 => if (msg.payload.len >= 4) {
                c.window = @max(std.mem.readInt(u32, msg.payload[0..4], .big), 1);
            },
            6 => {
                var w: [4]u8 = undefined;
                std.mem.writeInt(u32, &w, c.window, .big);
                try c.sendRaw(2, 5, 0, 0, &w);
            },
            4 => if (msg.payload.len >= 6 and msg.payload[0] == 0 and msg.payload[1] == 6) {
                // Ping → pong.
                const pong = [6]u8{ 0, 7, msg.payload[2], msg.payload[3], msg.payload[4], msg.payload[5] };
                try c.sendRaw(2, 4, 0, 0, &pong);
            },
            20 => return try amf.decodeAll(arena, msg.payload),
            17 => if (msg.payload.len > 0) return try amf.decodeAll(arena, msg.payload[1..]),
            else => {},
        }
        return null;
    }

    fn acknowledgeReceived(c: *Client) Error!void {
        if (c.bytes_in - c.bytes_acked < c.window) return;
        var ack: [4]u8 = undefined;
        std.mem.writeInt(u32, &ack, @truncate(c.bytes_in), .big);
        try c.sendRaw(2, 3, 0, 0, &ack);
        c.bytes_acked = c.bytes_in;
    }

    const Want = enum { result, publish_start };

    fn waitResult(c: *Client, arena: std.mem.Allocator, txn: f64) Error![]amf.Value {
        return c.waitCommand(arena, .result, txn);
    }

    fn waitCommand(c: *Client, arena: std.mem.Allocator, want: Want, txn: f64) Error![]amf.Value {
        while (true) {
            // Stops at the match: what came after it stays queued for the
            // next wait (a server may answer several calls in one read).
            while (try c.reader.next()) |msg| {
                defer c.gpa.free(msg.payload);
                const cmd = try c.handleControl(arena, msg) orelse continue;
                if (cmd.len == 0) continue;
                const name = cmd[0].asStr() orelse "";
                const cmd_txn = if (cmd.len > 1) cmd[1].asF64() else null;
                if (std.mem.eql(u8, name, "_error")) {
                    // releaseStream and FCPublish come from Flash Media Server;
                    // many servers lack them, and publishing needs neither.
                    if (cmd_txn == release_stream_txn or cmd_txn == fc_publish_txn) continue;
                    if (want == .result and cmd_txn == txn) {
                        c.noteStatus(cmd);
                        return error.Rejected;
                    }
                }
                chunk.checkFatalStatus(cmd) catch |e| {
                    c.noteStatus(cmd);
                    return e;
                };
                const matched = switch (want) {
                    .result => std.mem.eql(u8, name, "_result") and cmd_txn == txn,
                    .publish_start => if (chunk.statusCode(cmd)) |code| std.mem.eql(u8, code, "NetStream.Publish.Start") else false,
                };
                if (matched) {
                    try c.acknowledgeReceived();
                    return cmd;
                }
            }
            try c.acknowledgeReceived();
            try c.readMore();
        }
    }

    fn readMore(c: *Client) Error!void {
        c.in.fill(1) catch |e| return switch (e) {
            error.EndOfStream => error.ServerClosed,
            error.ReadFailed => error.ReadFailed,
        };
        const got = c.in.buffered();
        try c.reader.feed(got);
        c.bytes_in += got.len;
        c.in.tossBuffered();
    }

    fn noteStatus(c: *Client, cmd: []const amf.Value) void {
        c.last_status_len = chunk.describeStatus(cmd, &c.last_status).len;
    }

    /// Orderly close, best effort: what is queued goes first.
    pub fn close(c: *Client) void {
        c.out.flush() catch return;
        const sid = c.stream_id;
        c.sendCommand(sid, &.{ .str("FCUnpublish"), .num(6), .null, .str(c.key) }) catch return;
        c.sendCommand(sid, &.{ .str("deleteStream"), .num(7), .null, .num(sid) }) catch return;
    }
};

// ---------- Tests: a scripted server in memory ----------

const testing = std.testing;

fn serverCommand(w: *std.Io.Writer, stream_id: u32, values: []const amf.Value) !void {
    const body = try amf.encodeAll(testing.allocator, values);
    defer testing.allocator.free(body);
    try chunk.writeChunks(w, 3, 20, stream_id, 0, body, 128);
}

fn scriptedServer(publish_code: []const u8, level: []const u8) !std.Io.Writer.Allocating {
    var s: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer s.deinit();
    const w = &s.writer;
    try w.writeByte(3);
    try w.splatByteAll(0xAB, 1536 * 2);
    // A ping before the answer: the client must pong and go on.
    try chunk.writeChunks(w, 2, 4, 0, 0, &.{ 0, 6, 0, 0, 0, 42 }, 128);
    try serverCommand(w, 0, &.{ .str("_result"), .num(connect_txn), .null, .{ .object = &.{.{ .key = "code", .value = .str("NetConnection.Connect.Success") }} } });
    try serverCommand(w, 0, &.{ .str("_error"), .num(release_stream_txn), .null, .null });
    try serverCommand(w, 0, &.{ .str("_result"), .num(create_stream_txn), .null, .num(7) });
    try serverCommand(w, 7, &.{ .str("onStatus"), .num(0), .null, .{ .object = &.{
        .{ .key = "level", .value = .str(level) },
        .{ .key = "code", .value = .str(publish_code) },
    } } });
    return s;
}

test "publishes through a scripted server" {
    var server = try scriptedServer("NetStream.Publish.Start", "status");
    defer server.deinit();
    var in: std.Io.Reader = .fixed(server.written());
    var sent: std.Io.Writer.Allocating = .init(testing.allocator);
    defer sent.deinit();
    var c = Client.init(testing.allocator, &in, &sent.writer);
    defer c.deinit();
    var tc: [128]u8 = undefined;
    try c.publish(try chunk.parseUrl("rtmp://127.0.0.1/live", &tc), " abc ", false, 1);
    try testing.expectEqual(@as(u32, 7), c.stream_id);
    try c.sendMedia(flv.audioSequenceHeader());
    c.close();

    // What the client wrote: C0+C1, C2, then chunks a server can read.
    const out = sent.written();
    try testing.expectEqual(@as(u8, 3), out[0]);
    try testing.expectEqualSlices(u8, &@as([16]u8, @splat(0xAB)), out[1537..][0..16]);
    var r = chunk.ChunkReader.init(testing.allocator);
    defer r.deinit();
    try r.feed(out[1537 + 1536 ..]);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    var pong = false;
    while (try r.next()) |m| {
        defer testing.allocator.free(m.payload);
        if (m.type_id == 4 and m.payload[1] == 7) pong = m.payload[5] == 42;
        if (m.type_id == 20) {
            const v = try amf.decodeAll(arena.allocator(), m.payload);
            try names.append(arena.allocator(), try arena.allocator().dupe(u8, v[0].asStr().?));
        }
    }
    try testing.expect(pong);
    const want = [_][]const u8{ "connect", "releaseStream", "FCPublish", "createStream", "publish", "FCUnpublish", "deleteStream" };
    try testing.expectEqual(want.len, names.items.len);
    for (want, names.items) |a, b| try testing.expectEqualStrings(a, b);
}

test "a rejected key is reported" {
    var server = try scriptedServer("NetStream.Publish.BadName", "error");
    defer server.deinit();
    var in: std.Io.Reader = .fixed(server.written());
    var sent: std.Io.Writer.Allocating = .init(testing.allocator);
    defer sent.deinit();
    var c = Client.init(testing.allocator, &in, &sent.writer);
    defer c.deinit();
    var tc: [128]u8 = undefined;
    try testing.expectError(error.PublishRejected, c.publish(try chunk.parseUrl("rtmp://h/app", &tc), "k", false, 1));
    try testing.expectEqualStrings("NetStream.Publish.BadName", c.lastStatus());
    try testing.expectError(error.MissingKey, c.publish(try chunk.parseUrl("rtmp://h/app", &tc), "  ", false, 1));
}
