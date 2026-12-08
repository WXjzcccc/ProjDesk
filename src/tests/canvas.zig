//! The canvas, driven through `ui.Tester`: a click selects, a drag moves a
//! card and writes it, the wheel zooms about the pointer, a bubble folds a
//! subtree, and only the link grip changes a card's parent.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const app = @import("../app/state.zig");
const layout = @import("../canvas/layout.zig");
const view_minimap = @import("../views/minimap.zig");
const view_preview = @import("../views/preview.zig");
const file_preview = @import("../files/preview.zig");
const shell = @import("../views/shell.zig");

pub const Point = struct { x: f32, y: f32 };

pub const Harness = struct {
    gpa: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    s: app.State,
    t: ui.Tester = undefined,
    started: bool = false,

    pub fn init(gpa: std.mem.Allocator) !*Harness {
        const self = try gpa.create(Harness);
        errdefer gpa.destroy(self);
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(std.testing.io, &buf);
        const path = try std.fmt.allocPrint(gpa, "{s}/projdesk.db", .{buf[0..n]});
        defer gpa.free(path);
        // The attachment working copies stay in the temp folder: a test run
        // must not add directories to the real `%LOCALAPPDATA%`.
        const cache = try std.fmt.allocPrint(gpa, "{s}/cache", .{buf[0..n]});
        defer gpa.free(cache);
        self.* = .{ .gpa = gpa, .tmp = tmp, .s = try app.State.initAt(gpa, path, cache) };
        // The demo's dates are written relative to the day its library was
        // created (the real day of the run). Judging deadlines by that same
        // day keeps "overdue" and "due soon" stable on any calendar date.
        self.s.today = model.today(std.testing.io);
        try self.t.init(gpa, .init(&self.s, shell.build), .{
            .width = 1440,
            .height = 900,
            .scale = 1,
            .theme = ui.Theme.dark_theme,
        });
        self.started = true;
        self.t.settle(0.5);
        return self;
    }

    pub fn deinit(self: *Harness) void {
        if (self.started) self.t.deinit();
        self.s.deinit();
        self.tmp.cleanup();
        self.gpa.destroy(self);
    }

    /// The rect of the icon named `name` (the title bar's commands are icons,
    /// so a test cannot find them by label). The last one drawn wins.
    pub fn findIcon(self: *Harness, name: []const u8) ?ui.Rect {
        var found: ?ui.Rect = null;
        for (self.t.ctx.nodes.items) |n| switch (n.content) {
            .icon => |ic| if (std.mem.eql(u8, ic.name, name)) {
                found = n.rect;
            },
            else => {},
        };
        return found;
    }

    /// Clicks the icon named `name` in the title bar.
    pub fn clickIcon(self: *Harness, name: []const u8) !void {
        const r = self.findIcon(name) orelse return error.MissingIcon;
        self.t.click(r.x + r.w / 2, r.y + r.h / 2);
    }

    /// Pans so both cards sit inside the canvas at `zoom` (a user's pan).
    pub fn frame(self: *Harness, a: i64, b: ?i64, zoom: f32) void {
        const na = self.s.doc.findNode(a) orelse return;
        const nb = if (b) |id| self.s.doc.findNode(id) orelse na else na;
        const sa = layout.nodeSize(&self.s.doc, a);
        const sb = layout.nodeSize(&self.s.doc, nb.id);
        const left = @min(na.x, nb.x);
        const right = @max(na.x + sa.w, nb.x + sb.w);
        const top = @min(na.y, nb.y);
        const bottom = @max(na.y + sa.h, nb.y + sb.h);
        self.s.zoom = zoom;
        self.s.fitted = true;
        self.s.pan = .{
            self.s.viewport.w / 2 - (left + right) / 2 * zoom,
            self.s.viewport.h / 2 - (top + bottom) / 2 * zoom,
        };
        self.t.settle(0.2);
    }

    /// The middle of a node's card, in window points.
    pub fn center(self: *Harness, id: i64) Point {
        const n = self.s.doc.findNode(id) orelse return .{ .x = 0, .y = 0 };
        const v = self.s.canvasView();
        const size = layout.nodeSize(&self.s.doc, id);
        return .{
            .x = v.origin.x + v.pan.x + (n.x + size.w / 2) * v.zoom,
            .y = v.origin.y + v.pan.y + (n.y + size.h / 2) * v.zoom,
        };
    }

    pub fn byTitle(self: *Harness, title: []const u8) ?model.Node {
        for (self.s.doc.nodes.items) |n| {
            if (std.mem.eql(u8, n.title, title)) return n;
        }
        return null;
    }
};

