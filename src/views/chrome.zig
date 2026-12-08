//! The window's own title bar, drawn by the view: the app and the project this
//! canvas shows on the left, the tool bar's commands on the right, and
//! 最小化 / 最大化 / 关闭 after them — one 40-point band instead of a caption
//! plus a second tool bar row. The database a project lives in is an
//! implementation detail; the user only sees projects.
//!
//! The window runs with `title_bar = .hidden` and `decorations` left on, so the
//! system still owns the frame — the resize grips on every edge, the DWM
//! shadow, Windows 11's rounded corners — and the view owns only the band the
//! caption used to fill. Two styles bridge the two:
//! - `window_drag` on the box holding the app's name and on the empty stretch
//!   after the context: on Windows `WM_NCHITTEST` answers `HTCAPTION` for them,
//!   so pressing one moves the window and a second click is the caption's
//!   maximize; a borderless window starts the system's move loop instead.
//! - `window_maximize` on the □ button: `WM_NCHITTEST` answers `HTMAXBUTTON`,
//!   which is what makes hovering it open Windows 11's snap layouts, while the
//!   hover and the click still come back to the box as ordinary input.
//!
//! The controls sit *outside* the drag boxes on purpose: a button inside one
//! would hit-test as the caption and move the window instead of being pressed.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const view_settings = @import("settings.zig");
const app = @import("../app/state.zig");
const State = app.State;

/// What the □/❐ glyph shows. `nanoui` has no `Window.isZoomed` on any platform,
/// so this is the app's own last answer rather than the window's: a window
/// maximized by a double click on the bar, by Win+↑ or by a snap keeps the old
/// glyph until the button is pressed (which then restores, not maximizes).
/// Approximate by design; the button's own action is exact either way
/// (`Window.zoom` asks the system).
pub var zoomed_estimate: bool = false;

/// The band: `palette.title_bar_h` tall, full width, at the window's very top.
pub fn titleBar(s: *State, c: *ui.Context) void {
    // The strip the system treats as the caption where no box takes the
    // pointer, measured from the window's top. Set here rather than from the
    // window's default (32) so the gaps beside the controls still drag.
    c.title_bar_height = palette.title_bar_h;

    const bar = ui.div(c).row().wFull().h(palette.title_bar_h).pl(12).pr(6).gap(6).itemsCenter()
        .bg(palette.panel).borderW(1).border(palette.border_soft);
    defer bar.end();

    dragArea(c);
    context(s, c);
    // The empty stretch between the context and the commands is the caption
    // too: pressing the middle of the bar moves the window, exactly as the
    // name does.
    _ = ui.pressable(c, .{ .direction = .row, .grow = 1, .height = .fill, .window_drag = true }, null);
    c.end();
    commands(s, c);

    // A hairline between the app's tools and the window's own buttons: the
    // two clusters read as content then frame, not as one long button row.
    _ = c.open(.{ .width = .{ .px = 1 }, .height = .{ .px = 16 }, .background = palette.border }, null);
    c.end();

    const controls = ui.div(c).row().hFull().gap(2).itemsCenter();
    defer controls.end();
    if (prompt(c, "−", null, "最小化", palette.raised, false).clicked) minimize(s);
    // Restore wears a drawn pair of rectangles: `❐` is in no UI font here,
    // and shaping it pulled two CJK fonts into memory for one title-bar icon.
    if (prompt(c, "□", if (zoomed_estimate) "rectangle.on.rectangle" else null, if (zoomed_estimate) "还原" else "最大化", palette.raised, true).clicked) zoom(s);
    if (prompt(c, "×", null, "关闭", palette.danger, false).clicked) close(s);
}

// The three window calls, guarded twice: once for a build with no Window at
// all (`nanoui.Window` is `opaque` on the web, where its methods do not exist
// — the view still draws its bar there) and once for a view built off screen
// (a test has no window, and the buttons must shrug, not unwrap).

fn minimize(s: *State) void {
    if (comptime builtin.os.tag == .wasi) return;
    if (s.win) |w| w.minimize();
}

