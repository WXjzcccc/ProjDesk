//! The mind map's geometry, with no widgets in it: where a node's card lands
//! on screen, which card the pointer is over, the tree layout, and the points
//! a connector is drawn through. Everything is a function of the `View`
//! (pan + zoom) and the document, so tests can check it without a frame.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");

pub const Vec2 = struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub fn scale(a: Vec2, k: f32) Vec2 {
        return .{ .x = a.x * k, .y = a.y * k };
    }
    pub fn dist(a: Vec2, b: Vec2) f32 {
        const d = a.sub(b);
        return @sqrt(d.x * d.x + d.y * d.y);
    }
    pub fn point(a: Vec2) ui.Point {
        return .{ .x = a.x, .y = a.y };
    }
};

pub const MinZoom: f32 = 0.35;
pub const MaxZoom: f32 = 2.5;

/// How far a connector runs horizontally out of the parent (and into the
/// child) before it starts to climb: `connector`'s stub.
pub const connector_stub: f32 = 20;

/// Where the world sits on screen: `screen = pan + world * zoom`.
pub const View = struct {
    /// The viewport's top-left corner, in window points (the canvas box).
    origin: Vec2 = .{},
    /// Where the world's origin lands, relative to `origin`.
    pan: Vec2 = .{ .x = 48, .y = 40 },
    zoom: f32 = 1,

    pub fn toScreen(v: View, world: Vec2) Vec2 {
        return .{
            .x = v.origin.x + v.pan.x + world.x * v.zoom,
            .y = v.origin.y + v.pan.y + world.y * v.zoom,
        };
    }

    /// In the canvas box's own points (what `ui.canvas` draws in).
    pub fn toBox(v: View, world: Vec2) Vec2 {
        return .{
            .x = v.pan.x + world.x * v.zoom,
            .y = v.pan.y + world.y * v.zoom,
        };
    }

    pub fn toWorld(v: View, screen: Vec2) Vec2 {
        return .{
            .x = (screen.x - v.origin.x - v.pan.x) / v.zoom,
            .y = (screen.y - v.origin.y - v.pan.y) / v.zoom,
        };
    }

    pub fn cardRect(v: View, world: Vec2) ui.Rect {
        return v.cardRectSized(world, .{ .w = palette.node_w, .h = palette.node_h });
    }

    pub fn cardRectSized(v: View, world: Vec2, size: Size) ui.Rect {
        return .{
            .x = v.origin.x + v.pan.x + world.x * v.zoom,
            .y = v.origin.y + v.pan.y + world.y * v.zoom,
            .w = size.w * v.zoom,
            .h = size.h * v.zoom,
        };
    }

    /// Scales about a screen point, keeping the world point under it still.
    pub fn zoomAt(v: View, at: Vec2, factor: f32) View {
        const next = clampZoom(v.zoom * factor);
        if (next == v.zoom) return v;
        const anchor = v.toWorld(at);
        return .{
            .origin = v.origin,
            .zoom = next,
            .pan = .{
                .x = at.x - v.origin.x - anchor.x * next,
                .y = at.y - v.origin.y - anchor.y * next,
            },
        };
    }
};

pub fn clampZoom(z: f32) f32 {
    return std.math.clamp(z, MinZoom, MaxZoom);
}

pub const Size = struct { w: f32, h: f32 };

/// How many steps per doubling text follows the zoom in: 12 keeps every step
/// under 6% of a size, which a wheel notch already is, so the text does not
/// visibly jump — and a whole zoom sweep visits a few dozen sizes instead of
/// one new size every frame.
const text_steps_per_doubling: f32 = 12;

/// The zoom the canvas's text is drawn at: `zoom` snapped to a fixed ladder,
/// at most 3% off. Text is rasterized per size into one atlas, so a size that
/// follows the wheel exactly would leave a new glyph set behind on every
/// frame — that growth is what the memory and the frame time of a zoom spent
/// on. Boxes, cards and connectors still scale by the real zoom; only the
/// glyphs sit on the ladder.
pub fn textZoom(zoom: f32) f32 {
    if (!(zoom > 0)) return 1;
    return std.math.exp2(@round(@log2(zoom) * text_steps_per_doubling) / text_steps_per_doubling);
}

/// A node's card size: a file tile is tall and narrow, every other node is
/// the usual row.
pub fn nodeSize(doc: *const model.ProjectDoc, id: i64) Size {
    return if (doc.isFileNode(id))
        .{ .w = palette.file_w, .h = palette.file_h }
    else
        .{ .w = palette.node_w, .h = palette.node_h };
}