test "canvas: a click on a card selects its node" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("画布交互规范").?;
    h.frame(target.id, null, 1);
    const at = h.center(target.id);
    h.t.click(at.x, at.y);
    h.t.settle(0.3);

    try std.testing.expectEqual(target.id, h.s.selection.?);
    try std.testing.expectEqualStrings("画布交互规范", h.s.title_buf.text());
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: dragging a card 60 points moves it, and the move is in the file" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("竞品拆解").?;
    h.frame(target.id, null, 1);
    const at = h.center(target.id);
    h.t.drag(at.x, at.y, at.x + 60, at.y + 40);
    h.t.settle(0.5);

    const moved = h.s.doc.findNode(target.id).?;
    try std.testing.expectApproxEqAbs(target.x + 60, moved.x, 2);
    try std.testing.expectApproxEqAbs(target.y + 40, moved.y, 2);

    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    const stored = again.doc.findNode(target.id).?;
    try std.testing.expectApproxEqAbs(moved.x, stored.x, 0.5);
    try std.testing.expectApproxEqAbs(moved.y, stored.y, 0.5);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: an open context menu owns the cursor" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    const group = h.byTitle("需求与范围").?;
    const at = h.center(group.id);
    h.t.moveTo(at.x, at.y);
    try std.testing.expectEqual(ui.Cursor.hand, h.t.ctx.cursor);

    h.t.secondaryClick(at.x, at.y);
    h.t.settle(0.4);
    try std.testing.expect(h.s.menu.open);
    // The canvas must not paint its own cursor over the popover: no grab or
    // crosshair behind a menu.
    h.t.moveTo(at.x, at.y);
    h.t.settle(0.2);
    try std.testing.expect(h.t.ctx.cursor != .open_hand);
    try std.testing.expect(h.t.ctx.cursor != .crosshair);
    try std.testing.expect(h.t.ctx.cursor != .closed_hand);
    // Desktop menus keep the arrow over their rows.
    try std.testing.expect(!h.t.ctx.cursor_hand);
}

test "canvas: the cursor follows what is under the pointer" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    const vp = h.s.viewport;
    const empty = Point{ .x = vp.x + 18, .y = vp.y + vp.h - 18 };
    h.t.moveTo(empty.x, empty.y);
    try std.testing.expectEqual(ui.Cursor.open_hand, h.t.ctx.cursor);

    const group = h.byTitle("需求与范围").?;
    const at = h.center(group.id);
    h.t.moveTo(at.x, at.y);
    try std.testing.expectEqual(ui.Cursor.hand, h.t.ctx.cursor);

    const bubble = Point{ .x = at.x + palette.node_w / 2 * h.s.zoom + 6, .y = at.y };
    h.t.moveTo(bubble.x, bubble.y);
    try std.testing.expectEqual(ui.Cursor.hand, h.t.ctx.cursor);

    h.t.down(empty.x, empty.y);
    h.t.move(empty.x + 12, empty.y);
    try std.testing.expectEqual(ui.Cursor.closed_hand, h.t.ctx.cursor);
    h.t.up();
}

test "canvas: the collapse bubble shows the count only when collapsed" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const group = h.byTitle("需求与范围").?;
    h.t.settle(0.3);
    try std.testing.expect(!h.t.containsText("−2"));
    h.s.toggleCollapsed(group.id);
    h.t.settle(0.5);
    try std.testing.expect(h.t.hasText("+2"));
    h.s.toggleCollapsed(group.id);
    h.t.settle(0.5);
    try std.testing.expect(!h.t.containsText("−2"));
}

test "canvas: a card shows its type, due date and a high-priority chip" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    // A tall file tile moves the root to the middle of the tree; frame it so
    // this test looks at the card's content, not at the opening pan.
    h.s.centerOn(h.s.doc.nodes.items[0].id);
    h.t.settle(0.4);

    var type_seen = false;
    var due_seen = false;
    var high_seen = false;
    for (h.t.ctx.nodes.items) |n| {
        switch (n.content) {
            .text => |tx| {
                const at: ui.Point = .{ .x = n.rect.x + n.rect.w / 2, .y = n.rect.y + n.rect.h / 2 };
                if (!h.s.viewport.contains(at)) continue;
                if (std.mem.eql(u8, tx.str, "里程碑")) type_seen = true;
                if (std.mem.startsWith(u8, tx.str, "截止 ")) due_seen = true;
                if (std.mem.eql(u8, tx.str, "高")) high_seen = true;
            },
            else => {},
        }
    }
    try std.testing.expect(type_seen);
    try std.testing.expect(due_seen);
    try std.testing.expect(high_seen);
}

