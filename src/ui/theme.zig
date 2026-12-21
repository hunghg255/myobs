//! myobs's color themes: five dark studios and a light one, each a full
//! `ui.Theme`. A studio is dark by default: what is on the canvas should
//! stand out, not the chrome around it. Switching eases between them.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const Color = ui.Color;

pub const Name = @import("../config/types.zig").ThemeName;

pub const names = std.enums.values(Name);

const Spec = struct {
    dark: bool = true,
    background: u24,
    surface: u24,
    hover: u24,
    text: u24,
    muted: u24,
    border: u24,
    accent: u24,
    accent_text: u24 = 0xffffff,
    danger: u24 = 0xff4757,
    success: u24 = 0x2ed573,
    warning: u24 = 0xffa502,
};

const specs = std.enums.EnumArray(Name, Spec).init(.{
    // Electric violet on blue-black: the brand.
    .studio = .{ .background = 0x0b0d12, .surface = 0x141821, .hover = 0x1d2330, .text = 0xe8eaf0, .muted = 0x8a93a6, .border = 0x262c3a, .accent = 0x6d4aff },
    .ocean = .{ .background = 0x07131a, .surface = 0x0e1e27, .hover = 0x163140, .text = 0xe3f2f7, .muted = 0x7fa3b0, .border = 0x1f3b4a, .accent = 0x1fb6d0, .accent_text = 0x04161c },
    .ember = .{ .background = 0x120d0b, .surface = 0x1c1511, .hover = 0x2a1f18, .text = 0xf5ede6, .muted = 0xa8968a, .border = 0x35281f, .accent = 0xff7a1a, .accent_text = 0x1a0d03 },
    .forest = .{ .background = 0x0a120e, .surface = 0x111c16, .hover = 0x1a2b21, .text = 0xe6f2ea, .muted = 0x87a393, .border = 0x23392c, .accent = 0x2ecc71, .accent_text = 0x05170c },
    .graphite = .{ .background = 0x0e0e10, .surface = 0x18181b, .hover = 0x232327, .text = 0xf4f4f5, .muted = 0x9a9aa3, .border = 0x2a2a2f, .accent = 0xf4f4f5, .accent_text = 0x18181b },
    .daylight = .{ .dark = false, .background = 0xf5f6fa, .surface = 0xffffff, .hover = 0xeef0f6, .text = 0x14161c, .muted = 0x5f6677, .border = 0xe0e3eb, .accent = 0x5b3df5, .danger = 0xe5484d, .success = 0x1f9d55, .warning = 0xc76b00 },
});

/// The theme `n` names.
pub fn theme(n: Name) ui.Theme {
    const s = specs.get(n);
    const surface = Color.hex(s.surface);
    const accent = Color.hex(s.accent);
    return .{
        .dark = s.dark,
        .background = .hex(s.background),
        .surface = surface,
        .surface_hover = .hex(s.hover),
        .text = .hex(s.text),
        .muted = .hex(s.muted),
        .border = .hex(s.border),
        .accent = accent,
        .accent_hover = accent.mix(surface, 1.0 / 6.0),
        .accent_text = .hex(s.accent_text),
        .track = if (s.dark) Color.hex(s.border).mix(.hex(s.text), 0.08) else .hex(0xdce0ea),
        .knob = .white,
        .danger = .hex(s.danger),
        .success = .hex(s.success),
        .warning = .hex(s.warning),
        .ring = accent.mix(.hex(s.text), 0.3),
        .shadow = .{ .a = if (s.dark) 0.45 else 0.12 },
    };
}

/// A swatch's colors for the picker: background, surface, accent.
pub fn swatch(n: Name) [3]Color {
    const s = specs.get(n);
    return .{ .hex(s.background), .hex(s.surface), .hex(s.accent) };
}

test "every theme reads: text far from the surface, accent text on the accent" {
    for (names) |n| {
        const t = theme(n);
        try std.testing.expect(contrast(t.text, t.surface) >= 7);
        try std.testing.expect(contrast(t.muted, t.surface) >= 4.5);
        try std.testing.expect(contrast(t.accent_text, t.accent) >= 4.5);
    }
}

/// WCAG's contrast ratio.
fn contrast(a: Color, b: Color) f32 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

fn luminance(c: Color) f32 {
    const f = struct {
        fn lin(v: f32) f32 {
            return if (v <= 0.03928) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        }
    };
    return 0.2126 * f.lin(c.r) + 0.7152 * f.lin(c.g) + 0.0722 * f.lin(c.b);
}
