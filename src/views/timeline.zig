//! The timeline under everything: one row per node that has a date, a bar
//! for its span, week or day ticks, and a line at today. Rows scroll; a click
//! on a row selects its node.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

const row_h: f32 = 26;
const name_w: f32 = 140;
const pad: f32 = 16;
/// A bar's height inside its 26-point row.
const bar_h: f32 = 14;

pub fn pane(s: *State, c: *ui.Context) void {
    const h = if (s.timeline_folded) palette.timeline_folded_h else s.timeline_h;
    // `pb` is what makes the row area exactly 4 × 26 points tall: the panel's
    // height less its top padding, the head, the ticks, the two gaps and the
    // bottom padding (168 − 10 − 22 − 14 − 8 − 10 = 104). A row cut in half by
    // the bottom edge looks like a rendering fault, not like a list to scroll.
    const pad_b: f32 = if (s.timeline_folded) 0 else 10;
    const panel = ui.div(c).column().wFull().h(h).px(pad).pt(10).pb(pad_b).gap(4).bg(palette.panel).itemsStretch();
    defer panel.end();
    const rect = c.rects.get(panel.id()) orelse blk: {
        c.frameIn(0);
        break :blk ui.Rect{ .x = 0, .y = c.size.h - h, .w = c.size.w, .h = h };
    };
    const plot_w = @max(60, rect.w - 2 * pad - name_w);
    const range = spanOf(&s.doc, s.today, plot_w);
    header(s, c, range);
    if (s.timeline_folded) return;
    body(s, c, range);
}

/// The span the timeline shows: every dated node, a week of air on each side.
const Range = struct {
    start: model.Date,
    end: model.Date,
    ppd: f32,
    plot_w: f32,

    fn x(self: Range, day: model.Date) f32 {
        return name_w + @as(f32, @floatFromInt(model.Date.daysUntil(self.start, day))) * self.ppd;
    }

    fn days(self: Range) i32 {
        return @max(1, model.Date.daysUntil(self.start, self.end));
    }
};

fn spanOf(doc: *const model.ProjectDoc, today: model.Date, plot_w: f32) Range {
    var lo: ?model.Date = null;
    var hi: ?model.Date = null;
    for (doc.nodes.items) |n| {
        const a = model.Date.parse(n.start_at);
        const b = model.Date.parse(n.due_at);
        const first = a orelse b orelse continue;
        const last = b orelse a.?;
        if (lo == null or model.Date.compare(first, lo.?) == .lt) lo = first;
        if (hi == null or model.Date.compare(last, hi.?) == .gt) hi = last;
    }
    const from = (lo orelse today).addDays(-7);
    const to = (hi orelse today.addDays(14)).addDays(7);
    const days = @max(@as(i32, 10), model.Date.daysUntil(from, to));
    return .{ .start = from, .end = to, .ppd = plot_w / @as(f32, @floatFromInt(days)), .plot_w = plot_w };
}

fn header(s: *State, c: *ui.Context, range: Range) void {
    const head = ui.div(c).row().wFull().h(22).gap(10).itemsCenter();
    {
        defer head.end();
        ui.text(c, "时间轴", .{ .size = 12, .weight = .medium, .color = palette.text });
        ui.spacer(c);
        const at: usize = if (s.scale == .weeks) 0 else 1;
        if (kit.segmented(c, &.{ "周", "月" }, at, 22, .{ .px = 76 })) |pick| s.scale = if (pick == 0) .weeks else .months;
        if (kit.ghostButton(c, if (s.timeline_folded) "展开" else "收起", 22, true).clicked) {
            s.timeline_folded = !s.timeline_folded;
        }
        var buf: [10]u8 = undefined;
        ui.text(c, c.print("今天 {s}", .{s.today.format(&buf)}), .{
            .size = 10,
            .color = palette.muted,
            .tabular = true,
        });
    }
    if (s.timeline_folded) return;
    const ticks = ui.div(c).row().wFull().h(14).clip();
    defer ticks.end();
    // Labels must not crowd: one per week in the week scale, one per month in
    // the month scale. 71 labels 6.5pt apart read as a grey band, not a scale.
    const wanted_w: f32 = 34;
    const per_week = @max(1, @as(i32, @intFromFloat(@ceil(wanted_w / @max(range.ppd, 0.01)))));
    const step: i32 = if (s.scale == .weeks) per_week else 7 * per_week;
    var day = range.start;
    var guard: i32 = 0;
    while (guard < 200 and model.Date.compare(day, range.end) != .gt) : (guard += 1) {
        const x = range.x(day);
        if (x >= name_w and x <= name_w + range.plot_w - 36) {
            const cell = ui.div(c).absolute().offset(x, 0).w(44).h(14);
            defer cell.end();
            ui.text(c, tickLabel(c, day, s.scale), .{ .size = 9, .color = palette.muted, .tabular = true });
        }
        day = day.addDays(step);
    }
}

