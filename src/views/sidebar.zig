//! The left column: the three views, the project list, and the outline tree.
//! A row selects its node; every other panel follows.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

const entries = [_]struct { mode: app.View, label: []const u8 }{
    .{ .mode = .canvas, .label = "画布" },
    .{ .mode = .files, .label = "文件" },
};

pub fn pane(s: *State, c: *ui.Context) void {
    const side = ui.div(c).column().w(s.sidebar_w).p(12).gap(2).itemsStretch().bg(palette.panel);
    defer side.end();

    for (entries) |e| viewRow(s, c, e.mode, e.label);
    kit.section(c, "项目");
    projectList(s, c);
    kit.section(c, "大纲");
    outline(s, c);
}

/// Every project, with the groups above them; a click switches, and the group
/// row shows all of its projects at once.
fn projectList(s: *State, c: *ui.Context) void {
    const box_ = ui.div(c).column().wFull().gap(1);
    defer box_.end();

    // A project row that has travelled far enough is a drag, not a click.
    if (s.project_drag != null) {
        if (c.input.down) {
            const dx = c.input.mouse.x - s.project_drag_from[0];
            const dy = c.input.mouse.y - s.project_drag_from[1];
            if (dx * dx + dy * dy > 16) s.project_drag_moved = true;
        }
        // Rebuilt every frame by whatever row the pointer is over.
        s.project_drop_group = null;
        s.project_drop_valid = false;
    }

    // Groups first, each with its projects under it.
    for (s.groups.items) |g| {
        const on = s.group_id != null and s.group_id.? == g.id;
        const line = ui.div(c).row().wFull().h(26).gap(2).itemsCenter();
        defer line.end();
        {
            const index: u32 = @intCast(c.nodes.items.len);
            const it = ui.pressable(c, .{
                .direction = .row,
                .grow = 1,
                .height = .fill,
                .padding = .{ .left = 6, .right = 4, .top = 0, .bottom = 0 },
                .gap = 4,
                .radius = 6,
                .align_items = .center,
                .control = true,
                .background = if (on) palette.accent_dim else null,
            }, palette.raised);
            defer c.end();
            const drop = s.project_drag_moved and s.project_drag != null and
                it.rect != null and inside(it.rect.?, c.input.mouse);
            if (drop) {
                s.project_drop_group = g.id;
                s.project_drop_valid = true;
                c.node(index).style.background = palette.accent_dim;
                c.node(index).style.border = palette.accent;
            }
            if (it.clicked and !s.project_drag_moved) s.openGroup(g.id);
            ui.icon(c, "chevron.right", .{ .size = 9, .color = palette.muted, .frame = 10 });
            kit.text1(c, g.name, .{ .size = 12, .color = if (on) palette.text else palette.text_dim, .weight = .medium });
            ui.spacer(c);
            var count: usize = 0;
            for (s.projects.items) |p| {
                if (p.group_id != null and p.group_id.? == g.id) count += 1;
            }
            // A count is a badge, not a trailing ellipsis: a bare number
            // beside a group name was reading as clipped text.
            kit.chip(c, c.print("{d}", .{count}), palette.muted, 9);
        }
        // A small grip: the group's own dialog (rename, delete).
        const grip = ui.pressable(c, .{
            .direction = .row,
            .width = .{ .px = 18 },
            .height = .{ .px = 18 },
            .radius = 4,
            .align_items = .center,
            .justify = .center,
            .control = true,
        }, palette.raised);
        defer c.end();
        ui.text(c, "…", .{ .size = 11, .color = palette.muted });
        if (grip.clicked and !s.project_drag_moved) {
            s.group_buf.set(g.name);
            s.group_buf.focus();
            s.confirm = .{ .group = g.id };
        }
    }
    // Then the projects themselves, grouped ones indented.
    for (s.projects.items) |p| {
        const in_group = p.group_id != null;
        const on = s.group_id == null and p.id == s.project_id;
        const line = ui.div(c).row().wFull().h(24).gap(2).itemsCenter();
        defer line.end();
        {
            const index: u32 = @intCast(c.nodes.items.len);
            const it = ui.pressable(c, .{
                .direction = .row,
                .grow = 1,
                .height = .fill,
                .padding = .{ .left = if (in_group) 18 else 4, .right = 4, .top = 0, .bottom = 0 },
                .gap = 4,
                .radius = 6,
                .align_items = .center,
                .control = true,
                .background = if (on) palette.raised else null,
            }, palette.panel_alt);
            defer c.end();
            if (it.pressed and s.project_drag == null) {
                s.project_drag = p.id;
                s.project_drag_from = .{ c.input.mouse.x, c.input.mouse.y };
                s.project_drag_moved = false;
            }
            const drop = s.project_drag_moved and s.project_drag != null and
                it.rect != null and inside(it.rect.?, c.input.mouse);
            if (drop) {
                s.project_drop_group = p.group_id;
                s.project_drop_valid = true;
                c.node(index).style.background = palette.accent_dim;
                c.node(index).style.border = palette.accent;
            }
            if (it.clicked and !s.project_drag_moved) {
                s.group_id = null;
                s.switchProject(p.id);
            }
            kit.dot(c, if (on) palette.accent else palette.border, 5);
            kit.text1(c, p.name, .{ .size = 12, .color = if (on) palette.text else palette.text_dim });
            // A dragged project leaves a small mark in its row so the source
            // does not look like an ordinary click.
            if (s.project_drag_moved and s.project_drag != null and s.project_drag.? == p.id) {
                ui.spacer(c);
                ui.icon(c, "chevron.up.chevron.down", .{ .size = 10, .color = palette.accent, .frame = 10 });
            }
        }
        // The project's own dialog: rename, goal, delete.
        const grip = ui.pressable(c, .{
            .direction = .row,
            .width = .{ .px = 18 },
            .height = .{ .px = 18 },
            .radius = 4,
            .align_items = .center,
            .justify = .center,
            .control = true,
        }, palette.panel_alt);
        defer c.end();
        ui.text(c, "…", .{ .size = 11, .color = palette.muted });
        if (grip.clicked and !s.project_drag_moved) {
            s.project_buf.set(p.name);
            s.goal_buf.set(goalOf(s, p.id));
            s.edit_group = p.group_id orelse 0;
            s.group_menu = false;
            s.group_creating = false;
            s.project_buf.focus();
            s.confirm = .{ .project = p.id };
        }
    }
    // While a grouped project is being carried, offer the way out of its
    // group. It is a drop target, not a button: the press started on the row.
    if (s.project_drag) |drag_id| {
        if (s.project_drag_moved and groupOfProject(s, drag_id) != null) {
            const zone = ui.pressable(c, .{
                .direction = .row,
                .width = .fill,
                .height = .{ .px = 26 },
                .padding = .xy(8, 0),
                .gap = 6,
                .radius = 6,
                .align_items = .center,
                .control = true,
                .background = palette.panel_alt,
            }, palette.accent_dim);
            defer c.end();
            const drop = zone.rect != null and inside(zone.rect.?, c.input.mouse);
            if (drop) {
                s.project_drop_group = null;
                s.project_drop_valid = true;
            }
            ui.text(c, "↙", .{ .size = 11, .color = if (drop) palette.accent else palette.muted });
            ui.text(c, "移出分组", .{ .size = 11, .color = if (drop) palette.text else palette.text_dim });
        }
    }

    // A library that has no project yet says so, and offers the way out
    // right where the list would be (a group with nothing in it still
    // counts as an empty library).
    if (s.projects.items.len == 0) {
        const hint = ui.div(c).column().wFull().p(6).gap(6);
        {
            defer hint.end();
            ui.text(c, "还没有项目", .{ .size = 11, .color = palette.muted });
            if (kit.ghostButton(c, "＋ 新建项目", 22, true).clicked) {
                s.new_group = 0;
                s.group_menu = false;
                s.group_creating = false;
                s.confirm = .new_project;
            }
        }
    }
    {
        const row_ = ui.div(c).row().wFull().gap(4).pt(2);
        defer row_.end();
        if (kit.ghostButton(c, "＋ 分组", 22, true).clicked and s.project_drag == null) {
            s.group_buf.clear();
            s.group_buf.focus();
            s.confirm = .new_group;
        }
    }
    finishProjectDrag(s, c);
}

