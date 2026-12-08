//! ProjDesk's palette and metrics: one place for every colour, size and gap
//! the views use, so the app reads as a single designed surface.
//!
//! The named colours are module variables, not constants: a theme switch
//! assigns the whole set and every view picks it up on the next frame. Sizes
//! stay constant, because a theme changes colour, not layout.
const ui = @import("nanoui").ui;
const Color = ui.Color;

pub const ThemeId = enum { midnight, graphite, ocean, sand, mist };

pub const Theme = struct {
    id: ThemeId,
    name: []const u8,
    dark: bool,
    bg: Color,
    canvas: Color,
    panel: Color,
    panel_alt: Color,
    raised: Color,
    border: Color,
    border_soft: Color,
    card_border: Color,
    card_border_hover: Color,
    grid_dot: Color,
    text: Color,
    text_dim: Color,
    muted: Color,
    accent: Color,
    accent_dim: Color,
    danger: Color,
    danger_text: Color,
    success: Color,
    warn: Color,
};

const midnight = Theme{
    .id = .midnight,
    .name = "午夜",
    .dark = true,
    .bg = Color.hex(0x0E1014),
    .canvas = Color.hex(0x0B0D11),
    .panel = Color.hex(0x141821),
    .panel_alt = Color.hex(0x191E28),
    .raised = Color.hex(0x1F2531),
    .border = Color.hex(0x242B38),
    .border_soft = Color.hex(0x1C2230),
    .card_border = Color.hex(0x333D4F),
    .card_border_hover = Color.hex(0x465269),
    .grid_dot = Color.hex(0x1B2130),
    .text = Color.hex(0xE7EAF0),
    .text_dim = Color.hex(0xA6AEC0),
    .muted = Color.hex(0x8B93A7),
    .accent = Color.hex(0x6E8CFF),
    .accent_dim = Color.hex(0x2A3556),
    .danger = Color.hex(0xE5484D),
    .danger_text = Color.hex(0xF0666A),
    .success = Color.hex(0x3FBF7F),
    .warn = Color.hex(0xF0A93E),
};

const graphite = Theme{
    .id = .graphite,
    .name = "石墨",
    .dark = true,
    .bg = Color.hex(0x0F0F11),
    .canvas = Color.hex(0x0A0A0C),
    .panel = Color.hex(0x17171A),
    .panel_alt = Color.hex(0x1E1E22),
    .raised = Color.hex(0x26262B),
    .border = Color.hex(0x333338),
    .border_soft = Color.hex(0x232327),
    .card_border = Color.hex(0x3C3C43),
    .card_border_hover = Color.hex(0x4E4E58),
    .grid_dot = Color.hex(0x26262A),
    .text = Color.hex(0xF0EFEA),
    .text_dim = Color.hex(0xB3B2AC),
    .muted = Color.hex(0x8A8984),
    .accent = Color.hex(0xD9A05B),
    .accent_dim = Color.hex(0x3B2F22),
    .danger = Color.hex(0xE05252),
    .danger_text = Color.hex(0xEE7470),
    .success = Color.hex(0x6FAE7C),
    .warn = Color.hex(0xD9A14E),
};

const ocean = Theme{
    .id = .ocean,
    .name = "深海",
    .dark = true,
    .bg = Color.hex(0x071318),
    .canvas = Color.hex(0x041015),
    .panel = Color.hex(0x0C1D25),
    .panel_alt = Color.hex(0x10252E),
    .raised = Color.hex(0x153039),
    .border = Color.hex(0x1E3C47),
    .border_soft = Color.hex(0x14303A),
    .card_border = Color.hex(0x2A4B57),
    .card_border_hover = Color.hex(0x3B6570),
    .grid_dot = Color.hex(0x17313A),
    .text = Color.hex(0xE4F1F1),
    .text_dim = Color.hex(0xA4C1C5),
    .muted = Color.hex(0x7D9A9F),
    .accent = Color.hex(0x3BC4BF),
    .accent_dim = Color.hex(0x123E3E),
    .danger = Color.hex(0xDF5B5B),
    .danger_text = Color.hex(0xF17C7C),
    .success = Color.hex(0x55BF88),
    .warn = Color.hex(0xE0B05A),
};

const sand = Theme{
    .id = .sand,
    .name = "暖沙",
    .dark = false,
    .bg = Color.hex(0xECE4D7),
    .canvas = Color.hex(0xF4EFE5),
    .panel = Color.hex(0xE7DED0),
    .panel_alt = Color.hex(0xDFD5C4),
    .raised = Color.hex(0xF8F4EC),
    .border = Color.hex(0xD3C7B4),
    .border_soft = Color.hex(0xE0D7C8),
    .card_border = Color.hex(0xC7B9A3),
    .card_border_hover = Color.hex(0xB5A58C),
    .grid_dot = Color.hex(0xD9D0C1),
    .text = Color.hex(0x2B2822),
    .text_dim = Color.hex(0x5C554A),
    .muted = Color.hex(0x6C6457),
    .accent = Color.hex(0xB25E37),
    .accent_dim = Color.hex(0xEFD5C5),
    .danger = Color.hex(0xC3413D),
    .danger_text = Color.hex(0xA52F2C),
    .success = Color.hex(0x3E7651),
    .warn = Color.hex(0x9C621C),
};

