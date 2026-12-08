//! The mind map's geometry, checked without a frame: pan/zoom mapping, hit
//! testing, the tree layout and the connector sampling.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const geo = @import("../canvas/layout.zig");
const stroke = @import("../canvas/stroke.zig");

fn docWithNodes(gpa: std.mem.Allocator, specs: []const struct { id: i64, parent: ?i64, x: f32, y: f32 }) !model.ProjectDoc {
    var doc = model.ProjectDoc.init(gpa);
    for (specs) |s| try doc.nodes.append(doc.allocator(), .{
        .id = s.id,
        .parent_id = s.parent,
        .title = "n",
        .x = s.x,
        .y = s.y,
    });
    return doc;
}

test "screen and world are inverses at any zoom" {
    const v: geo.View = .{ .origin = .{ .x = 248, .y = 52 }, .pan = .{ .x = 30, .y = -10 }, .zoom = 1.75 };
    const world = geo.Vec2{ .x = 320, .y = 96 };
    const back = v.toWorld(v.toScreen(world));
    try std.testing.expectApproxEqAbs(world.x, back.x, 0.001);
    try std.testing.expectApproxEqAbs(world.y, back.y, 0.001);
}

test "zoomAt keeps the world point under the pointer" {
    const v: geo.View = .{ .origin = .{ .x = 248, .y = 52 }, .pan = .{ .x = 40, .y = 60 }, .zoom = 1 };
    const at = geo.Vec2{ .x = 700, .y = 400 };
    const before = v.toWorld(at);
    const zoomed = v.zoomAt(at, 1.25);
    const after = zoomed.toWorld(at);
    try std.testing.expectApproxEqAbs(before.x, after.x, 0.001);
    try std.testing.expectApproxEqAbs(before.y, after.y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), zoomed.zoom, 0.001);
}

test "zoom is clamped, and a clamped zoom leaves the view alone" {
    var v: geo.View = .{ .zoom = 2.4 };
    v = v.zoomAt(.{ .x = 0, .y = 0 }, 4);
    try std.testing.expectApproxEqAbs(geo.MaxZoom, v.zoom, 0.001);
    const again = v.zoomAt(.{ .x = 10, .y = 10 }, 4);
    try std.testing.expectEqual(v.pan.x, again.pan.x);
}

test "hit finds the topmost card under the pointer" {
    const gpa = std.testing.allocator;
    var doc = try docWithNodes(gpa, &.{
        .{ .id = 1, .parent = null, .x = 0, .y = 0 },
        .{ .id = 2, .parent = 1, .x = 0, .y = 20 }, // drawn after, overlapping
    });
    defer doc.deinit();
    var cards = try geo.cards(&doc, gpa, .{ .origin = .{ .x = 0, .y = 0 }, .pan = .{ .x = 0, .y = 0 } });
    defer cards.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), cards.items.len);
    // In the second card only.
    try std.testing.expectEqual(@as(?i64, 2), geo.hitId(cards.items, .{ .x = 10, .y = 60 }));
    // In the first card only.
    try std.testing.expectEqual(@as(?i64, 1), geo.hitId(cards.items, .{ .x = 10, .y = 5 }));
    // On the background.
    try std.testing.expectEqual(@as(?i64, null), geo.hitId(cards.items, .{ .x = 600, .y = 400 }));
}

test "a collapsed subtree's cards are not shown" {
    const gpa = std.testing.allocator;
    var doc = try docWithNodes(gpa, &.{
        .{ .id = 1, .parent = null, .x = 0, .y = 0 },
        .{ .id = 2, .parent = 1, .x = 300, .y = 0 },
        .{ .id = 3, .parent = 2, .x = 600, .y = 0 },
    });
    defer doc.deinit();
    doc.node(2).?.collapsed = true;
    var cards = try geo.cards(&doc, gpa, .{});
    defer cards.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 2), cards.items.len);
}