fn tickLabel(c: *ui.Context, day: model.Date, scale: app.Scale) []const u8 {
    if (scale == .weeks) {
        // A week scale wants days: "12/01" is where a date is read from, and
        // "周一…周日" repeated eleven times says nothing new.
        if (day.weekday() == 0) return c.print("{d}/{d:0>2}", .{ day.month, day.day });
        return c.print("{d}", .{day.day});
    }
    return c.print("{d}/{d:0>2}", .{ day.month, day.day });
}

fn body(s: *State, c: *ui.Context, range: Range) void {
    // The row area clips: nothing is left cut in half at the bottom edge, and
    // the fade at that edge says there are more rows below.
    const box_ = ui.div(c).column().wFull().grow().gap(0).clip().scrollY().scrollBarFades().scrollEdgeFade(12);
    defer box_.end();

    var dated = std.ArrayList(model.Node).empty;
    defer dated.deinit(c.alloc());
    for (s.doc.nodes.items) |n| {
        if (model.ProjectDoc.hasDates(n)) dated.append(c.alloc(), n) catch {};
    }
    if (dated.items.len == 0) {
        _ = kit.empty(c, "还没有设日期的节点", null);
        return;
    }
    for (dated.items) |n| row(s, c, n, range);
}

fn row(s: *State, c: *ui.Context, n: model.Node, range: Range) void {
    const on = s.selection != null and s.selection.? == n.id;
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = row_h },
        .gap = 0,
        .align_items = .center,
        .radius = 4,
        .control = true,
        .background = if (on) palette.raised else null,
    }, palette.panel_alt);
    defer c.end();
    if (it.clicked) s.select(n.id);
    kit.textCell(c, .{ .px = name_w }, n.title, .{ .size = 11, .color = if (on) palette.text else palette.text_dim });
    // Each row carries its own plot: the grid, today's line and its bar. A
    // bar therefore cannot outgrow its row, however the list is scrolled.
    const cv = ui.canvas(c, .{ .width = .fill, .height = .{ .px = row_h } });
    plot(s, cv, n, range);
}

/// One row's plot, in the plot canvas's own points.
fn plot(s: *State, cv: *ui.Canvas, n: model.Node, range: Range) void {
    const step: i32 = if (s.scale == .weeks) 1 else 7;
    var day = range.start;
    var guard: i32 = 0;
    while (guard < 200 and model.Date.compare(day, range.end) != .gt) : (guard += 1) {
        cv.rect(.{ .x = range.x(day), .y = 0, .w = 1, .h = row_h }, palette.border_soft, 0);
        day = day.addDays(step);
    }
    if (model.Date.compare(s.today, range.start) != .lt and model.Date.compare(s.today, range.end) != .gt) {
        cv.rect(.{ .x = range.x(s.today), .y = 0, .w = 1.5, .h = row_h }, palette.accent, 0);
    }
    const a = model.Date.parse(n.start_at) orelse model.Date.parse(n.due_at) orelse return;
    const b = model.Date.parse(n.due_at) orelse a;
    const x0 = range.x(a);
    const x1 = @max(range.x(b) + range.ppd, x0 + 6);
    const color = kit.kindColor(&s.doc, n.kind_id);
    const w = x1 - x0;
    const y = (row_h - bar_h) / 2;
    if (s.selection != null and s.selection.? == n.id) {
        cv.rect(.{ .x = x0 - 1, .y = y - 2, .w = w + 2, .h = bar_h + 4 }, palette.accent.alpha(0.16), 6);
    }
    cv.rect(.{ .x = x0, .y = y, .w = w, .h = bar_h }, color.alpha(0.38), 5);
    cv.rect(.{ .x = x0, .y = y, .w = 3, .h = bar_h }, color, 1);
    if (s.doc.isOverdue(n, s.today)) {
        cv.rect(.{ .x = x0, .y = y, .w = w, .h = bar_h }, palette.danger.alpha(0.16), 5);
        cv.rect(.{ .x = x0, .y = y, .w = 2.5, .h = bar_h }, palette.danger, 1);
    }
}
