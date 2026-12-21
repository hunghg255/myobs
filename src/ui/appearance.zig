//! Settings → Appearance: the color theme, as swatch cards, and the
//! icons' weight. Both apply at once; the theme eases into place.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const App = @import("../app.zig").App;
const L = @import("../i18n.zig").L;
const theme = @import("theme.zig");
const ic = @import("icons.zig");
const caption = @import("dialogs.zig").caption;

const labels = std.enums.EnumArray(theme.Name, []const u8).init(.{
    .studio = "Studio",
    .ocean = "Ocean",
    .ember = "Ember",
    .forest = "Forest",
    .graphite = "Graphite",
    .daylight = "Daylight",
});

pub fn view(a: *App, c: *ui.Context) bool {
    var changed = false;
    caption(c, L.text(.colorTheme));
    // Three to a row.
    var i: usize = 0;
    while (i < theme.names.len) : (i += 3) {
        ui.row(c, .{ .gap = 8, .width = .fill });
        for (theme.names[i..@min(i + 3, theme.names.len)]) |n| if (card(c, n, a.cfg().ui.theme == n)) {
            a.cfg().ui.theme = n;
            a.theme.switchTo(theme.theme(n));
            changed = true;
        };
        ui.end(c);
    }

    caption(c, L.text(.iconStyle));
    var sel: usize = @intFromEnum(a.cfg().ui.icons);
    if (ui.segmented(c, &.{ L.text(.iconLight), L.text(.iconRegular), L.text(.iconBold) }, &sel)) {
        a.cfg().ui.icons = ic.styles[sel];
        ic.style = ic.styles[sel];
        c.changed = true;
        changed = true;
    }
    // What the weight looks like.
    ui.row(c, .{ .gap = 14, .padding = .xy(4, 6), .align_items = .center });
    inline for (.{ "radio", "monitor", "camera", "mic", "layers", "settings", "sparkles" }) |name| {
        ui.icon(c, ic.n(name), .{ .size = 20, .color = c.theme.text });
    }
    ui.end(c);
    return changed;
}

/// A theme's card: its background, surface and accent, and its name.
fn card(c: *ui.Context, n: theme.Name, selected: bool) bool {
    const sw = theme.swatch(n);
    const th = c.theme;
    const box = c.open(.{
        .direction = .column,
        .width = .{ .px = 142 },
        .gap = 6,
        .padding = .all(6),
        .radius = 10,
        .background = th.surface,
        .border = if (selected) th.accent else th.border,
        .border_width = if (selected) 2 else 1,
    }, @tagName(n));
    const it = c.interact(box, .{});
    {
        ui.row(c, .{ .width = .fill, .height = .{ .px = 44 }, .radius = 6, .background = sw[0], .padding = .all(6), .gap = 4, .align_items = .end, .clip = true });
        ui.row(c, .{ .width = .{ .px = 46 }, .height = .{ .px = 26 }, .radius = 4, .background = sw[1] });
        ui.end(c);
        ui.spacer(c);
        ui.row(c, .{ .width = .{ .px = 22 }, .height = .{ .px = 12 }, .radius = 6, .background = sw[2] });
        ui.end(c);
        ui.end(c);
        ui.row(c, .{ .gap = 6, .align_items = .center, .padding = .xy(2, 0) });
        ui.text(c, labels.get(n), .{ .size = 12, .weight = .medium });
        if (selected) {
            ui.spacer(c);
            ui.icon(c, ic.n("check"), .{ .size = 12, .color = th.accent });
        }
        ui.end(c);
    }
    c.end();
    return it.clicked;
}
