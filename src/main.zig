//! myobs: go live everywhere at once, a port of Midulive to Zig and myzig.
//! Based on Midulive by midudev (https://github.com/midudev/midulive).
//! Midulive: Copyright © 2026 Miguel Ángel Durán (midudev). GPL-3.0 with
//! additional terms: see NOTICE.md.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("app.zig").App;
const main_view = @import("ui/main_view.zig");
const i18n = @import("i18n.zig");
const icons = @import("ui/icons.zig");
const backend = @import("engine/backend.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const app = try myzig.App.create(init, .{ .name = "myobs" });
    defer app.destroy();

    var state = App.init(gpa, io);
    defer state.deinit();
    state.live.levels = &state.levels;
    state.live.chat = &state.hub.chat;
    const dir_path = try myzig.appPath(gpa, .config, "myobs");
    defer gpa.free(dir_path);
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    defer dir.close(io);
    state.dir = dir;
    state.profile.load(io, dir) catch |e| switch (e) {
        error.FileNotFound => {
            try state.profile.initDefault();
            state.commit();
        },
        else => {
            std.log.err("the profile could not be read ({s}); starting a new one", .{@errorName(e)});
            try state.profile.initDefault();
        },
    };
    state.env = init.environ_map;
    state.accounts.load(dir) catch |e| if (e != error.FileNotFound) std.log.warn("accounts.json could not be read ({s})", .{@errorName(e)});
    i18n.apply(gpa, state.profile.cfg.ui.language);
    icons.install();
    backend.detect(init.arena.allocator(), io, init.environ_map);

    _ = try app.newWindow(.{
        .title = "myobs",
        .width = 1360,
        .height = 860,
        .min_width = 960,
        .min_height = 640,
        .theme = @import("ui/theme.zig").theme(state.cfg().ui.theme),
        .content = .{ .view = .init(&state, main_view.view) },
    });
    try app.run();
}

test {
    _ = @import("engine/amf.zig");
    _ = @import("engine/flv.zig");
    _ = @import("engine/rtmp_chunk.zig");
    _ = @import("engine/rtmp.zig");
    _ = @import("engine/rtmp_net.zig");
    _ = @import("engine/session.zig");
    _ = @import("engine/flv_reader.zig");
    _ = @import("engine/ffmpeg.zig");
    _ = @import("engine/compositor.zig");
    _ = @import("engine/compositor_ref.zig");
    _ = @import("engine/output.zig");
    _ = @import("engine/rtmp_server.zig");
    _ = @import("engine/capture.zig");
    _ = @import("engine/plan.zig");
    _ = @import("engine/pipeline.zig");
    _ = @import("engine/pipeline_test.zig");
    _ = @import("engine/live.zig");
    _ = @import("engine/recorder.zig");
    _ = @import("engine/levels.zig");
    _ = @import("engine/audio_args.zig");
    _ = @import("engine/audio_monitor.zig");
    _ = @import("engine/zmq.zig");
    _ = @import("chat/commands.zig");
    _ = @import("engine/chat_feed.zig");
    _ = @import("engine/aux_audio.zig");
    _ = @import("engine/media_test.zig");
    _ = @import("chat/moderation.zig");
    _ = @import("accounts/twitch_mod.zig");
    _ = @import("engine/volume_control.zig");
    _ = @import("engine/voice.zig");
    _ = @import("config/geometry.zig");
    _ = @import("config/profile.zig");
    _ = @import("config/obs_import.zig");
    _ = @import("config/obs_files.zig");
    _ = @import("net/http.zig");
    _ = @import("accounts/oauth.zig");
    _ = @import("accounts/accounts_test.zig");
    _ = @import("chat/model.zig");
    _ = @import("chat/irc.zig");
    _ = @import("chat/emotes.zig");
    _ = @import("chat/pictures.zig");
    _ = @import("chat/badges.zig");
    _ = @import("chat/youtube_chat.zig");
    _ = @import("accounts/accounts.zig");
    _ = @import("accounts/jobs.zig");
    _ = @import("i18n.zig");
    _ = @import("ui/dialogs.zig");
    _ = @import("ui/tests.zig");
    _ = @import("ui/icons.zig");
    _ = @import("ui/theme.zig");
    _ = @import("ui/canvas_drag.zig");
    _ = @import("ui/chat_message.zig");
    _ = @import("ui/chat_tests.zig");
    _ = @import("ui/edit_tests.zig");
    _ = @import("config/history.zig");
}
