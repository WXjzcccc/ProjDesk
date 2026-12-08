//! The window's frame: the title bar, the three columns, the timeline, and the
//! overlays (the toast and the confirm modals) above them.
//!
//! One function per panel, and every panel closes its own box — a sibling
//! opened before its predecessor's `end` would become that predecessor's
//! child and the whole frame would slide sideways.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;
const view_canvas = @import("canvas.zig");
const view_sidebar = @import("sidebar.zig");
const view_inspector = @import("inspector.zig");
const view_timeline = @import("timeline.zig");
const view_files = @import("files.zig");
const view_chrome = @import("chrome.zig");
const view_search = @import("search.zig");
const view_dates = @import("dates.zig");
const view_kinds = @import("kinds.zig");
const view_settings = @import("settings.zig");
const view_busy = @import("busy.zig");
const app_jobs = @import("../app/jobs.zig");
const text_atlas = @import("../ui/text_atlas.zig");
const view_dividers = @import("dividers.zig");
const view_preview = @import("preview.zig");
const preview_load = @import("../files/preview_load.zig");

/// The window's view (what `main.zig` and the tests hand to `ui.View.init`).
pub fn build(s: *State, c: *ui.Context) void {
    tick(s, c);
    // The kit's own widgets (menus, scrollbars, tooltips) follow light or
    // dark with the chosen theme; our colours are installed by `palette`.
    const theme = if (palette.current().dark) ui.Theme.dark_theme else ui.Theme.light;
    c.theme = theme;
    c.theme_chosen = theme;
    const root = ui.div(c).column().sizeFull().bg(palette.bg);
    defer root.end();
    // The window's own title bar first: it is at the window's top edge and
    // carries the tool bar's controls, so the body starts right below it.
    view_chrome.titleBar(s, c);
    const body = ui.div(c).row().grow().wFull().itemsStretch();
    {
        defer body.end();
        view_sidebar.pane(s, c);
        view_dividers.vertical(s, c, .sidebar);
        // The main panel is keyed by the view: switching tabs fades the new
        // one in, matching the sidebar highlight that moved to it.
        ui.keyInt(c, @backingInt(s.mode));
        const main = ui.div(c).row().grow().hFull().motion(ui.motion.frame(c, .{
            .initial = .{ .opacity = 0, .y = 4 },
            .transition = .{ .tween = .{ .duration = 0.18, .ease = .ease_out } },
        }));
        {
            defer main.end();
            switch (s.mode) {
                .canvas => view_canvas.pane(s, c),
                .files => view_files.pane(s, c),
            }
        }
        view_dividers.vertical(s, c, .inspector);
        view_inspector.pane(s, c);
    }
    view_dividers.horizontal(s, c);
    view_timeline.pane(s, c);
    overlays(s, c);
}

// ---------------------------------------------------------------- dividers

// ------------------------------------------------------------------ timers

/// Whether this event typed a space. Space is not a `Key`: it arrives as a
/// character, like any printable one.
fn typedSpace(c: *ui.Context) bool {
    return std.mem.indexOfScalar(u8, c.input.chars, ' ') != null;
}

fn tick(s: *State, c: *ui.Context) void {
    text_atlas.tick(c, s); // the glyph page: one sheet, which only grows
    // A preview read on the worker hands its bytes back here, once it is done.
    preview_load.poll(s);
    // The job a button queued last frame runs now: the spinner drawn for it
    // has already been on screen for a frame.
    app_jobs.tick(s);
    if (s.toast_pending) {
        s.toast_pending = false;
        s.toast_until = c.time + 3.2;
        c.frameIn(3.2);
    }
    if (s.toast_len > 0 and c.time >= s.toast_until) {
        s.toast_len = 0;
        c.changed = true;
    }
    keys(s, c);
}

