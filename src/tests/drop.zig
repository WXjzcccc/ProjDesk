//! Dropping files from another app onto the canvas, and the file URL → path
//! step underneath it. Also the fold/expand motion: a hidden subtree is gone
//! to the pointer at once, but the frame still draws it while it fades.
const std = @import("std");
const ui = @import("nanoui").ui;
const file_url = @import("../files/url.zig");
const Harness = @import("canvas.zig").Harness;

/// Whether the `title` is drawn inside the canvas — the sidebar has an
/// outline with the same titles, so `hasText` alone cannot tell a card from
/// its row.
fn onCanvas(h: *Harness, title: []const u8) bool {
    for (h.t.ctx.nodes.items) |n| {
        switch (n.content) {
            .text => |tx| {
                if (!std.mem.eql(u8, tx.str, title)) continue;
                const at: ui.Point = .{ .x = n.rect.x + n.rect.w / 2, .y = n.rect.y + n.rect.h / 2 };
                if (h.s.viewport.contains(at)) return true;
            },
            else => {},
        }
    }
    return false;
}

/// A file:// URL for a name in the test's temp folder.
fn dropUrl(gpa: std.mem.Allocator, dir: std.Io.Dir, name: []const u8) ![]u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try dir.realPath(std.testing.io, &buf);
    const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ buf[0..n], name });
    defer gpa.free(path);
    const slash = try gpa.dupe(u8, path);
    defer gpa.free(slash);
    std.mem.replaceScalar(u8, slash, '\\', '/');
    return if (slash[0] == '/')
        std.fmt.allocPrint(gpa, "file://{s}", .{slash})
    else
        std.fmt.allocPrint(gpa, "file:///{s}", .{slash});
}

test "drop: a file URL becomes the path the archive can open" {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "file:///C:/Users/ada/%E4%B8%AD%20%231.txt", "C:/Users/ada/中 #1.txt" },
        .{ "file:///tmp/a%20b.mov", "/tmp/a b.mov" },
        .{ "file://server/share/two.txt", "//server/share/two.txt" },
    };
    for (cases) |case| {
        const path = (try file_url.path(gpa, case[0])) orelse return error.NotAFilePath;
        defer gpa.free(path);
        try std.testing.expectEqualStrings(case[1], path);
    }

    // A link dragged out of a browser is not a file, and neither is a bare
    // scheme with no path behind it.
    try std.testing.expect((try file_url.path(gpa, "https://x.org/a")) == null);
    try std.testing.expect((try file_url.path(gpa, "file://")) == null);
}

test "canvas: a file dropped on a card attaches to that node" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("竞品拆解").?;
    h.frame(target.id, null, 0.8);

    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "拖入 附件.txt", .data = "拖进来的内容" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const file_path = try std.fmt.allocPrint(gpa, "{s}/拖入 附件.txt", .{buf[0..n]});
    defer gpa.free(file_path);
    const slash = try gpa.dupe(u8, file_path);
    defer gpa.free(slash);
    std.mem.replaceScalar(u8, slash, '\\', '/');
    // A Windows drive path needs the third slash; a POSIX path already has
    // its root slash.
    const url = if (slash[0] == '/')
        try std.fmt.allocPrint(gpa, "file://{s}", .{slash})
    else
        try std.fmt.allocPrint(gpa, "file:///{s}", .{slash});
    defer gpa.free(url);

    const before = h.s.doc.files.items.len;
    const at = h.center(target.id);
    h.t.drop(at.x, at.y, &.{url}, "");
    h.t.settle(0.3);

    try std.testing.expectEqual(before + 1, h.s.doc.files.items.len);
    var file_node: ?i64 = null;
    for (h.s.doc.files.items) |f| {
        if (!std.mem.eql(u8, f.name, "拖入 附件.txt")) continue;
        const fn_ = h.s.doc.findNode(f.node_id) orelse continue;
        if (fn_.parent_id != target.id) continue;
        file_node = f.node_id;
    }
    try std.testing.expect(file_node != null);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "文件") != null);
    // The new file node is selected, so the inspector shows its file.
    try std.testing.expectEqual(file_node.?, h.s.selection.?);
}

