//! The title bar's icon buttons: a glyph in a square, the action's name on
//! hover. The label stays in the tooltip, so a command that is used once a
//! session does not take a word's width of the bar.
const ui = @import("nanoui").ui;
const palette = @import("palette.zig");

const Tooltip = struct {
    delay: f32 = 0.35,
    background: ?ui.Color = null,
    border: ?ui.Color = null,
    text: ?ui.TextStyle = null,
};

fn ask(c: *ui.Context, index: u32, label: []const u8) void {
    ui.tooltip(c, index, label, .{
        .delay = 0.35,
        .background = palette.raised,
        .border = palette.border,
        .text = .{ .size = 11, .color = palette.text },
    });
}

/// A quiet icon button. Height is the button's box; width matches it, so the
/// bar reads as a row of equal squares. False when the press landed while
/// `enabled` is false.
pub fn iconButton(c: *ui.Context, icon: []const u8, label: []const u8, height: f32, enabled: bool) bool {
    return draw(c, icon, label, height, enabled, .quiet);
}

/// The one filled icon button on a surface: used for the command a session
/// starts with, so it is findable without reading the tooltip.
pub fn primaryIconButton(c: *ui.Context, icon: []const u8, label: []const u8, height: f32, enabled: bool) bool {
    return draw(c, icon, label, height, enabled, .primary);
}

const Variant = enum { quiet, primary };

fn draw(c: *ui.Context, icon: []const u8, label: []const u8, height: f32, enabled: bool, variant: Variant) bool {
    // The tooltip's argument is a node *index*, not the interaction's id.
    const index: u32 = @intCast(c.nodes.items.len);
    const primary = variant == .primary;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = height },
        .height = .{ .px = height },
        .radius = 7,
        .align_items = .center,
        .justify = .center,
        .control = true,
        .background = if (primary) palette.accent else null,
        .opacity = if (enabled) 1 else 0.4,
    }, if (primary) palette.accent.mix(ui.Color.white, 0.12) else palette.raised);
    {
        defer c.end();
        ui.icon(c, icon, .{
            .size = 14,
            .color = if (primary) ui.Color.white else if (enabled) palette.text_dim else palette.muted,
        });
        ask(c, index, label);
    }
    return enabled and it.clicked;
}
