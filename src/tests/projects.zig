//! The project side of the sidebar: moving a project between groups from
//! its settings dialog, and by dragging its row onto a group (or onto the
//! drop zone that takes it out). Kept apart from `src/tests/actions.zig` so that file
//! stays under the 600-line ceiling.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const Harness = @import("canvas.zig").Harness;

/// Clicks the last text box drawing `label`: dialogs and menus are built
/// after the sidebar, so their copy is the one that should receive the press.
fn clickLast(t: *ui.Tester, label: []const u8) !void {
    var found: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            if (std.mem.eql(u8, tx.str, label)) found = n.rect;
        },
        else => {},
    };
    const r = found orelse return error.MissingElement;
    t.click(r.x + r.w / 2, r.y + r.h / 2);
}

fn sidebarRect(t: *ui.Tester, label: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |n| {
        switch (n.content) {
            .text => |tx| {
                if (!std.mem.eql(u8, tx.str, label)) continue;
                if (n.rect.x >= palette.sidebar_w or n.rect.y <= palette.title_bar_h) continue;
                return n.rect;
            },
            else => {},
        }
    }
    return null;
}

test "canvas: a project changes groups from its settings dialog" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const pid = h.s.project_id;
    const gid = h.s.groups.items[0].id;
    h.s.confirm = .{ .project = pid };
    h.s.project_buf.set(h.s.doc.project.name);
    h.s.goal_buf.set(h.s.doc.project.goal);
    h.t.settle(0.5);
    try std.testing.expectEqual(gid, h.s.edit_group);

    // The current group is the picker's label; open it and leave the group.
    try clickLast(&h.t, "客户端产品");
    h.t.settle(0.3);
    try std.testing.expect(h.s.group_menu);
    try clickLast(&h.t, "不归组");
    h.t.settle(0.3);
    try std.testing.expectEqual(@as(i64, 0), h.s.edit_group);
    try clickLast(&h.t, "保存");
    h.t.settle(0.5);
    var after_leave: ?i64 = null;
    for (h.s.projects.items) |p| if (p.id == pid) {
        after_leave = p.group_id;
    };
    try std.testing.expectEqual(@as(?i64, null), after_leave);

    // Open it again and put it back into the group.
    h.s.confirm = .{ .project = pid };
    h.s.project_buf.set(h.s.doc.project.name);
    h.s.goal_buf.set(h.s.doc.project.goal);
    h.s.edit_group = -1;
    h.t.settle(0.4);
    try clickLast(&h.t, "不归组");
    h.t.settle(0.3);
    try clickLast(&h.t, "客户端产品");
    h.t.settle(0.3);
    try std.testing.expectEqual(gid, h.s.edit_group);
    try clickLast(&h.t, "保存");
    h.t.settle(0.5);
    var after_join: ?i64 = null;
    for (h.s.projects.items) |p| if (p.id == pid) {
        after_join = p.group_id;
    };
    try std.testing.expectEqual(@as(?i64, gid), after_join);
}

test "canvas: dragging a project row moves it between groups" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    h.s.newProject("拖动测试");
    h.t.settle(0.5);
    const gid = h.s.groups.items[0].id;
    const from = sidebarRect(&h.t, "拖动测试") orelse return error.MissingElement;
    const to = sidebarRect(&h.t, "客户端产品") orelse return error.MissingElement;
    h.t.drag(from.x + from.w / 2, from.y + from.h / 2, to.x + to.w / 2, to.y + to.h / 2);
    h.t.settle(0.5);

    var joined = false;
    for (h.s.projects.items) |p| {
        if (std.mem.eql(u8, p.name, "拖动测试")) {
            joined = true;
            try std.testing.expectEqual(@as(?i64, gid), p.group_id);
        }
    }
    try std.testing.expect(joined);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "分组") != null);

    // Now carry it onto the drop zone that appears while dragging.
    const again = sidebarRect(&h.t, "拖动测试") orelse return error.MissingElement;
    h.t.down(again.x + again.w / 2, again.y + again.h / 2);
    h.t.move(again.x + again.w / 2 + 14, again.y + again.h / 2 + 14);
    const zone = h.t.findText("移出分组") orelse return error.MissingElement;
    h.t.move(zone.x + zone.w / 2, zone.y + zone.h / 2);
    h.t.up();
    h.t.settle(0.5);

    for (h.s.projects.items) |p| {
        if (std.mem.eql(u8, p.name, "拖动测试")) {
            try std.testing.expectEqual(@as(?i64, null), p.group_id);
        }
    }
}

test "canvas: a group can be created from the new-project dialog's dropdown" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    try h.clickIcon("square.grid.2x2");
    h.t.settle(0.4);
    try h.t.clickText("例如：官网改版");
    h.t.settle(0.2);
    h.t.typeText("带分组的新项目");
    h.t.settle(0.2);
    // The dropdown lists the existing groups and offers a new one.
    try clickLast(&h.t, "不归组");
    h.t.settle(0.3);
    try clickLast(&h.t, "＋ 新建分组");
    h.t.settle(0.3);
    h.t.typeText("研究项目");
    h.t.settle(0.2);
    try h.t.clickText("新建");
    h.t.settle(0.4);

    // The created group is selected by the dropdown, and the project lands in
    // it when the dialog is confirmed.
    try std.testing.expect(h.t.hasText("研究项目"));
    try h.t.clickText("创建");
    h.t.settle(0.5);

    var made: ?i64 = null;
    for (h.s.projects.items) |p| {
        if (std.mem.eql(u8, p.name, "带分组的新项目")) made = p.group_id;
    }
    try std.testing.expect(made != null);
    const gid = made.?;
    var name: []const u8 = "";
    for (h.s.groups.items) |g| if (g.id == gid) {
        name = g.name;
    };
    try std.testing.expectEqualStrings("研究项目", name);
}

test "canvas: the project dialog can move a project into a new group" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // The sidebar's … opens 项目设置 on the seeded project, whose group is
    // the picker's label (the sidebar has a row of the same name).
    try clickLast(&h.t, "…");
    h.t.settle(0.4);
    try clickLast(&h.t, "客户端产品");
    h.t.settle(0.3);
    try clickLast(&h.t, "＋ 新建分组");
    h.t.settle(0.3);
    h.t.typeText("归档");
    h.t.settle(0.2);
    try h.t.clickText("新建");
    h.t.settle(0.4);
    try std.testing.expect(h.t.hasText("归档"));
    try h.t.clickText("保存");
    h.t.settle(0.5);

    const pid = h.s.project_id;
    var moved: ?i64 = null;
    for (h.s.projects.items) |p| if (p.id == pid) {
        moved = p.group_id;
    };
    try std.testing.expect(moved != null);
    var name: []const u8 = "";
    for (h.s.groups.items) |g| if (g.id == moved.?) {
        name = g.name;
    };
    try std.testing.expectEqualStrings("归档", name);
}