/// A card as the pointer sees it: the node, and where it is drawn. A card
/// under a folded ancestor is still a card here — it is `visible = false`,
/// kept so the frame can fade it out before it goes.
pub const Card = struct {
    id: i64,
    rect: ui.Rect,
    world: Vec2,
    visible: bool = true,

    pub fn centerY(c: Card) f32 {
        return c.rect.y + c.rect.h / 2;
    }
};

/// Every card the canvas shows, in tree order (parents before children), so a
/// later card is drawn over an earlier one. Collapsed subtrees are skipped.
pub fn cards(doc: *const model.ProjectDoc, gpa: std.mem.Allocator, v: View) !std.ArrayList(Card) {
    var out: std.ArrayList(Card) = .empty;
    errdefer out.deinit(gpa);
    var order = try doc.treeOrder(gpa, true);
    defer order.deinit(gpa);
    for (order.items) |id| {
        const n = doc.findNode(id) orelse continue;
        try out.append(gpa, .{
            .id = id,
            .rect = v.cardRectSized(.{ .x = n.x, .y = n.y }, nodeSize(doc, id)),
            .world = .{ .x = n.x, .y = n.y },
        });
    }
    return out;
}

/// Every card, folded subtrees included, each marked `visible`. The canvas
/// draws a card that just became hidden for one short exit animation; hit
/// testing still goes through `cards`, which leaves it out at once.
pub fn allCards(doc: *const model.ProjectDoc, gpa: std.mem.Allocator, v: View) !std.ArrayList(Card) {
    var out: std.ArrayList(Card) = .empty;
    errdefer out.deinit(gpa);
    var order = try doc.treeOrder(gpa, false);
    defer order.deinit(gpa);
    for (order.items) |id| {
        const n = doc.findNode(id) orelse continue;
        try out.append(gpa, .{
            .id = id,
            .rect = v.cardRectSized(.{ .x = n.x, .y = n.y }, nodeSize(doc, id)),
            .world = .{ .x = n.x, .y = n.y },
            .visible = !hiddenUnder(doc, n),
        });
    }
    return out;
}

fn hiddenUnder(doc: *const model.ProjectDoc, n: model.Node) bool {
    var parent = n.parent_id;
    var guard: u8 = 0;
    while (parent) |id| : (guard += 1) {
        if (guard > 64) return true;
        const p = doc.findNode(id) orelse return false;
        if (p.collapsed) return true;
        parent = p.parent_id;
    }
    return false;
}

/// The card under `at` (window points), the last drawn winning; null when the
/// pointer is on the background.
pub fn hit(list: []const Card, at: Vec2) ?usize {
    var i = list.len;
    while (i > 0) {
        i -= 1;
        const r = list[i].rect;
        if (at.x >= r.x and at.x <= r.x + r.w and at.y >= r.y and at.y <= r.y + r.h) return i;
    }
    return null;
}

pub fn hitId(list: []const Card, at: Vec2) ?i64 {
    const i = hit(list, at) orelse return null;
    return list[i].id;
}

/// The little grip on a card's **left** edge that a drag starts a child link
/// from: its centre, and the radius that counts as on it. The right edge is
/// the collapse bubble's, so a card has one handle per side.
pub fn linkHandle(card: Card, zoom: f32) struct { at: Vec2, radius: f32 } {
    return .{
        .at = .{ .x = card.rect.x, .y = card.rect.y + card.rect.h / 2 },
        .radius = @max(7, 6 * zoom),
    };
}

pub fn onLinkHandle(cards_list: []const Card, at: Vec2, zoom: f32) ?i64 {
    var i = cards_list.len;
    while (i > 0) {
        i -= 1;
        const h = linkHandle(cards_list[i], zoom);
        if (Vec2.dist(h.at, at) <= h.radius) return cards_list[i].id;
    }
    return null;
}

/// How far the flattened path may sit off the true cubic, in canvas points.
/// Well under a pixel, and the stroke is about 1.2 points wide, so the
/// difference cannot be seen; it keeps the line smooth at any zoom.
pub const connector_tolerance: f32 = 0.2;