/// Ends a sidebar project drag. A real drag applies the group the pointer
/// found; a press that never moved is an ordinary click and is left to the
/// row's own clicked handler.
fn finishProjectDrag(s: *State, c: *ui.Context) void {
    const id = s.project_drag orelse return;
    if (c.input.down) return;
    const moved = s.project_drag_moved;
    const valid = s.project_drop_valid;
    const target = s.project_drop_group;
    s.project_drag = null;
    s.project_drag_moved = false;
    s.project_drop_valid = false;
    s.project_drop_group = null;
    if (moved and valid) s.moveProjectToGroup(id, target);
}

/// The group a project sits in, from the sidebar's own list.
fn groupOfProject(s: *const State, id: i64) ?i64 {
    for (s.projects.items) |p| {
        if (p.id == id) return p.group_id;
    }
    return null;
}

fn inside(r: ui.Rect, p: ui.Point) bool {
    return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h;
}

/// A project's goal text, from the loaded document when it is the one on
/// screen (the sidebar's list only carries names).
fn goalOf(s: *const State, id: i64) []const u8 {
    for (s.doc.projects.items) |p| {
        if (p.id == id) return p.goal;
    }
    return if (s.doc.project.id == id) s.doc.project.goal else "";
}

fn viewRow(s: *State, c: *ui.Context, mode: app.View, label: []const u8) void {
    const on = s.mode == mode;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 32 },
        .padding = .{ .left = 10, .right = 8, .top = 0, .bottom = 0 },
        .gap = 6,
        .radius = 8,
        .align_items = .center,
        .control = true,
    }, palette.raised);
    defer c.end();
    if (it.clicked) s.mode = mode;
    // The row's tint and its accent bar fade between views; the bar keeps its
    // slot when off, so labels do not jump sideways as the choice moves.
    const tint = ui.motion.frame(c, .{
        .target = .{ .opacity = if (on) 1 else 0 },
        .transition = .{ .tween = .{ .duration = 0.16, .ease = .ease_out } },
    });
    _ = ui.div(c).absolute().sizeFull().rounded(8).bg(palette.accent_dim).motion(tint);
    c.end();
    const bar = ui.motion.frame(c, .{
        .target = .{ .opacity = if (on) 1 else 0 },
        .transition = .{ .tween = .{ .duration = 0.16, .ease = .ease_out } },
    });
    _ = ui.div(c).w(3).h(16).rounded(2).bg(palette.accent).motion(bar);
    c.end();
    ui.text(c, label, .{
        .size = palette.size_body,
        .color = if (on) palette.text else palette.text_dim,
        .weight = if (on) .medium else .regular,
    });
}