fn zoom(s: *State) void {
    if (comptime builtin.os.tag == .wasi) return;
    if (s.win) |w| {
        w.zoom();
        zoomed_estimate = !zoomed_estimate;
    }
}

fn close(s: *State) void {
    if (comptime builtin.os.tag == .wasi) return;
    if (s.win) |w| w.close();
}

/// The caption's left end: just the app's name. A press here moves the
/// window, like the empty stretch after the context.
fn dragArea(c: *ui.Context) void {
    _ = ui.pressable(c, .{
        .direction = .row,
        .height = .fill,
        .gap = 10,
        .align_items = .center,
        .window_drag = true,
    }, null);
    defer c.end();
    // The same mark as the window/taskbar icon, so the title bar and the task
    // bar read as one app — drawn here from boxes rather than as a decoded
    // picture: one `ui.image` is worth about 16 MB of picture atlas for an
    // 18-point mark, and the bar's copy is not worth that.
    mark(c);
    ui.text(c, "ProjDesk", .{ .size = 12, .weight = .semibold, .color = palette.text });
}

/// The app's mark: a blue tile with a three-node tree, the same shape as the
/// window icon. Six boxes and two hairline branches — an icon, not a decode.
fn mark(c: *ui.Context) void {
    const tile = ui.div(c).w(18).h(18).rounded(5).bg(palette.accent);
    {
        defer tile.end();
        node(c, 3.5, 2.5);
        node(c, 3.5, 11.5);
        node(c, 11, 8);
        branch(c, 5.0, 3.5, 11, 8);
        branch(c, 5.0, 12.5, 11, 8);
    }
}

fn node(c: *ui.Context, x: f32, y: f32) void {
    const dot = ui.div(c).absolute().offset(x, y).w(3.5).h(3.5).roundedFull().bg(ui.Color.white);
    dot.end();
}

fn branch(c: *ui.Context, x: f32, y: f32, x2: f32, y2: f32) void {
    _ = x2;
    const len = @abs(y2 - y) + 0.4;
    const line = ui.div(c).absolute().offset(x, @min(y, y2)).w(1).h(len).bg(ui.Color.white.alpha(0.9));
    line.end();
}

/// The context next to the name: the project (or whole group) this canvas
/// shows, and whether the last write stuck. Only the switcher takes a click;
/// it sits outside the drag boxes so the press is not a window move.
fn context(s: *State, c: *ui.Context) void {
    // `occlude` makes the gaps between the switcher and the chip the app's
    // too: without it, a press there falls through to the caption and drags
    // the window.
    const group = ui.div(c).row().gap(6).itemsCenter().occlude();
    defer group.end();
    switcher(s, c);
    const ok = s.status == .saved;
    kit.chip(c, if (ok) "已保存" else "保存失败", if (ok) palette.success else palette.danger, 10);
}

/// The commands that used to fill the row below the caption. Every one takes
/// the pointer, so they must stay outside the drag boxes.
fn commands(s: *State, c: *ui.Context) void {
    const group = ui.div(c).row().gap(4).itemsCenter().occlude();
    defer group.end();
    // A group's document is read-only, so the commands that would
    // restructure it are greyed out rather than silently failing.
    const writable = !s.readOnly();
    createGroup(s, c, writable);
    if (kit.iconButton(c, "arrow.triangle.branch", "自动布局", 30, writable)) s.autoLayout();
    if (kit.iconButton(c, "arrow.up.left.and.arrow.down.right", "适应画布", 30, true)) s.fitCanvas();
    if (kit.iconButton(c, "gearshape", "设置", 30, true)) openSettings(s);
}

/// The two create commands, side by side and ahead of the rest. One adds a
/// node to the open project, the other starts a new project: the node one is
/// filled and wears a bare `+`, the project one is quiet and wears a `+`
/// inside a frame — two buttons that never look like the same action twice.
fn createGroup(s: *State, c: *ui.Context, writable: bool) void {
    const pair = ui.div(c).row().gap(2).itemsCenter();
    defer pair.end();
    if (kit.primaryIconButton(c, "plus", "新建节点", 30, writable)) s.createChild();
    if (kit.iconButton(c, "square.grid.2x2", "新建项目", 30, true)) {
        s.new_group = 0;
        s.group_menu = false;
        s.group_creating = false;
        s.confirm = .new_project;
    }
}

