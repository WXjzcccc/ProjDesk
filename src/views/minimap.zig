//! The canvas minimap: the whole world at a glance, with the viewport drawn
//! on top. A click jumps the camera there; dragging carries the viewport,
//! which is the fastest way back when a project outgrows one screen.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const layout = @import("../canvas/layout.zig");
const State = app.State;

pub const w: f32 = 148;
pub const h: f32 = 96;
const margin: f32 = 12;
const inner_pad: f32 = 7;

/// Where the map sits: the canvas's bottom right, clear of the zoom bar at
/// the top right.
pub fn rectFor(viewport: ui.Rect) ui.Rect {
    return .{
        .x = viewport.x + viewport.w - w - margin,
        .y = viewport.y + viewport.h - h - margin,
        .w = w,
        .h = h,
    };
}

const Inner = struct { x: f32, y: f32, w: f32, h: f32, scale: f32 };

fn innerFor(bounds: ui.Rect) Inner {
    const iw = w - 2 * inner_pad;
    const ih = h - 2 * inner_pad;
    const scale = @min(iw / @max(bounds.w, 1), ih / @max(bounds.h, 1));
    return .{
        .x = inner_pad + (iw - bounds.w * scale) / 2,
        .y = inner_pad + (ih - bounds.h * scale) / 2,
        .w = iw,
        .h = ih,
        .scale = scale,
    };
}

fn project(bounds: ui.Rect, inner: Inner, world: layout.Vec2) layout.Vec2 {
    return .{
        .x = inner.x + (world.x - bounds.x) * inner.scale,
        .y = inner.y + (world.y - bounds.y) * inner.scale,
    };
}

fn unproject(bounds: ui.Rect, inner: Inner, at: layout.Vec2) layout.Vec2 {
    return .{
        .x = bounds.x + (at.x - inner.x) / @max(inner.scale, 0.0001),
        .y = bounds.y + (at.y - inner.y) / @max(inner.scale, 0.0001),
    };
}

pub fn draw(s: *State, c: *ui.Context, viewport: ui.Rect, view: layout.View) void {
    const bounds = layout.worldBounds(&s.doc) orelse return;
    const inner = innerFor(bounds);

    // The layout places the map at the canvas's bottom-right (a full-size
    // layer with the plate at its end): an offset read from the cached canvas
    // rect would use the previous frame's size and jump on the next one.
    const layer = ui.div(c).absolute().offset(0, 0).wFull().hFull()
        .column().justifyEnd().itemsEnd().p(margin);
    defer layer.end();
    const plate = ui.div(c)
        .w(w)
        .h(h)
        .rounded(10)
        .bg(palette.panel.alpha(0.94))
        .border(palette.card_border)
        .shadow(.{ .color = ui.Color.black.alpha(0.35), .blur = 18, .y = 5 })
        .occlude()
        .clip();
    defer plate.end();
    const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });

    for (s.doc.nodes.items) |n| {
        const size = layout.nodeSize(&s.doc, n.id);
        const a = project(bounds, inner, .{ .x = n.x, .y = n.y });
        const b = project(bounds, inner, .{ .x = n.x + size.w, .y = n.y + size.h });
        const r = ui.Rect{
            .x = a.x,
            .y = a.y,
            .w = @max(2, b.x - a.x),
            .h = @max(2, b.y - a.y),
        };
        const color = kit.kindColor(&s.doc, n.kind_id);
        cv.rect(r, if (s.doc.isOverdue(n, s.today)) palette.danger_text else color, 1);
    }

    // The window onto the world. A viewport larger than the world is clamped
    // to the map's edge rather than drawn outside it.
    const frame = viewRect(bounds, inner, view, viewport);
    const dragging = switch (s.drag) {
        .minimap => true,
        else => false,
    };
    cv.rect(frame, palette.accent.alpha(if (dragging) 0.18 else 0.10), 3);
    cv.rect(frame, palette.accent.alpha(if (dragging) 1.0 else 0.78), if (dragging) 2 else 1);
}