/// Delete, Tab, Enter, the arrows and Escape act on the canvas's selection,
/// but only while no text field has the keys.
///
/// Tab is the window's focus cycle before any view sees it (`Context.begin`
/// consumes it whenever something is focusable), so a child is also on
/// ⌘↩ / Ctrl+↩.
fn keys(s: *State, c: *ui.Context) void {
    // A long job owns the keyboard too: Delete must not queue a dialog the
    // job's own reload would then pull the ground from under.
    if (app_jobs.busy(s)) return;
    if (s.confirm != null) return;
    // The quick switcher opens from anywhere, and closes on Escape before
    // anything else can read the key.
    if (s.search_open) {
        if (c.input.key == .escape) view_search.close(s);
        return;
    }
    // The preview owns Escape and Space while it is up: it was opened with
    // one of them, and the desk behind it is not taking keys.
    if (s.preview != null) {
        if (c.input.key == .escape or typedSpace(c)) app.files.closePreview(s);
        return;
    }
    // The calendar and the type manager own Escape while they are up; arrows
    // and Enter still belong to the fields they were opened from.
    if (s.manage_kinds) {
        if (c.input.key == .escape) view_kinds.close(s);
        return;
    }
    if (s.date_pick != null) {
        if (c.input.key == .escape) {
            s.date_pick = null;
            c.changed = true;
        }
        return;
    }
    if (c.shortcut(.{ .key = 'k', .cmd = true }) or c.shortcut(.{ .key = 'k', .ctrl = true })) {
        view_search.open(s);
        return;
    }
    // Typing owns the keyboard: every shortcut below this line would fire in
    // the middle of a word otherwise.
    if (c.focus != 0) return;
    // Space reads the selected file: the canvas's own "look inside". It is
    // typed, not a key, so it is tested here rather than in the switch below.
    if (typedSpace(c)) {
        const sel = s.selection orelse return;
        if (!s.overlayOpen() and s.doc.fileOfNode(sel) != null) app.files.previewNode(s, sel);
        return;
    }
    // Ctrl+Enter is a shortcut like the rest, so it comes after the focus
    // check: before it, writing a note and hitting Ctrl+Enter built a node.
    if (c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) {
        s.createChild();
        return;
    }
    // A picture on the clipboard becomes a file node under the selection.
    // With a field focused, the paste above never reaches this: the field
    // takes the text it holds.
    if (c.shortcut(.{ .key = 'v', .ctrl = true }) or c.shortcut(.{ .key = 'v', .cmd = true })) {
        if (!s.overlayOpen()) _ = app.fileedit.pasteImage(s);
        return;
    }
    const key = c.input.key orelse return;
    if (key == .escape) {
        s.selection = null;
        s.drag = .none;
        return;
    }
    const id = s.selection orelse return;
    switch (key) {
        // Delete acts on what the view is showing: a node on the canvas,
        // nothing in the tables (their rows have buttons).
        .delete => switch (s.mode) {
            .canvas => s.confirm = .{ .delete_node = id },
            .files => {},
        },
        .tab => s.createChild(),
        .enter => s.createSibling(),
        .up => moveSelection(s, -1),
        .down => moveSelection(s, 1),
        .left => {
            if (s.doc.findNode(id)) |n| {
                if (n.parent_id) |p| s.select(p);
            }
        },
        .right => {
            for (s.doc.nodes.items) |k| {
                if (k.parent_id == id) {
                    s.select(k.id);
                    break;
                }
            }
        },
        else => {},
    }
}

fn moveSelection(s: *State, delta: i64) void {
    var order = s.doc.treeOrder(s.gpa, true) catch return;
    defer order.deinit(s.gpa);
    const current = s.selection orelse {
        if (order.items.len > 0) s.select(order.items[0]);
        return;
    };
    for (order.items, 0..) |id, i| {
        if (id != current) continue;
        const next = @as(i64, @intCast(i)) + delta;
        if (next >= 0 and next < @as(i64, @intCast(order.items.len)))
            s.select(order.items[@intCast(next)]);
        return;
    }
}

// ---------------------------------------------------------------- overlays

