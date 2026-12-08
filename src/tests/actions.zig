//! What the shell does with the state: the canvas's context menu, a group's
//! read-only view, the project switcher and the 新建项目 dialog. They drive the
//! whole window (`view_shell.build`), so they live beside `src/tests/canvas.zig`
//! and share its harness.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const store_schema = @import("../data/schema.zig");
const palette = @import("../ui/palette.zig");
const app = @import("../app/state.zig");
const shell = @import("../views/shell.zig");
const tests_canvas = @import("canvas.zig");

const Harness = tests_canvas.Harness;

/// Clicks the *last* node drawing `text`: overlays (a dialog or a menu) are
/// built after the panels, so the same label in the sidebar comes first.
fn clickLast(t: *ui.Tester, text: []const u8) !void {
    var found: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text)) {
            found = n.rect;
        },
        else => {},
    };
    const r = found orelse return error.TextNotFound;
    t.click(r.x + r.w / 2, r.y + r.h / 2);
}

const Point = tests_canvas.Point;

test "canvas: a right press opens the node menu, and its items act" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("画布交互规范").?;
    h.frame(target.id, null, 1);
    const at = h.center(target.id);
    h.t.secondaryClick(at.x, at.y);
    h.t.settle(0.4);
    try std.testing.expect(h.s.menu.open);
    try std.testing.expectEqual(target.id, h.s.menu.node_id);
    // The menu's own labels are on screen.
    try std.testing.expect(h.t.hasText("新建子节点"));
    try std.testing.expect(h.t.hasText("删除节点"));

    // The rows the menu offers, including the type submenu's project types.
    try std.testing.expect(h.t.hasText("新建兄弟节点"));
    try std.testing.expect(h.t.hasText("重命名"));
    try std.testing.expect(h.t.hasText("复制标题"));
    try std.testing.expect(h.t.hasText("改类型"));

    // The actions behind the rows (the rows themselves are `kit.menu`'s own
    // hit-testing, covered by the kit's tests).
    h.s.closeMenu();
    const before = h.s.doc.childCount(target.id);
    h.s.createChildOf(target.id);
    h.t.settle(0.4);
    try std.testing.expectEqual(target.id, h.s.doc.findNode(h.s.selection.?).?.parent_id);
    try std.testing.expectEqual(before + 1, h.s.doc.childCount(target.id));
    try std.testing.expect(!h.s.menu.open);
}

test "canvas: a group shows one root per project, read-only" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // A second project in the same group as the demo, with one root.
    const st = h.s.db().?;
    const gid = h.s.groups.items[0].id;
    const schema = @import("../data/schema.zig");
    const pid = try schema.createProject(st, h.s.io, "第二个项目", "");
    try schema.setProjectGroup(st, pid, gid);
    // One root of its own, so the group has two trees on one canvas.
    _ = try schema.insertNode(st, h.s.io, .{ .project_id = pid, .title = "另一个根" });
    h.s.reloadProjects() catch {};
    h.s.openGroup(gid);
    h.t.settle(0.5);

    try std.testing.expectEqual(@as(?i64, gid), h.s.group_id);
    try std.testing.expectEqual(@as(usize, 2), h.s.doc.projects.items.len);
    // Each project contributes its own root, so there are two roots.
    var roots: usize = 0;
    for (h.s.doc.nodes.items) |n| {
        if (n.parent_id == null) roots += 1;
    }
    try std.testing.expect(roots >= 2);
    try std.testing.expect(!h.t.ctx.animating);

    // Back to a single project: the group view is left behind.
    h.s.closeGroup();
    h.t.settle(0.4);
    try std.testing.expectEqual(@as(?i64, null), h.s.group_id);
}

test "canvas: a node made from another view never holds the keyboard" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // Make a node while looking at the files table: the rename field lives on
    // the canvas, so it must not be armed here — an undrawn field that still
    // wants focus swallows typing into whichever node was last selected.
    try h.t.clickText("文件");
    h.t.settle(0.3);
    try h.clickIcon("plus");
    h.t.settle(0.4);
    try std.testing.expect(h.s.renaming == null);

    const made = h.s.selection.?;
    // Copy the title: the document's strings die with the next reload.
    var before_buf: [64]u8 = undefined;
    const before_len = @min(h.s.doc.findNode(made).?.title.len, before_buf.len);
    @memcpy(before_buf[0..before_len], h.s.doc.findNode(made).?.title[0..before_len]);
    const before = before_buf[0..before_len];

    // Back on the canvas, type without clicking anything: nothing may change.
    try h.t.clickText("画布");
    h.t.settle(0.4);
    h.t.typeText("abc");
    h.t.key(.enter);
    h.t.settle(0.3);
    try std.testing.expectEqualStrings(before, h.s.doc.findNode(made).?.title);
    try std.testing.expect(h.s.renaming == null);
}

