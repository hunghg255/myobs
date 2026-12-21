//! The live pipeline of Linux and Windows: captures → compositor → the
//! ffmpeg encoder → FLV packets → every destination and the recording.
//! It runs while streaming or recording. After midulive's
//! `src/engine/core.rs`.
const std = @import("std");
const Io = std.Io;
const t = @import("../config/types.zig");
const geo = @import("../config/geometry.zig");
const flv = @import("flv.zig");
const flv_reader = @import("flv_reader.zig");
const ffmpeg = @import("ffmpeg.zig");
const comp = @import("compositor.zig");
const Capture = @import("capture.zig").Capture;
const chat_feed = @import("chat_feed.zig");
const Feed = chat_feed.Feed;

/// What a Chat or Alerts source draws; null for other sources, or when
/// the pipeline has no chat (tests).
fn feedContent(o: Options, kind: t.SourceKind) ?chat_feed.Content {
    return switch (kind) {
        .chat_feed => |st| .{ .chat = .{ .chat = o.chat orelse return null, .style = st } },
        .alerts => |st| .{ .alerts = .{ .queue = o.alerts orelse return null, .style = st } },
        else => null,
    };
}
const output = @import("output.zig");
const Recorder = @import("recorder.zig").Recorder;
const rec_encoder = @import("rec_encoder.zig");
const levels_mod = @import("levels.zig");
const zmq = @import("zmq.zig");
const audio_args = @import("audio_args.zig");
const volume_control = @import("volume_control.zig");
const plan_mod = @import("plan.zig");
pub const Plan = plan_mod.Plan;

pub const Options = struct {
    ffmpeg: []const u8,
    /// Live devices replaced by test patterns and silence (selftests).
    fake: bool = false,
    vaapi: bool = false,
    /// Where the meters' levels go; the encoder measures its inputs.
    levels: ?*levels_mod.Levels = null,
    /// ffmpeg has `azmq`: volumes and mutes change while it runs.
    live_volume: bool = false,
    /// The chat that "Chat" sources show; without it they stay empty.
    chat: ?*@import("../chat/model.zig").Chat = null,
    /// The alerts that "Alerts" sources show.
    alerts: ?*@import("../chat/alerts.zig").Queue = null,
};