/// Points of a parent→child connector, in the canvas box's points.
///
/// It leaves the parent's right edge horizontally, curves across the column
/// gap and arrives at the child's left edge horizontally again. The two
/// horizontal runs are what keep a fan of five siblings from collapsing into
/// one near-vertical bundle: every line starts and ends flat, so the vertical
/// work happens in the middle where curves can be told apart.
///
/// The cubic is flattened adaptively: flat stretches get two or three chords,
/// tight ones are subdivided until every point of the true curve sits within
/// `connector_tolerance` of the drawn line. Unlike a fixed sample count that
/// starts showing its corners when a line is long or zoomed, the outline is
/// as smooth as the pixels allow, and a short line stays cheap.
pub fn connector(from: Vec2, to: Vec2, out: []Vec2) []Vec2 {
    return connectorWithin(from, to, connector_tolerance, out);
}

/// `connector` with the flatness tolerance as an argument: tests compare a
/// normal path against a very finely flattened one.
pub fn connectorWithin(from: Vec2, to: Vec2, tolerance: f32, out: []Vec2) []Vec2 {
    if (out.len < 2) return out[0..0];

    // The run each end keeps horizontal: as long as asked for, but never so
    // long that the stubs would swallow a narrow gap.
    const gap = to.x - from.x;
    const room = @max(2, gap * 0.45);
    // The exit run also grows with the climb: a parent with six children far
    // apart then starts each line at its own point, so the vertical runs sit
    // side by side instead of merging into one rope.
    const dy = @abs(to.y - from.y);
    const exit = @min(@max(connector_stub, dy * 0.12), connector_stub * 3, room);
    const entry = @min(connector_stub, room);
    const a = Vec2{ .x = from.x + exit, .y = from.y };
    const b = Vec2{ .x = to.x - entry, .y = to.y };
    const dx = @max(20, @abs(b.x - a.x) * 0.5);
    const c1 = Vec2{ .x = a.x + dx, .y = a.y };
    const c2 = Vec2{ .x = b.x - dx, .y = b.y };

    if (out.len < 4) {
        // Too few points for a curve (callers hand in 17 or more): the
        // straight line between the ends.
        const count = out.len;
        out[0] = from;
        out[count - 1] = to;
        for (1..count - 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count - 1));
            out[i] = lerp(from, to, t);
        }
        return out[0..count];
    }

    out[0] = from;
    var n: usize = 1;
    out[n] = a;
    n += 1;
    // The last slot belongs to `to`: a curve too tangled for the buffer
    // still ends at the child, even if its middle is drawn coarser.
    flattenCubic(a, c1, c2, b, @max(tolerance, 0.01), 0, out[0 .. out.len - 1], &n);
    out[n] = to;
    n += 1;
    return out[0..n];
}

