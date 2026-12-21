//! A "Chat" source in the stream: a thread draws the chat feed's view
//! offscreen with myzig's CPU renderer (`ui.Tester`) whenever the chat
//! changes, at most every `step_ms`, and publishes the frame to a slot for
//! the compositor. Messages that arrive meanwhile come in together, as in
//! midulive's `chat_feed.rs`.
const std = @import("std");
const Io = std.Io;
const myzig = @import("myzig");
const ui = myzig.ui;
const t = @import("../config/types.zig");
const model = @import("../chat/model.zig");
const Slot = @import("compositor.zig").Slot;
const view = @import("../ui/chat_feed_view.zig");

const step_ms = 250;

pub const Feed = struct {
    gpa: std.mem.Allocator,
    io: Io,
    id: u64,
    chat: *model.Chat,
    style: t.ChatFeed,
    slot: Slot,
    thread: std.Thread = undefined,
    stop: std.atomic.Value(bool) = .init(false),

    pub fn start(gpa: std.mem.Allocator, io: Io, id: u64, chat: *model.Chat, style: t.ChatFeed, w: u32, h: u32) !*Feed {
        const f = try gpa.create(Feed);
        errdefer gpa.destroy(f);
        f.* = .{ .gpa = gpa, .io = io, .id = id, .chat = chat, .style = style, .slot = try Slot.init(gpa, w, h) };
        errdefer f.slot.deinit(gpa);
        f.thread = try std.Thread.spawn(.{}, run, .{f});
        return f;
    }

    pub fn destroy(f: *Feed) void {
        f.stop.store(true, .release);
        f.thread.join();
        f.slot.deinit(f.gpa);
        f.gpa.destroy(f);
    }

    fn run(f: *Feed) void {
        var off: view.Offscreen = .{ .style = f.style };
        var tr: ui.Tester = undefined;
        tr.init(f.gpa, .init(&off, view.Offscreen.view), .{
            .width = @floatFromInt(f.slot.w),
            .height = @floatFromInt(f.slot.h),
            .scale = 1,
            .theme = ui.Theme.dark_theme,
        }) catch return;
        defer tr.deinit();
        const frame = f.gpa.alloc(u8, f.slot.pixels.len) catch return;
        defer f.gpa.free(frame);
        const on_white = f.gpa.alloc(u8, f.slot.pixels.len) catch return;
        defer f.gpa.free(on_white);
        var arena: std.heap.ArenaAllocator = .init(f.gpa);
        defer arena.deinit();
        // Drawn once at the start, empty or not, then on each change.
        var seen: ?u32 = null;
        while (!f.stop.load(.acquire)) {
            const v = f.chat.version.load(.acquire);
            if (seen == null or seen.? != v) {
                seen = v;
                _ = arena.reset(.retain_capacity);
                off.msgs = f.chat.latest(arena.allocator(), view.max_messages) catch &.{};
                // The window's background is left out (alpha 0). The CPU
                // renderer's frames are opaque all the same: drawn over
                // black and over white, the difference is the alpha.
                tr.theme.background = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
                tr.frame();
                tr.rasterize(frame);
                tr.theme.background = .{ .r = 1, .g = 1, .b = 1, .a = 0 };
                tr.rasterize(on_white);
                unblend(frame, on_white);
                f.slot.publish(f.io, frame);
            }
            Io.sleep(f.io, .fromMilliseconds(step_ms), .awake) catch {};
        }
    }
};

/// From the same BGRA frame drawn over black (`px`) and over white, the
/// RGBA with straight alpha that captures give, into `px`.
pub fn unblend(px: []u8, on_white: []const u8) void {
    var i: usize = 0;
    while (i + 4 <= px.len) : (i += 4) {
        // Over black a channel is c·a; over white c·a + (1 − a).
        const d: u32 = on_white[i + 1] -| px[i + 1];
        const a: u8 = @intCast(255 - @min(d, 255));
        const b = px[i];
        const g = px[i + 1];
        const r = px[i + 2];
        if (a == 0) {
            @memset(px[i..][0..4], 0);
            continue;
        }
        px[i] = unmul(r, a);
        px[i + 1] = unmul(g, a);
        px[i + 2] = unmul(b, a);
        px[i + 3] = a;
    }
}

fn unmul(c: u8, a: u8) u8 {
    return @intCast(@min(255, (@as(u32, c) * 255 + a / 2) / a));
}

test "alpha from a frame over black and over white" {
    // Red at half opacity, nothing, opaque blue (BGRA).
    var black = [_]u8{ 0, 0, 128, 255, 0, 0, 0, 255, 255, 0, 0, 255 };
    const white = [_]u8{ 127, 127, 255, 255, 255, 255, 255, 255, 255, 0, 0, 255 };
    unblend(&black, &white);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 128, 0, 0, 0, 0, 0, 0, 255, 255 }, &black);
}

test "the feed draws the chat's messages into its slot" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    @import("../ui/icons.zig").install();
    var chat: model.Chat = .init(gpa, io);
    defer chat.deinit();
    chat.push(.{ .source = .twitch, .author = "Ada", .text = "hello from the stream" });
    const f = try Feed.start(gpa, io, 1, &chat, .{}, 320, 300);
    defer f.destroy();
    var waited: u32 = 0;
    while (waited < 50) : (waited += 1) {
        f.slot.mutex.lockUncancelable(io);
        const frames = f.slot.frames;
        f.slot.mutex.unlock(io);
        if (frames > 0) break;
        try Io.sleep(io, .fromMilliseconds(50), .awake);
    }
    f.slot.mutex.lockUncancelable(io);
    defer f.slot.mutex.unlock(io);
    try std.testing.expect(f.slot.frames > 0);
    // The message's box is drawn at the bottom; the top stays clear.
    var drawn: usize = 0;
    var i: usize = 3;
    while (i < f.slot.pixels.len) : (i += 4) if (f.slot.pixels[i] > 0) {
        drawn += 1;
    };
    try std.testing.expect(drawn > 500);
    try std.testing.expectEqual(@as(u8, 0), f.slot.pixels[3]);
}
