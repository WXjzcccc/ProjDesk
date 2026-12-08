//! The mind map: the dot grid, the connectors, the node cards and everything
//! the pointer does on them (select, drag, link, collapse, rename, pan, zoom).
//!
//! Zoom is the view's own (`screen = origin + pan + world * zoom`), not
//! `div.scale`: a scaled box and `ui.canvas` disagree about where the origin
//! is, and cards would slide off their connectors.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const layout = @import("../canvas/layout.zig");
const view_cards = @import("cards.zig");
const view_minimap = @import("minimap.zig");
const canvas_stroke = @import("../canvas/stroke.zig");
const view_hints = @import("hints.zig");
const canvas_menu = @import("../canvas/menu.zig");
const State = app.State;

/// How far the pointer travels before a press becomes a drag.
const drag_threshold: f32 = 4;

/// The floating zoom control's box, from the canvas's top right.
const zoom_bar_w: f32 = 156;
const zoom_bar_h: f32 = 30;

/// A card this frame draws, with the presence frame it is at: `ghost` is a
/// card whose subtree was just folded and is on its way out.
const Drawn = struct { card: layout.Card, frame: ui.motion.Frame, ghost: bool };

pub fn pane(s: *State, c: *ui.Context) void {
    const box_ = ui.div(c).column().grow().hFull().clip().bg(palette.canvas);
    defer box_.end();
    // The box's rect is only known once a frame has laid it out (these are
    // the previous frame's numbers). A guessed size would put everything
    // that hangs off it — the shortcut plate and the minimap at its bottom,
    // the zoom bar at its right, the cards from its origin — in the wrong
    // place for one frame, then jump. Draw the empty pane this once and ask
    // for the next frame now; it has the real rect.
    const rect = c.rects.get(box_.id()) orelse {
        c.frameIn(0);
        return;
    };
    s.viewport = rect;
    if (!s.fitted) {
        s.fitted = true;
        // Readable, not everything: the whole tree at once is what the
        // 适应画布 button is for. A group's view is the exception — the point
        // of 查看整组 is seeing every project's tree at once, so it frames
        // the way that button does.
        if (s.group_id != null) s.fitCanvas() else s.fitReadable();
        // The opening frame starts at the tree's own top. A card cut in half
        // by the canvas's upper edge reads as a clipping bug; one that runs
        // past the bottom edge reads as "there is more, pan down".
        if (layout.worldBounds(&s.doc)) |b| s.pan[1] = 24 - b.y * s.zoom;
    }
    const pointer = layout.Vec2{ .x = c.input.mouse.x, .y = c.input.mouse.y };
    const in_box = pointIn(rect, pointer);
    if (in_box) {
        // The wheel is the canvas's wherever it is under the pointer; the
        // cursor depends on what is under it (see `setCursor`).
        c.wants_wheel = true;
    }

    const view = s.canvasView();
    var cards = layout.cards(&s.doc, c.alloc(), view) catch return;

    // The control's own box: the plate sits 4 points from the corner and
    // pads 4 more, so it ends 8 points in. Kept in step with `zoomBar`.
    const zoom_rect = ui.Rect{ .x = rect.x + rect.w - zoom_bar_w - 8, .y = rect.y + 12, .w = zoom_bar_w, .h = zoom_bar_h };
    const over_zoom_bar = in_box and pointIn(zoom_rect, pointer);
    if (!over_zoom_bar) handleInput(s, c, view, cards.items, pointer, in_box);
    // A card being dragged moved in `doc`; the frame draws it where the
    // pointer left it, not where this frame found it.
    if (s.drag != .none) {
        cards.deinit(c.alloc());
        cards = layout.cards(&s.doc, c.alloc(), view) catch return;
    }
    setCursor(s, c, view, cards.items, pointer, in_box, over_zoom_bar);

    // Every node gets a presence frame: a visible card draws at rest, and a
    // subtree that was just folded keeps drawing while it fades out. The keys
    // are node ids, so a card moving up the list cannot inherit its
    // neighbour's animation.
    var draws = std.ArrayList(Drawn).empty;
    defer draws.deinit(c.alloc());
    const all = layout.allCards(&s.doc, c.alloc(), view) catch return;
    for (all.items) |card_| {
        const key = c.print("node:{d}", .{card_.id});
        const f = ui.motion.present(c, key, card_.visible, view_cards.card_motion) orelse continue;
        draws.append(c.alloc(), .{ .card = card_, .frame = f, .ghost = !card_.visible }) catch continue;
    }
    // `present` leaves its key pending for the box that follows it; the
    // canvas below is not that box.
    c.next_key = null;

    const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });
    grid(cv, rect, view);
    connectors(s, cv, view, draws.items);
    dragLine(s, cv, view, cards.items, pointer);

    if (cards.items.len == 0) {
        const empty_ = ui.div(c).absolute().offset(0, 0).wFull().hFull().column().itemsCenter().justifyCenter().gap(10);
        defer empty_.end();
        // An empty library and an empty project are two different states: the
        // first has nothing to put a node in, and its way out is a project.
        if (s.project_id == 0 and s.group_id == null) {
            ui.text(c, "还没有项目", .{ .size = 12, .color = palette.muted });
            if (kit.primaryButton(c, "新建项目", 28).clicked) {
                s.new_group = 0;
                s.group_menu = false;
                s.group_creating = false;
                s.confirm = .new_project;
            }
        } else {
            ui.text(c, "画布是空的", .{ .size = 12, .color = palette.muted });
            if (kit.primaryButton(c, "新建节点", 28).clicked) s.createChild();
        }
        return;
    }

    // Leaving cards under the live ones, so a fading subtree never covers a
    // card the pointer can still use.
    for (draws.items) |d| if (d.ghost) view_cards.draw(s, c, d.card, view, d.frame, true);
    for (draws.items) |d| if (!d.ghost) view_cards.draw(s, c, d.card, view, d.frame, false);
    for (cards.items) |card_| view_cards.chrome(s, c, card_, view);

    zoomBar(s, c, rect, view);
    if (s.show_hints) view_hints.draw(c);
    view_minimap.draw(s, c, rect, view);
    canvas_menu.draw(s, c);
    handleDrop(s, c, cards.items);
}

