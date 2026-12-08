//! The `文件` view: every file node in the project, with the package's own
//! summary line above the table.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const view_cards = @import("cards.zig");
const app_jobs = @import("../app/jobs.zig");
const State = app.State;

pub fn pane(s: *State, c: *ui.Context) void {
    const box_ = ui.div(c).column().grow().hFull().p(16).gap(8).bg(palette.canvas).itemsStretch();
    defer box_.end();
    ui.text(c, "文件", .{ .size = 12, .color = palette.muted });

    var summary_buf: [160]u8 = undefined;
    var size_buf: [24]u8 = undefined;
    const line = app.files.summary(s, &summary_buf, &size_buf);
    const bar = ui.div(c).row().wFull().h(32).px(10).rounded(8).gap(8).itemsCenter()
        .bg(palette.panel).border(palette.border_soft);
    {
        defer bar.end();
        kit.dot(c, palette.accent, 6);
        kit.text1(c, line, .{ .size = 11, .color = palette.text_dim });
        ui.spacer(c);
        if (kit.ghostButton(c, "重新同步", 24, true).clicked) app_jobs.push(s, .sync_files);
        // Always on screen: a button that vanishes with the selection reads as
        // a missing feature. With nothing selected it is grey, and the hint
        // beside it says what to do first.
        if (kit.ghostButton(c, "＋ 添加文件节点", 24, s.selection != null and !s.readOnly()).clicked) {
            if (s.selection) |id| app.files.pick(s, id);
        }
        if (s.selection == null) {
            ui.text(c, "先选一个节点", .{ .size = 10, .color = palette.muted });
        }
    }

    const cols = ui.div(c).row().wFull().h(24).gap(8).itemsCenter();
    {
        defer cols.end();
        head(c, "文件名", 0);
        head(c, "大小", 70);
        head(c, "所属节点", 150);
        head(c, "加入时间", 130);
        head(c, "操作", 90);
    }
    const list = ui.div(c).column().wFull().grow().gap(1).scrollY().scrollBarFades();
    {
        defer list.end();
        if (s.doc.files.items.len == 0) {
            _ = kit.empty(c, "还没有文件节点", null);
            return;
        }
        var ids = std.ArrayList(i64).empty;
        for (s.doc.files.items) |f| ids.append(c.alloc(), f.id) catch {};
        for (ids.items, 0..) |id, i| {
            const fresh = app.files.byId(s, id) orelse continue;
            fileRow(s, c, fresh, i);
        }
    }
}

fn fileRow(s: *State, c: *ui.Context, f: model.FileRef, i: usize) void {
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 34 },
        .padding = .xy(6, 0),
        .gap = 8,
        .radius = 6,
        .align_items = .center,
        .control = true,
        .background = if (i % 2 == 1) palette.panel_alt.alpha(0.5) else null,
    }, palette.raised);
    defer c.end();
    if (it.clicked) {
        s.select(f.node_id);
        s.centerOn(f.node_id);
    }
    {
        const cell = ui.div(c).row().grow().gap(6).itemsCenter();
        defer cell.end();
        view_cards.fileIcon(s, c, f.name, 16);
        kit.text1(c, f.name, .{ .size = 12, .color = palette.text });
    }
    var size_buf: [24]u8 = undefined;
    label(c, model.formatSize(&size_buf, f.size), 70);
    const node = s.doc.findNode(f.node_id);
    const owner = if (node) |n| (if (n.parent_id) |pid| kit.nodeTitle(&s.doc, pid) else "项目根") else "—";
    label(c, owner, 150);
    // The whole YYYY-MM-DD HH:MM, not 12-05: the year is half of what the
    // column is for.
    label(c, f.added_at, 130);
    const actions = ui.div(c).row().w(90).gap(4).itemsCenter();
    {
        defer actions.end();
        if (kit.ghostButton(c, "打开", 22, true).clicked) app.files.open(s, f.id);
        if (kit.ghostButton(c, "删除", 22, !s.readOnly()).clicked) s.confirm = .{ .delete_node = f.node_id };
    }
}

fn head(c: *ui.Context, text: []const u8, w: f32) void {
    const box_ = if (w > 0) ui.div(c).row().w(w) else ui.div(c).row().grow();
    defer box_.end();
    ui.text(c, text, .{ .size = 10, .color = palette.muted });
}

fn label(c: *ui.Context, text: []const u8, w: f32) void {
    kit.textCell(c, .{ .px = w }, text, .{ .size = 11, .color = palette.text_dim });
}
