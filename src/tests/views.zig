//! The views around the canvas: the three view switches, a timeline row, the
//! inspector's title field, and cancelling a rename.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const app = @import("../app/state.zig");
const file_icons = @import("../files/icons.zig");
const layout = @import("../canvas/layout.zig");
const shell = @import("../views/shell.zig");

const Bench = struct {
    gpa: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    s: app.State,
    t: ui.Tester = undefined,
    started: bool = false,

    fn init(gpa: std.mem.Allocator) !*Bench {
        const self = try gpa.create(Bench);
        errdefer gpa.destroy(self);
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(std.testing.io, &buf);
        const path = try std.fmt.allocPrint(gpa, "{s}/views.db", .{buf[0..n]});
        defer gpa.free(path);
        const cache = try std.fmt.allocPrint(gpa, "{s}/cache", .{buf[0..n]});
        defer gpa.free(cache);
        self.* = .{ .gpa = gpa, .tmp = tmp, .s = try app.State.initAt(gpa, path, cache) };
        // The demo's dates are written relative to the day its library was
        // created (the real day of the run), so judge them by that day too.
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

    fn deinit(self: *Bench) void {
        if (self.started) self.t.deinit();
        self.s.deinit();
        self.tmp.cleanup();
        self.gpa.destroy(self);
    }

    fn byTitle(self: *Bench, title: []const u8) ?model.Node {
        for (self.s.doc.nodes.items) |n| {
            if (std.mem.eql(u8, n.title, title)) return n;
        }
        return null;
    }
};

test "views: a file node is a tall tile with a wrapped name and its icon" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();
    const file_id = b.s.doc.files.items[0].node_id;
    b.s.select(file_id);
    b.s.centerOn(file_id);
    b.t.settle(0.4);

    const view = b.s.canvasView();
    var all = try layout.allCards(&b.s.doc, gpa, view);
    defer all.deinit(gpa);
    var rect: ui.Rect = .{};
    for (all.items) |card| {
        if (card.id == file_id) rect = card.rect;
    }
    try std.testing.expect(rect.h > rect.w);
    try std.testing.expectApproxEqAbs(palette.file_h * b.s.zoom, rect.h, 1);
    try std.testing.expectApproxEqAbs(palette.file_w * b.s.zoom, rect.w, 1);

    var lines: usize = 0;
    var icon: bool = false;
    for (b.t.ctx.nodes.items) |node| {
        const at: ui.Point = .{ .x = node.rect.x + node.rect.w / 2, .y = node.rect.y + node.rect.h / 2 };
        if (!rect.contains(at)) continue;
        switch (node.content) {
            .image => |im| switch (im.source) {
                .pixels => |p| if (p.width > 0) {
                    icon = true;
                },
                else => {},
            },
            .text => {
                lines += 1;
                // The tile centres its lines under the icon.
                try std.testing.expectApproxEqAbs(rect.x + rect.w / 2, at.x, 2);
            },
            else => {},
        }
    }
    try std.testing.expect(icon);
    try std.testing.expect(lines >= 3);
}

test "file icons: cache keys are the lowercased suffixes" {
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings(".md", file_icons.extension("notes/Plan.MD", &buf));
    try std.testing.expectEqualStrings(".txt", file_icons.extension("C:\\tmp\\a.b.txt", &buf));
    try std.testing.expectEqualStrings("", file_icons.extension("README", &buf));
    try std.testing.expectEqualStrings("", file_icons.extension("folder.", &buf));
}

test "file icons: the shell gives a mark for a known suffix" {
    if (comptime @import("builtin").os.tag != .windows) return;
    const gpa = std.testing.allocator;
    var cache: file_icons.Cache = .{};
    defer cache.deinit(gpa);
    const icon = cache.get(gpa, "plan.md") orelse return error.NoSystemIcon;
    try std.testing.expect(icon.width > 0 and icon.height > 0);
    try std.testing.expectEqual(@as(usize, icon.width * icon.height * 4), icon.bgra.len);
    var has_alpha = false;
    for (0..icon.width * icon.height) |i| {
        if (icon.bgra[i * 4 + 3] != 0) has_alpha = true;
    }
    try std.testing.expect(has_alpha);
}