fn pointIn(r: ui.Rect, p: layout.Vec2) bool {
    return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h;
}

/// The cursor says what the pointer can do: grab the background, point at a
/// card, fold via the bubble, link from the grip. It is not a hand over the
/// whole canvas — that made every pixel look clickable and none of them say
/// what they do.
fn setCursor(s: *State, c: *ui.Context, view: layout.View, cards: []const layout.Card, pointer: layout.Vec2, in_box: bool, over_zoom_bar: bool) void {
    // An overlay owns the pointer while it is up: `c.cursor` would win over
    // the menu rows' own hand cursor and the default arrow on its panel.
    // Menus are desktop menus, not links: their rows keep the arrow too.
    if (s.menu.open or s.switcher_open or s.kind_menu_open) {
        c.hand_cursor = false;
        return;
    }
    if (s.overlayOpen() or s.renaming != null) return;
    switch (s.drag) {
        .pan, .node, .minimap => {
            c.cursor = .closed_hand;
            return;
        },
        .link => {
            c.cursor = .crosshair;
            return;
        },
        .none => {},
    }
    if (!in_box or over_zoom_bar) return;
    if (view_minimap.contains(s, s.viewport, pointer)) {
        c.cursor = .hand;
        return;
    }
    for (cards) |card_| {
        if (s.doc.childCount(card_.id) == 0) continue;
        const b = view_cards.badgeAt(card_, view.zoom);
        if (layout.Vec2.dist(b, pointer) <= @max(9, view_cards.badge_r * view.zoom)) {
            c.cursor = .hand;
            return;
        }
    }
    if (s.selection) |sel| {
        for (cards) |card_| {
            if (card_.id != sel) continue;
            const h = layout.linkHandle(card_, view.zoom);
            if (layout.Vec2.dist(h.at, pointer) <= h.radius) c.cursor = .crosshair else c.cursor = if (layout.hit(cards, pointer) != null) .hand else .open_hand;
            return;
        }
    }
    if (layout.hit(cards, pointer) != null) {
        // Cards take clicks (select, drag, double-click rename): the hand
        // appears on hover, before any press.
        c.cursor = .hand;
    } else {
        // Empty canvas: an open hand is the invitation to pan.
        c.cursor = .open_hand;
    }
}

// ------------------------------------------------------------------- input

