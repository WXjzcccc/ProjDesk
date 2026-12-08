//! The thin strips between the panels, and the drag that sizes them.
//!
//! Split from the frame so the shell stays the layout it draws, and so the
//! measuring (where the press started, what the panel measured then) is
//! tested where it lives.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

/// The strip between two panels. Its visible line is one point; the strip
/// that takes the pointer is six, so it is draggable without hunting for a
/// hairline. `drag` does the actual measuring.
pub fn vertical(s: *State, c: *ui.Context, side: app.Resize) void {
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = 6 },
        .height = .fill,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    defer c.end();
    kit.emptyBox(c, .{ .width = .{ .px = 1 }, .height = .fill, .background = palette.border });
    if (it.hovered or s.resize == side) c.cursor = .resize_left_right;
    drag(s, c, side, it.pressed);
}

pub fn horizontal(s: *State, c: *ui.Context) void {
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 6 },
        .align_items = .center,
        .control = true,
    }, palette.raised);
    defer c.end();
    kit.emptyBox(c, .{ .width = .fill, .height = .{ .px = 1 }, .background = palette.border });
    if (it.hovered or s.resize == .timeline) c.cursor = .resize_up_down;
    drag(s, c, .timeline, it.pressed);
}

/// Starts a divider drag on a press, then follows the pointer until the
/// button is released. The panel's size at the press is the origin, so a
/// slow drag does not accumulate rounding.
fn drag(s: *State, c: *ui.Context, side: app.Resize, pressed: bool) void {
    const along = if (side == .timeline) c.input.mouse.y else c.input.mouse.x;
    if (pressed and s.resize == .none) {
        s.resize = side;
        s.resize_from = along;
        s.resize_start = switch (side) {
            .sidebar => s.sidebar_w,
            .inspector => s.inspector_w,
            .timeline => s.timeline_h,
            .none => 0,
        };
    }
    if (s.resize != side) return;
    if (!c.input.down) {
        s.resize = .none;
        return;
    }
    const delta = along - s.resize_from;
    switch (side) {
        .sidebar => {
            const hi = @max(@as(f32, 180), @min(@as(f32, 360), c.size.w - s.inspector_w - 360));
            s.sidebar_w = std.math.clamp(s.resize_start + delta, 180, hi);
        },
        .inspector => {
            // Dragging the right divider leftwards makes the inspector wider.
            const hi = @max(@as(f32, 240), @min(@as(f32, 420), c.size.w - s.sidebar_w - 360));
            s.inspector_w = std.math.clamp(s.resize_start - delta, 240, hi);
        },
        .timeline => {
            const hi = @max(@as(f32, 96), @min(@as(f32, 360), c.size.h - palette.title_bar_h - 160));
            s.timeline_h = std.math.clamp(s.resize_start - delta, 96, hi);
        },
        .none => {},
    }
    c.changed = true;
}
