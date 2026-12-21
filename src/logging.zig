//! The log: `std.log` lines go to stderr and, once `start` ran, to
//! `myobs.log` in the app's logs folder (`myzig.appPath(.logs)`:
//! `~/.local/state/myobs/logs`, `%LOCALAPPDATA%\myobs\Logs`,
//! `~/Library/Logs/myobs`). A line is formatted where
//! it is logged and queued; a background thread writes the queue, so a
//! thread that logs never waits on the disk. The queue is bounded: when
//! it is full, lines are dropped and counted. The file is rotated at
//! 2 MB, keeping one older file (`myobs.log.1`). After midulive's
//! `src/logging.rs`.
const std = @import("std");
const Io = std.Io;

pub const file_name = "myobs.log";
pub const old_name = "myobs.log.1";
pub const max_lines = 256;
pub const line_len = 512;

const Line = struct {
    len: u16 = 0,
    bytes: [line_len]u8 = undefined,
};

pub const Logger = struct {
    io: Io,
    dir: Io.Dir,
    rotate_at: u64 = 2 << 20,
    mutex: Io.Mutex = .init,
    cond: Io.Condition = .init,
    lines: [max_lines]Line = undefined,
    head: usize = 0,
    count: usize = 0,
    dropped: u32 = 0,
    stop: bool = false,
    thread: ?std.Thread = null,
    file: ?Io.File = null,
    size: u64 = 0,

    /// Queues one line (a newline is added); drops it when the queue is full.
    pub fn push(l: *Logger, text: []const u8) void {
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        if (l.count == max_lines) {
            l.dropped += 1;
            return;
        }
        const line = &l.lines[(l.head + l.count) % max_lines];
        const n: usize = @min(text.len, line_len - 1);
        @memcpy(line.bytes[0..n], text[0..n]);
        line.bytes[n] = '\n';
        line.len = @intCast(n + 1);
        l.count += 1;
        l.cond.signal(l.io);
    }

    pub fn spawn(l: *Logger) !void {
        l.thread = try std.Thread.spawn(.{}, run, .{l});
    }

    /// Writes what is queued, then stops the thread.
    pub fn deinit(l: *Logger) void {
        l.mutex.lockUncancelable(l.io);
        l.stop = true;
        l.cond.signal(l.io);
        l.mutex.unlock(l.io);
        if (l.thread) |th| th.join();
        l.thread = null;
        if (l.file) |f| f.close(l.io);
        l.file = null;
    }

    fn run(l: *Logger) void {
        var line: Line = .{};
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        while (true) {
            if (l.count > 0) {
                line = l.lines[l.head];
                l.head = (l.head + 1) % max_lines;
                l.count -= 1;
            } else if (l.dropped > 0) {
                // After the lines queued before them: those dropped came later.
                const s = std.fmt.bufPrint(&line.bytes, "({d} log lines dropped: the queue was full)\n", .{l.dropped}) catch unreachable;
                line.len = @intCast(s.len);
                l.dropped = 0;
            } else if (l.stop) {
                return;
            } else {
                l.cond.waitUncancelable(l.io, &l.mutex);
                continue;
            }
            l.mutex.unlock(l.io);
            l.write(line.bytes[0..line.len]);
            l.mutex.lockUncancelable(l.io);
        }
    }

    fn write(l: *Logger, bytes: []const u8) void {
        if (l.file != null and l.size + bytes.len > l.rotate_at) {
            l.file.?.close(l.io);
            l.file = null;
            l.dir.rename(file_name, l.dir, old_name, l.io) catch {};
        }
        if (l.file == null) {
            const f = l.dir.createFile(l.io, file_name, .{ .truncate = false }) catch return;
            l.file = f;
            l.size = f.length(l.io) catch 0;
        }
        l.file.?.writePositionalAll(l.io, bytes, l.size) catch return;
        l.size += bytes.len;
    }
};

var global: std.atomic.Value(?*Logger) = .init(null);
/// Lines go to stderr as well as the file (`--selftest` prints its own).
pub var to_stderr = true;
var storage: Logger = undefined;

/// Starts writing the log into the folder at `path` (made if missing).
/// Lines logged before go to stderr only.
pub fn start(io: Io, path: []const u8) !void {
    const logs = try Io.Dir.cwd().createDirPathOpen(io, path, .{});
    storage = .{ .io = io, .dir = logs };
    try storage.spawn();
    global.store(&storage, .release);
}

/// Writes what is queued and closes the file.
pub fn stop() void {
    const l = global.swap(null, .acq_rel) orelse return;
    l.deinit();
    l.dir.close(l.io);
}

/// `std.options.logFn`: stderr as usual, and the file once started.
pub fn logFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const l = global.load(.acquire);
    if (to_stderr or l == null) std.log.defaultLog(level, scope, format, args);
    const lg = l orelse return;
    var buf: [line_len]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    stamp(&w, Io.Clock.real.now(lg.io).toSeconds()) catch {};
    w.print(" {s}", .{comptime level.asText()}) catch {};
    if (scope != .default) w.print("({t})", .{scope}) catch {};
    w.writeAll(": ") catch {};
    w.print(format, args) catch {};
    lg.push(w.buffered());
}

/// `2026-12-21 06:51:03` (UTC).
pub fn stamp(w: *Io.Writer, secs: i64) !void {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(secs, 0)) };
    const day = es.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const ds = es.getDaySeconds();
    try w.print("{d}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{
        day.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    });
}

const testing = std.testing;

fn readLog(io: Io, dir: Io.Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(io, name, testing.allocator, .limited(1 << 20));
}

test "lines are written in order, and a full queue counts what it drops" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var l: Logger = .{ .io = io, .dir = tmp.dir };
    // No writer yet: the queue fills, then drops.
    for (0..max_lines + 5) |i| {
        var b: [16]u8 = undefined;
        l.push(std.fmt.bufPrint(&b, "line {d}", .{i}) catch unreachable);
    }
    try testing.expectEqual(@as(u32, 5), l.dropped);
    try l.spawn();
    l.deinit();
    const data = try readLog(io, tmp.dir, file_name);
    defer testing.allocator.free(data);
    try testing.expect(std.mem.startsWith(u8, data, "line 0\nline 1\n"));
    try testing.expect(std.mem.endsWith(u8, data, "line 255\n(5 log lines dropped: the queue was full)\n"));
}

test "the file is rotated, one older file kept" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var l: Logger = .{ .io = io, .dir = tmp.dir, .rotate_at = 100 };
    try l.spawn();
    for (0..12) |i| {
        var b: [32]u8 = undefined;
        l.push(std.fmt.bufPrint(&b, "line number {d:0>4}", .{i}) catch unreachable);
    }
    l.deinit();
    const cur = try readLog(io, tmp.dir, file_name);
    defer testing.allocator.free(cur);
    const old = try readLog(io, tmp.dir, old_name);
    defer testing.allocator.free(old);
    try testing.expect(cur.len <= 100 and old.len <= 100);
    try testing.expect(std.mem.endsWith(u8, cur, "line number 0011\n"));
    try testing.expect(std.mem.indexOf(u8, old, "line number") != null);
}

test "time stamps" {
    var b: [32]u8 = undefined;
    var w: Io.Writer = .fixed(&b);
    try stamp(&w, 1798000000);
    try testing.expectEqualStrings("2026-12-23 04:26:40", w.buffered());
}
