//! The long jobs: the ones that read or write a whole package, or copy the
//! library to another folder. They are queued from a button and run one frame
//! later, so the spinner the frame before them drew is already on screen when
//! the work starts.
//!
//! The file jobs (adding files, dropping a deleted node's entries, and
//! `重新同步`) and moving the library run on a worker thread, which is what
//! keeps the spinner turning while a big copy or package rewrite is in
//! progress. Moving closes the store first and reopens it from the copy when
//! the worker is done.
const std = @import("std");
const app = @import("state.zig");
const app_filework = @import("file_work.zig");
const data_move = @import("move.zig");
const State = app.State;

/// Queues `job`. Its memory is the queue's now; a job is not dropped for
/// being queued while another runs (a drop of five files is five jobs).
pub fn push(s: *State, job: app.Job) void {
    s.jobs.append(s.gpa, job) catch {
        var dropped = job;
        dropped.deinit(s.gpa);
    };
}

/// True while a job is queued or running (the view draws its spinner then).
/// File work running on its worker thread counts too: the queue waits for it.
pub fn busy(s: *const State) bool {
    return s.jobs.items.len > 0 or app_filework.busy() or data_move.busy();
}

/// Runs the front job, once the frame that painted the spinner is done.
/// Called at the top of the next frame's build.
pub fn tick(s: *State) void {
    // A worker thread owns the file work until it finishes; the frame keeps
    // drawing its spinner meanwhile.
    if (app_filework.poll(s)) return;
    if (data_move.poll(s)) return;
    if (s.jobs.items.len == 0) return;
    if (!s.job_painted) return;
    s.job_painted = false;
    // Taken out before it runs: the job's own reload must not see it twice.
    const job = s.jobs.orderedRemove(0);
    defer {
        var done = job;
        done.deinit(s.gpa);
    }
    switch (job) {
        .sync_files => app_filework.beginSync(s),
        .move_data => |loc| data_move.start(s, loc),
        .attach => |a| app_filework.beginAdd(s, a.node_id, &.{a.path}),
        .drop => |d| app_filework.beginAdd(s, d.node_id, d.paths),
    }
}

/// Drops every queued job without running it (the window is closing).
pub fn clear(s: *State) void {
    app_filework.cancel();
    data_move.cancel();
    for (s.jobs.items) |*job| job.deinit(s.gpa);
    s.jobs.clearRetainingCapacity();
}
