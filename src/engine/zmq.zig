//! Just enough ZeroMQ (ZMTP 3.0, NULL security, a REQ socket) to send a
//! command to ffmpeg's `azmq` filter and read its answer: how volumes
//! change while the encoder runs. One connection per request, on the
//! loopback only.
const std = @import("std");
const Io = std.Io;

pub const Error = error{ BadGreeting, BadFrame, Refused, MessageTooLong };

/// A port nothing listens on now, for ffmpeg to bind. Another process
/// could take it first; the commands then fail and volumes stay.
pub fn freePort(io: Io) !u16 {
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try addr.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    return server.socket.address.getPort();
}

/// Sends `msg` (`volume@mic volume 0.50`) and returns the answer, in
/// `reply`: `0 Success` when ffmpeg took it.
pub fn request(io: Io, port: u16, msg: []const u8, reply: []u8) ![]const u8 {
    if (msg.len > 255) return error.MessageTooLong;
    const addr: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const stream = try addr.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    var rb: [512]u8 = undefined;
    var wb: [512]u8 = undefined;
    var r = stream.reader(io, &rb);
    var w = stream.writer(io, &wb);
    return exchange(&r.interface, &w.interface, msg, reply);
}

/// The conversation, on any reader and writer (the tests use buffers).
pub fn exchange(r: *Io.Reader, w: *Io.Writer, msg: []const u8, reply: []u8) ![]const u8 {
    // libzmq hangs up on anything sent before it has the whole greeting
    // and has answered with its own.
    try w.writeAll(&greeting);
    try w.flush();
    const g = try r.takeArray(64);
    if (g[0] != 0xff or g[9] != 0x7f or g[10] < 3) return error.BadGreeting;
    const ready_body = "\x05READY\x0bSocket-Type\x00\x00\x00\x03REQ";
    try w.writeAll(&.{ 0x04, ready_body.len });
    try w.writeAll(ready_body);
    // A REQ message: an empty delimiter, then the command.
    try w.writeAll(&.{ 0x01, 0x00, 0x00, @intCast(msg.len) });
    try w.writeAll(msg);
    try w.flush();

    // The peer's READY, then the answer's delimiter and body.
    var got_ready = false;
    var parts: u8 = 0;
    while (true) {
        const flags = try r.takeByte();
        // Long frames (flag 0x02) carry more than ffmpeg ever answers.
        if (flags & 0x02 != 0) return error.BadFrame;
        const len: usize = try r.takeByte();
        if (flags & 0x04 != 0) {
            const body = try r.take(len);
            if (body.len < 6 or !std.mem.eql(u8, body[0..6], "\x05READY")) return error.BadFrame;
            got_ready = true;
            continue;
        }
        if (!got_ready) return error.BadFrame;
        parts += 1;
        if (flags & 0x01 != 0) {
            // The delimiter (empty) comes first.
            if (len != 0 or parts != 1) return error.BadFrame;
            try r.discardAll(len);
            continue;
        }
        const n = @min(len, reply.len);
        try r.readSliceAll(reply[0..n]);
        try r.discardAll(len - n);
        if (!std.mem.startsWith(u8, reply[0..n], "0 ")) return error.Refused;
        return reply[0..n];
    }
}

/// Signature, version 3.0, the NULL mechanism, not a server, filler.
const greeting: [64]u8 = blk: {
    var g: [64]u8 = @splat(0);
    g[0] = 0xff;
    g[9] = 0x7f;
    g[10] = 3;
    g[11] = 0;
    @memcpy(g[12..16], "NULL");
    break :blk g;
};

test "a request and ffmpeg's answer" {
    // What ffmpeg's azmq (libzmq 4.3) sends back.
    const peer = [_]u8{ 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0x7f, 3, 1 } ++ "NULL".* ++ @as([48]u8, @splat(0)) ++
        [_]u8{ 0x04, 25 } ++ "\x05READY\x0bSocket-Type\x00\x00\x00\x03REP".* ++
        [_]u8{ 0x01, 0x00, 0x00, 9 } ++ "0 Success".*;
    var r: Io.Reader = .fixed(&peer);
    var out: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&out);
    var reply: [64]u8 = undefined;
    try std.testing.expectEqualStrings("0 Success", try exchange(&r, &w, "volume@mic volume 0.50", &reply));
    const sent = w.buffered();
    try std.testing.expectEqualSlices(u8, &greeting, sent[0..64]);
    try std.testing.expectEqual(@as(u8, 0x04), sent[64]);
    try std.testing.expect(std.mem.endsWith(u8, sent, "\x01\x00\x00\x16volume@mic volume 0.50"));

    // An unknown filter: ffmpeg says why.
    const refused = peer[0 .. peer.len - 13] ++ [_]u8{ 0x00, 19 } ++ "38 Function not imp".*;
    var r2: Io.Reader = .fixed(refused);
    var w2: Io.Writer = .fixed(&out);
    try std.testing.expectError(error.Refused, exchange(&r2, &w2, "x", &reply));
}