fn handleInput(s: *State, c: *ui.Context, view: layout.View, cards: []const layout.Card, pointer: layout.Vec2, in_box: bool) void {
    // While the card's menu is up, the pointer belongs to it: its popover owns
    // the press (a row, or a click outside that dismisses), and the canvas
    // must not see it at all — a press here used to close the menu before the
    // row it landed on could run.
    // A dialog, a popover or the date picker owns the pointer. Clear the
    // hover and any half-finished drag too: a modal can open between two
    // frames of a drag, and the release would otherwise pan the canvas.
    if (s.overlayOpen()) {
        s.hover = null;
        s.drag = .none;
        return;
    }
    // A minimap drag owns the pointer even after it leaves the little map:
    // the user is carrying the camera, not pointing at a card.
    switch (s.drag) {
        .minimap => {
            s.hover = null;
            if (c.input.down) {
                view_minimap.dragTo(s, s.viewport, view, pointer);
            } else {
                view_minimap.finish(s, s.viewport, view, pointer);
            }
            return;
        },
        else => {},
    }
    // The minimap is a control, not a piece of the map: a press on it starts
    // a camera drag and must not also pan or pick a card behind it.
    if (in_box and view_minimap.contains(s, s.viewport, pointer)) {
        s.hover = null;
        if (c.input.pressed and c.input.button == .left) {
            view_minimap.beginDrag(s, s.viewport, view, pointer);
        }
        return;
    }
    handleWheel(s, c, pointer, in_box);
    if (s.renaming != null) return;

    s.hover = if (in_box) layout.hitId(cards, pointer) else null;
    if (!in_box) {
        if (!c.input.down) s.drag = .none;
        return;
    }
    // A right press is its own event (`secondary`), not a `pressed` one: it
    // asks for the card's menu and starts no drag.
    if (c.input.secondary) {
        if (layout.hit(cards, pointer)) |i| {
            s.openMenu(cards[i].id, .{ pointer.x, pointer.y });
        } else {
            // The empty canvas is a place too: a new node can be born where
            // the right press landed, without a trip to the selection.
            s.openCanvasMenu(.{ pointer.x, pointer.y }, view.toWorld(pointer));
        }
        s.drag = .none;
        return;
    }
    if (c.input.pressed) {
        if (c.input.button == .middle) {
            s.drag = .{ .pan = .{ .last = .{ pointer.x, pointer.y } } };
            return;
        }
        if (c.input.button == .left) {
            press(s, c, view, cards, pointer);
            return;
        }
    }
    if (c.input.down and s.drag != .none) {
        dragged(s, view, cards, pointer);
        return;
    }
    if (c.input.released and s.drag != .none) release(s);
}

fn handleWheel(s: *State, c: *ui.Context, pointer: layout.Vec2, in_box: bool) void {
    if (!in_box) return;
    const dy = c.input.scroll.y;
    const dx = c.input.scroll.x;
    if (dy == 0 and dx == 0) return;
    if (c.input.ctrl or c.input.cmd) {
        // Zooming keeps the world point under the pointer still. The wheel's
        // direction is the app's own: a notch up zooms out, a notch down
        // zooms in (the inverse of the platform default, by request).
        s.setZoomAt(std.math.pow(f32, 1.0018, dy), .{ pointer.x, pointer.y });
        return;
    }
    s.pan[0] += dx;
    s.pan[1] += dy;
}

fn press(s: *State, c: *ui.Context, view: layout.View, cards: []const layout.Card, pointer: layout.Vec2) void {
    s.closeMenu();
    // A collapse bubble first, then a link handle, then the card itself.
    for (cards) |card_| {
        const kids = s.doc.childCount(card_.id);
        if (kids == 0) continue;
        const b = view_cards.badgeAt(card_, view.zoom);
        if (layout.Vec2.dist(b, pointer) <= @max(9, view_cards.badge_r * view.zoom)) {
            s.toggleCollapsed(card_.id);
            return;
        }
    }
    if (layout.onLinkHandle(cards, pointer, view.zoom)) |from| {
        if (s.readOnly()) {
            s.groupIsReadOnly();
            return;
        }
        s.select(from);
        s.drag = .{ .link = .{ .from = from, .to = null } };
        return;
    }
    if (layout.hit(cards, pointer)) |i| {
        const card_ = cards[i];
        s.select(card_.id);
        if (c.input.click_count >= 2) {
            // A file card shows its file in the window's own preview; there
            // is no title to edit. This works in a group's read-only view too.
            if (s.doc.fileOfNode(card_.id) != null) {
                app.files.previewNode(s, card_.id);
                s.drag = .none;
                return;
            }
            if (!s.readOnly()) {
                const n = s.doc.findNode(card_.id) orelse return;
                s.renaming = card_.id;
                s.rename_buf.set(n.title);
                s.rename_buf.focus();
            }
            s.drag = .none;
            return;
        }
        if (s.readOnly()) {
            // Point, pan and zoom only: a group's cards cannot be moved or
            // re-parented, so a drag would just snap back on release.
            s.drag = .none;
            return;
        }
        const n = s.doc.findNode(card_.id) orelse return;
        const world = view.toWorld(pointer);
        s.drag = .{ .node = .{
            .id = card_.id,
            .grab = .{ world.x - n.x, world.y - n.y },
            .moved = false,
        } };
        return;
    }
    s.drag = .{ .pan = .{ .last = .{ pointer.x, pointer.y } } };
}

