//! The 设置 dialog: two pages, 外观 and 数据.
//!
//! 外观 is the theme picker (five themes, each row showing its own swatches)
//! and the canvas shortcut legend. 数据 is where the library lives, with the
//! copy that switching makes. The theme used to be its own title-bar menu;
//! folding it in here is what makes the bar a row of commands rather than a
//! second settings panel.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const app_jobs = @import("../app/jobs.zig");
const data_paths = @import("../app/paths.zig");
const State = app.State;

pub fn modal(s: *State, c: *ui.Context) void {
    if (c.input.key == .escape) {
        close(s);
        return;
    }
    if (s.settings_location == null) s.settings_location = s.data_location;

    const row_ = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.55)).occlude().itemsCenter().justifyCenter();
    defer row_.end();
    const panel = ui.div(c).column().w(560).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();

    header(c);
    const body = ui.div(c).row().wFull().h(392).itemsStretch();
    {
        defer body.end();
        nav(s, c);
        const page = ui.div(c).column().grow().p(18).gap(14).scrollY().scrollBarFades();
        {
            defer page.end();
            switch (s.settings_tab) {
                .appearance => appearance(s, c),
                .data => data(s, c),
            }
        }
    }
    footer(s, c);
}

fn close(s: *State) void {
    s.settings_location = null;
    s.confirm = null;
}

/// The title row: the app's name for the dialog, and the close button.
///
/// No border on the header itself: a boxed row's square corners would be
/// drawn over the panel's rounded ones. The separation is a hairline under
/// it, which never reaches a corner.
fn header(c: *ui.Context) void {
    const bar = ui.div(c).row().wFull().h(48).px(18).gap(10).itemsCenter();
    {
        defer bar.end();
        ui.icon(c, "gearshape", .{ .size = 15, .color = palette.text_dim });
        ui.text(c, "设置", .{ .size = 14, .weight = .semibold, .color = palette.text });
    }
    hairline(c);
}

/// A one-point rule the width of the panel, inset from both edges so it
/// stays inside the rounded corners.
fn hairline(c: *ui.Context) void {
    const row_ = ui.div(c).row().wFull().px(1);
    {
        defer row_.end();
        kit.emptyBox(c, .{ .width = .fill, .height = .{ .px = 1 }, .background = palette.border_soft });
    }
}

/// The left rail: one row per page, the selected one lit like the sidebar's.
fn nav(s: *State, c: *ui.Context) void {
    const rail = ui.div(c).column().w(150).p(10).gap(2).bg(palette.panel_alt);
    {
        defer rail.end();
        navRow(s, c, .appearance, "sun.max", "外观");
        navRow(s, c, .data, "desktopcomputer", "数据");
    }
    // The rail's edge, drawn as its own one-point column: a border on the
    // rail would square off the panel's corners.
    const edge = ui.div(c).column().w(1).hFull();
    {
        defer edge.end();
        kit.emptyBox(c, .{ .width = .{ .px = 1 }, .height = .fill, .background = palette.border_soft });
    }
}

fn navRow(s: *State, c: *ui.Context, tab: app.SettingsTab, icon: []const u8, text: []const u8) void {
    const on = s.settings_tab == tab;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 32 },
        .padding = .xy(9, 0),
        .gap = 8,
        .radius = 7,
        .align_items = .center,
        .control = true,
        .background = if (on) palette.accent_dim else null,
    }, palette.raised);
    {
        defer c.end();
        ui.icon(c, icon, .{ .size = 13, .color = if (on) palette.text else palette.muted });
        kit.text1(c, text, .{
            .size = 12,
            .color = if (on) palette.text else palette.text_dim,
            .weight = if (on) .medium else .regular,
        });
    }
    if (it.clicked) s.settings_tab = tab;
}

// --------------------------------------------------------------- appearance

fn appearance(s: *State, c: *ui.Context) void {
    pageTitle(c, "主题", "选择配色，立即生效并记在这个项目库里。");
    const grid = ui.div(c).column().wFull().gap(6);
    {
        defer grid.end();
        for (palette.themes) |t| themeRow(s, c, t);
    }
    ui.divider(c);
    pageTitle(c, "画布", "左下角的快捷键提示只在这台机器上占用一点空间。");
    if (toggleRow(c, "显示快捷键提示", s.show_hints)) |on| s.setShowHints(on);
}

/// One theme: its three swatches, its name, and a check when it is in use.
fn themeRow(s: *State, c: *ui.Context, t: palette.Theme) void {
    const selected = s.theme == t.id;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 36 },
        .padding = .xy(10, 0),
        .gap = 10,
        .radius = 8,
        .align_items = .center,
        .control = true,
        .background = if (selected) palette.accent_dim else null,
        .border = if (selected) palette.accent else palette.border,
    }, palette.raised);
    {
        defer c.end();
        // Three swatches: the canvas, a panel, the accent. Enough to tell two
        // dark themes apart at a glance.
        const swatches = ui.div(c).row().gap(3);
        {
            defer swatches.end();
            swatch(c, t.bg);
            swatch(c, t.panel);
            swatch(c, t.accent);
        }
        kit.text1(c, t.name, .{
            .size = 12,
            .color = if (selected) palette.text else palette.text_dim,
            .weight = if (selected) .medium else .regular,
        });
        ui.spacer(c);
        if (selected) ui.icon(c, "checkmark", .{ .size = 12, .color = palette.accent });
    }
    if (it.clicked) s.setTheme(t.id);
}

fn swatch(c: *ui.Context, color: ui.Color) void {
    kit.emptyBox(c, .{
        .width = .{ .px = 14 },
        .height = .{ .px = 14 },
        .radius = 4,
        .background = color,
        .border = palette.border,
    });
}