test "canvas: a file node is a leaf and opens on a double click" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    try std.testing.expect(h.s.doc.files.items.len > 0);
    const file_id = h.s.doc.files.items[0].node_id;
    const file = h.s.doc.fileOfNode(file_id).?;

    // No children, by key or by drop.
    h.s.select(file_id);
    const nodes_before = h.s.doc.nodes.items.len;
    h.s.createChild();
    h.t.settle(0.3);
    try std.testing.expectEqual(nodes_before, h.s.doc.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 0), h.s.doc.childCount(file_id));
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "文件节点不能有子节点") != null);

    const normal = h.byTitle("竞品拆解").?;
    try std.testing.expect(!h.s.reparent(normal.id, file_id));
    h.t.settle(0.2);
    try std.testing.expectEqual(normal.parent_id, h.s.doc.findNode(normal.id).?.parent_id);

    // Double click shows the file in the window's own preview.
    h.frame(file_id, null, 1.0);
    const at = h.center(file_id);
    h.t.doubleClick(at.x, at.y);
    h.t.settle(0.3);
    const p = h.s.preview orelse return error.MissingPreview;
    try std.testing.expectEqual(file.id, p.file_id);
    try std.testing.expectEqual(file_preview.Kind.text, p.kind);
    try std.testing.expect(std.mem.indexOf(u8, p.data, "画布交互规范") != null);
    // The panel names the file and the way out to the system's own program.
    try std.testing.expect(h.t.hasText(file.name));
    try std.testing.expect(h.t.hasText("在系统中打开"));
    try std.testing.expect(h.s.renaming == null);
    try std.testing.expectEqual(file_id, h.s.selection.?);
    try std.testing.expectEqualStrings(file.name, h.s.selected().?.title);

    // Escape closes it, and the desk is back.
    h.t.key(.escape);
    h.t.settle(0.3);
    try std.testing.expect(h.s.preview == null);
}