fn dragged(s: *State, view: layout.View, cards: []const layout.Card, pointer: layout.Vec2) void {
    switch (s.drag) {
        .pan => |*p| {
            s.pan[0] += pointer.x - p.last[0];
            s.pan[1] += pointer.y - p.last[1];
            p.last = .{ pointer.x, pointer.y };
        },
        .node => |*d| {
            const n = s.doc.findNode(d.id) orelse return;
            const world = view.toWorld(pointer);
            const x = world.x - d.grab[0];
            const y = world.y - d.grab[1];
            if (!d.moved) {
                const dx = (x - n.x) * view.zoom;
                const dy = (y - n.y) * view.zoom;
                if (dx * dx + dy * dy < drag_threshold * drag_threshold) return;
                d.moved = true;
            }
            // Only the card the pointer holds moves. Its children stay where
            // they are and their connectors stretch: a card is a thing of its
            // own, not the handle of its subtree.
            const live = s.doc.node(d.id) orelse return;
            if (x == live.x and y == live.y) return;
            live.x = x;
            live.y = y;
        },
        .link => |*l| l.to = layout.hitId(cards, pointer),
        // The minimap drag is consumed in handleInput, map included.
        .minimap, .none => {},
    }
}

fn release(s: *State) void {
    const drag = s.drag;
    s.drag = .none;
    switch (drag) {
        .node => |d| {
            if (!d.moved) return; // a click, already handled by the press
            // Exactly where the pointer let go: the body drag only moves the
            // card, even when it is dropped on another one. Linking is the
            // left grip's job (the `.link` case below), so a card put on top
            // of another stays there and overlaps it.
            const n = s.doc.findNode(d.id) orelse return;
            s.moveNodeTo(d.id, n.x, n.y);
        },
        .link => |l| {
            if (l.to) |target| {
                if (target != l.from) _ = s.reparent(l.from, target);
            }
        },
        .pan, .minimap, .none => {},
    }
}

// ----------------------------------------------------------------- drawing

fn grid(cv: *ui.Canvas, rect: ui.Rect, view: layout.View) void {
    const step: f32 = 24;
    const dot = 1.6;
    var y: f32 = @mod(view.pan.y, step);
    while (y < rect.h) : (y += step) {
        var x: f32 = @mod(view.pan.x, step);
        while (x < rect.w) : (x += step) {
            cv.rect(.{ .x = x, .y = y, .w = dot, .h = dot }, palette.grid_dot, dot);
        }
    }
}

fn linePoints(from: layout.Vec2, to: layout.Vec2, out: *[canvas_stroke.max_points]layout.Vec2) []const ui.Point {
    const pts = layout.connector(from, to, out);
    return @as([*]const ui.Point, @ptrCast(pts.ptr))[0..pts.len];
}