test "canvas: several dropped files become child nodes, folders are ignored" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("竞品拆解").?;
    h.frame(target.id, null, 0.8);
    const io = std.testing.io;
    try h.tmp.dir.writeFile(io, .{ .sub_path = "多选一.txt", .data = "one" });
    try h.tmp.dir.writeFile(io, .{ .sub_path = "多选二.txt", .data = "two" });
    try h.tmp.dir.createDirPath(io, "不要这个文件夹");

    var urls = [_][]u8{
        try dropUrl(gpa, h.tmp.dir, "多选一.txt"),
        try dropUrl(gpa, h.tmp.dir, "多选二.txt"),
        try dropUrl(gpa, h.tmp.dir, "不要这个文件夹"),
    };
    defer for (urls) |u| gpa.free(u);

    const before = h.s.doc.files.items.len;
    const at = h.center(target.id);
    h.t.drop(at.x, at.y, urls[0..], "");
    h.t.settle(0.3);

    try std.testing.expectEqual(before + 2, h.s.doc.files.items.len);
    var first = false;
    var second = false;
    var folder = false;
    for (h.s.doc.nodes.items) |n| {
        if (n.parent_id != target.id) continue;
        if (std.mem.eql(u8, n.title, "多选一.txt")) first = true;
        if (std.mem.eql(u8, n.title, "多选二.txt")) second = true;
        if (std.mem.eql(u8, n.title, "不要这个文件夹")) folder = true;
    }
    try std.testing.expect(first and second);
    try std.testing.expect(!folder);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "2 个文件节点") != null);
}

/// The opacity of the canvas card whose title is `title` — its absolute
/// ancestor, because the card box carries the presence frame's style.
fn cardOpacity(h: *Harness, title: []const u8) ?f32 {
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
                    if (box.style.absolute) return box.style.opacity;
                    if (box.parent >= h.t.ctx.nodes.items.len) break;
                    idx = box.parent;
                }
            },
            else => {},
        }
    }
    return null;
}

test "canvas: folding a subtree keeps it on screen while it fades" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const group = h.byTitle("需求与范围").?;
    const child = h.byTitle("竞品拆解").?;
    h.frame(group.id, child.id, 0.8);
    h.t.settle(0.3);
    try std.testing.expect(onCanvas(h, "竞品拆解"));

    h.s.toggleCollapsed(group.id);
    h.t.frame();
    // Gone to the pointer, still drawn for the exit: that is the animation,
    // not an instant pop.
    try std.testing.expect(h.t.ctx.animating);
    try std.testing.expect(onCanvas(h, "竞品拆解"));

    // Partway through the exit the card's box is translucent — the motion is
    // actually interpolating, not just delaying the disappearance.
    h.t.advance(0.06);
    const op = cardOpacity(h, "竞品拆解") orelse return error.NoCard;
    try std.testing.expect(op > 0.05 and op < 0.99);

    h.t.settle(0.6);
    try std.testing.expect(!onCanvas(h, "竞品拆解"));
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: expanding a subtree brings its cards back with motion" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const group = h.byTitle("需求与范围").?;
    const child = h.byTitle("竞品拆解").?;
    h.frame(group.id, child.id, 0.8);

    h.s.toggleCollapsed(group.id);
    h.t.settle(0.6);
    try std.testing.expect(!onCanvas(h, "竞品拆解"));

    h.s.toggleCollapsed(group.id);
    h.t.frame();
    try std.testing.expect(h.t.ctx.animating);
    h.t.settle(0.6);
    try std.testing.expect(onCanvas(h, "竞品拆解"));
    try std.testing.expect(!h.t.ctx.animating);
}
