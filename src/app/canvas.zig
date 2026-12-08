//! The canvas's view of the world: where the origin sits (pan), how far it is
//! zoomed, and the two framings the app offers.
//!
//! Two framings, because they answer different questions:
//! - The first frame has to be *readable*: a twelve-row tree fitted to the
//!   canvas's height would draw 5-point titles, so it fits the width and never
//!   goes below 78%.
//! - `适应画布` is the user asking to see the whole thing, so it may go down to
//!   the canvas's own minimum (35%) and shows every card at once.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const layout = @import("../canvas/layout.zig");
const app = @import("state.zig");
const State = app.State;

/// The canvas's box, or the one the shell would give it before the first
/// layout has run.
fn viewport(s: *const State) ui.Rect {
    if (s.viewport.w > 80) return s.viewport;
    return .{
        .x = s.sidebar_w,
        .y = palette.title_bar_h,
        .w = 1440 - s.sidebar_w - s.inspector_w,
        .h = 900 - palette.title_bar_h - s.timeline_h,
    };
}

/// `适应画布`: the whole tree, as small as it needs to be (down to 35%).
pub fn fitCanvas(s: *State) void {
    fitAt(s, 0.35);
}

/// The opening frame: the same fit, but never smaller than 78% so the cards
/// stay readable. `view_canvas` then pulls it to the tree's top.
pub fn fitReadable(s: *State) void {
    fitAt(s, 0.78);
}

fn fitAt(s: *State, min_zoom: f32) void {
    const bounds = layout.worldBounds(&s.doc) orelse return;
    const vp = viewport(s);
    const room_w = @max(vp.w - 96, 120);
    const room_h = @max(vp.h - 96, 120);
    const both = @min(room_w / @max(bounds.w, palette.node_w), room_h / @max(bounds.h, palette.node_h));
    const zoom = std.math.clamp(both, min_zoom, 1.05);
    var root_y = bounds.y + bounds.h / 2;
    for (s.doc.nodes.items) |n| {
        if (n.parent_id == null) {
            root_y = n.y + layout.nodeSize(&s.doc, n.id).h / 2;
            break;
        }
    }
    s.zoom = zoom;
    s.zoom_touched = true;
    s.pan = .{
        @max(24, (vp.w - bounds.w * zoom) / 2) - bounds.x * zoom,
        vp.h / 2 - root_y * zoom,
    };
    // Never past the tree's own ends.
    s.pan[1] = @min(s.pan[1], 32 - bounds.y * zoom);
    s.pan[1] = @max(s.pan[1], vp.h - 32 - (bounds.y + bounds.h) * zoom);
}

/// Scales about a window point, keeping the world point under it still.
pub fn setZoomAt(s: *State, factor: f32, anchor: [2]f32) void {
    const next = canvasView(s).zoomAt(.{ .x = anchor[0], .y = anchor[1] }, factor);
    s.zoom_touched = s.zoom_touched or next.zoom != s.zoom;
    s.zoom = next.zoom;
    s.pan = .{ next.pan.x, next.pan.y };
}

pub fn canvasView(s: *State) layout.View {
    return .{
        .origin = .{ .x = s.viewport.x, .y = s.viewport.y },
        .pan = .{ .x = s.pan[0], .y = s.pan[1] },
        .zoom = s.zoom,
    };
}