test "autoLayout puts children in the next column, centred on their block" {
    const gpa = std.testing.allocator;
    var doc = try docWithNodes(gpa, &.{
        .{ .id = 1, .parent = null, .x = 0, .y = 0 },
        .{ .id = 2, .parent = 1, .x = 0, .y = 0 },
        .{ .id = 3, .parent = 1, .x = 0, .y = 0 },
        .{ .id = 4, .parent = 2, .x = 0, .y = 0 },
    });
    defer doc.deinit();
    try geo.autoLayout(&doc, gpa);

    const root = doc.findNode(1).?;
    const c2 = doc.findNode(2).?;
    const c3 = doc.findNode(3).?;
    const g4 = doc.findNode(4).?;

    try std.testing.expectEqual(palette.node_pad_x, root.x);
    try std.testing.expectApproxEqAbs(palette.node_pad_x + palette.node_gap_x, c2.x, 0.01);
    try std.testing.expectEqual(c2.x, c3.x);
    try std.testing.expectApproxEqAbs(c2.x + palette.node_gap_x, g4.x, 0.01);
    // Root sits between its two children.
    try std.testing.expect(root.y > @min(c2.y, c3.y));
    try std.testing.expect(root.y < @max(c2.y, c3.y));
    // Siblings do not overlap.
    try std.testing.expect(c3.y - c2.y >= palette.node_h);
}

test "fit centres the bounds inside the viewport" {
    const viewport: ui.Rect = .{ .x = 248, .y = 51, .w = 872, .h = 560 };
    const bounds: ui.Rect = .{ .x = 0, .y = 0, .w = 400, .h = 200 };
    const v = geo.fit(bounds, viewport, 24, 1.2);
    const mid = v.toScreen(.{ .x = 200, .y = 100 });
    try std.testing.expectApproxEqAbs(viewport.x + viewport.w / 2, mid.x, 0.5);
    try std.testing.expectApproxEqAbs(viewport.y + viewport.h / 2, mid.y, 0.5);
}

test "connector starts at the parent's right edge and ends at the child's left" {
    var buf: [17]geo.Vec2 = undefined;
    const pts = geo.connector(.{ .x = 100, .y = 50 }, .{ .x = 300, .y = 150 }, &buf);
    // Adaptive: as many chords as this curve needs within the buffer, not a
    // fixed count.
    try std.testing.expect(pts.len >= 4);
    try std.testing.expect(pts.len <= 17);
    try std.testing.expectApproxEqAbs(@as(f32, 100), pts[0].x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50), pts[0].y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 300), pts[pts.len - 1].x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 150), pts[pts.len - 1].y, 0.01);
    // Monotonic in x: no backtracking loops.
    var i: usize = 1;
    while (i < pts.len) : (i += 1) try std.testing.expect(pts[i].x >= pts[i - 1].x - 0.01);
}

test "the link handle sits on the card's left edge" {
    const card: geo.Card = .{ .id = 7, .rect = .{ .x = 100, .y = 40, .w = 196, .h = 56 }, .world = .{} };
    const h = geo.linkHandle(card, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 100), h.at.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 68), h.at.y, 0.01);
    var list = [_]geo.Card{card};
    try std.testing.expectEqual(@as(?i64, 7), geo.onLinkHandle(&list, h.at, 1));
    try std.testing.expectEqual(@as(?i64, null), geo.onLinkHandle(&list, .{ .x = 10, .y = 10 }, 1));
}

fn pointSegDist(p: geo.Vec2, a: geo.Vec2, b: geo.Vec2) f32 {
    const abx = b.x - a.x;
    const aby = b.y - a.y;
    const len2 = abx * abx + aby * aby;
    const t: f32 = if (len2 > 1e-6) std.math.clamp(((p.x - a.x) * abx + (p.y - a.y) * aby) / len2, 0, 1) else 0;
    return geo.Vec2.dist(p, .{ .x = a.x + abx * t, .y = a.y + aby * t });
}