test "views: the sidebar switches both views" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    try b.t.clickText("文件");
    b.t.settle(0.5);
    try std.testing.expectEqual(app.View.files, b.s.mode);
    try std.testing.expect(b.t.hasText("画布交互规范.md"));
    try b.t.clickText("画布");
    b.t.settle(0.5);
    try std.testing.expectEqual(app.View.canvas, b.s.mode);
    try std.testing.expect(!b.t.ctx.animating);
}

test "views: the timeline's first rows select their nodes" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    // The rows sit under the panel's head and ticks; the second row is the
    // root's first child (the demo's 需求与范围).
    const body_top = 900 - palette.timeline_h + 10 + 22 + 4 + 14 + 4;
    const row_y = body_top + 26 * 1 + 13;
    b.t.click(320, row_y);
    b.t.settle(0.5);
    try std.testing.expectEqual(b.byTitle("需求与范围").?.id, b.s.selection.?);
    try std.testing.expectEqualStrings("需求与范围", b.s.title_buf.text());
    try std.testing.expect(!b.t.ctx.animating);
}

/// Clicks the last node drawing `text`: menu rows and picker options are
/// built after the canvas and the inspector.
fn clickLast(t: *ui.Tester, text: []const u8) !void {
    var found: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            if (std.mem.eql(u8, tx.str, text)) found = n.rect;
        },
        else => {},
    };
    const r = found orelse return error.MissingElement;
    t.click(r.x + r.w / 2, r.y + r.h / 2);
}

test "views: the type picker opens a list and changes the node's type" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    try clickLast(&b.t, "任务");
    b.t.settle(0.3);
    try std.testing.expect(b.s.kind_menu_open);

    // The list is a popover above everything else, so its own 分组 row is
    // the last one on screen.
    try clickLast(&b.t, "分组");
    b.t.settle(0.4);
    try std.testing.expect(!b.s.kind_menu_open);
    const fresh = b.s.doc.findNode(target.id).?;
    try std.testing.expectEqualStrings("分组", b.s.doc.kindName(fresh.kind_id));
}

test "views: switching a segmented control animates its fill" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    try b.t.clickText("周");
    // The click changes the scale; the fill's opacity tween must keep the
    // frame loop awake for a moment rather than snapping.
    try std.testing.expectEqual(app.Scale.weeks, b.s.scale);
    b.t.frame();
    try std.testing.expect(b.t.ctx.animating);
    b.t.settle(0.5);
    try std.testing.expect(!b.t.ctx.animating);
}

test "views: the dividers resize the panels" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    // The sidebar's strip sits just right of the panel.
    const sx = b.s.sidebar_w + 3;
    b.t.drag(sx, 300, sx + 40, 300);
    b.t.settle(0.2);
    try std.testing.expectApproxEqAbs(@as(f32, 288), b.s.sidebar_w, 3);

    // The inspector's divider drags leftwards to widen it.
    const ix = 1440 - b.s.inspector_w - 3;
    b.t.drag(ix, 300, ix - 40, 300);
    b.t.settle(0.2);
    try std.testing.expectApproxEqAbs(@as(f32, 360), b.s.inspector_w, 3);

    // The timeline's strip is above it; dragging up makes the timeline taller.
    const ty = 900 - b.s.timeline_h - 3;
    b.t.drag(700, ty, 700, ty - 40);
    b.t.settle(0.2);
    try std.testing.expectApproxEqAbs(@as(f32, 208), b.s.timeline_h, 3);
}

test "views: closing the calendar clears its mask" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();
    b.t.settle(0.3);

    const before = try b.t.render(gpa);
    defer before.deinit(gpa);
    try b.t.clickText("日");
    b.t.settle(0.3);
    b.t.click(700, 400); // the calendar is on the inspector, this is the canvas
    b.t.settle(0.4);
    try std.testing.expect(b.s.date_pick == null);

    const after = try b.t.render(gpa);
    defer after.deinit(gpa);
    // A point under the old full-window mask: if the mask were left behind,
    // this pixel would still be darkened by it.
    const at = (300 * after.width + 300) * 4;
    try std.testing.expectEqualSlices(u8, before.bytes[at .. at + 4], after.bytes[at .. at + 4]);
}

test "views: one click outside the calendar closes it" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    try b.t.clickText("日");
    b.t.settle(0.3);
    try std.testing.expect(b.s.date_pick != null);
    b.t.click(700, 400);
    b.t.settle(0.3);
    try std.testing.expect(b.s.date_pick == null);
}