test "canvas: ctrl+wheel zooms about the pointer" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("画布交互规范").?;
    h.frame(target.id, null, 1);
    const anchor = h.center(target.id);
    const before = h.s.canvasView();
    const world_before = before.toWorld(.{ .x = anchor.x, .y = anchor.y });

    h.t.moveTo(anchor.x, anchor.y); // the wheel is the canvas's from now on
    h.t.setMods(.{ .ctrl = true });
    h.t.scroll(anchor.x, anchor.y, 120);
    h.t.setMods(.{});
    h.t.settle(0.5);

    try std.testing.expect(h.s.zoom > before.zoom + 0.01);
    const world_after = h.s.canvasView().toWorld(.{ .x = anchor.x, .y = anchor.y });
    try std.testing.expectApproxEqAbs(world_before.x, world_after.x, 0.6);
    try std.testing.expectApproxEqAbs(world_before.y, world_after.y, 0.6);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: folding a group hides its children from the pointer" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const group = h.byTitle("需求与范围").?;
    const child = h.byTitle("竞品拆解").?;
    h.frame(group.id, child.id, 0.8);
    // The bubble sits on the card's right edge, halfway down (the left edge
    // is the link grip's).
    const at = h.center(group.id);
    const bubble = Point{
        .x = at.x + palette.node_w / 2 * h.s.zoom + 6,
        .y = at.y,
    };
    h.t.click(bubble.x, bubble.y);
    h.t.settle(0.5);
    try std.testing.expect(h.s.doc.findNode(group.id).?.collapsed);

    // Where the child's card was is now empty background: the click on it
    // only pans, and the selection stays where it was.
    h.s.select(group.id);
    h.t.settle(0.2);
    const hidden_at = h.center(child.id);
    h.t.click(hidden_at.x, hidden_at.y);
    h.t.settle(0.3);
    try std.testing.expectEqual(group.id, h.s.selection.?);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: a card dropped on another only moves, it does not become its child" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const card = h.byTitle("竞品拆解").?;
    const onto = h.byTitle("交互设计").?;
    h.frame(card.id, onto.id, 0.55);
    const from = h.center(card.id);
    const to = h.center(onto.id);
    h.t.drag(from.x, from.y, to.x, to.y);
    h.t.settle(0.5);

    // The body drag is a move: the parent is the same, and the card sits
    // where the pointer left it (on top of the other card).
    const moved = h.s.doc.findNode(card.id).?;
    try std.testing.expectEqual(card.parent_id, moved.parent_id);
    try std.testing.expectApproxEqAbs(card.x + (to.x - from.x) / 0.55, moved.x, 0.6);
    try std.testing.expectApproxEqAbs(card.y + (to.y - from.y) / 0.55, moved.y, 0.6);

    // Written, not just drawn: reopening the library finds both.
    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    const stored = again.doc.findNode(card.id).?;
    try std.testing.expectEqual(card.parent_id, stored.parent_id);
    try std.testing.expectApproxEqAbs(moved.x, stored.x, 0.5);
    try std.testing.expectApproxEqAbs(moved.y, stored.y, 0.5);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: a card cannot be reparented onto its own descendant" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("画布引擎").?;
    const descendant = h.byTitle("拖拽与缩放").?;
    // The rule lives in `reparent`, which every link drop goes through.
    try std.testing.expect(!h.s.reparent(parent.id, descendant.id));
    h.t.settle(0.3);

    const still = h.s.doc.findNode(parent.id).?;
    try std.testing.expectEqual(@as(?i64, h.byTitle("Atlas 客户端 1.0").?.id), still.parent_id);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "不能挂到自己的子节点下") != null);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: dragging a card leaves its children where they are" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("画布引擎").?;
    const child = h.byTitle("布局与命中").?;
    h.frame(parent.id, child.id, 0.8);
    const from = h.center(parent.id);
    h.t.drag(from.x, from.y, from.x + 60, from.y + 40);
    h.t.settle(0.5);

    const moved_parent = h.s.doc.findNode(parent.id).?;
    const moved_child = h.s.doc.findNode(child.id).?;
    // The card the pointer held moved; its child did not. Only the connector
    // across the gap changes.
    const pdx = moved_parent.x - parent.x;
    const pdy = moved_parent.y - parent.y;
    try std.testing.expect(pdx > 20 or pdy > 20);
    try std.testing.expectApproxEqAbs(child.x, moved_child.x, 0.01);
    try std.testing.expectApproxEqAbs(child.y, moved_child.y, 0.01);

    // And that is what the file holds: the child kept its place across a
    // reopen, the parent kept the new one.
    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    const stored_child = again.doc.findNode(child.id).?;
    try std.testing.expectApproxEqAbs(child.x, stored_child.x, 0.5);
    try std.testing.expectApproxEqAbs(child.y, stored_child.y, 0.5);
    const stored_parent = again.doc.findNode(parent.id).?;
    try std.testing.expectApproxEqAbs(moved_parent.x, stored_parent.x, 0.5);
    try std.testing.expectApproxEqAbs(moved_parent.y, stored_parent.y, 0.5);
}

test "canvas: a dropped card stays exactly where it was put" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const a = h.byTitle("交互设计").?;
    const b = h.byTitle("画布引擎").?;
    h.frame(a.id, b.id, 1.0);
    const ca = h.center(a.id);
    const cb = h.center(b.id);
    const aw = layout.nodeSize(&h.s.doc, a.id).w;
    const bw = layout.nodeSize(&h.s.doc, b.id).w;
    // Press inside A's left quarter (clear of the link grip on the edge), so
    // the card extends to the right of the pointer: it can overlap B while
    // the pointer itself lands just beside it.
    const press = Point{ .x = ca.x - aw / 2 + 24, .y = ca.y };
    // Drop so A overlaps B by a few points, with the pointer just clear of B.
    const to = Point{ .x = cb.x - bw / 2 - 3, .y = press.y };
    h.t.drag(press.x, press.y, to.x, to.y);
    h.t.settle(0.4);

    const moved = h.s.doc.findNode(a.id).?;
    // Exact: the delta is the pointer's, integer for integer. The old
    // collision pass threw the card to the nearest free spot instead.
    try std.testing.expectApproxEqAbs(a.x + (to.x - press.x), moved.x, 0.01);
    try std.testing.expectApproxEqAbs(a.y + (to.y - press.y), moved.y, 0.01);
    // And the drop is a move, not a re-parent.
    try std.testing.expectEqual(a.parent_id, moved.parent_id);

    // The file has the same numbers, not a nudged copy.
    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    const stored = again.doc.findNode(a.id).?;
    try std.testing.expectApproxEqAbs(moved.x, stored.x, 0.5);
    try std.testing.expectApproxEqAbs(moved.y, stored.y, 0.5);
}