test "a connector stays within a fraction of a point of its curve" {
    // Long and steep: the shape that used to be capped into visible chords.
    const from = geo.Vec2{ .x = 40, .y = 20 };
    const to = geo.Vec2{ .x = 640, .y = 520 };
    var buf: [512]geo.Vec2 = undefined;
    const pts = geo.connector(from, to, &buf);
    try std.testing.expect(pts.len >= 4);
    try std.testing.expect(pts.len < buf.len);

    // A reference flattened to a two-hundredth of a point: every point of it
    // must sit on the drawn path within the promised tolerance.
    var fine_buf: [4096]geo.Vec2 = undefined;
    const fine = geo.connectorWithin(from, to, 0.005, &fine_buf);
    for (fine) |p| {
        var best: f32 = std.math.floatMax(f32);
        for (0..pts.len - 1) |i| best = @min(best, pointSegDist(p, pts[i], pts[i + 1]));
        try std.testing.expect(best <= geo.connector_tolerance + 0.1);
    }
}

test "a stroke runs its two sides a half width either side of the line" {
    const pts = [_]ui.Point{ .{ .x = 0, .y = 10 }, .{ .x = 30, .y = 10 } };
    var left: [2]ui.Point = undefined;
    var right: [2]ui.Point = undefined;
    const n = stroke.sides(&pts, 1, &left, &right);
    try std.testing.expectEqual(@as(usize, 2), n);
    for (0..2) |i| {
        try std.testing.expectApproxEqAbs(@as(f32, 11), left[i].y, 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 9), right[i].y, 0.001);
        try std.testing.expectApproxEqAbs(pts[i].x, left[i].x, 0.001);
    }
}

test "a corner's mitre keeps the stroke one width wide round the bend" {
    const pts = [_]ui.Point{ .{ .x = 10, .y = 10 }, .{ .x = 30, .y = 10 }, .{ .x = 30, .y = 30 } };
    var left: [3]ui.Point = undefined;
    var right: [3]ui.Point = undefined;
    _ = stroke.sides(&pts, 1, &left, &right);
    // The outside of the corner is pushed out on both axes, so the two
    // sides meet in a mitre: no notch in the bend and no spike past it.
    try std.testing.expectApproxEqAbs(@as(f32, 29), left[1].x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 11), left[1].y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 31), right[1].x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 9), right[1].y, 0.001);
}

test "a dash's round ends make it exactly as long as asked" {
    const pts = [_]ui.Point{ .{ .x = 0, .y = 0 }, .{ .x = 40, .y = 0 } };
    const run = stroke.dashRun(&pts, 7, 4, 1.2).?;
    // The axis is pulled in by half the width at either end, so with its
    // round caps the dash runs from 7 to 11 and not 4 short of the marks.
    try std.testing.expectApproxEqAbs(@as(f32, 7.6), run[0].x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 10.4), run[1].x, 0.001);
    // A dash that would start past the line's end is not drawn.
    try std.testing.expect(stroke.dashRun(&pts, 41, 4, 1.2) == null);
}

test "canvas text follows the zoom in stable steps" {
    // A new font size costs a glyph set in the atlas, and the atlas keeps it
    // for good. Text therefore sits on a fixed ladder: a few percent of zoom
    // (the size of a wheel notch) leaves it where it is, and a whole sweep
    // visits a handful of sizes instead of one per frame.
    try std.testing.expectEqual(@as(f32, 1), geo.textZoom(1));
    try std.testing.expectEqual(geo.textZoom(1), geo.textZoom(1.02));
    var seen: [64]f32 = undefined;
    var n: usize = 0;
    var z: f32 = geo.MinZoom;
    while (z <= geo.MaxZoom) : (z *= 1.005) {
        const step = geo.textZoom(z);
        // Never more than a step away from the zoom it stands for.
        try std.testing.expect(step >= z / 1.03 and step <= z * 1.03);
        var known = false;
        for (seen[0..n]) |s| if (@abs(s - step) < 1e-4) {
            known = true;
        };
        if (!known) {
            try std.testing.expect(n < seen.len);
            seen[n] = step;
            n += 1;
        }
    }
    // The whole zoom range is a few dozen sizes, not one per frame.
    try std.testing.expect(n <= 40);
    try std.testing.expect(n >= 8);
}