fn connectors(s: *State, cv: *ui.Canvas, view: layout.View, draws: []const Drawn) void {
    var buf: [canvas_stroke.max_points]layout.Vec2 = undefined;
    for (draws) |d| {
        // A folded card fades with its line: the line's alpha is the card's
        // own presence opacity, so the subtree leaves as one piece.
        if (d.frame.opacity <= 0.01) continue;
        const n = s.doc.findNode(d.card.id) orelse continue;
        const parent_id = n.parent_id orelse continue;
        const parent = drawOf(draws, parent_id) orelse continue;
        const from = layout.Vec2{ .x = parent.card.rect.x + parent.card.rect.w - view.origin.x, .y = parent.card.centerY() - view.origin.y };
        const to = layout.Vec2{ .x = d.card.rect.x - view.origin.x, .y = d.card.centerY() - view.origin.y };
        // Selection and hover both light a connector: moving the pointer
        // over a card is the fastest way to see how it hangs in the tree.
        const selected = s.selection != null and (s.selection.? == d.card.id or s.selection.? == parent_id);
        const hovered = s.hover != null and (s.hover.? == d.card.id or s.hover.? == parent_id);
        const op = d.frame.opacity;
        canvas_stroke.stroke(cv, linePoints(from, to, &buf), if (selected) 1.8 else if (hovered) 1.6 else 1.2, if (selected)
            palette.accent.alpha(0.80 * op)
        else if (hovered)
            palette.accent.alpha(0.55 * op)
        else
            palette.card_border.alpha(0.85 * op), null);
    }
    for (s.doc.edges.items) |e| {
        const a = drawOf(draws, e.from_node) orelse continue;
        const b = drawOf(draws, e.to_node) orelse continue;
        const op = @min(a.frame.opacity, b.frame.opacity);
        if (op <= 0.01) continue;
        const from = layout.Vec2{ .x = a.card.rect.x + a.card.rect.w - view.origin.x, .y = a.card.centerY() - view.origin.y };
        const to = layout.Vec2{ .x = b.card.rect.x - view.origin.x, .y = b.card.centerY() - view.origin.y };
        canvas_stroke.stroke(cv, linePoints(from, to, &buf), 1.2, palette.muted.alpha(op), .{ 4, 3 });
    }
}

fn drawOf(draws: []const Drawn, id: i64) ?*const Drawn {
    for (draws, 0..) |_, i| {
        if (draws[i].card.id == id) return &draws[i];
    }
    return null;
}

/// While a link is being dragged: a dashed line from the card's grip to the
/// pointer, and a ring on whatever card it would land on.
fn dragLine(s: *State, cv: *ui.Canvas, view: layout.View, cards: []const layout.Card, pointer: layout.Vec2) void {
    const from_id = switch (s.drag) {
        .link => |l| l.from,
        else => return,
    };
    const card_ = find(cards, from_id) orelse return;
    const grip = layout.linkHandle(card_, view.zoom);
    const from = layout.Vec2{ .x = grip.at.x - view.origin.x, .y = grip.at.y - view.origin.y };
    const to = layout.Vec2{ .x = pointer.x - view.origin.x, .y = pointer.y - view.origin.y };
    // Still on the grip: the preview is the dot alone. A curve whose ends
    // coincide would draw a little loop before the pointer has moved.
    if (layout.Vec2.dist(grip.at, pointer) > 3) {
        var buf: [canvas_stroke.max_points]layout.Vec2 = undefined;
        canvas_stroke.stroke(cv, linePoints(from, to, &buf), 1.4, palette.accent, .{ 4, 3 });
    }
    cv.circle(to.point(), 3, palette.accent);
}

fn find(cards: []const layout.Card, id: i64) ?layout.Card {
    for (cards) |c| {
        if (c.id == id) return c;
    }
    return null;
}

fn zoomBar(s: *State, c: *ui.Context, rect: ui.Rect, view: layout.View) void {
    // The control floats on its own rounded background. It used to sit on a
    // solid plate in the canvas colour, which read as a white block over
    // whatever card passed under it in the light themes. The layer only
    // places it: the layout puts the control at the box's top-right from the
    // current frame's size, not from the canvas's cached rect.
    const layer = ui.div(c).absolute().offset(0, 0).wFull().hFull()
        .row().justifyEnd().itemsStart().pr(8).pt(12);
    defer layer.end();
    const action = kit.zoomBar(c, @intFromFloat(@round(view.zoom * 100)));
    const center: [2]f32 = .{ rect.x + rect.w / 2, rect.y + rect.h / 2 };
    switch (action) {
        .in => s.setZoomAt(1.2, center),
        .out => s.setZoomAt(1.0 / 1.2, center),
        .fit => s.fitCanvas(),
        .actual => s.setZoomAt(1.0 / view.zoom, center),
        .none => {},
    }
}

// ------------------------------------------------------------------- drops

/// A file dropped from another app on a card becomes that node's attachment.
/// The card is found in the same visible list the pointer uses, so a fading
/// ghost never accepts a file. Handled after every box is drawn: the write
/// reloads the document, and no view may still hold the old one.
fn handleDrop(s: *State, c: *ui.Context, cards: []const layout.Card) void {
    const d = c.input.drop orelse return;
    if (s.confirm != null or s.search_open or s.menu.open) return;
    const i = layout.hit(cards, .{ .x = d.point.x, .y = d.point.y }) orelse return;
    // `attach` selects the file node it just made, so the inspector shows
    // the new file rather than the card it landed on.
    _ = app.files.attachDropped(s, cards[i].id, d.urls);
}