fn outline(s: *State, c: *ui.Context) void {
    // The fade hides the half-row a scroll container leaves at its edge, and
    // tells the eye there is more below.
    const box_ = ui.div(c).column().wFull().grow().gap(1).scrollY().scrollBarFades().scrollEdgeFade(16);
    defer box_.end();
    var order = s.doc.treeOrder(c.alloc(), true) catch return;
    defer order.deinit(c.alloc());
    var guard: usize = 0;
    for (order.items) |id| {
        guard += 1;
        if (guard > 2000) break;
        const n = s.doc.findNode(id) orelse continue;
        outlineRow(s, c, n);
    }
}

fn outlineRow(s: *State, c: *ui.Context, n: model.Node) void {
    const on = s.selection != null and s.selection.? == n.id;
    const depth = depthOf(&s.doc, n);
    const kids = s.doc.childCount(n.id);
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 28 },
        .padding = .{ .left = 4, .right = 6, .top = 0, .bottom = 0 },
        .gap = 4,
        .radius = 6,
        .align_items = .center,
        .control = true,
        .background = if (on) palette.raised else null,
    }, palette.panel_alt);
    defer c.end();
    if (it.clicked) {
        s.select(n.id);
        // A row is a request to go there, not just to load the inspector.
        if (s.mode == .canvas) s.centerOn(n.id);
    }

    treeGuides(c, @min(depth, 8));
    if (kids > 0) {
        const arrow = ui.pressable(c, .{
            .direction = .row,
            .width = .{ .px = 12 },
            .height = .{ .px = 12 },
            .align_items = .center,
            .justify = .center,
            .radius = 3,
            .control = true,
        }, palette.raised);
        defer c.end();
        if (arrow.clicked) {
            s.toggleCollapsed(n.id);
            return;
        }
        ui.icon(c, if (n.collapsed) "chevron.right" else "chevron.down", .{ .size = 9, .color = palette.muted, .frame = 10 });
    } else {
        kit.emptyBox(c, .{ .width = .{ .px = 12 }, .height = .{ .px = 1 } });
    }
    kit.dot(c, kit.kindColor(&s.doc, n.kind_id), 5);
    if (on) kit.text1(c, n.title, .{ .size = 12, .color = palette.text, .weight = .medium }) else kit.text1(c, n.title, .{ .size = 12, .color = palette.text_dim });
}

/// One faint vertical line per ancestor level. The 1-point gap between rows
/// turns them into a dotted rail, so a deep outline reads as a tree instead of
/// a block of indented text.
fn treeGuides(c: *ui.Context, depth: u8) void {
    var i: u8 = 0;
    while (i < depth) : (i += 1) {
        const cell = ui.div(c).row().w(12).hFull().itemsCenter().justifyCenter();
        kit.emptyBox(c, .{
            .width = .{ .px = 1 },
            .height = .fill,
            .background = palette.border,
        });
        cell.end();
    }
}

/// How deep a node sits (0 for a root), for the outline's indent.
pub fn depthOf(doc: *const model.ProjectDoc, n: model.Node) u8 {
    var depth: u8 = 0;
    var cur = n;
    while (cur.parent_id) |p| {
        depth += 1;
        cur = doc.findNode(p) orelse break;
        if (depth > 30) break;
    }
    return depth;
}