test "views: one click outside the type manager closes it" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    try b.t.clickText("管理类型…");
    b.t.settle(0.3);
    try std.testing.expect(b.s.manage_kinds);
    // The panel is centred; this point is over the sidebar, well outside it.
    b.t.click(200, 300);
    b.t.settle(0.3);
    try std.testing.expect(!b.s.manage_kinds);
}

test "views: a file is a node with its own panel" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();
    try std.testing.expectEqual(@as(usize, 2), b.s.doc.files.items.len);
    const file_id = b.s.doc.files.items[0].node_id;
    b.s.select(file_id);
    b.t.settle(0.4);
    try std.testing.expect(b.s.selected().?.id == file_id);
    try std.testing.expect(!b.t.hasText("在资源管理器中显示"));
    try std.testing.expect(!b.t.hasText("附件"));
    // The card (and the panel) draws the shell's pixels, not a generic glyph.
    var shell_icon = false;
    for (b.t.ctx.nodes.items) |node| {
        switch (node.content) {
            .image => |im| switch (im.source) {
                .pixels => |p| {
                    const at: ui.Point = .{ .x = node.rect.x + node.rect.w / 2, .y = node.rect.y + node.rect.h / 2 };
                    if (p.width > 0 and p.height > 0 and b.s.viewport.contains(at)) shell_icon = true;
                },
                else => {},
            },
            else => {},
        }
    }
    try std.testing.expect(shell_icon);
    // The file is a child of the node it used to belong to.
    const parent = b.s.selected().?.parent_id orelse return error.MissingParent;
    try std.testing.expect(b.s.doc.findNode(parent) != null);
}

test "views: the calendar writes the start date" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    // Both fields carry the icon inside them; the first one is 开始.
    try b.t.clickText("日");
    b.t.settle(0.3);
    const pick = b.s.date_pick orelse return error.NoDatePicker;
    try std.testing.expectEqual(app.DateWhich.start, pick.which);

    try b.t.clickText("今天");
    b.t.settle(0.4);
    var buf: [10]u8 = undefined;
    try std.testing.expectEqualStrings(model.Date.format(b.s.today, &buf), b.s.doc.findNode(target.id).?.start_at);
    try std.testing.expect(b.s.date_pick == null);
}

test "views: the type manager keeps its rows inside the panel" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    try b.t.clickText("管理类型…");
    b.t.settle(0.3);

    const left: f32 = (1440 - 420) / 2;
    const right = left + 420;
    const labels = [_][]const u8{ "管理节点类型", "删除这个类型", "添加", "颜色", "名称" };
    var color_y: f32 = 0;
    var name_y: f32 = 0;
    var delete_y: f32 = 0;
    for (labels) |label| {
        const r = b.t.findText(label) orelse return error.MissingElement;
        try std.testing.expect(r.x >= left - 1 and r.x + r.w <= right + 1);
        if (std.mem.eql(u8, label, "颜色")) color_y = r.y;
        if (std.mem.eql(u8, label, "名称")) name_y = r.y;
        if (std.mem.eql(u8, label, "删除这个类型")) delete_y = r.y;
    }
    // Name, colour and the destructive action are three rows now; before the
    // fix they nested inside the name box and the delete label ran out of the
    // panel.
    try std.testing.expect(name_y < color_y);
    try std.testing.expect(color_y < delete_y);
}

test "views: the type manager adds a type" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    try b.t.clickText("管理类型…");
    b.t.settle(0.3);
    try std.testing.expect(b.s.manage_kinds);

    const before = b.s.doc.kinds.items.len;
    b.s.kind_buf.set("评审");
    b.s.kind_buf.focus();
    b.t.settle(0.1);
    try b.t.clickText("添加");
    b.t.settle(0.5);
    try std.testing.expectEqual(before + 1, b.s.doc.kinds.items.len);
    try std.testing.expect(b.t.hasText("评审"));
    try std.testing.expect(b.s.manage_kinds);
}

test "views: the stage concept is gone from the chrome" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    try std.testing.expect(!b.t.hasText("生命周期"));
    try std.testing.expect(!b.t.hasText("阶段进度"));
    try std.testing.expect(!b.t.hasText("阶段"));
}