test "canvas: the link grip re-parents the card it is dragged from" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const from_id = h.byTitle("更新说明").?.id;
    const onto = h.byTitle("安装包与签名").?.id;
    h.s.select(from_id);
    h.frame(from_id, onto, 0.9);
    const at = h.center(from_id);
    // The grip sits on the card's left edge, halfway down (the right edge is
    // the collapse bubble's).
    const grip = Point{ .x = at.x - palette.node_w / 2 * h.s.zoom, .y = at.y };
    const target = h.center(onto);
    h.t.drag(grip.x, grip.y, target.x, target.y);
    h.t.settle(0.5);

    try std.testing.expectEqual(@as(?i64, onto), h.s.doc.findNode(from_id).?.parent_id);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: the zoom bar's plus steps the zoom up" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const start = h.s.zoom;
    try h.t.clickText("＋");
    h.t.settle(0.5);
    try std.testing.expect(h.s.zoom > start + 0.01);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: ctrl+Return adds a child, Delete asks before removing" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("存储层").?;
    h.s.select(parent.id);
    h.t.settle(0.2);
    const before = h.s.doc.nodes.items.len;
    // A child is ⌘↩ (Ctrl+↩ here): Tab is the window's focus cycle.
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter, .ctrl = true });
    h.t.settle(0.4);

    try std.testing.expectEqual(before + 1, h.s.doc.nodes.items.len);
    const fresh = h.s.doc.findNode(h.s.selection.?).?;
    try std.testing.expectEqual(@as(?i64, parent.id), fresh.parent_id);
    // The new node is being named; Escape leaves it as it is.
    try std.testing.expectEqual(fresh.id, h.s.renaming.?);
    h.t.key(.escape);
    h.t.settle(0.3);
    try std.testing.expect(h.s.renaming == null);

    // Delete asks first: cancelling keeps the node.
    h.t.key(.delete);
    h.t.settle(0.3);
    try std.testing.expect(h.s.confirm != null);
    try h.t.clickText("取消");
    h.t.settle(0.4);
    try std.testing.expect(h.s.confirm == null);
    try std.testing.expectEqual(before + 1, h.s.doc.nodes.items.len);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: a card dropped on another keeps its parent and its place" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const moving = h.byTitle("竞品拆解").?;
    const onto = h.byTitle("范围裁剪").?;
    h.frame(moving.id, onto.id, 0.9);
    const from = h.center(moving.id);
    const to = h.center(onto.id);
    h.t.drag(from.x, from.y, to.x, to.y);
    h.t.settle(0.5);

    // Dropped right on the other card: it stays there, overlapping it, and
    // the two keep their places in the tree.
    const a = h.s.doc.findNode(moving.id).?;
    const b = h.s.doc.findNode(onto.id).?;
    const overlap = @abs(a.x - b.x) < palette.node_w and @abs(a.y - b.y) < palette.node_h;
    try std.testing.expect(overlap);
    try std.testing.expectEqual(moving.parent_id, a.parent_id);
    try std.testing.expectEqual(onto.parent_id, b.parent_id);
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: a connector is drawn as one filled ribbon, not stacked capsules" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("需求与范围").?;
    const child = h.byTitle("竞品拆解").?;
    h.frame(parent.id, child.id, 1.4);

    // A capsule per sample double-composites at every join, which is the
    // bead the old connectors showed. The canvas draws no solid capsules
    // of its own now; a connector is one ribbon, as triangles.
    const kind_segment: f32 = 6; // nanoui's gpu.Kind: a round-capped line
    const kind_triangle: f32 = 7;
    var ribbon: usize = 0;
    var capsules: usize = 0;
    for (h.t.instances.items) |inst| {
        if (inst.kind == kind_triangle) ribbon += 1;
        if (inst.kind == kind_segment and inst.border_color[0] <= 0) capsules += 1;
    }
    try std.testing.expect(ribbon > 8);
    try std.testing.expectEqual(@as(usize, 0), capsules);
    try std.testing.expect(!h.t.ctx.animating);
}
