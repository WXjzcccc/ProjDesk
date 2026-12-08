//! Reading a preview off the window's thread.
//!
//! Five megabytes of picture plus its decode can take long enough for the
//! panel to look frozen, so the bytes are read by a worker while the panel
//! paints a turning spinner (`view_preview`). The result is handed back on
//! the window's thread by `poll`, which runs once a frame; the panel keeps
//! asking for frames while it waits, and that is what turns the dots.
//!
//! A test runs the same read inline: a test may not race itself.
const std = @import("std");
const builtin = @import("builtin");
const app = @import("../app/state.zig");
const file_preview = @import("preview.zig");
const model = @import("../data/model.zig");
const State = app.State;

const Task = struct {
    gpa: std.mem.Allocator = std.heap.page_allocator,
    io: std.Io,
    node_id: i64,
    file_id: i64,
    size: i64,
    /// The file's name and its path in the working copy (both owned).
    name: []u8,
    path: []u8,
    preview: file_preview.Preview = .{},
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
};

var current: ?*Task = null;

/// A test may take the threaded path once, to exercise the handoff.
pub var force_thread: bool = false;

pub fn busy() bool {
    return current != null;
}

/// Starts reading the file `f` (its working copy at `path`) for the panel.
/// `s.preview` becomes the loading state first, so the frame that opens the
/// panel already has something to draw.
pub fn begin(s: *State, f: model.FileRef, path: []const u8) void {
    // A read for a file the panel no longer shows is dropped, not applied.
    cancel(s);
    s.preview = .{
        .node_id = f.node_id,
        .file_id = f.id,
        .name = s.gpa.dupe(u8, f.name) catch &.{},
        .size = f.size,
        .kind = file_preview.kindOf(f.name),
        .loading = true,
        .gpa = s.gpa,
    };
    if (comptime builtin.is_test) {
        if (!force_thread) return finish(s, readInline(s, f, path));
    }
    start(s, f, path) catch {
        // No thread could be made: the window reads it itself, one long frame.
        finish(s, readInline(s, f, path));
    };
}

fn readInline(s: *State, f: model.FileRef, path: []const u8) file_preview.Preview {
    return file_preview.read(s.gpa, s.io, f.node_id, f.id, f.name, f.size, path);
}

fn start(s: *State, f: model.FileRef, path: []const u8) !void {
    const gpa = std.heap.page_allocator;
    const task = try gpa.create(Task);
    errdefer gpa.destroy(task);
    const name = try gpa.dupe(u8, f.name);
    errdefer gpa.free(name);
    const own_path = try gpa.dupe(u8, path);
    errdefer gpa.free(own_path);
    // A test's io is built for a single thread; the worker gets the process's.
    const io: std.Io = if (comptime builtin.is_test) std.Io.Threaded.global_single_threaded.io() else s.io;
    task.* = .{
        .io = io,
        .node_id = f.node_id,
        .file_id = f.id,
        .size = f.size,
        .name = name,
        .path = own_path,
    };
    task.thread = try std.Thread.spawn(.{}, work, .{task});
    current = task;
}

fn work(task: *Task) void {
    defer task.done.store(true, .release);
    task.preview = file_preview.read(task.gpa, task.io, task.node_id, task.file_id, task.name, task.size, task.path);
}

/// Applies a finished read, once a frame. The panel may have been closed (or
/// another file opened) while the worker read: only the request still up
/// takes the bytes.
pub fn poll(s: *State) void {
    const task = current orelse return;
    if (!task.done.load(.acquire)) return;
    if (task.thread) |t| t.join();
    current = null;
    swap(s, task.preview);
    std.heap.page_allocator.free(task.name);
    std.heap.page_allocator.free(task.path);
    std.heap.page_allocator.destroy(task);
}

fn swap(s: *State, preview: file_preview.Preview) void {
    const take = if (s.preview) |p|
        p.loading and p.file_id == preview.file_id and p.node_id == preview.node_id
    else
        false;
    if (!take) {
        var dropped = preview;
        dropped.deinit();
        return;
    }
    if (s.preview) |*p| p.deinit();
    s.preview = preview;
}

/// Puts the loading preview in place of `s.preview`, freeing what was there.
fn finish(s: *State, preview: file_preview.Preview) void {
    if (s.preview) |*p| p.deinit();
    s.preview = preview;
    // The inline read is done: nothing should still say loading.
    if (s.preview) |*p| p.loading = false;
}

/// Drops a read in flight (the panel closed, another file opened, or the
/// window is going away). Joins the worker first: its buffers must not
/// outlive the request.
pub fn cancel(s: *State) void {
    _ = s;
    const task = current orelse return;
    current = null;
    if (task.thread) |t| t.join();
    var preview = task.preview;
    preview.deinit();
    std.heap.page_allocator.free(task.name);
    std.heap.page_allocator.free(task.path);
    std.heap.page_allocator.destroy(task);
}
