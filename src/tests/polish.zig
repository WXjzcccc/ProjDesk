//! The polish pass: card risk styling, the overdue filter, the minimap,
//! the empty-canvas menu, and the guarantee that a modal owns the pointer.
//! Kept apart from `src/tests/canvas.zig` so that file stays about the core pointer
//! grammar (select, drag, link, fold).
const std = @import("std");
const ui = @import("nanoui").ui;
const layout = @import("../canvas/layout.zig");
const view_minimap = @import("../views/minimap.zig");
const Harness = @import("canvas.zig").Harness;
const Point = @import("canvas.zig").Point;

test "canvas: a modal blocks panning, card dragging and zooming" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("SQLite 封装").?;
    h.frame(target.id, null, 1.0);
    h.s.select(target.id);
    h.t.settle(0.2);
    h.t.key(.delete);
    h.t.settle(0.3);
    try std.testing.expect(h.s.confirm != null);

    const from = h.center(target.id);
    const pan_before = h.s.pan;
    const zoom_before = h.s.zoom;
    const pos_before = h.s.doc.findNode(target.id).?;
    h.t.drag(from.x, from.y, from.x + 90, from.y + 60);
    h.t.settle(0.3);
    const pos_after = h.s.doc.findNode(target.id).?;
    try std.testing.expectApproxEqAbs(pan_before[0], h.s.pan[0], 0.5);
    try std.testing.expectApproxEqAbs(pan_before[1], h.s.pan[1], 0.5);
    try std.testing.expectApproxEqAbs(pos_before.x, pos_after.x, 0.5);
    try std.testing.expectApproxEqAbs(pos_before.y, pos_after.y, 0.5);

    h.t.moveTo(from.x, from.y);
    h.t.setMods(.{ .ctrl = true });
    h.t.scroll(from.x, from.y, 120);
    h.t.settle(0.3);
    try std.testing.expectApproxEqAbs(zoom_before, h.s.zoom, 0.001);
}

test "canvas: clicking the zoom percentage returns to 100%" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.s.zoom = 0.5;
    h.t.settle(0.3);
    try h.t.clickText("50%");
    h.t.settle(0.3);
    try std.testing.expectApproxEqAbs(@as(f32, 1), h.s.zoom, 0.001);
}

fn cardStyle(h: *Harness, title: []const u8) ?ui.Style {
    for (h.t.ctx.nodes.items, 0..) |n, i| {
        switch (n.content) {
            .text => |tx| {
                if (!std.mem.eql(u8, tx.str, title)) continue;
                const at: ui.Point = .{ .x = n.rect.x + n.rect.w / 2, .y = n.rect.y + n.rect.h / 2 };
                if (!h.s.viewport.contains(at)) continue;
                var idx: u32 = @intCast(i);
                var guard: u8 = 0;
                while (guard < 12) : (guard += 1) {
                    const box = h.t.ctx.nodes.items[idx];
                    if (box.style.absolute) return box.style;
                    if (box.parent >= h.t.ctx.nodes.items.len) break;
                    idx = box.parent;
                }
            },
            else => {},
        }
    }
    return null;
}

/// A screen point on the canvas that no card, the zoom bar or the minimap
/// covers.
fn blankPoint(h: *Harness) ?Point {
    var cards = layout.cards(&h.s.doc, h.gpa, h.s.canvasView()) catch return null;
    defer cards.deinit(h.gpa);
    const vp = h.s.viewport;
    const map = view_minimap.rectFor(vp);
    var y = vp.y + 18;
    while (y < vp.y + vp.h - 18) : (y += 18) {
        var x = vp.x + 18;
        while (x < vp.x + vp.w - 18) : (x += 18) {
            const p: ui.Point = .{ .x = x, .y = y };
            if (map.contains(p)) continue;
            // Top right belongs to the zoom control.
            if (x > vp.x + vp.w - 190 and y < vp.y + 60) continue;
            if (layout.hit(cards.items, .{ .x = x, .y = y }) == null) return .{ .x = x, .y = y };
        }
    }
    return null;
}