test "canvas: a toast does not lock the top bar" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // Every command raises a 3.2s toast; the bar must stay live underneath it.
    h.s.newProject("提示测试");
    h.t.settle(0.2);
    try std.testing.expect(h.s.toastText().len > 0);
    try h.clickIcon("plus");
    h.t.settle(0.4);
    try std.testing.expectEqual(@as(usize, 1), h.s.doc.nodes.items.len);
}

test "canvas: Ctrl+Return in a field does not add a node" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const n = h.byTitle("存储层").?;
    h.s.select(n.id);
    h.t.settle(0.2);
    h.s.notes_buf.focus();
    h.t.frame();
    h.t.frame();
    // The field is the one taking keys now.
    try std.testing.expect(h.t.ctx.focus != 0);
    const before = h.s.doc.nodes.items.len;
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter, .ctrl = true });
    h.t.settle(0.4);
    try std.testing.expectEqual(before, h.s.doc.nodes.items.len);
}

test "canvas: a new child lands below its siblings, in the parent's next column" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("存储层").?;
    var lowest: f32 = parent.y;
    for (h.s.doc.nodes.items) |n| {
        if (n.parent_id) |p| {
            if (p == parent.id) lowest = @max(lowest, n.y);
        }
    }
    h.s.select(parent.id);
    h.s.createChild();
    h.t.settle(0.3);
    const fresh = h.s.doc.findNode(h.s.selection.?).?;
    try std.testing.expectApproxEqAbs(parent.x + palette.node_gap_x, fresh.x, 1);
    try std.testing.expect(fresh.y > lowest);
    try std.testing.expect(fresh.y <= lowest + palette.node_gap_y + 1);
}

test "canvas: a new node is born clear of every other card" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const parent = h.byTitle("存储层").?;
    h.s.select(parent.id);
    var i: usize = 0;
    // Enough children to run past the parent's own column.
    while (i < 6) : (i += 1) h.s.createChild();
    h.t.settle(0.4);

    for (h.s.doc.nodes.items, 0..) |a, ai| {
        for (h.s.doc.nodes.items[ai + 1 ..]) |b| {
            const overlap = @abs(a.x - b.x) < palette.node_w and @abs(a.y - b.y) < palette.node_h;
            try std.testing.expect(!overlap);
        }
    }
}

test "canvas: the project switcher menu stays up after the click" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    try h.t.clickText("Atlas 客户端 1.0  ▼");
    h.t.settle(0.6);
    // A menu whose flag was a per-frame local fades out in ~0.43s and its rows
    // are gone; one that lives keeps drawing them.
    try std.testing.expect(h.s.switcher_open);
    try std.testing.expect(h.t.hasText("分组：客户端产品"));
    try std.testing.expect(!h.t.ctx.animating);
}

test "canvas: a group's view refuses structural writes" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const gid = h.s.groups.items[0].id;
    h.s.openGroup(gid);
    h.t.settle(0.5);
    const before = h.s.doc.nodes.items.len;
    h.s.createChild();
    h.t.settle(0.3);
    try std.testing.expectEqual(before, h.s.doc.nodes.items.len);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "只读") != null);

    // The inspector explains instead of offering fields.
    try std.testing.expect(h.t.hasText("整组视图只读：可以点选、拖动、缩放；改结构请进入具体项目。"));
}

test "canvas: a group's node keeps its own project's parent" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const schema = @import("../data/schema.zig");
    const st = h.s.db().?;
    const gid = h.s.groups.items[0].id;
    const other = try schema.createProject(st, h.s.io, "另一个项目", "");
    try schema.setProjectGroup(st, other, gid);
    _ = try schema.insertNode(st, h.s.io, .{
        .project_id = other,
        .title = "另一个根",
    });
    h.s.reloadProjects() catch {};
    h.s.openGroup(gid);
    h.t.settle(0.5);
    try std.testing.expect(h.s.readOnly());

    // A cross-project parent is refused at the writable layer.
    const atlas_root = h.byTitle("Atlas 客户端 1.0").?.id;
    try std.testing.expectError(error.CrossProject, schema.insertNode(st, h.s.io, .{
        .project_id = other,
        .parent_id = atlas_root,
        .title = "跨项目",
    }));
}