fn lerp(a: Vec2, b: Vec2, t: f32) Vec2 {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

/// Appends the cubic `p0…p3` as chords, splitting it in half until every
/// control point is within `tolerance` of the chord it would become.
fn flattenCubic(p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2, tolerance: f32, depth: u8, out: []Vec2, n: *usize) void {
    if (n.* >= out.len) return;
    if (depth >= 14 or cubicIsFlat(p0, p1, p2, p3, tolerance)) {
        out[n.*] = p3;
        n.* += 1;
        return;
    }
    const p01 = lerp(p0, p1, 0.5);
    const p12 = lerp(p1, p2, 0.5);
    const p23 = lerp(p2, p3, 0.5);
    const p012 = lerp(p01, p12, 0.5);
    const p123 = lerp(p12, p23, 0.5);
    const mid = lerp(p012, p123, 0.5);
    flattenCubic(p0, p01, p012, mid, tolerance, depth + 1, out, n);
    flattenCubic(mid, p123, p23, p3, tolerance, depth + 1, out, n);
}

fn cubicIsFlat(p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2, tolerance: f32) bool {
    const tol2 = tolerance * tolerance;
    return segDistSq(p1, p0, p3) <= tol2 and segDistSq(p2, p0, p3) <= tol2;
}

/// Squared distance from `p` to the segment `a→b`.
fn segDistSq(p: Vec2, a: Vec2, b: Vec2) f32 {
    const abx = b.x - a.x;
    const aby = b.y - a.y;
    const len2 = abx * abx + aby * aby;
    const t: f32 = if (len2 > 1e-6) std.math.clamp(((p.x - a.x) * abx + (p.y - a.y) * aby) / len2, 0, 1) else 0;
    const dx = p.x - (a.x + abx * t);
    const dy = p.y - (a.y + aby * t);
    return dx * dx + dy * dy;
}
/// The bounds of every card in the world, or null for an empty project.
pub fn worldBounds(doc: *const model.ProjectDoc) ?ui.Rect {
    if (doc.nodes.items.len == 0) return null;
    var lo = Vec2{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
    var hi = Vec2{ .x = -std.math.floatMax(f32), .y = -std.math.floatMax(f32) };
    for (doc.nodes.items) |n| {
        const size = nodeSize(doc, n.id);
        lo.x = @min(lo.x, n.x);
        lo.y = @min(lo.y, n.y);
        hi.x = @max(hi.x, n.x + size.w);
        hi.y = @max(hi.y, n.y + size.h);
    }
    return .{ .x = lo.x, .y = lo.y, .w = hi.x - lo.x, .h = hi.y - lo.y };
}

/// A view that shows `bounds` inside `viewport` with a margin, centred.
pub fn fit(bounds: ui.Rect, viewport: ui.Rect, margin: f32, max_zoom: f32) View {
    const w = @max(bounds.w, palette.node_w);
    const h = @max(bounds.h, palette.node_h);
    const room_w = @max(viewport.w - 2 * margin, 80);
    const room_h = @max(viewport.h - 2 * margin, 80);
    const zoom = clampZoom(@min(room_w / w, room_h / h) * 0.94);
    const z = @min(zoom, max_zoom);
    return .{
        .origin = .{ .x = viewport.x, .y = viewport.y },
        .zoom = z,
        .pan = .{
            .x = (viewport.w - w * z) / 2 - bounds.x * z,
            .y = (viewport.h - h * z) / 2 - bounds.y * z,
        },
    };
}

/// The tree, left to right: a node's column is its depth, and its row is
/// centred on the block its subtree takes. Writes `x`/`y` on every node.
pub fn autoLayout(doc: *model.ProjectDoc, gpa: std.mem.Allocator) !void {
    if (doc.nodes.items.len == 0) return;
    var cursor: f32 = 0;
    for (doc.nodes.items) |n| {
        if (n.parent_id != null) continue;
        const used = try layoutSubtree(doc, gpa, n.id, 0, cursor);
        cursor += used + palette.node_gap_y;
    }
}

fn layoutSubtree(doc: *model.ProjectDoc, gpa: std.mem.Allocator, id: i64, depth: u8, top: f32) !f32 {
    const node = doc.node(id) orelse return 0;
    const own_h = nodeSize(doc, id).h;
    if (depth > 64) return own_h; // a malformed tree must not hang the UI

    var kids: std.ArrayList(i64) = .empty;
    defer kids.deinit(gpa);
    for (doc.nodes.items) |n| if (n.parent_id) |p| {
        if (p == id) try kids.append(gpa, n.id);
    };

    const x = palette.node_pad_x + @as(f32, @floatFromInt(depth)) * palette.node_gap_x;
    if (kids.items.len == 0) {
        node.x = x;
        node.y = top;
        return own_h;
    }

    var y = top;
    for (kids.items, 0..) |kid, i| {
        y += try layoutSubtree(doc, gpa, kid, depth + 1, y);
        if (i + 1 < kids.items.len) y += palette.node_gap_y;
    }
    const height = @max(y - top, own_h);
    node.x = x;
    node.y = top + (height - own_h) / 2;
    return height;
}

/// Rounds a screen coordinate so cards and strokes land on the same pixel.
pub fn snap(v: f32) f32 {
    return @round(v * 2) / 2;
}

/// A place for a card that overlaps none of `others`.
///
/// `want` is where the drag left it; when that would sit on another card the
/// card is pushed down (and sideways when the column is full) until it is
/// clear. A card that already fits keeps exactly where it was put, so
/// dragging in open space never nudges anything.
pub const Footprint = struct { x: f32, y: f32, w: f32, h: f32 };

pub fn freeSpot(others: []const Footprint, want: Vec2, size: Size) Vec2 {
    const step = size.h + 12;
    const side = size.w + 24;
    var spot = want;
    var tries: u8 = 0;
    while (tries < 64) : (tries += 1) {
        var clash = false;
        for (others) |o| {
            if (@abs(o.x - spot.x) < @max(size.w, o.w) and @abs(o.y - spot.y) < @max(size.h, o.h)) {
                clash = true;
                break;
            }
        }
        if (!clash) return spot;
        spot.y += step;
        // Every few rows, start a fresh column: a long run of cards pushed
        // down would otherwise walk off the bottom of the world.
        if (@mod(tries, 8) == 7) {
            spot.y = want.y;
            spot.x += side;
        }
    }
    return spot;
}