test "views: typing in the inspector renames the node everywhere" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.2);
    // The title field takes the keys, then what is typed lands in it.
    b.s.title_buf.set("");
    b.s.title_buf.focus();
    b.t.settle(0.2);
    b.t.typeText("竞品拆解（改）");
    b.t.settle(0.5);

    try std.testing.expectEqualStrings("竞品拆解（改）", b.s.doc.findNode(target.id).?.title);
    // The canvas card and the outline both drew the new title.
    try std.testing.expect(b.t.hasText("竞品拆解（改）"));
    try std.testing.expect(!b.t.ctx.animating);
}

test "views: a date that is not a date is not written" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    // The seed writes dates relative to the day the library is made, so the
    // value to keep is read here rather than written into the test.
    var kept: [10]u8 = undefined;
    @memcpy(&kept, target.start_at);
    b.s.select(target.id);
    b.t.settle(0.2);
    b.s.start_buf.set("");
    b.s.start_buf.focus();
    b.t.settle(0.2);
    b.t.typeText("2026-99-99");
    b.t.settle(0.4);

    // The field holds what was typed; the row still holds its own date.
    try std.testing.expectEqualStrings("2026-99-99", b.s.start_buf.text());
    try std.testing.expectEqualStrings(&kept, b.s.doc.findNode(target.id).?.start_at);
    try std.testing.expect(!b.t.ctx.animating);
}

test "views: a double click renames in place and Escape cancels it" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("深色主题 tokens").?;
    // It has to be on screen: the canvas opens with its root centred.
    b.s.zoom = 1;
    b.s.fitted = true;
    b.s.pan = .{
        b.s.viewport.w / 2 - (target.x + palette.node_w / 2),
        b.s.viewport.h / 2 - (target.y + palette.node_h / 2),
    };
    b.t.settle(0.3);
    const v = b.s.canvasView();
    const at = .{
        .x = v.origin.x + v.pan.x + (target.x + palette.node_w / 2) * v.zoom,
        .y = v.origin.y + v.pan.y + (target.y + palette.node_h / 2) * v.zoom,
    };
    b.t.doubleClick(at.x, at.y);
    b.t.settle(0.3);
    try std.testing.expectEqual(target.id, b.s.renaming.?);

    b.t.typeText("不想要的名字");
    b.t.settle(0.2);
    b.t.key(.escape);
    b.t.settle(0.5);

    try std.testing.expect(b.s.renaming == null);
    try std.testing.expectEqualStrings("深色主题 tokens", b.s.doc.findNode(target.id).?.title);
    try std.testing.expect(!b.t.ctx.animating);
}

test "views: an inspector section folds to one line and opens again" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    try std.testing.expect(b.s.sectionOpen(.notes));

    try clickLast(&b.t, "备注");
    b.t.settle(0.3);
    try std.testing.expect(!b.s.sectionOpen(.notes));
    // Folded, the header still says what is inside.
    try std.testing.expect(b.t.hasText("无"));

    try clickLast(&b.t, "备注");
    b.t.settle(0.3);
    try std.testing.expect(b.s.sectionOpen(.notes));
}

test "views: the delete button is drawn in the danger colour" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    const target = b.byTitle("竞品拆解").?;
    b.s.select(target.id);
    b.t.settle(0.3);
    var color: ?ui.Color = null;
    for (b.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| {
            if (std.mem.eql(u8, tx.str, "删除节点")) color = tx.color;
        },
        else => {},
    };
    const drawn = color orelse return error.MissingElement;
    try std.testing.expect(std.meta.eql(drawn, palette.danger_text));
}

test "views: a library with no project offers to create one" {
    const gpa = std.testing.allocator;
    var b = try Bench.init(gpa);
    defer b.deinit();

    // Delete the only project: the app ships no data, so this is the fresh
    // install's screen.
    b.s.deleteProject(b.s.project_id);
    b.t.settle(0.4);
    try std.testing.expectEqual(@as(usize, 0), b.s.projects.items.len);
    try std.testing.expectEqual(@as(i64, 0), b.s.project_id);
    try std.testing.expect(b.t.hasText("还没有项目"));
    try std.testing.expect(b.t.hasText("新建项目"));
    try std.testing.expect(b.t.hasText("＋ 新建项目"));
    // And it is a way out: the dialog behind the button is the new-project one.
    try b.t.clickText("＋ 新建项目");
    b.t.settle(0.3);
    try std.testing.expectEqual(@as(?app.Confirm, .new_project), b.s.confirm);
}
