//! Small pieces every panel shares: the small text styles, the chips, the
//! compact segmented control, the invalid-date ring, the modal and the
//! zoom bar. Kept here so each view file only talks about its own content.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("palette.zig");

pub const Color = ui.Color;

/// `#RRGGBB` (the database stores type colours that way) to a colour.
pub fn parseHex(s: []const u8) Color {
    var text = s;
    if (text.len > 0 and text[0] == '#') text = text[1..];
    if (text.len != 6) return palette.muted;
    const v = std.fmt.parseInt(u24, text, 16) catch return palette.muted;
    return Color.hex(v);
}

/// A node's type colour, from the project's own `kinds` rows.
pub fn kindColor(doc: *const model.ProjectDoc, kind_id: i64) Color {
    return parseHex(doc.kindColor(kind_id));
}

/// One line of text that ends in an ellipsis when its box is too narrow:
/// wrapped text keeps at most a line, so long titles never spill.
pub fn text1(c: *ui.Context, str: []const u8, style: ui.TextStyle) void {
    var s = style;
    s.wrap = true;
    s.max_lines = 1;
    ui.text(c, str, s);
}

/// A panel heading: `项目`, `大纲`.
pub fn section(c: *ui.Context, title: []const u8) void {
    const box = ui.div(c).row().wFull().h(22).itemsCenter().gap(6).pt(6);
    defer box.end();
    ui.text(c, title, .{ .size = 11, .color = palette.muted, .tracking = 0.4 });
}

/// A label and value on one line, the label in a fixed column.
pub fn fieldLabel(c: *ui.Context, label: []const u8, width: f32) void {
    const box = ui.div(c).row().w(width).itemsCenter();
    defer box.end();
    ui.text(c, label, .{ .size = 11, .color = palette.muted });
}

/// One line of text in a table cell of a fixed width: an ellipsis instead of
/// a cut when it does not fit (a `wrap` text fills a row, so it needs a box
/// of its own).
pub fn textCell(c: *ui.Context, width: ui.Length, str: []const u8, style: ui.TextStyle) void {
    _ = c.open(.{ .direction = .column, .width = width, .align_items = .stretch, .clip = true }, null);
    defer c.end();
    text1(c, str, style);
}

/// A 6px dot of `color`.
pub fn dot(c: *ui.Context, color: Color, size: f32) void {
    emptyBox(c, .{ .width = .{ .px = size }, .height = .{ .px = size }, .radius = 1e4, .corner_circular = true, .background = color });
}

/// A box with nothing in it: opened and closed at once, so the siblings that
/// follow stay siblings (an unclosed `ui.div` would adopt them).
pub fn emptyBox(c: *ui.Context, style: ui.Style) void {
    _ = c.open(style, null);
    c.end();
}

/// The colour a newly added node type gets: the next of a small palette, so
/// a project's types stay distinguishable without asking for a colour.
pub fn nextKindColor(count: usize) []const u8 {
    const hexes = [_][]const u8{ "#F0A93E", "#7C6CF0", "#3E9BF0", "#3FBF7F", "#E5484D", "#8B93A7" };
    return hexes[count % hexes.len];
}

/// A rounded chip of text (a node's type).
pub fn chip(c: *ui.Context, label: []const u8, color: Color, size: f32) void {
    const box = ui.div(c).row().px(7).py(1).rounded(6).itemsCenter().bg(color.alpha(0.16));
    defer box.end();
    ui.text(c, label, .{ .size = size, .color = color, .weight = .medium });
}

pub const Button = struct {
    clicked: bool,
    hovered: bool,
};

/// A quiet icon button: the glyph in a square, the action's name on hover.
pub const iconButton = @import("icon.zig").iconButton;

/// The one filled icon button on a surface, for the primary command.
pub const primaryIconButton = @import("icon.zig").primaryIconButton;

/// A quiet text button: `＋ 节点`, `适应画布`. Height 30, 10px side padding.
pub fn ghostButton(c: *ui.Context, label: []const u8, height: f32, enabled: bool) Button {
    const base = ui.Style{
        .direction = .row,
        .padding = .xy(10, 0),
        .radius = 7,
        .height = .{ .px = height },
        .align_items = .center,
        .justify = .center,
        .control = true,
        .opacity = if (enabled) 1 else 0.4,
    };
    const it = ui.pressable(c, base, palette.raised);
    defer c.end();
    ui.text(c, label, .{ .size = 12, .color = palette.text_dim });
    var it2 = it;
    if (!enabled) {
        it2.clicked = false;
    }
    return .{ .clicked = it2.clicked, .hovered = it.hovered };
}