test "canvas: a menu row acts on the card the menu was opened on" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("画布引擎").?;
    h.s.openMenu(target.id, .{ 700, 400 });
    h.t.settle(0.6);

    // 新建子节点: the row itself is clicked (not the command called directly):
    // the canvas used to close the menu on the very press that landed on it.
    const kids = h.s.doc.childCount(target.id);
    try h.t.clickText("新建子节点");
    h.t.settle(0.5);
    try std.testing.expectEqual(kids + 1, h.s.doc.childCount(target.id));
    try std.testing.expect(!h.s.menu.open);

    // 折叠子树 folds the card it belongs to.
    h.s.openMenu(target.id, .{ 700, 400 });
    h.t.settle(0.6);
    try h.t.clickText("折叠子树");
    h.t.settle(0.5);
    try std.testing.expect(h.s.doc.findNode(target.id).?.collapsed);

    // 复制标题 puts the title on the clipboard and says so.
    h.s.openMenu(target.id, .{ 700, 400 });
    h.t.settle(0.6);
    try h.t.clickText("复制标题");
    h.t.settle(0.4);
    try std.testing.expectEqualStrings("已复制标题", h.s.toastText());
}

test "canvas: a click outside the menu closes it and touches nothing" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("画布引擎").?;
    const kids = h.s.doc.childCount(target.id);
    const selected = h.s.selection;
    h.s.openMenu(target.id, .{ 700, 400 });
    h.t.settle(0.6);
    // Far from the popover, on the canvas.
    h.t.click(420, 200);
    h.t.settle(0.5);
    try std.testing.expect(!h.s.menu.open);
    try std.testing.expectEqual(kids, h.s.doc.childCount(target.id));
    _ = selected;

    // The press that dismissed it must not also drag a card.
    try std.testing.expect(h.s.drag == .none);
}

test "canvas: a new project can join a group from its dialog" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    try h.clickIcon("square.grid.2x2");
    h.t.settle(0.4);
    h.t.typeText("第二个产品");
    h.t.settle(0.2);
    // The dialog's 分组 dropdown opens on 不归组; pick an existing group
    // from its list.
    try std.testing.expect(h.t.hasText("所属分组"));
    try clickLast(&h.t, "不归组");
    h.t.settle(0.3);
    try clickLast(&h.t, "客户端产品");
    h.t.settle(0.3);
    h.t.settle(0.2);
    try h.t.clickText("创建");
    h.t.settle(0.5);

    const pid = h.s.project_id;
    var found = false;
    for (h.s.projects.items) |p| {
        if (p.id == pid) {
            found = true;
            try std.testing.expect(p.group_id != null);
            try std.testing.expectEqual(h.s.groups.items[0].id, p.group_id.?);
        }
    }
    try std.testing.expect(found);
    try std.testing.expectEqual(@as(?i64, null), h.s.group_id);
}

test "canvas: a project can be renamed and given a goal from its own dialog" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const pid = h.s.project_id;
    // The sidebar's … on the project row opens 项目设置.
    try clickLast(&h.t, "…");
    h.t.settle(0.4);
    try std.testing.expectEqual(@as(?app.Confirm, .{ .project = pid }), h.s.confirm);

    h.s.project_buf.set("改过的名字");
    h.s.goal_buf.set("让画布手感对齐 Finder");
    try clickLast(&h.t, "保存");
    h.t.settle(0.5);
    try std.testing.expectEqual(@as(?app.Confirm, null), h.s.confirm);
    try std.testing.expectEqualStrings("改过的名字", h.s.doc.project.name);
    try std.testing.expectEqualStrings("让画布手感对齐 Finder", h.s.doc.project.goal);
    // And the sidebar's own list was reloaded with the new name.
    var listed = false;
    for (h.s.projects.items) |pr| {
        if (pr.id == pid) {
            listed = true;
            try std.testing.expectEqualStrings("改过的名字", pr.name);
        }
    }
    try std.testing.expect(listed);
}

test "canvas: deleting a project asks first, then leaves the library consistent" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // A second project, so there is something left after the delete.
    h.s.newProject("要删掉的");
    h.t.settle(0.4);
    try std.testing.expectEqual(@as(usize, 2), h.s.projects.items.len);
    const doomed = h.s.project_id;

    h.s.confirm = .{ .delete_project = doomed };
    h.t.settle(0.4);
    try std.testing.expect(h.t.hasText("删除整个项目？"));
    try clickLast(&h.t, "取消");
    h.t.settle(0.3);
    try std.testing.expectEqual(@as(usize, 2), h.s.projects.items.len);

    h.s.confirm = .{ .delete_project = doomed };
    h.t.settle(0.4);
    try clickLast(&h.t, "删除");
    h.t.settle(0.5);
    try std.testing.expectEqual(@as(usize, 1), h.s.projects.items.len);
    try std.testing.expectEqual(h.s.projects.items[0].id, h.s.project_id);
    try std.testing.expectEqual(@as(usize, 21), h.s.doc.nodes.items.len);
}

