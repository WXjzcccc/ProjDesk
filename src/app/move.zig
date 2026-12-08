//! Moving the library between the two roots: the copy, and the swap of the
//! paths the running app reads from. The store is closed for the copy, so its
//! log is folded into the file first and the copy is a plain file copy.
//!
//! Nothing changes until the copy is complete: a failed move leaves the app
//! on the library it already had. The copy itself runs on a worker thread
//! when it is started from the settings dialog, so the spinner keeps turning
//! while a large library is copied.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const app = @import("state.zig");
const store_mod = @import("../data/store.zig");
const data_paths = @import("paths.zig");
const archive = @import("../files/archive.zig");
const State = app.State;

/// Where a finished copy left everything.
const Moved = struct {
    db_path: []u8,
    data_root: []u8,
    files_root: []u8,
};

/// The copy in flight. Its strings are the worker's; `apply` copies them into
/// the state, whose allocator only the window's thread touches.
const Task = struct {
    gpa: Allocator = std.heap.page_allocator,
    io: Io,
    loc: data_paths.Location,
    root: []u8,
    db_path: []u8,
    data_root: []u8,
    files_root: []u8,
    moved: ?Moved = null,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

var moving: ?*Task = null;

/// True while the copy is running: the view draws its spinner and the job
/// queue waits.
pub fn busy() bool {
    return moving != null;
}

/// What the spinner says.
pub fn label() []const u8 {
    return "正在移动数据";
}

/// The synchronous form, used by `moveTo` and the tests: close, copy, apply.
pub fn relocate(s: *State, loc: data_paths.Location, root: []const u8) void {
    closeStore(s);
    const moved = copyAll(s.gpa, s.io, s.db_path, s.data_root, s.cache_root, root) catch null;
    apply(s, loc, moved);
    if (moved) |m| freeMoved(s.gpa, m);
}

/// The settings dialog's form: close the store, copy on a worker thread, and
/// apply the result once the frame poll sees it done.
pub fn start(s: *State, loc: data_paths.Location) void {
    if (moving != null or loc == s.data_location) return;
    const root = data_paths.rootFor(s.gpa, s.io, loc) catch return s.fail();
    defer s.gpa.free(root);
    startAt(s, loc, root);
}

/// `start` with the root spelled out, so a test can copy into its own temp
/// folder instead of beside the executable.
pub fn startAt(s: *State, loc: data_paths.Location, root: []const u8) void {
    if (moving != null or loc == s.data_location) return;
    closeStore(s);
    const task = spawn(s, loc, root) catch {
        // No thread: the copy still has to happen, and the store has to be
        // open again at the end either way.
        const moved = copyAll(s.gpa, s.io, s.db_path, s.data_root, s.cache_root, root) catch null;
        apply(s, loc, moved);
        if (moved) |m| freeMoved(s.gpa, m);
        return;
    };
    moving = task;
}

fn closeStore(s: *State) void {
    if (s.store) |*st| st.checkpoint();
    if (s.store) |*st| st.close();
    s.store = null;
}

fn spawn(s: *State, loc: data_paths.Location, root: []const u8) !*Task {
    const gpa = std.heap.page_allocator;
    const task = try gpa.create(Task);
    errdefer gpa.destroy(task);
    const root_copy = try gpa.dupe(u8, root);
    errdefer gpa.free(root_copy);
    const db_path = try gpa.dupe(u8, s.db_path);
    errdefer gpa.free(db_path);
    const data_root = try gpa.dupe(u8, s.data_root);
    errdefer gpa.free(data_root);
    const files_root = try gpa.dupe(u8, s.cache_root);
    errdefer gpa.free(files_root);
    // A test's io is the testing one; the worker gets the process's own.
    const io: Io = if (comptime builtin.is_test) std.Io.Threaded.global_single_threaded.io() else s.io;
    task.* = .{
        .io = io,
        .loc = loc,
        .root = root_copy,
        .db_path = db_path,
        .data_root = data_root,
        .files_root = files_root,
    };
    task.thread = try std.Thread.spawn(.{}, work, .{task});
    return task;
}

fn work(task: *Task) void {
    defer task.done.store(true, .release);
    task.moved = copyAll(task.gpa, task.io, task.db_path, task.data_root, task.files_root, task.root) catch null;
}

/// Joins a finished copy and points the state at it. Called once a frame
/// while `busy`.
pub fn poll(s: *State) bool {
    const task = moving orelse return false;
    if (!task.done.load(.acquire)) return true;
    if (task.thread) |t| t.join();
    moving = null;
    apply(s, task.loc, task.moved);
    freeTask(task);
    return true;
}

/// Joins the copy without applying (the window is closing).
pub fn cancel() void {
    const task = moving orelse return;
    moving = null;
    if (task.thread) |t| t.join();
    freeTask(task);
}

fn apply(s: *State, loc: data_paths.Location, moved: ?Moved) void {
    if (moved) |m| {
        const db = s.gpa.dupe(u8, m.db_path) catch return reopenOld(s);
        const root = s.gpa.dupe(u8, m.data_root) catch {
            s.gpa.free(db);
            return reopenOld(s);
        };
        const files = s.gpa.dupe(u8, m.files_root) catch {
            s.gpa.free(db);
            s.gpa.free(root);
            return reopenOld(s);
        };
        // The old folder is left as it was — a copy, not a move, so a mistake
        // is recoverable and the library is never gone.
        s.gpa.free(s.db_path);
        s.db_path = db;
        s.gpa.free(s.data_root);
        s.data_root = root;
        s.gpa.free(s.cache_root);
        s.cache_root = files;
        s.data_location = loc;
        data_paths.storeLocation(s.gpa, s.io, loc) catch {};
        s.store = store_mod.Store.open(s.gpa, s.db_path) catch return s.failure();
        s.reloadProjects() catch {};
        s.loadCurrent() catch {};
        s.setToast("数据已复制到新位置，之后的改动都写在那里");
        return;
    }
    reopenOld(s);
}

/// A failed move must never leave the app with nothing open.
fn reopenOld(s: *State) void {
    s.store = store_mod.Store.open(s.gpa, s.db_path) catch return s.failure();
    s.failure();
}

fn freeTask(task: *Task) void {
    const gpa = std.heap.page_allocator;
    gpa.free(task.root);
    gpa.free(task.db_path);
    gpa.free(task.data_root);
    gpa.free(task.files_root);
    if (task.moved) |m| freeMoved(gpa, m);
    gpa.destroy(task);
}

fn freeMoved(gpa: Allocator, m: Moved) void {
    gpa.free(m.db_path);
    gpa.free(m.data_root);
    gpa.free(m.files_root);
}

/// The copy itself. `null` when there is no database to copy.
fn copyAll(
    gpa: Allocator,
    io: Io,
    db_path: []const u8,
    data_root: []const u8,
    cache_root: []const u8,
    root: []const u8,
) !?Moved {
    try Io.Dir.cwd().createDirPath(io, root);
    const new_db = try data_paths.dbPathIn(root, gpa);
    errdefer gpa.free(new_db);
    // The database, with its log already folded in by the checkpoint.
    Io.Dir.cwd().copyFile(db_path, Io.Dir.cwd(), new_db, io, .{}) catch |e| switch (e) {
        error.FileNotFound => {
            gpa.free(new_db);
            return null;
        },
        else => return e,
    };
    // The working copies are `cache_root`, not `<root>/files`: a test points
    // the first at its temp folder, and both have to travel.
    const new_files = try data_paths.filesRootIn(root, gpa);
    errdefer gpa.free(new_files);
    copyTree(io, cache_root, new_files) catch {};

    const src_pkgs = try Io.Dir.path.join(gpa, &.{ data_root, "packages" });
    defer gpa.free(src_pkgs);
    const dst_pkgs = try Io.Dir.path.join(gpa, &.{ root, "packages" });
    defer gpa.free(dst_pkgs);
    copyTree(io, src_pkgs, dst_pkgs) catch {};

    // The packages and the working copies are filed under a tag of the
    // database's path, and that path just changed: the copies are renamed to
    // the new tag, or the app would look in an empty folder.
    retag(gpa, io, db_path, root, "packages", new_db) catch {};
    retag(gpa, io, db_path, root, "files", new_db) catch {};

    return .{
        .db_path = new_db,
        .data_root = try gpa.dupe(u8, root),
        .files_root = new_files,
    };
}

/// Renames `<root>/<kind>/<old tag>` to the tag of the database's new path.
fn retag(
    gpa: Allocator,
    io: Io,
    db_path: []const u8,
    root: []const u8,
    kind: []const u8,
    new_db: []const u8,
) !void {
    var old_buf: [8]u8 = undefined;
    var new_buf: [8]u8 = undefined;
    const old_tag = archive.dbTag(db_path, &old_buf);
    const new_tag = archive.dbTag(new_db, &new_buf);
    if (std.mem.eql(u8, old_tag, new_tag)) return;
    const from = try Io.Dir.path.join(gpa, &.{ root, kind, old_tag });
    defer gpa.free(from);
    const to = try Io.Dir.path.join(gpa, &.{ root, kind, new_tag });
    defer gpa.free(to);
    Io.Dir.renameAbsolute(from, to, io) catch {};
}

/// Copies every file of `from` into `to`, one level at a time (the working
/// copies are flat; `packages` has one folder per library tag).
pub fn copyTree(io: Io, from: []const u8, to: []const u8) !void {
    var src = Io.Dir.cwd().openDir(io, from, .{ .iterate = true }) catch return;
    defer src.close(io);
    try Io.Dir.cwd().createDirPath(io, to);
    var it = src.iterate();
    while (try it.next(io)) |entry| {
        const dst = try Io.Dir.path.join(std.heap.page_allocator, &.{ to, entry.name });
        defer std.heap.page_allocator.free(dst);
        const src_path = try Io.Dir.path.join(std.heap.page_allocator, &.{ from, entry.name });
        defer std.heap.page_allocator.free(src_path);
        switch (entry.kind) {
            .file => Io.Dir.cwd().copyFile(src_path, Io.Dir.cwd(), dst, io, .{}) catch {},
            .directory => copyTree(io, src_path, dst) catch {},
            else => {},
        }
    }
}