/// A quiet destructive button: red text, a red-tinted hover. Used on the
/// left of a dialog footer, beside the neutral decisions.
pub fn dangerButton(c: *ui.Context, label: []const u8, height: f32) Button {
    const base = ui.Style{
        .direction = .row,
        .padding = .xy(10, 0),
        .radius = 7,
        .height = .{ .px = height },
        .align_items = .center,
        .justify = .center,
        .control = true,
    };
    const it = ui.pressable(c, base, palette.danger.alpha(0.14));
    defer c.end();
    ui.text(c, label, .{ .size = 12, .color = palette.danger_text });
    return .{ .clicked = it.clicked, .hovered = it.hovered };
}

/// A filled button for the one primary action on a surface.
pub fn primaryButton(c: *ui.Context, label: []const u8, height: f32) Button {
    const base = ui.Style{
        .direction = .row,
        .padding = .xy(12, 0),
        .radius = 7,
        .height = .{ .px = height },
        .align_items = .center,
        .justify = .center,
        .control = true,
        .background = palette.accent,
    };
    const it = ui.pressable(c, base, palette.accent.mix(Color.white, 0.12));
    defer c.end();
    ui.text(c, label, .{ .size = 12, .color = Color.white, .weight = .medium });
    return .{ .clicked = it.clicked, .hovered = it.hovered };
}

pub const DialogChoice = enum { none, danger, cancel, confirm };
pub const DialogFooter = struct {
    /// The destructive action, on the far left, separated from the rest.
    danger: ?[]const u8 = null,
    cancel: ?[]const u8 = "取消",
    confirm: ?[]const u8 = null,
};

/// Every dialog's actions, in one order: **delete on the left**, then the
/// safe choices at the right with **cancel before confirm**. A footer with
/// no delete starts right-aligned with cancel.
pub fn dialogFooter(c: *ui.Context, opts: DialogFooter) DialogChoice {
    const row = ui.div(c).row().wFull().gap(8).itemsCenter().pt(4);
    defer row.end();
    var choice: DialogChoice = .none;
    if (opts.danger) |label| {
        if (dangerButton(c, label, 30).clicked) choice = .danger;
        ui.spacer(c);
    } else {
        ui.spacer(c);
    }
    if (opts.cancel) |label| {
        if (ghostButton(c, label, 30, true).clicked) choice = .cancel;
    }
    if (opts.confirm) |label| {
        if (primaryButton(c, label, 30).clicked) choice = .confirm;
    }
    return choice;
}

/// A row of choices as one control, each cell growing to share the width.
/// Returns the newly chosen index, or null.
pub fn segmented(c: *ui.Context, labels: []const []const u8, selected: usize, height: f32, width: ui.Length) ?usize {
    _ = c.open(.{
        .direction = .row,
        .width = width,
        .height = .{ .px = height },
        .padding = .all(2),
        .gap = 2,
        .radius = 8,
        .background = palette.panel_alt,
    }, null);
    defer c.end();
    var picked: ?usize = null;
    for (labels, 0..) |label, i| {
        const on = i == selected;
        const it = ui.pressable(c, .{
            .direction = .row,
            .grow = 1,
            .height = .fill,
            .radius = 6,
            .align_items = .center,
            .justify = .center,
            .control = true,
        }, palette.raised);
        defer c.end();
        if (it.clicked and !on) picked = i;
        // The selected fill is its own box so it can cross-fade: switching
        // groups eases the tint from one cell to the next instead of
        // snapping the highlight across.
        const fill = ui.motion.frame(c, .{
            .target = .{ .opacity = if (on) 1 else 0 },
            .transition = .{ .tween = .{ .duration = 0.16, .ease = .ease_out } },
        });
        _ = ui.div(c).absolute().sizeFull().rounded(6).bg(palette.accent_dim).motion(fill);
        c.end();
        // A truncating label keeps its natural width when it fits, so the
        // cell's `justify: center` really centres it; a `wrap` label fills
        // the cell and reads as left-aligned.
        ui.text(c, label, .{
            .size = 11,
            .color = if (on) palette.text else palette.text_dim,
            .weight = if (on) .semibold else .regular,
            .truncate = .ellipsis,
        });
    }
    return picked;
}

