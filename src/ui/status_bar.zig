//! The status bar under everything: whether this machine can encode, the
//! canvases being made, and the bitrate.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const ic = @import("icons.zig");
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const backend = @import("../engine/backend.zig");

pub fn view(a: *App, c: *ui.Context) void {
    const th = c.theme;
    const cfg = a.cfg();
    ui.row(c, .{ .width = .fill, .height = .{ .px = 28 }, .align_items = .center, .gap = 16, .padding = .xy(14, 0), .background = th.surface, .border = th.border });
    defer ui.end(c);
    const ready = backend.capabilities.encoder;
    item(c, if (ready) th.success else th.warning, if (ready) L.text(.encoderReady) else L.text(.encoderNone));
    ui.row(c, .{ .gap = 6, .align_items = .center });
    ui.icon(c, ic.n("monitor"), .{ .size = 12, .color = th.muted });
    ui.textf(c, .{ .size = 11, .color = th.muted, .mono = true }, "{d}×{d} · {d} fps", .{ cfg.video.width, cfg.video.height, cfg.video.fps });
    ui.end(c);
    if (cfg.vertical.enabled) {
        ui.row(c, .{ .gap = 6, .align_items = .center });
        ui.icon(c, ic.n("smartphone"), .{ .size = 12, .color = th.muted });
        ui.textf(c, .{ .size = 11, .color = th.muted, .mono = true }, "{d}×{d}", .{ cfg.vertical.width, cfg.vertical.height });
        ui.end(c);
    }
    ui.row(c, .{ .gap = 6, .align_items = .center });
    ui.icon(c, ic.n("gauge"), .{ .size = 12, .color = th.muted });
    ui.text(c, L.t(c, .kbps, .{ .n = cfg.output.video_bitrate_kbps }), .{ .size = 11, .color = th.muted, .mono = true });
    ui.end(c);
    ui.spacer(c);
    @import("update_view.zig").badge(a, c);
    ui.textf(c, .{ .size = 11, .color = th.muted }, "myobs {s}", .{@import("../app.zig").version});
}

/// A colored dot and a label.
fn item(c: *ui.Context, color: ui.Color, label: []const u8) void {
    ui.row(c, .{ .gap = 6, .align_items = .center });
    defer ui.end(c);
    ui.row(c, .{ .width = .{ .px = 7 }, .height = .{ .px = 7 }, .radius = 4, .background = color });
    ui.end(c);
    ui.text(c, label, .{ .size = 11, .color = c.theme.muted });
}