// --------------------------------------------------------------------- data

fn data(s: *State, c: *ui.Context) void {
    pageTitle(c, "数据位置", "项目库、文件包和解包后的文件都放在这里。切换会把它们复制到新位置。");
    const pick = s.settings_location orelse s.data_location;
    locationRow(s, c, .appdata, pick);
    locationRow(s, c, .appdir, pick);

    var buf: [2 * std.Io.Dir.max_path_bytes]u8 = undefined;
    if (rootText(s, pick, &buf)) |path| {
        // The whole path, wrapped: a folder a person cannot read is not a
        // location they can verify.
        const box = ui.div(c).row().wFull().p(10).gap(8).rounded(7).itemsStart()
            .bg(palette.panel_alt).border(palette.border);
        {
            defer box.end();
            ui.icon(c, "folder", .{ .size = 12, .color = palette.muted });
            const col = ui.div(c).column().grow().gap(2);
            {
                defer col.end();
                ui.text(c, path, .{ .size = 10, .color = palette.text_dim, .wrap = true });
                kit.text1(c, if (pick == .appdata) "%LOCALAPPDATA%\\ProjDesk" else "<程序目录>\\ProjDeskData", .{
                    .size = 9,
                    .color = palette.muted,
                });
            }
        }
    }
}

/// One of the two places, as a radio row. The whole row is the target, not
/// just the dot.
fn locationRow(s: *State, c: *ui.Context, loc: data_paths.Location, pick: data_paths.Location) void {
    const on = pick == loc;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 38 },
        .padding = .xy(10, 0),
        .gap = 9,
        .radius = 8,
        .align_items = .center,
        .control = true,
        .background = if (on) palette.accent_dim else palette.panel_alt,
        .border = if (on) palette.accent else palette.border,
    }, palette.raised);
    {
        defer c.end();
        radio(c, on);
        kit.text1(c, label(loc), .{
            .size = 12,
            .color = if (on) palette.text else palette.text_dim,
            .weight = if (on) .medium else .regular,
        });
        ui.spacer(c);
        if (s.data_location == loc) kit.text1(c, "当前", .{ .size = 10, .color = palette.muted });
    }
    if (it.clicked) s.settings_location = loc;
}

fn label(loc: data_paths.Location) []const u8 {
    return switch (loc) {
        .appdata => "用户数据目录",
        .appdir => "程序所在目录",
    };
}

/// The picked root, written into `buf` so the dialog allocates nothing.
fn rootText(s: *State, loc: data_paths.Location, buf: []u8) ?[]const u8 {
    const root = data_paths.rootFor(s.gpa, s.io, loc) catch return null;
    defer s.gpa.free(root);
    if (root.len > buf.len) return null;
    @memcpy(buf[0..root.len], root);
    return buf[0..root.len];
}

// ------------------------------------------------------------------- pieces

fn pageTitle(c: *ui.Context, title: []const u8, hint: []const u8) void {
    const box_ = ui.div(c).column().wFull().gap(3);
    {
        defer box_.end();
        ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = palette.text });
        kit.text1(c, hint, .{ .size = 11, .color = palette.muted });
    }
}

/// A labelled switch. The whole row is the target, not just the switch:
/// pressing the words is what people do, and a label that does nothing
/// reads as a broken control. Returns the new value when it was flipped.
fn toggleRow(c: *ui.Context, label_text: []const u8, on: bool) ?bool {
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 34 },
        .padding = .xy(2, 0),
        .gap = 10,
        .radius = 7,
        .align_items = .center,
        .control = true,
    }, palette.raised);
    {
        defer c.end();
        kit.text1(c, label_text, .{ .size = 12, .color = palette.text_dim });
        ui.spacer(c);
        switch_(c, on);
    }
    return if (it.clicked) !on else null;
}

fn radio(c: *ui.Context, on: bool) void {
    const box = ui.div(c).w(15).h(15).roundedFull().center()
        .bg(if (on) palette.accent else palette.panel)
        .border(if (on) palette.accent else palette.border);
    {
        defer box.end();
        if (on) kit.emptyBox(c, .{ .width = .{ .px = 6 }, .height = .{ .px = 6 }, .radius = 3, .background = ui.Color.white });
    }
}

/// The switch's appearance only: the row around it takes the press, so the
/// knob is not a second control that can disagree with its label.
fn switch_(c: *ui.Context, on: bool) void {
    const box = ui.div(c).w(34).h(20).rounded(10)
        .bg(if (on) palette.accent else palette.raised)
        .border(if (on) palette.accent else palette.border);
    {
        defer box.end();
        // The knob: an absolute box at one end or the other.
        const knob = ui.div(c).absolute()
            .offset(if (on) 17 else 3, 3)
            .w(14).h(14).roundedFull().bg(ui.Color.white);
        knob.end();
    }
}

fn footer(s: *State, c: *ui.Context) void {
    // Same as the header: a hairline above, never a border round the row, or
    // its square corners would be drawn over the panel's rounded ones.
    hairline(c);
    const bar = ui.div(c).row().wFull().h(58).px(18).gap(8).itemsCenter();
    {
        defer bar.end();
        // With the current location picked, the confirm only closes the
        // dialog; the move is offered only for the other root.
        const switched = (s.settings_location orelse s.data_location) != s.data_location;
        switch (kit.dialogFooter(c, .{
            .cancel = "取消",
            .confirm = if (switched) "移动数据" else "完成",
        })) {
            .cancel => close(s),
            .confirm => {
                const target = s.settings_location orelse s.data_location;
                close(s);
                if (target != s.data_location) app_jobs.push(s, .{ .move_data = target });
            },
            .danger, .none => {},
        }
    }
}
