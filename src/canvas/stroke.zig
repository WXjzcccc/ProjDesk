//! The canvas's connector strokes: a curve drawn as one ribbon of triangles
//! instead of a string of round-capped segments.
//!
//! `ui.canvas.polyline` draws every segment as its own capsule. Where two
//! segments meet, near-collinear as they are on a sampled curve, their round
//! ends still overlap: the alpha composites twice and a darker, slightly wider
//! bead sits on every sample point. With the 17 samples a connector used to
//! have, those beads are the kinks the eye catches along the line. A connector
//! here is a single filled outline through the same samples — one alpha for
//! the whole line, round joins, round ends. Dashes are laid along the curve as
//! separate round-capped runs, so no dash stacks on the one before it either.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Point = ui.Point;
const Color = ui.Color;

/// The most points a stroke is drawn through. The connector flattens its
/// curve to a fraction of a point and normally needs a few dozen; this is the
/// ceiling for a pathological one (a link drag folded back on itself), and
/// `view_canvas` lends the connector a buffer of this size.
pub const max_points = 512;

/// How many segments a round end's outline is built from.
const cap_steps = 4;

/// The two sides of a stroke `half` either side of its centreline, mitred at
/// every sample so neither side crosses itself. Writes `left` and `right`;
/// returns how many points of them are filled (0 for fewer than two points).
pub fn sides(pts: []const Point, half: f32, left: []Point, right: []Point) usize {
    const n = @min(pts.len, @min(left.len, right.len));
    if (n < 2) return 0;
    for (0..n) |i| {
        const cur = pts[i];
        const prev = if (i > 0) pts[i - 1] else cur;
        const next = if (i + 1 < n) pts[i + 1] else cur;
        // The ends take the one direction they have; a sample in the middle
        // takes the mitre between the two it sits on.
        const m = miter(direction(prev, cur), direction(cur, next), half);
        left[i] = .{ .x = cur.x + m.x, .y = cur.y + m.y };
        right[i] = .{ .x = cur.x - m.x, .y = cur.y - m.y };
    }
    return n;
}

/// Draws `pts` as one smooth stroke `width` wide. `dash` cuts it into runs
/// (`on`, then `off`, in points) that follow the curve.
pub fn stroke(cv: *ui.Canvas, pts_in: []const Point, width: f32, color: Color, dash: ?[2]f32) void {
    if (width <= 0.01 or pts_in.len == 0) return;
    const pts = pts_in[0..@min(pts_in.len, max_points)];
    if (pts.len == 1) {
        cv.circle(pts[0], width * 0.5, color);
        return;
    }
    if (dash) |pattern| return dashes(cv, pts, width, color, pattern);

    var left: [max_points]Point = undefined;
    var right: [max_points]Point = undefined;
    const n = sides(pts, width * 0.5, &left, &right);
    if (n < 2) return;
    // Two triangles per step: the outer sides carry the smoothing, the cross
    // edges between them are inside the ribbon and stay sharp so the pieces
    // meet without a seam.
    for (0..n - 1) |i| {
        cv.triangle(left[i], left[i + 1], right[i + 1], color, 1);
        cv.triangle(left[i], right[i + 1], right[i], color, 2);
    }
    const half = width * 0.5;
    const end_dir: Point = direction(pts[n - 2], pts[n - 1]) orelse .{ .x = 1, .y = 0 };
    const start_dir: Point = direction(pts[0], pts[1]) orelse .{ .x = 1, .y = 0 };
    cap(cv, pts[n - 1], left[n - 1], right[n - 1], half, .{
        .x = pts[n - 1].x + end_dir.x * half,
        .y = pts[n - 1].y + end_dir.y * half,
    }, color);
    cap(cv, pts[0], right[0], left[0], half, .{
        .x = pts[0].x - start_dir.x * half,
        .y = pts[0].y - start_dir.y * half,
    }, color);
}

/// The axis of the dash that starts `start` points along `pts` and runs
/// `on` long with its round caps: the caps are what make it `on` long, so
/// its axis is pulled in by `width / 2` at either end. Null past the end.
pub fn dashRun(pts: []const Point, start: f32, on: f32, width: f32) ?[2]Point {
    if (pts.len < 2 or on <= 0) return null;
    const n = @min(pts.len, max_points);
    var lengths: [max_points]f32 = undefined;
    const total = measure(pts[0..n], lengths[0..n]);
    if (total <= 0 or start >= total) return null;
    const end = @min(start + on, total);
    const pull = @min(width * 0.5, (end - start) * 0.5);
    return .{
        at(pts[0..n], lengths[0..n], start + pull),
        at(pts[0..n], lengths[0..n], end - pull),
    };
}