pub const Pipeline = struct {
    gpa: std.mem.Allocator,
    io: Io,
    opts: Options,
    width: u32,
    height: u32,
    fps: u32,
    out: t.OutputSettings,
    encoder: std.process.Child,
    frame: []u8,
    // What is composited, replaced on a scene change.
    layers_mutex: Io.Mutex = .init,
    layers: std.ArrayList(comp.Layer) = .empty,
    captures: std.ArrayList(*Capture) = .empty,
    /// "Chat" sources, drawn offscreen.
    feeds: std.ArrayList(*Feed) = .empty,
    // Where packets go.
    sinks_mutex: Io.Mutex = .init,
    fanout: output.Fanout,
    recorder: ?Recorder = null,
    /// A recording at its own quality and codec, with the audio's tap.
    rec: ?*rec_encoder.RecEncoder = null,
    tap: ?*rec_encoder.Tap = null,
    /// Metadata and sequence headers, for sinks that join later.
    headers: std.ArrayList(flv.MediaPacket) = .empty,
    stop: std.atomic.Value(bool) = .init(false),
    frames: std.atomic.Value(u32) = .init(0),
    packets: std.atomic.Value(u32) = .init(0),
    compositor_thread: ?std.Thread = null,
    /// The frame a transition leaves, and how it goes (under layers_mutex).
    from: []u8 = &.{},
    transition: t.TransitionSettings = .{ .kind = .cut },
    transition_start_ns: i96 = 0,
    reader_thread: ?std.Thread = null,
    /// Reads the encoder's stderr: the meters' levels and its errors.
    stderr_thread: ?std.Thread = null,
    meter_inputs: audio_args.Inputs = .{ .first = 1 },
    /// The sound of video files, into the encoder.
    mixer: ?*@import("aux_audio.zig").Mixer = null,
    /// Sends volume changes to the encoder, with `live_volume`.
    control: ?volume_control.Control = null,

    pub fn start(gpa: std.mem.Allocator, io: Io, cfg: t.Config, plan: Plan, opts: Options) !*Pipeline {
        const p = try gpa.create(Pipeline);
        errdefer gpa.destroy(p);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var args: ffmpeg.Args = .{ .arena = arena.allocator() };
        var inputs: audio_args.Inputs = .{ .first = 1 };
        const port: ?u16 = if (opts.live_volume) zmq.freePort(io) catch null else null;
        const mixer = try @import("aux_audio.zig").Mixer.start(gpa, io);
        errdefer mixer.destroy();
        const tap: ?*rec_encoder.Tap = if (cfg.output.record_quality != .same_as_stream) try rec_encoder.Tap.start(gpa, io) else null;
        errdefer if (tap) |tp| tp.destroy();
        try ffmpeg.encoderArgs(&args, opts.ffmpeg, .{
            .width = plan.width,
            .height = plan.height,
            .fps = plan.fps,
            .out = cfg.output,
            .audio = cfg.audio,
            .os = ffmpeg.Os.native(),
            .tones = opts.fake,
            .vaapi = opts.vaapi,
            .meter_channels = &inputs,
            .control_port = port,
            .aux_port = mixer.port,
            .tap_port = if (tap) |tp| tp.in_port else null,
        });
        p.* = .{
            .gpa = gpa,
            .io = io,
            .opts = opts,
            .width = plan.width,
            .height = plan.height,
            .fps = plan.fps,
            .out = cfg.output,
            .encoder = undefined,
            .frame = try gpa.alloc(u8, @as(usize, plan.width) * plan.height * 4),
            .fanout = .{ .gpa = gpa },
            .meter_inputs = inputs,
            .mixer = mixer,
            .tap = tap,
        };
        errdefer gpa.free(p.frame);
        p.encoder = try std.process.spawn(io, .{
            .argv = args.list.items,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
            .create_no_window = true,
        });
        errdefer p.encoder.kill(io);
        if (port) |pt| if (inputs.len > 0) {
            var has: [2]bool = .{ false, false };
            for (inputs.slice()) |ch| has[@intFromEnum(ch)] = true;
            p.control = .init(io, pt, volume_control.state(cfg.audio), has);
            p.control.?.spawn() catch {
                p.control = null;
            };
        };
        errdefer if (p.control) |*c| c.deinit();
        p.stderr_thread = try std.Thread.spawn(.{}, readStderr, .{p});
        try p.setPlan(plan);
        p.reader_thread = try std.Thread.spawn(.{}, readPackets, .{p});
        p.compositor_thread = try std.Thread.spawn(.{}, compositeLoop, .{p});
        return p;
    }

    /// Stops everything: the encoder finishes what it has, then the
    /// destinations and the recording close.
    pub fn destroy(p: *Pipeline) void {
        if (p.control) |*c| c.deinit();
        p.stop.store(true, .release);
        if (p.compositor_thread) |th| th.join();
        if (p.encoder.stdin) |f| f.close(p.io);
        p.encoder.stdin = null;
        if (p.tap) |tp| tp.endInput();
        if (p.reader_thread) |th| th.join();
        // Its stderr closes as it exits.
        if (p.stderr_thread) |th| th.join();
        _ = p.encoder.wait(p.io) catch {};
        for (p.captures.items) |c| c.destroy();
        if (p.mixer) |m| m.destroy();
        p.captures.deinit(p.gpa);
        for (p.feeds.items) |f| f.destroy();
        p.feeds.deinit(p.gpa);
        p.layers.deinit(p.gpa);
        p.fanout.deinit();
        if (p.recorder) |*r| r.close(p.io);
        if (p.rec) |r| r.close();
        if (p.tap) |tp| tp.destroy();
        for (p.headers.items) |h| p.gpa.free(h.data);
        p.headers.deinit(p.gpa);
        p.gpa.free(p.frame);
        p.gpa.free(p.from);
        p.gpa.destroy(p);
    }

    /// Whether volumes and mutes change while the encoder runs.
    pub fn liveVolume(p: *const Pipeline) bool {
        return p.control != null;
    }

    /// The volumes and mutes from now on, where `liveVolume`.
    pub fn setAudio(p: *Pipeline, a: t.AudioSettings) void {
        if (p.control) |*c| c.set(volume_control.state(a));
    }

    fn readStderr(p: *Pipeline) void {
        const file = p.encoder.stderr orelse return;
        var none: levels_mod.Levels = .{};
        levels_mod.pump(p.io, file, .{ .levels = p.opts.levels orelse &none, .map = p.meter_inputs.slice() });
    }

    /// Composites `plan` from now on: captures of sources that stay are
    /// kept, new ones start, the others stop.
    pub fn setPlan(p: *Pipeline, plan: Plan) !void {
        return p.setPlanWith(plan, .{ .kind = .cut });
    }

    /// `setPlan`, going from what is on screen to the new plan through
    /// `transition` (a scene change).
    pub fn setPlanWith(p: *Pipeline, plan: Plan, transition: t.TransitionSettings) !void {
        if (transition.durationMs() > 0 and p.from.len == 0) p.from = try p.gpa.alloc(u8, p.frame.len);
        var next: std.ArrayList(*Capture) = .empty;
        defer next.deinit(p.gpa);
        var next_feeds: std.ArrayList(*Feed) = .empty;
        defer next_feeds.deinit(p.gpa);
        var layers: std.ArrayList(comp.Layer) = .empty;
        errdefer layers.deinit(p.gpa);
        for (plan.sources) |s| {
            var layer: comp.Layer = .{ .x = s.x, .y = s.y, .w = s.w, .h = s.h, .opacity = s.opacity };
            if (s.kind == .color) {
                layer.fill = s.kind.color.rgb;
            } else if (feedContent(p.opts, s.kind)) |content| {
                const f = p.takeFeed(s, content) orelse try Feed.start(p.gpa, p.io, s.id, content, s.w, s.h);
                try next_feeds.append(p.gpa, f);
                layer.slot = &f.slot;
            } else {
                const cap = p.takeCapture(s) orelse try Capture.start(p.gpa, p.io, p.opts.ffmpeg, s.id, s.kind, s.w, s.h, p.fps, s.crop, p.opts.fake, p.mixer) orelse continue;
                try next.append(p.gpa, cap);
                layer.slot = &cap.slot;
            }
            try layers.append(p.gpa, layer);
        }
        p.layers_mutex.lockUncancelable(p.io);
        if (transition.durationMs() > 0) {
            @memcpy(p.from, p.frame);
            p.transition = transition;
            p.transition_start_ns = Io.Clock.awake.now(p.io).nanoseconds;
        }
        std.mem.swap(std.ArrayList(comp.Layer), &p.layers, &layers);
        std.mem.swap(std.ArrayList(*Capture), &p.captures, &next);
        std.mem.swap(std.ArrayList(*Feed), &p.feeds, &next_feeds);
        p.layers_mutex.unlock(p.io);
        layers.deinit(p.gpa);
        // What is left in `next` now is the old captures no layer uses.
        for (next.items) |c| c.destroy();
        for (next_feeds.items) |f| f.destroy();
    }

    fn takeFeed(p: *Pipeline, s: plan_mod.Source, content: chat_feed.Content) ?*Feed {
        for (p.feeds.items, 0..) |f, i| {
            if (f.id == s.id and f.slot.w == s.w and f.slot.h == s.h and std.meta.eql(f.content, content)) {
                _ = p.feeds.swapRemove(i);
                return f;
            }
        }
        return null;
    }

    fn takeCapture(p: *Pipeline, s: plan_mod.Source) ?*Capture {
        for (p.captures.items, 0..) |c, i| {
            if (c.id == s.id and c.tag == s.kind and c.slot.w == s.w and c.slot.h == s.h and s.kind != .text) {
                _ = p.captures.swapRemove(i);
                return c;
            }
        }
        return null;
    }

    /// Starts sending to `d`, with the headers so far.
    pub fn addDestination(p: *Pipeline, d: t.Destination) !void {
        p.sinks_mutex.lockUncancelable(p.io);
        defer p.sinks_mutex.unlock(p.io);
        try p.fanout.add(p.io, d, p.out);
        const s = p.fanout.senders.items[p.fanout.senders.items.len - 1];
        for (p.headers.items) |h| s.push(h) catch {};
    }

    pub fn removeDestinations(p: *Pipeline) void {
        p.sinks_mutex.lockUncancelable(p.io);
        const old = p.fanout;
        p.fanout = .{ .gpa = p.gpa };
        p.sinks_mutex.unlock(p.io);
        var o = old;
        o.deinit();
    }

    /// Records into `dir`/`name`: MP4 when the name ends so (remuxed by
    /// ffmpeg), else FLV.
    pub fn startRecording(p: *Pipeline, dir: Io.Dir, name: []const u8) !void {
        p.sinks_mutex.lockUncancelable(p.io);
        defer p.sinks_mutex.unlock(p.io);
        if (p.recorder != null or p.rec != null) return;
        if (p.tap) |tp| {
            const hw: rec_encoder.Hardware = if (p.opts.vaapi) .vaapi else if (@import("builtin").os.tag == .windows) .mf else .none;
            p.rec = try rec_encoder.RecEncoder.start(p.gpa, p.io, p.opts.ffmpeg, .{
                .width = p.width,
                .height = p.height,
                .fps = p.fps,
                .out = p.out,
                .hardware = hw,
                .audio_port = tp.out_port,
                .name = name,
            }, dir, tp);
            return;
        }
        var r = try Recorder.open(p.gpa, p.io, dir, name, p.opts.ffmpeg);
        errdefer r.close(p.io);
        for (p.headers.items) |h| try r.write(h);
        p.recorder = r;
    }

    pub fn stopRecording(p: *Pipeline) void {
        p.sinks_mutex.lockUncancelable(p.io);
        defer p.sinks_mutex.unlock(p.io);
        if (p.recorder) |*r| r.close(p.io);
        p.recorder = null;
        if (p.rec) |r| r.close();
        p.rec = null;
    }

    pub fn status(p: *Pipeline, id: u64) ?@import("session.zig").DestState {
        p.sinks_mutex.lockUncancelable(p.io);
        defer p.sinks_mutex.unlock(p.io);
        return p.fanout.status(id);
    }

    fn compositeLoop(p: *Pipeline) void {
        var buf: [256 * 1024]u8 = undefined;
        var w = p.encoder.stdin.?.writerStreaming(p.io, &buf);
        const t0 = Io.Clock.awake.now(p.io);
        const frame_ns: i96 = @divTrunc(std.time.ns_per_s, p.fps);
        var n: u64 = 0;
        while (!p.stop.load(.acquire)) : (n += 1) {
            p.layers_mutex.lockUncancelable(p.io);
            comp.compose(p.io, p.frame, p.width, p.height, p.layers.items);
            p.applyTransition();
            p.layers_mutex.unlock(p.io);
            w.interface.writeAll(p.frame) catch return;
            w.interface.flush() catch return;
            if (p.tap != null) {
                p.sinks_mutex.lockUncancelable(p.io);
                if (p.rec) |r| r.offer(p.frame);
                p.sinks_mutex.unlock(p.io);
            }
            _ = p.frames.fetchAdd(1, .monotonic);
            // Paced by the clock: a late frame is not waited for.
            const due = t0.nanoseconds + @as(i96, @intCast(n + 1)) * frame_ns;
            const now = Io.Clock.awake.now(p.io).nanoseconds;
            if (due > now) Io.sleep(p.io, .fromNanoseconds(due - now), .awake) catch return;
        }
    }

    /// Mixes the frame a transition leaves into the one just composited.
    fn applyTransition(p: *Pipeline) void {
        const ms = p.transition.durationMs();
        if (ms == 0) return;
        const elapsed = Io.Clock.awake.now(p.io).nanoseconds - p.transition_start_ns;
        const total: i96 = @as(i96, ms) * std.time.ns_per_ms;
        if (elapsed >= total) {
            p.transition = .{ .kind = .cut };
            return;
        }
        const w: u32 = @intCast(@divTrunc(elapsed * 255, total));
        switch (p.transition.kind) {
            .cut => {},
            .fade => comp.crossfade(p.frame, p.from, w),
            // The old scene to black in the first half, black to the new
            // one in the second.
            .fade_to_black => if (w < 128) {
                @memcpy(p.frame, p.from);
                comp.dim(p.frame, 255 - w * 2);
            } else comp.dim(p.frame, (w - 128) * 2 + 1),
        }
    }

    fn readPackets(p: *Pipeline) void {
        var buf: [256 * 1024]u8 = undefined;
        var r = p.encoder.stdout.?.readerStreaming(p.io, &buf);
        var fr: flv_reader.Reader = .{ .gpa = p.gpa, .in = &r.interface };
        while (true) {
            const tag = (fr.next() catch return) orelse return;
            defer p.gpa.free(tag.data);
            var pkt = tag.packet();
            var meta: ?[]const u8 = null;
            defer if (meta) |m| p.gpa.free(m);
            if (pkt.kind == .script) {
                // RTMP wants `@setDataFrame` before `onMetaData`.
                const mp = flv.metadataPacket(p.gpa, .{
                    .width = p.width,
                    .height = p.height,
                    .fps = p.fps,
                    .video_kbps = p.out.video_bitrate_kbps,
                    .audio_kbps = p.out.audio_bitrate_kbps,
                }) catch continue;
                meta = mp.data;
                pkt = mp;
            }
            p.sinks_mutex.lockUncancelable(p.io);
            defer p.sinks_mutex.unlock(p.io);
            if (pkt.header) p.keepHeader(pkt) catch {};
            p.fanout.push(pkt);
            if (p.recorder) |*rec| rec.write(pkt) catch {
                rec.close(p.io);
                p.recorder = null;
            };
            _ = p.packets.fetchAdd(1, .monotonic);
        }
    }

    fn keepHeader(p: *Pipeline, pkt: flv.MediaPacket) !void {
        var copy = pkt;
        copy.data = try p.gpa.dupe(u8, pkt.data);
        for (p.headers.items) |*h| if (h.kind == pkt.kind) {
            p.gpa.free(h.data);
            h.* = copy;
            return;
        };
        try p.headers.append(p.gpa, copy);
    }
};