test "canvas: an overdue card has a red edge and a note has a mark" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // SQLite 封装 is late; its parent 存储层 is due in eight days.
    const late = h.byTitle("SQLite 封装").?;
    const normal = h.byTitle("存储层").?;
    h.frame(late.id, normal.id, 0.9);
    const late_style = cardStyle(h, "SQLite 封装").?;
    const normal_style = cardStyle(h, "存储层").?;
    // Both cards are unselected; only the late one is heavier.
    try std.testing.expect(late_style.border_width > normal_style.border_width);

    const noted = h.byTitle("Atlas 客户端 1.0").?;
    h.frame(noted.id, null, 0.9);
    // The mark is drawn (a small page icon), not `✎`: no UI font here has
    // that glyph, and shaping it loaded two CJK fonts for one dot.
    const v = h.s.canvasView();
    const size = layout.nodeSize(&h.s.doc, noted.id);
    const card = ui.Rect{
        .x = v.origin.x + v.pan.x + noted.x * v.zoom,
        .y = v.origin.y + v.pan.y + noted.y * v.zoom,
        .w = size.w * v.zoom,
        .h = size.h * v.zoom,
    };
    var marked = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .icon => |ic| if (std.mem.eql(u8, ic.name, "doc.text")) {
            if (card.contains(.{ .x = node.rect.x + node.rect.w / 2, .y = node.rect.y + node.rect.h / 2 })) marked = true;
        },
        else => {},
    };
    try std.testing.expect(marked);
}

test "canvas: a click on the minimap recenters the camera" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.4);

    const map = view_minimap.rectFor(h.s.viewport);
    h.s.pan = .{ -4000, -4000 };
    const before = h.s.pan;
    h.t.click(map.x + map.w * 0.3, map.y + map.h * 0.6);
    h.t.settle(0.2);
    const moved = @abs(h.s.pan[0] - before[0]) + @abs(h.s.pan[1] - before[1]);
    try std.testing.expect(moved > 10);
    try std.testing.expect(h.s.fitted);
}

test "canvas: dragging the minimap carries the camera" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.4);

    const map = view_minimap.rectFor(h.s.viewport);
    const v0 = h.s.canvasView();
    const before = v0.toWorld(.{
        .x = v0.origin.x + h.s.viewport.w / 2,
        .y = v0.origin.y + h.s.viewport.h / 2,
    });
    const y = map.y + map.h * 0.5;
    h.t.drag(map.x + map.w * 0.45, y, map.x + map.w * 0.75, y);
    h.t.settle(0.3);

    const v1 = h.s.canvasView();
    const after = v1.toWorld(.{
        .x = v1.origin.x + h.s.viewport.w / 2,
        .y = v1.origin.y + h.s.viewport.h / 2,
    });
    // The camera moved the same way as the pointer, not back to its centre.
    try std.testing.expect(after.x > before.x + 1);
    try std.testing.expect(h.s.fitted);
}

test "canvas: the empty canvas menu creates a node where it opened" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.4);

    const at = blankPoint(h) orelse return error.NoBlankCanvasPoint;
    const before = h.s.doc.nodes.items.len;
    h.t.secondaryClick(at.x, at.y);
    h.t.settle(0.3);
    try std.testing.expect(h.s.menu.open);
    try std.testing.expect(h.s.menu.canvas);
    const world = h.s.menu.world;

    try h.t.clickText("在此新建节点");
    h.t.settle(0.4);
    try std.testing.expectEqual(before + 1, h.s.doc.nodes.items.len);
    const made = h.s.doc.findNode(h.s.selection.?).?;
    try std.testing.expectApproxEqAbs(world.x, made.x, 30);
    try std.testing.expectApproxEqAbs(world.y, made.y, 30);
}