fn overlays(s: *State, c: *ui.Context) void {
    // A long job owns the window while it runs: the spinner is the only thing
    // to press (nothing), and the panels behind it are covered.
    if (app_jobs.busy(s)) {
        view_busy.overlay(s, c);
        return;
    }
    if (s.confirm) |which| {
        confirmModal(s, c, which);
        return;
    }
    // The preview sits on the desk, under the dialogs: a confirm opened from
    // it is the thing that must be answered first.
    if (s.preview != null) {
        view_preview.handlePointer(s, c);
        view_preview.overlay(s, c);
        return;
    }
    if (s.search_open) {
        view_search.overlay(s, c);
        return;
    }
    if (s.manage_kinds) {
        view_kinds.modal(s, c);
        return;
    }
    if (s.date_pick != null) {
        view_dates.overlay(s, c);
        return;
    }
    if (s.toast_len > 0) {
        // Only the pill itself takes the pointer: the strip around it used to
        // be an `occlude` band across the whole top bar, which made every top
        // bar button dead for the 3.2 seconds a toast lives.
        // Below the bar: a toast over the title bar would cover the window
        // buttons and the tools it now carries.
        const row_ = ui.div(c).fixed().wFull().itemsCenter().justifyCenter().pt(palette.title_bar_h + 12);
        defer row_.end();
        const pill = ui.div(c).row().h(30).px(14).rounded(15).itemsCenter().gap(8)
            .bg(palette.raised).border(palette.border).shadowMd().occlude();
        defer pill.end();
        kit.dot(c, if (s.status == .failed) palette.danger else palette.success, 6);
        kit.text1(c, s.toastText(), .{ .size = 12, .color = palette.text });
    }
}

fn confirmModal(s: *State, c: *ui.Context, which: app.Confirm) void {
    switch (which) {
        .delete_node => |id| {
            const title = if (s.doc.findNode(id)) |n| n.title else "";
            const choice = kit.modal(c, "删除这个节点？", title, "删除", "取消", true);
            if (choice == .primary) {
                s.confirm = null;
                s.deleteNode(id);
            } else if (choice == .secondary or c.input.key == .escape) s.confirm = null;
        },
        .settings => view_settings.modal(s, c),
        .new_project => newProjectModal(s, c),
        .new_group => groupModal(s, c, null),
        .group => |id| groupModal(s, c, id),
        .project => |id| projectModal(s, c, id),
        .delete_project => |id| {
            const name = if (s.doc.project.id == id) s.doc.project.name else "这个项目";
            const choice = kit.modal(c, "删除整个项目？", c.print("{s} 的节点和文件都会一起删除，无法恢复。", .{name}), "删除", "取消", true);
            if (choice == .primary) {
                s.confirm = null;
                s.deleteProject(id);
            } else if (choice == .secondary) s.confirm = null;
        },
    }
}

/// A project's own dialog: its name, its goal, and the way to delete it.
fn projectModal(s: *State, c: *ui.Context, id: i64) void {
    if (c.input.key == .escape) {
        s.confirm = null;
        s.edit_group = -1;
        s.group_menu = false;
        return;
    }
    // A dialog opened directly (a test, a future command) has no sidebar to
    // seed the choice: read the project's current group on the first frame.
    if (s.edit_group < 0) s.edit_group = groupOfProject(s, id) orelse 0;
    const row_ = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.55)).occlude().itemsCenter().justifyCenter();
    defer row_.end();
    const panel = ui.div(c).column().w(380).p(20).gap(10).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();
    ui.text(c, "项目设置", .{ .size = 15, .weight = .semibold, .color = palette.text });
    ui.text(c, "项目名称", .{ .size = 11, .color = palette.muted });
    {
        const name_box = ui.div(c).row().wFull().h(30).px(8).rounded(7).itemsCenter().bg(palette.panel_alt).border(palette.border);
        defer name_box.end();
        _ = kit.bareField(c, &s.project_buf, "项目名称", 13);
    }
    ui.text(c, "所属分组", .{ .size = 11, .color = palette.muted });
    if (groupPicker(s, c, s.edit_group, &s.group_menu, &s.group_creating)) |gid| s.edit_group = gid;
    ui.text(c, "目标", .{ .size = 11, .color = palette.muted });
    // One line, like the inspector's title field: a multi-line area inside a
    // dialog that sizes to its content has no width to wrap against.
    {
        const goal_box = ui.div(c).row().wFull().h(30).px(8).rounded(7).itemsCenter().bg(palette.panel_alt).border(palette.border);
        defer goal_box.end();
        _ = kit.bareField(c, &s.goal_buf, "这个项目要达成什么", 12);
    }
    switch (kit.dialogFooter(c, .{ .danger = "删除项目", .cancel = "取消", .confirm = "保存" })) {
        .danger => {
            s.edit_group = -1;
            s.group_menu = false;
            s.confirm = .{ .delete_project = id };
            return;
        },
        .cancel => {
            s.edit_group = -1;
            s.group_menu = false;
            s.confirm = null;
            return;
        },
        .confirm => {
            const gid = s.edit_group;
            s.edit_group = -1;
            s.group_menu = false;
            s.confirm = null;
            s.renameProjectTo(id, s.project_buf.text());
            s.setProjectGoal(id, s.goal_buf.text());
            if (gid != (groupOfProject(s, id) orelse 0)) s.moveProjectToGroup(id, if (gid == 0) null else gid);
        },
        .none => {},
    }
}