pub const Field = struct {
    res: ui.TextFieldResult,
    /// The field's own box, so a caller can mark it invalid.
    index: u32,
};

/// A field whose box the caller owns: no background or border of its own.
pub fn bareField(c: *ui.Context, buffer: *ui.TextBuffer, placeholder: []const u8, size: f32) Field {
    const index: u32 = @intCast(c.nodes.items.len);
    const res = ui.textField(c, buffer, .{
        .placeholder = placeholder,
        .width = .fill,
        .size = size,
        .bare = true,
        .placeholder_color = palette.muted,
    });
    return .{ .res = res, .index = index };
}

pub const DateField = struct {
    res: ui.TextFieldResult,
    /// The outer box, for anchoring the calendar under it.
    box: u32,
    /// The calendar glyph inside the field was pressed.
    calendar: bool,
};

/// One date field in the inspector. The box turns red when `valid` is false
/// (what the user typed is not a `YYYY-MM-DD` date yet). The calendar sits
/// *inside* the field by the right edge — no second control next to it.
pub fn dateField(c: *ui.Context, buffer: *ui.TextBuffer, placeholder: []const u8, valid: bool) DateField {
    const box = ui.div(c).row().grow().h(30).pl(8).pr(4).rounded(7).itemsCenter().borderW(1)
        .bg(palette.panel_alt)
        .border(if (valid) palette.border else palette.danger);
    defer box.end();
    var res: ui.TextFieldResult = undefined;
    {
        const field = ui.div(c).row().grow().hFull().itemsCenter();
        defer field.end();
        res = bareField(c, buffer, placeholder, 12).res;
    }
    const icon_index: u32 = @intCast(c.nodes.items.len);
    const icon = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = 20 },
        .height = .{ .px = 20 },
        .radius = 5,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    {
        defer c.end();
        // `日` is the calendar: a box with a rule through it, drawn from the
        // CJK face the UI already has. `▦` (the old mark) is in none of them,
        // and its fallback loaded 34 MB of fonts for one button.
        ui.text(c, "日", .{ .size = 11, .color = palette.muted });
        ui.tooltip(c, icon_index, "选择日期", .{
            .delay = 0.4,
            .background = palette.raised,
            .border = palette.border,
            .text = .{ .size = 11, .color = palette.text },
        });
    }
    return .{ .res = res, .box = box.index, .calendar = icon.clicked };
}

/// An empty state: one muted line and an optional action button.
pub fn empty(c: *ui.Context, message: []const u8, action: ?[]const u8) ?bool {
    const box_ = ui.div(c).column().wFull().grow().itemsCenter().justifyCenter().gap(10);
    defer box_.end();
    ui.text(c, message, .{ .size = 12, .color = palette.muted });
    if (action) |label| {
        return primaryButton(c, label, 28).clicked;
    }
    return null;
}

/// A modal over everything: dark backdrop, a card, a title, its detail and
/// two buttons. Returns which one was chosen.
pub const Choice = enum { none, primary, secondary };

pub fn modal(c: *ui.Context, title: []const u8, detail: []const u8, primary: []const u8, secondary: []const u8, danger: bool) Choice {
    // Escape closes every modal here, so no caller has to remember the
    // fallback (one of them did not, and its dialog could not be dismissed).
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) return .secondary;
    const backdrop = ui.div(c).fixed().sizeFull().bg(Color.black.alpha(0.55)).occlude().itemsCenter().justifyCenter();
    defer backdrop.end();
    const panel = ui.div(c).column().w(360).p(20).gap(12).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();
    ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = palette.text });
    if (detail.len > 0) {
        ui.text(c, detail, .{ .size = 12, .color = palette.text_dim, .wrap = true, .max_lines = 3 });
    }
    const row_ = ui.div(c).row().wFull().gap(8).itemsCenter().pt(4);
    defer row_.end();
    var choice: Choice = .none;
    // Same order as every other dialog: the destructive choice on the left,
    // then a spacer, then cancel, then the primary action on the right.
    if (danger) {
        if (filledDialogButton(c, primary, true)) choice = .primary;
        ui.spacer(c);
        if (secondary.len > 0 and ghostButton(c, secondary, 30, true).clicked) choice = .secondary;
    } else {
        ui.spacer(c);
        if (secondary.len > 0 and ghostButton(c, secondary, 30, true).clicked) choice = .secondary;
        if (filledDialogButton(c, primary, false)) choice = .primary;
    }
    return choice;
}

