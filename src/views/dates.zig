//! The calendar behind the inspector's date fields. Opened from the small
//! 日历 button next to 开始/截止, drawn above the whole window so the scroll
//! pane cannot clip it, and closed by a day, 今天, 清除 or a click outside.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

const panel_w: f32 = 238;
const cell_h: f32 = 26;

pub fn overlay(s: *State, c: *ui.Context) void {
    if (s.confirm != null) return;
    const original = s.date_pick orelse return;
    // The picker is for one node; a selection change (or a reload that
    // dropped the node) closes it rather than writing a date somewhere the
    // user is no longer looking.
    const n = s.doc.findNode(original.node_id) orelse {
        s.date_pick = null;
        c.changed = true;
        return;
    };
    _ = n;
    if (s.selection) |sel| {
        if (sel != original.node_id) {
            s.date_pick = null;
            c.changed = true;
            return;
        }
    } else {
        s.date_pick = null;
        c.changed = true;
        return;
    }

    const w: f32 = panel_w;
    const h: f32 = 300;
    var x = original.anchor[0];
    var y = original.anchor[1] + original.anchor[3] + 6;
    if (x + w > c.size.w - 8) x = @max(8, c.size.w - w - 8);
    if (y + h > c.size.h - 8) y = @max(8, original.anchor[1] - h - 6);
    const panel_rect = ui.Rect{ .x = x, .y = y, .w = w, .h = h };

    // Close on the press itself, not on its release: the first outside press
    // used to be spent on whatever sat under the popover (or on the field
    // that opened it), so the backdrop seemed to need a second click. The
    // backdrop still catches a press the point test misses.
    if (c.input.pressed and !panel_rect.contains(c.input.mouse)) {
        s.date_pick = null;
        // The mask is a full-window fill: removing it must repaint the whole
        // frame, or the damage tracker leaves the dark rectangle behind until
        // something else changes.
        c.changed = true;
        return;
    }
    const back = ui.div(c).fixed().sizeFull().occlude().bg(ui.Color.black.alpha(0.14));
    const bit = back.interaction();
    back.end();
    if (bit.clicked) {
        s.date_pick = null;
        c.changed = true;
        return;
    }

    const p = &s.date_pick.?;

    const motion = ui.motion.frame(c, .{
        .initial = .{ .opacity = 0, .scale = 0.97, .y = -4 },
        .transition = .{ .spring = ui.motion.Spring.snappy },
    });
    const panel = ui.div(c).fixed().offset(x, y).w(w).h(h).p(10).column().gap(6).rounded(12)
        .bg(palette.panel).border(palette.border).shadowMd().occlude().motion(motion);
    defer panel.end();

    header(s, c, p);
    weekdays(c);
    grid(s, c, p);
    footer(s, c);
}