/// The viewport's rectangle in the map's own points.
fn viewRect(bounds: ui.Rect, inner: Inner, view: layout.View, viewport: ui.Rect) ui.Rect {
    const top_left = view.toWorld(view.origin);
    const bottom_right = view.toWorld(.{ .x = view.origin.x + viewport.w, .y = view.origin.y + viewport.h });
    const a = project(bounds, inner, top_left);
    const b = project(bounds, inner, bottom_right);
    const x0 = std.math.clamp(@min(a.x, b.x), 0, w);
    const y0 = std.math.clamp(@min(a.y, b.y), 0, h);
    const x1 = std.math.clamp(@max(a.x, b.x), 0, w);
    const y1 = std.math.clamp(@max(a.y, b.y), 0, h);
    return .{ .x = x0, .y = y0, .w = @max(2, x1 - x0), .h = @max(2, y1 - y0) };
}

/// The world point under a screen point on the map. Points beyond the map's
/// edge clamp to that edge, so a wild drag cannot fling the camera away.
fn worldAt(bounds: ui.Rect, inner: Inner, map: ui.Rect, pointer: layout.Vec2) layout.Vec2 {
    return unproject(bounds, inner, .{
        .x = std.math.clamp(pointer.x - map.x, 0, w),
        .y = std.math.clamp(pointer.y - map.y, 0, h),
    });
}

/// Starts carrying the viewport. A press inside the little window grabs it
/// where it is; a press elsewhere jumps the camera to that point first.
pub fn beginDrag(s: *State, viewport: ui.Rect, view: layout.View, pointer: layout.Vec2) void {
    const bounds = layout.worldBounds(&s.doc) orelse return;
    const map = rectFor(viewport);
    const inner = innerFor(bounds);
    const local = layout.Vec2{ .x = pointer.x - map.x, .y = pointer.y - map.y };
    const frame = viewRect(bounds, inner, view, viewport);
    const inside = local.x >= frame.x and local.x <= frame.x + frame.w and
        local.y >= frame.y and local.y <= frame.y + frame.h;
    const world = worldAt(bounds, inner, map, pointer);
    const center = view.toWorld(.{
        .x = view.origin.x + viewport.w / 2,
        .y = view.origin.y + viewport.h / 2,
    });
    s.drag = .{ .minimap = .{
        .grab = if (inside) .{ .x = world.x - center.x, .y = world.y - center.y } else .{},
        .last = pointer,
        .moved = !inside,
    } };
    if (!inside) dragTo(s, viewport, view, pointer);
}

/// Moves the camera with the pointer while the map is held.
pub fn dragTo(s: *State, viewport: ui.Rect, view: layout.View, pointer: layout.Vec2) void {
    const held = switch (s.drag) {
        .minimap => |m| m,
        else => return,
    };
    const bounds = layout.worldBounds(&s.doc) orelse return;
    const map = rectFor(viewport);
    const inner = innerFor(bounds);
    const world = worldAt(bounds, inner, map, pointer);
    const center = .{ .x = world.x - held.grab.x, .y = world.y - held.grab.y };
    s.pan = .{
        viewport.w / 2 - center.x * view.zoom,
        viewport.h / 2 - center.y * view.zoom,
    };
    s.fitted = true;
    if (layout.Vec2.dist(pointer, held.last) > 0.5) {
        s.drag = .{ .minimap = .{ .grab = held.grab, .last = pointer, .moved = true } };
    }
}

/// The pointer came up. A press that never moved is a click: center there.
pub fn finish(s: *State, viewport: ui.Rect, view: layout.View, pointer: layout.Vec2) void {
    const held = switch (s.drag) {
        .minimap => |m| m,
        else => return,
    };
    if (!held.moved) jump(s, viewport, view, pointer);
    s.drag = .none;
}

/// True when the pointer is over the map, so the canvas can let it jump
/// instead of starting a pan or a card drag.
pub fn contains(s: *const State, viewport: ui.Rect, pointer: layout.Vec2) bool {
    if (s.doc.nodes.items.len == 0) return false;
    return rectFor(viewport).contains(pointer.point());
}

/// Centers the camera on the world point under the pointer.
pub fn jump(s: *State, viewport: ui.Rect, view: layout.View, pointer: layout.Vec2) void {
    const bounds = layout.worldBounds(&s.doc) orelse return;
    const map = rectFor(viewport);
    const inner = innerFor(bounds);
    const world = unproject(bounds, inner, .{
        .x = pointer.x - map.x,
        .y = pointer.y - map.y,
    });
    s.pan = .{
        viewport.w / 2 - world.x * view.zoom,
        viewport.h / 2 - world.y * view.zoom,
    };
    s.fitted = true;
}