/// The one group dropdown, shared by 新建项目 and 项目设置: 不归组, every
/// existing group, and a row that turns the popover into a name field for a
/// new one. Returns the choice when the person picked (or created) one.
///
/// The list scrolls, so a library with many groups is still one control
/// rather than a wrapping row of chips.
fn groupPicker(s: *State, c: *ui.Context, chosen: i64, menu: *bool, creating: *bool) ?i64 {
    const before: u32 = @intCast(c.nodes.items.len);
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 30 },
        .padding = .xy(10, 0),
        .gap = 8,
        .radius = 7,
        .align_items = .center,
        .control = true,
        .background = palette.panel_alt,
        .border = if (menu.*) palette.accent else palette.border,
    }, palette.raised);
    {
        defer c.end();
        ui.icon(c, "folder", .{ .size = 12, .color = palette.muted });
        kit.text1(c, if (chosen == 0) "不归组" else groupName(s, chosen), .{
            .size = 12,
            .color = palette.text,
        });
        ui.spacer(c);
        ui.icon(c, "chevron.down", .{ .size = 10, .color = palette.muted, .frame = 10 });
    }
    if (it.clicked) {
        menu.* = !menu.*;
        // Opening it again starts on the list, never on the half-typed name.
        creating.* = false;
        s.group_buf.clear();
    }
    if (!menu.*) return null;

    const anchor = c.rects.get(c.node(before).id);
    var pop = nanoui.kit.popover(c, "group-picker", menu, anchor, .{
        .width = 300,
        .padding = 4,
        .gap = 2,
    }) orelse return null;
    defer pop.end();
    _ = pop.div.bg(palette.panel).border(palette.card_border).rounded(10);

    if (creating.*) return newGroupField(s, c, menu, creating);

    const list = ui.div(c).column().wFull().maxH(220).scrollY().scrollBarFades().gap(2);
    {
        defer list.end();
        if (groupRow(c, "不归组", chosen == 0)) {
            menu.* = false;
            return 0;
        }
        for (s.groups.items) |g| {
            if (groupRow(c, g.name, chosen == g.id)) {
                menu.* = false;
                return g.id;
            }
        }
    }
    ui.divider(c);
    if (groupRow(c, "＋ 新建分组", false)) {
        creating.* = true;
        s.group_buf.clear();
        s.group_buf.focus();
    }
    return null;
}

/// The popover's second state: a name field and the button that adds the
/// group and selects it, without leaving the dialog that asked for it.
fn newGroupField(s: *State, c: *ui.Context, menu: *bool, creating: *bool) ?i64 {
    const box = ui.div(c).column().wFull().gap(6).p(4);
    {
        defer box.end();
        const field = ui.div(c).row().wFull().h(28).px(8).rounded(6).itemsCenter()
            .bg(palette.panel_alt).border(palette.border);
        {
            defer field.end();
            _ = kit.bareField(c, &s.group_buf, "新分组名称", 12);
        }
        const buttons = ui.div(c).row().wFull().gap(6).itemsCenter();
        {
            defer buttons.end();
            ui.spacer(c);
            if (kit.ghostButton(c, "返回", 24, true).clicked) {
                creating.* = false;
                return null;
            }
            const name = std.mem.trim(u8, s.group_buf.text(), " ");
            // `新建`, not `创建`: the dialog behind this popover has its own
            // 创建, and two identical words two rows apart read as one button.
            if (name.len > 0 and kit.primaryButton(c, "新建", 24).clicked) {
                if (s.newGroup(name)) |id| {
                    creating.* = false;
                    menu.* = false;
                    s.group_buf.clear();
                    return id;
                }
            }
        }
    }
    return null;
}