fn filledDialogButton(c: *ui.Context, label: []const u8, danger: bool) bool {
    const base = ui.Style{
        .direction = .row,
        .padding = .xy(14, 0),
        .radius = 7,
        .height = .{ .px = 30 },
        .align_items = .center,
        .justify = .center,
        .control = true,
        .background = if (danger) palette.danger else palette.accent,
    };
    const it = ui.pressable(c, base, if (danger) palette.danger.mix(Color.white, 0.12) else palette.accent.mix(Color.white, 0.12));
    defer c.end();
    ui.text(c, label, .{ .size = 12, .color = Color.white, .weight = .medium });
    return it.clicked;
}

/// The floating zoom control at the canvas's top right: `− 100% ＋ 适应`.
pub const ZoomAction = enum { none, out, in, fit, actual };

pub fn zoomBar(c: *ui.Context, zoom_percent: i32) ZoomAction {
    const box_ = ui.div(c).row().h(30).p(0).gap(0).rounded(8)
        .bg(palette.panel_alt).border(palette.border).itemsCenter().occlude();
    defer box_.end();
    var action: ZoomAction = .none;
    if (glyphButton(c, "−", 28).clicked) action = .out;
    // The percentage is a button: one click returns to 1:1, which is the
    // zoom most people want when they have zoomed themselves somewhere odd.
    if (ghostButton(c, zoomPercent(c, zoom_percent), 28, true).clicked) action = .actual;
    if (glyphButton(c, "＋", 28).clicked) action = .in;
    if (ghostButton(c, "适应", 28, true).clicked) action = .fit;
    return action;
}

fn zoomPercent(c: *ui.Context, pct: i32) []const u8 {
    return c.print("{d}%", .{pct});
}

fn glyphButton(c: *ui.Context, glyph: []const u8, size: f32) Button {
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = size },
        .height = .fill,
        .radius = 7,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    defer c.end();
    ui.text(c, glyph, .{ .size = 14, .color = palette.text_dim });
    return .{ .clicked = it.clicked, .hovered = it.hovered };
}

/// `2026-12-03` from a node's date text, or `—`.
pub fn dateOr(text: []const u8) []const u8 {
    return if (text.len == 10) text else "—";
}

/// A node's title, for a table row that only kept its id.
pub fn nodeTitle(doc: *const model.ProjectDoc, id: i64) []const u8 {
    return if (doc.findNode(id)) |n| n.title else "—";
}

/// `MM/DD` for a stamp of the form `YYYY-MM-DD HH:MM`.
pub fn shortStamp(stamp: []const u8) []const u8 {
    if (stamp.len >= 10) return stamp[5..10];
    return stamp;
}

/// Twelve dots round a circle, brightest at the head: no image, no shader,
/// just boxes turned by the clock.
/// Twelve dots round a circle, brightest at the head: no image, no shader,
/// just boxes turned by the clock. The caller asks for frames (`c.frameIn`)
/// while it is up, and the dots turn.
pub fn spinner(c: *ui.Context) void {
    const size: f32 = 34;
    const box_ = ui.div(c).w(size).h(size).center();
    defer box_.end();
    const t = @as(f32, @floatCast(c.time)) * 2.2;
    var i: usize = 0;
    while (i < 12) : (i += 1) {
        const phase = t - @as(f32, @floatFromInt(i)) * 0.24;
        // 1 at the head, fading round to 0.15 at the tail.
        const fade = 0.15 + 0.85 * @max(@as(f32, 0), @cos(phase));
        const angle = @as(f32, @floatFromInt(i)) * (std.math.pi / 6.0);
        const pip = ui.div(c).absolute()
            .offset(size / 2 - 2 + @cos(angle) * 12, size / 2 - 2 + @sin(angle) * 12)
            .w(4).h(4).roundedFull().bg(palette.accent.alpha(fade));
        pip.end();
    }
}