const mist = Theme{
    .id = .mist,
    .name = "晨雾",
    .dark = false,
    .bg = Color.hex(0xE7EDF2),
    .canvas = Color.hex(0xF1F5F9),
    .panel = Color.hex(0xE1E8EE),
    .panel_alt = Color.hex(0xD8E1E9),
    .raised = Color.hex(0xF8FBFD),
    .border = Color.hex(0xC9D5E0),
    .border_soft = Color.hex(0xD9E2EB),
    .card_border = Color.hex(0xB8C6D4),
    .card_border_hover = Color.hex(0xA5B7C7),
    .grid_dot = Color.hex(0xD3DDE7),
    .text = Color.hex(0x1D2935),
    .text_dim = Color.hex(0x4F5F6F),
    .muted = Color.hex(0x68798A),
    .accent = Color.hex(0x3E6DD7),
    .accent_dim = Color.hex(0xD4E1FA),
    .danger = Color.hex(0xC24141),
    .danger_text = Color.hex(0xA62E2E),
    .success = Color.hex(0x2D7452),
    .warn = Color.hex(0x98621C),
};

pub const themes = [_]Theme{ midnight, graphite, ocean, sand, mist };

pub var current_theme: ThemeId = .midnight;

/// Window, panels and the canvas behind them.
pub var bg = midnight.bg;
pub var canvas = midnight.canvas;
pub var panel = midnight.panel;
pub var panel_alt = midnight.panel_alt;
pub var raised = midnight.raised;
pub var border = midnight.border;
pub var border_soft = midnight.border_soft;
/// The edge of a card. A little brighter than the shell's border: cards sit
/// on the canvas, not inside a panel, and a card must read as an object.
pub var card_border = midnight.card_border;
pub var card_border_hover = midnight.card_border_hover;
pub var grid_dot = midnight.grid_dot;

/// Type.
pub var text = midnight.text;
pub var text_dim = midnight.text_dim;
/// The muted tone is 11px in the smallest places (a card's due line),
/// so it is kept above 4.5:1 on every surface it lands on.
pub var muted = midnight.muted;
pub var accent = midnight.accent;
pub var accent_dim = midnight.accent_dim;
/// Fills (a delete button's background) need the saturated red; text on a dark
/// card needs the lighter one to stay legible at 11px.
pub var danger = midnight.danger;
pub var danger_text = midnight.danger_text;
pub var success = midnight.success;
pub var warn = midnight.warn;

pub fn theme(id: ThemeId) Theme {
    return themes[@backingInt(id)];
}

pub fn current() Theme {
    return theme(current_theme);
}

/// Installs a theme. Every view reads these variables as it draws, so the
/// next frame is already in the new colours.
pub fn applyTheme(id: ThemeId) void {
    const t = theme(id);
    current_theme = id;
    bg = t.bg;
    canvas = t.canvas;
    panel = t.panel;
    panel_alt = t.panel_alt;
    raised = t.raised;
    border = t.border;
    border_soft = t.border_soft;
    card_border = t.card_border;
    card_border_hover = t.card_border_hover;
    grid_dot = t.grid_dot;
    text = t.text;
    text_dim = t.text_dim;
    muted = t.muted;
    accent = t.accent;
    accent_dim = t.accent_dim;
    danger = t.danger;
    danger_text = t.danger_text;
    success = t.success;
    warn = t.warn;
}

/// Sizes of the shell.
/// The window's own title bar, drawn by `view_chrome` (the window runs with
/// `title_bar = .hidden`): the app and project on the left, the tool bar's
/// controls, and the window buttons on the right — one band, so no second row
/// is spent on a tool bar. 40 leaves the 30-point controls 5 points of air on
/// either side.
pub const title_bar_h: f32 = 40;
pub const sidebar_w: f32 = 248;
pub const inspector_w: f32 = 320;
pub const timeline_h: f32 = 168;
pub const timeline_folded_h: f32 = 36;

/// The mind map's cards. The column pitch leaves 92 points between a card's
/// right edge and the next card's left edge: room for a connector to leave
/// and arrive horizontally before it has to climb.
pub const node_w: f32 = 196;
pub const node_h: f32 = 56;
/// A file node is a tile, not a row: a large system icon over a wrapped
/// file name. Narrower and much taller than a card.
pub const file_w: f32 = 136;
pub const file_h: f32 = 144;
pub const node_gap_x: f32 = 288;
pub const node_gap_y: f32 = 76;
pub const node_pad_x: f32 = 64;

/// Radii.
pub const r_control: f32 = 8;
pub const r_card: f32 = 10;
pub const r_popover: f32 = 14;

/// Gaps and paddings.
pub const gap_xs: f32 = 4;
pub const gap_sm: f32 = 8;
pub const gap_md: f32 = 12;
pub const gap_lg: f32 = 16;
pub const gap_xl: f32 = 24;

/// Type sizes.
pub const size_body: f32 = 13;
pub const size_label: f32 = 11;
pub const size_node: f32 = 13;
pub const size_meta: f32 = 11;
pub const size_title: f32 = 14;
pub const size_big: f32 = 22;

/// A kind's colour, by index (see `model.Kind`).
pub fn kindColor(kind: usize) Color {
    const colors = [_]Color{ warn, Color.hex(0x7C6CF0), Color.hex(0x3E9BF0) };
    return colors[@min(kind, colors.len - 1)];
}