test "canvas: Ctrl+K finds a node and brings it into view" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const target = h.byTitle("安装包与签名").?;
    // Park the canvas somewhere else: the point of the switcher is that the
    // card is off screen.
    h.s.pan = .{ 4000, 4000 };
    h.t.settle(0.3);
    const parked = h.s.pan;

    _ = h.t.shortcut(.{ .key = 'k', .ctrl = true });
    h.t.settle(0.4);
    try std.testing.expect(h.s.search_open);
    h.t.typeText("安装包");
    h.t.settle(0.4);
    // The list narrows to the node, showing where it sits.
    try std.testing.expect(h.t.hasText("安装包与签名"));

    h.t.key(.enter);
    h.t.settle(0.6);
    try std.testing.expectEqual(@as(?i64, target.id), h.s.selection);
    try std.testing.expect(!h.s.search_open);
    // The view followed the pick instead of leaving the card off screen.
    try std.testing.expect(h.s.pan[0] != parked[0] or h.s.pan[1] != parked[1]);
}

test "canvas: Escape closes the switcher without moving the selection" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const before = h.s.selection;
    _ = h.t.shortcut(.{ .key = 'k', .ctrl = true });
    h.t.settle(0.4);
    h.t.typeText("竞品");
    h.t.settle(0.3);
    h.t.key(.escape);
    h.t.settle(0.4);
    try std.testing.expect(!h.s.search_open);
    try std.testing.expectEqual(before, h.s.selection);
}

test "canvas: Enter with no match does nothing" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const before = h.s.selection;
    _ = h.t.shortcut(.{ .key = 'k', .ctrl = true });
    h.t.settle(0.4);
    h.t.typeText("没有这个东西");
    h.t.settle(0.3);
    try std.testing.expect(h.t.hasText("没有匹配的节点"));
    h.t.key(.enter);
    h.t.settle(0.4);
    // Still open: there was nothing to take.
    try std.testing.expect(h.s.search_open);
    try std.testing.expectEqual(before, h.s.selection);
}

/// The text's centre x, in window points.
fn midX(t: *ui.Tester, label: []const u8) !f32 {
    const r = t.findText(label) orelse return error.MissingElement;
    return r.x + r.w / 2;
}

test "dialogs: delete is left, then cancel, then confirm" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // Project settings: [删除项目] ... [取消] [保存]
    h.s.confirm = .{ .project = h.s.project_id };
    h.s.project_buf.set(h.s.doc.project.name);
    h.s.goal_buf.set(h.s.doc.project.goal);
    h.t.settle(0.4);
    try std.testing.expect(try midX(&h.t, "删除项目") < try midX(&h.t, "取消"));
    try std.testing.expect(try midX(&h.t, "取消") < try midX(&h.t, "保存"));

    // Group settings: the same three roles.
    h.s.confirm = .{ .group = h.s.groups.items[0].id };
    h.s.group_buf.set(h.s.groups.items[0].name);
    h.t.settle(0.4);
    try std.testing.expect(try midX(&h.t, "删除分组") < try midX(&h.t, "取消"));
    try std.testing.expect(try midX(&h.t, "取消") < try midX(&h.t, "保存"));

    // Creation has no delete: [取消] [创建].
    h.s.confirm = .new_project;
    h.t.settle(0.4);
    try std.testing.expect(try midX(&h.t, "取消") < try midX(&h.t, "创建"));

    // A destructive confirmation keeps the same left-hand delete.
    h.s.confirm = .{ .delete_node = h.s.selection.? };
    h.t.settle(0.4);
    try std.testing.expect(try midX(&h.t, "删除") < try midX(&h.t, "取消"));
}

test "canvas: the project dialog stacks its parts instead of running them on one row" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    h.s.confirm = .{ .project = h.s.project_id };
    h.s.project_buf.set(h.s.doc.project.name);
    h.s.goal_buf.set(h.s.doc.project.goal);
    h.t.settle(0.5);

    // A `defer box.end()` opened before two more boxes closes at the end of the
    // function, not at the end of its scope: everything after it became its
    // children and the dialog drew as one row. Each part must sit on its own.
    const title = h.t.findText("项目设置").?;
    const group = h.t.findText("所属分组").?;
    const goal = h.t.findText("目标").?;
    const del = h.t.findText("删除项目").?;
    try std.testing.expect(group.y > title.y + 10);
    try std.testing.expect(goal.y > group.y + 10);
    try std.testing.expect(del.y > goal.y + 10);
    // Fields and buttons share the dialog's width, not a sliver of it.
    const button = h.t.findText("保存").?;
    try std.testing.expect(button.y + button.h <= title.y + 320);
}