fn header(s: *State, c: *ui.Context, p: *app.DatePick) void {
    const row = ui.div(c).row().wFull().itemsCenter().gap(4);
    defer row.end();
    const prev = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = 24 },
        .height = .{ .px = 24 },
        .radius = 6,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    {
        defer c.end();
        ui.text(c, "‹", .{ .size = 15, .color = palette.text_dim });
    }
    if (prev.clicked) {
        if (p.month == 1) {
            if (p.year > 1) {
                p.month = 12;
                p.year -= 1;
            }
        } else p.month -= 1;
    }
    const title = ui.div(c).row().grow().itemsCenter().justifyCenter();
    {
        defer title.end();
        ui.text(c, c.print("{d} 年 {d} 月", .{ p.year, p.month }), .{
            .size = 12,
            .weight = .medium,
            .color = palette.text,
        });
    }
    const next = ui.pressable(c, .{
        .direction = .row,
        .width = .{ .px = 24 },
        .height = .{ .px = 24 },
        .radius = 6,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    {
        defer c.end();
        ui.text(c, "›", .{ .size = 15, .color = palette.text_dim });
    }
    if (next.clicked) {
        if (p.month == 12) {
            if (p.year < 9999) {
                p.month = 1;
                p.year += 1;
            }
        } else p.month += 1;
    }
    _ = s;
}

fn weekdays(c: *ui.Context) void {
    const names = [_][]const u8{ "一", "二", "三", "四", "五", "六", "日" };
    const row = ui.div(c).row().wFull().gap(2);
    defer row.end();
    for (names) |name| {
        const cell = ui.div(c).row().grow().h(18).itemsCenter().justifyCenter();
        {
            defer cell.end();
            ui.text(c, name, .{ .size = 9, .color = palette.muted });
        }
    }
}

fn grid(s: *State, c: *ui.Context, p: *app.DatePick) void {
    const first = model.Date{ .year = p.year, .month = p.month, .day = 1 };
    // Monday is column 0; 1970-01-01 was a Thursday.
    const lead: i32 = @intCast(@mod(first.epochDay() + 3, 7));
    const dim = model.daysInMonth(p.year, p.month);
    const chosen = if (p.which == .start) model.Date.parse(s.start_buf.text()) else model.Date.parse(s.due_buf.text());
    var slot: i32 = 0;
    while (slot < 42) : (slot += 7) {
        const row = ui.div(c).row().wFull().gap(2);
        defer row.end();
        var col: i32 = 0;
        while (col < 7) : (col += 1) {
            const day = slot + col - lead + 1;
            if (day < 1 or day > @as(i32, dim)) {
                kit.emptyBox(c, .{ .width = .fill, .height = .{ .px = cell_h }, .grow = 1 });
                continue;
            }
            dayCell(s, c, p, @intCast(day), chosen);
        }
    }
}

fn dayCell(s: *State, c: *ui.Context, p: *app.DatePick, day: u8, chosen: ?model.Date) void {
    const today = s.today;
    const selected = if (chosen) |d| d.year == p.year and d.month == p.month and d.day == day else false;
    const is_today = today.year == p.year and today.month == p.month and today.day == day;
    const it = ui.pressable(c, .{
        .direction = .row,
        .grow = 1,
        .height = .{ .px = cell_h },
        .radius = 6,
        .align_items = .center,
        .justify = .center,
        .control = true,
        .background = if (selected) palette.accent else null,
        .border = if (is_today and !selected) palette.accent else null,
        .border_width = 1,
    }, palette.raised);
    defer c.end();
    ui.text(c, c.print("{d}", .{day}), .{
        .size = 11,
        .color = if (selected) ui.Color.white else palette.text_dim,
        .weight = if (selected) .medium else .regular,
        .tabular = true,
    });
    if (it.clicked) apply(s, c, .{ .year = p.year, .month = p.month, .day = day });
}

fn footer(s: *State, c: *ui.Context) void {
    const row = ui.div(c).row().wFull().gap(6).pt(2);
    defer row.end();
    if (kit.ghostButton(c, "今天", 24, true).clicked) apply(s, c, s.today);
    if (kit.ghostButton(c, "清除", 24, true).clicked) apply(s, c, null);
    ui.spacer(c);
    const close = kit.ghostButton(c, "关闭", 24, true);
    if (close.clicked) {
        s.date_pick = null;
        c.changed = true;
    }
}

/// Writes the chosen day (or "") into the field's buffer and through the
/// normal date write, so the database and every other view follow.
fn apply(s: *State, c: *ui.Context, day: ?model.Date) void {
    const p = s.date_pick orelse return;
    s.date_pick = null;
    c.changed = true;
    const n = s.doc.findNode(p.node_id) orelse return;
    var buf: [10]u8 = undefined;
    const text = if (day) |d| model.Date.format(d, &buf) else "";
    const start = if (p.which == .start) text else n.start_at;
    const due = if (p.which == .due) text else n.due_at;
    if (p.which == .start) s.start_buf.set(text) else s.due_buf.set(text);
    s.setDates(p.node_id, start, due);
}