/// Opens the settings dialog on its appearance page: the theme and the
/// legend are what a person changes mid-session, the data folder rarely.
pub fn openSettings(s: *State) void {
    s.settings_tab = .appearance;
    s.settings_location = s.data_location;
    s.confirm = .settings;
}

/// `组 › 项目` with a menu of every project, plus each group as one entry
/// that shows the whole group at once.
fn switcher(s: *State, c: *ui.Context) void {
    const groups = s.groups.items;
    const name = if (s.group_id) |gid| blk: {
        for (groups) |g| if (g.id == gid) break :blk g.name;
        break :blk s.doc.project.name;
    } else if (s.projects.items.len == 0)
        // A library with no project yet: the switcher says so rather than
        // drawing an empty label.
        "还没有项目"
    else
        s.doc.project.name;
    const items = c.alloc().alloc(nanoui.kit.MenuItem, s.projects.items.len + groups.len + 2) catch return;
    var n: usize = 0;
    for (s.projects.items) |p| {
        items[n] = .{ .label = p.name, .id = c.print("p:{d}", .{p.id}), .checked = s.group_id == null and p.id == s.project_id };
        n += 1;
    }
    if (groups.len > 0) {
        items[n] = .{ .separator = true };
        n += 1;
        for (groups) |g| {
            items[n] = .{ .label = c.print("分组：{s}", .{g.name}), .id = c.print("g:{d}", .{g.id}), .checked = s.group_id != null and s.group_id.? == g.id };
            n += 1;
        }
    }

    // The popover's open flag lives in `State`: a local rebuilt as false each
    // frame makes `motion.present` play the *leaving* animation from the
    // start — a menu that is invisible (peak 13% opacity) but still clickable.
    // The anchor is the button's own rect, or the menu opens at the window's
    // centre, far from what was pressed.
    const before: u32 = @intCast(c.nodes.items.len);
    const button = kit.ghostButton(c, c.print("{s}  ▼", .{name}), 30, true);
    if (button.clicked) s.switcher_open = true;
    const anchor = c.rects.get(c.node(before).id);
    var chosen: []const u8 = "";
    _ = nanoui.kit.menu(c, "project-switcher", &s.switcher_open, anchor, items[0..n], .{
        .width = 220,
        .chosen_id = &chosen,
    });
    if (chosen.len == 0) return;
    s.switcher_open = false;
    if (std.mem.startsWith(u8, chosen, "g:")) {
        const id = std.fmt.parseInt(i64, chosen[2..], 10) catch return;
        s.openGroup(id);
        return;
    }
    if (std.mem.startsWith(u8, chosen, "p:")) {
        const id = std.fmt.parseInt(i64, chosen[2..], 10) catch return;
        s.group_id = null;
        s.switchProject(id);
    }
}

/// One window button. `maximize` marks it the system's maximize button, which
/// is what offers the snap layouts on hover; the click still comes back here.
fn prompt(c: *ui.Context, glyph: []const u8, icon: ?[]const u8, hint: []const u8, hover: ui.Color, maximize: bool) ui.Interaction {
    // The box's index is taken before it opens, so its tooltip can name it.
    const index: u32 = @intCast(c.nodes.items.len);
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = 40 },
        .height = .{ .px = 28 },
        .radius = 6,
        .align_items = .center,
        .justify = .center,
        .control = true,
        .window_maximize = maximize,
    }, hover);
    defer c.end();
    if (icon) |name| {
        ui.icon(c, name, .{ .size = 12, .color = palette.text_dim, .frame = 14 });
    } else {
        ui.text(c, glyph, .{ .size = 14, .color = palette.text_dim });
    }
    ui.tooltip(c, index, hint, .{
        .delay = 0.4,
        .background = palette.raised,
        .border = palette.border,
        .text = .{ .size = 11, .color = palette.text },
    });
    return it;
}