fn dashes(cv: *ui.Canvas, pts: []const Point, width: f32, color: Color, pattern: [2]f32) void {
    const on = @max(pattern[0], 0.5);
    const period = on + @max(pattern[1], 0.01);
    var lengths: [max_points]f32 = undefined;
    const total = measure(pts, lengths[0..pts.len]);
    if (total <= 0) return;
    var start: f32 = 0;
    while (start < total) : (start += period) {
        const run = dashRun(pts, start, on, width) orelse return;
        cv.line(run[0], run[1], .{ .width = width, .color = color });
    }
}

/// The half disc at a stroke's end, from `from` round through `apex` to
/// `to`: it fills the cap the round ends of two segments used to overdraw.
fn cap(cv: *ui.Canvas, center: Point, from: Point, to: Point, half: f32, apex: Point, color: Color) void {
    if (half <= 0.01) return;
    const a0 = std.math.atan2(from.y - center.y, from.x - center.x);
    const am = std.math.atan2(apex.y - center.y, apex.x - center.x);
    // Which way round the outside of the stroke the apex lies.
    const turn: f32 = if (@sin(am - a0) >= 0) 1 else -1;
    var prev = from;
    for (1..cap_steps + 1) |k| {
        const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(cap_steps));
        const next: Point = if (k == cap_steps) to else .{
            .x = center.x + half * @cos(a0 + turn * std.math.pi * t),
            .y = center.y + half * @sin(a0 + turn * std.math.pi * t),
        };
        cv.triangle(center, prev, next, color, 2);
        prev = next;
    }
}

fn direction(from: Point, to: Point) ?Point {
    const dx = to.x - from.x;
    const dy = to.y - from.y;
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 1e-4) return null;
    return .{ .x = dx / len, .y = dy / len };
}

fn normal(d: Point) Point {
    return .{ .x = -d.y, .y = d.x };
}

fn miter(prev_dir: ?Point, next_dir: ?Point, half: f32) Point {
    if (prev_dir == null and next_dir == null) return .{ .x = 0, .y = half };
    if (prev_dir == null) {
        const n = normal(next_dir.?);
        return .{ .x = n.x * half, .y = n.y * half };
    }
    if (next_dir == null) {
        const n = normal(prev_dir.?);
        return .{ .x = n.x * half, .y = n.y * half };
    }
    const n1 = normal(prev_dir.?);
    const n2 = normal(next_dir.?);
    var mx = n1.x + n2.x;
    var my = n1.y + n2.y;
    const len = @sqrt(mx * mx + my * my);
    if (len < 1e-4) return .{ .x = n1.x * half, .y = n1.y * half };
    mx /= len;
    my /= len;
    // A hairpin would spike: the mitre is never more than twice the width.
    const cos_half = @max(0.5, mx * n1.x + my * n1.y);
    return .{ .x = mx * half / cos_half, .y = my * half / cos_half };
}

fn measure(pts: []const Point, lengths: []f32) f32 {
    var total: f32 = 0;
    lengths[0] = 0;
    for (1..pts.len) |i| {
        const dx = pts[i].x - pts[i - 1].x;
        const dy = pts[i].y - pts[i - 1].y;
        total += @sqrt(dx * dx + dy * dy);
        lengths[i] = total;
    }
    return total;
}

/// The point `at` points along the polyline, by arc length.
fn at(pts: []const Point, lengths: []const f32, value: f32) Point {
    const total = lengths[lengths.len - 1];
    if (value <= 0) return pts[0];
    if (value >= total) return pts[pts.len - 1];
    var i: usize = 1;
    while (i + 1 < lengths.len and lengths[i] < value) : (i += 1) {}
    const span = lengths[i] - lengths[i - 1];
    const f = if (span > 1e-6) (value - lengths[i - 1]) / span else 0;
    return .{
        .x = pts[i - 1].x + (pts[i].x - pts[i - 1].x) * f,
        .y = pts[i - 1].y + (pts[i].y - pts[i - 1].y) * f,
    };
}