fn groupRow(c: *ui.Context, label: []const u8, selected: bool) bool {
    const row = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 28 },
        .padding = .xy(8, 0),
        .gap = 8,
        .radius = 6,
        .align_items = .center,
        .control = true,
        .background = if (selected) palette.accent_dim else null,
    }, palette.raised);
    {
        defer c.end();
        kit.text1(c, label, .{
            .size = 12,
            .color = if (selected) palette.text else palette.text_dim,
            .weight = if (selected) .medium else .regular,
        });
        if (selected) {
            ui.spacer(c);
            ui.icon(c, "checkmark", .{ .size = 10, .color = palette.accent, .frame = 12 });
        }
    }
    return row.clicked;
}

fn groupName(s: *const State, id: i64) []const u8 {
    for (s.groups.items) |g| {
        if (g.id == id) return g.name;
    }
    return "不归组";
}

fn groupOfProject(s: *const State, id: i64) ?i64 {
    for (s.projects.items) |p| {
        if (p.id == id) return p.group_id;
    }
    return null;
}

fn newProjectModal(s: *State, c: *ui.Context) void {
    if (c.input.key == .escape) {
        s.confirm = null;
        return;
    }
    const row_ = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.55)).occlude().itemsCenter().justifyCenter();
    defer row_.end();
    const panel = ui.div(c).column().w(380).p(20).gap(10).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();
    ui.text(c, "新建项目", .{ .size = 15, .weight = .semibold, .color = palette.text });
    ui.text(c, "项目名称", .{ .size = 11, .color = palette.muted });
    _ = kit.bareField(c, &s.new_buf, "例如：官网改版", 13);

    // 分组: right away, from the same dropdown the project dialog uses —
    // including a group that does not exist yet.
    ui.text(c, "所属分组", .{ .size = 11, .color = palette.muted });
    if (groupPicker(s, c, s.new_group, &s.group_menu, &s.group_creating)) |id| s.new_group = id;

    switch (kit.dialogFooter(c, .{ .cancel = "取消", .confirm = "创建" })) {
        .cancel => s.confirm = null,
        .confirm => {
            s.confirm = null;
            s.newProjectIn(s.new_buf.text(), if (s.new_group == 0) null else s.new_group);
            s.new_buf.clear();
            s.new_group = 0;
        },
        .danger, .none => {},
    }
}

/// 新建 / 重命名 / 删除一个分组. `existing` is the group being edited, or
/// null to create one. Its field is `group_buf`, so a name typed into the
/// project dialog can never end up naming a group.
fn groupModal(s: *State, c: *ui.Context, existing: ?i64) void {
    if (c.input.key == .escape) {
        s.confirm = null;
        return;
    }
    const row_ = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.55)).occlude().itemsCenter().justifyCenter();
    defer row_.end();
    const panel = ui.div(c).column().w(360).p(20).gap(10).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();
    ui.text(c, if (existing == null) "新建分组" else "分组", .{ .size = 15, .weight = .semibold, .color = palette.text });
    ui.text(c, "分组名称", .{ .size = 11, .color = palette.muted });
    _ = kit.bareField(c, &s.group_buf, "例如：客户端产品", 13);
    const footer: kit.DialogFooter = if (existing != null)
        .{ .danger = "删除分组", .cancel = "取消", .confirm = "保存" }
    else
        .{ .cancel = "取消", .confirm = "创建" };
    switch (kit.dialogFooter(c, footer)) {
        .danger => {
            const id = existing orelse return;
            s.confirm = null;
            if (s.group_id != null and s.group_id.? == id) s.closeGroup();
            s.deleteGroup(id);
        },
        .cancel => s.confirm = null,
        .confirm => {
            s.confirm = null;
            if (existing) |id| {
                s.renameGroup(id, s.group_buf.text());
            } else {
                _ = s.newGroup(std.mem.trim(u8, s.group_buf.text(), " "));
                s.group_buf.clear();
            }
        },
        .none => {},
    }
}
