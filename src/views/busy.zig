//! The spinner for a long job: a dimmed window, a card, and a turning arc of
//! dots. It keeps asking for frames so the arc turns, and marks the job
//! painted — a queued job runs on the frame after this was drawn, and a file
//! or copy worker keeps this on screen for as long as it runs.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const app_filework = @import("../app/file_work.zig");
const data_move = @import("../app/move.zig");
const State = app.State;

pub fn overlay(s: *State, c: *ui.Context) void {
    s.job_painted = true;
    c.frameIn(0.033);
    const dim = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.42)).occlude().center();
    defer dim.end();
    const card = ui.div(c).column().w(240).p(22).gap(12).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).shadowLg().itemsCenter().occlude();
    defer card.end();
    kit.spinner(c);
    // A job from the queue, or the worker the queue handed its work to (it
    // is no longer in the list while it runs).
    const queued = s.jobs.items.len > 0;
    const moving = data_move.busy() or (queued and std.meta.activeTag(s.jobs.items[0]) == .move_data);
    const label = if (moving)
        data_move.label()
    else if (queued)
        jobLabel(s.jobs.items[0])
    else
        app_filework.label();
    const sub = if (moving)
        "请稍候，正在复制数据库与文件…"
    else
        "请稍候，正在处理文件…";
    ui.text(c, label, .{ .size = 12, .color = palette.text });
    ui.text(c, sub, .{ .size = 10, .color = palette.muted });
}

fn jobLabel(job: app.Job) []const u8 {
    return switch (job) {
        .sync_files => "正在重新打包文件",
        .move_data => "正在移动数据",
        .attach => "正在加入文件",
        .drop => "正在加入文件",
    };
}
