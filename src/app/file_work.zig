//! The file half of the long jobs: copying files in, dropping their entries
//! and repacking the project's ZIP. It runs on a worker thread while the
//! window keeps painting its spinner, so a big copy or a large package
//! rewrite looks like progress instead of a window that stopped answering.
//!
//! The database stays on the window's thread: the worker only touches files,
//! and hands back the entries and stamps it read; `poll` writes the rows once
//! it is done. Under `comptime builtin.is_test` the same work runs inline, so
//! the tests stay deterministic.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const app = @import("state.zig");
const app_files = @import("files.zig");
const archive = @import("../files/archive.zig");
const archive_sync = @import("../files/archive_sync.zig");
const archive_zip = @import("../files/archive_zip.zig");
const package_store = @import("../files/package_store.zig");
const file_pack = @import("../files/pack.zig");
const State = app.State;

/// The kind of file work a task does.
const Mode = enum {
    /// Copy new files into the working copy and append them to the package.
    add,
    /// Drop deleted entries from the working copy and the package.
    repack,
    /// `重新同步`: rewrite the package where a file changed.
    sync,
};

/// Why the worker gave up, in the words the toast uses.
pub const Failed = enum { none, unreadable, corrupt, too_large, save };

/// One job in flight. Everything the worker reads was copied out of the state
/// before the thread started; the document is never touched from below.
const Task = struct {
    gpa: Allocator = std.heap.page_allocator,
    io: Io,
    mode: Mode,
    parent_id: i64 = 0,
    project_id: i64,
    cache_root: []u8,
    db_path: []u8,
    data_root: []u8,
    /// `add`: the files to copy in.
    paths: [][]u8 = &[_][]u8{},
    /// `add` and `sync`: the rows as the packer sees them.
    existing: []archive.FileState = &[_]archive.FileState{},
    /// `repack`: package entries to drop (and files to remove).
    entries: [][]u8 = &[_][]u8{},
    /// The entries the worker wrote into the working copy.
    addeds: std.ArrayList(archive.Added) = .empty,
    /// `sync`: each file as it was read, for the rows the main thread writes.
    stamps: std.ArrayList(archive_sync.StampRow) = .empty,
    /// `sync`: whether a fresh package was written.
    wrote: bool = false,
    failed: Failed = .none,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
};

var current: ?*Task = null;

/// Tests run the work inline; this makes one test take the threaded path so
/// the worker is exercised for real. Never set in the app.
pub var force_thread: bool = false;

/// True while file work is running: the view draws its spinner and the job
/// queue waits.
pub fn busy() bool {
    return current != null;
}

/// What the spinner says.
pub fn label() []const u8 {
    const task = current orelse return "正在处理文件";
    return switch (task.mode) {
        .add => "正在加入文件",
        .repack => "正在更新文件包",
        .sync => "正在重新打包文件",
    };
}

/// Starts copying `paths` in under `node_id`. In a test the same work runs
/// inline (see `app_files.attachFiles`): a test may not race itself.
pub fn beginAdd(s: *State, node_id: i64, paths: []const []const u8) void {
    if (current != null) return;
    if (comptime builtin.is_test) {
        if (!force_thread) {
            _ = app_files.attachFiles(s, node_id, paths);
            return;
        }
    }
    if (s.readOnly()) return s.groupIsReadOnly();
    const parent_id = app_files.parentFor(s, node_id) orelse return;
    const parent = s.doc.findNode(parent_id) orelse return;

    const task = spawnAdd(s, parent_id, parent.project_id, paths) catch {
        // No thread, no spinner: the inline path still does the work.
        _ = app_files.attachFiles(s, node_id, paths);
        return;
    };
    current = task;
}

/// Starts dropping `entries` after their rows are gone (a node was deleted).
/// True when the work is on its way; in a test it has already run and the
/// result is `app_files.prune`'s.
pub fn beginRepack(s: *State, entries: []const []const u8) bool {
    if (entries.len == 0) return true;
    if (current != null) return false;
    if (comptime builtin.is_test) {
        if (!force_thread) return app_files.prune(s, entries);
    }
    const task = spawnRepack(s, entries) catch return app_files.prune(s, entries);
    current = task;
    return true;
}

/// Starts `重新同步`. In a test the same work runs inline, as the views'
/// button used to.
pub fn beginSync(s: *State) void {
    if (current != null) return;
    if (comptime builtin.is_test) {
        if (!force_thread) {
            app_files.sync(s);
            return;
        }
    }
    const task = spawnSync(s) catch {
        app_files.sync(s);
        return;
    };
    current = task;
}

// ------------------------------------------------------------------ spawning

fn newTask(s: *State, mode: Mode, project_id: i64) !*Task {
    const gpa = std.heap.page_allocator;
    const task = try gpa.create(Task);
    errdefer gpa.destroy(task);

    const cache_root = try gpa.dupe(u8, s.cache_root);
    errdefer gpa.free(cache_root);
    const db_path = try gpa.dupe(u8, s.db_path);
    errdefer gpa.free(db_path);
    const data_root = try gpa.dupe(u8, s.data_root);
    errdefer gpa.free(data_root);

    // A test's io is the testing one, built for a single thread; the worker
    // gets the process's own.
    const io: Io = if (comptime builtin.is_test) std.Io.Threaded.global_single_threaded.io() else s.io;
    task.* = .{
        .io = io,
        .mode = mode,
        .project_id = project_id,
        .cache_root = cache_root,
        .db_path = db_path,
        .data_root = data_root,
    };
    return task;
}

fn spawnAdd(s: *State, parent_id: i64, project_id: i64, paths: []const []const u8) !*Task {
    const gpa = std.heap.page_allocator;
    const task = try newTask(s, .add, project_id);
    errdefer freeTask(task);
    task.parent_id = parent_id;
    task.paths = try copyPaths(gpa, paths);
    task.existing = try copyStates(s, gpa);
    task.thread = try std.Thread.spawn(.{}, work, .{task});
    return task;
}

fn spawnRepack(s: *State, entries: []const []const u8) !*Task {
    const gpa = std.heap.page_allocator;
    const task = try newTask(s, .repack, s.project_id);
    errdefer freeTask(task);
    task.entries = try copyPaths(gpa, entries);
    task.thread = try std.Thread.spawn(.{}, work, .{task});
    return task;
}

fn spawnSync(s: *State) !*Task {
    const gpa = std.heap.page_allocator;
    const task = try newTask(s, .sync, s.project_id);
    errdefer freeTask(task);
    task.existing = try copyStates(s, gpa);
    task.thread = try std.Thread.spawn(.{}, work, .{task});
    return task;
}

fn copyPaths(gpa: Allocator, paths: []const []const u8) ![][]u8 {
    var copied: std.ArrayList([]u8) = .empty;
    errdefer {
        for (copied.items) |p| gpa.free(p);
        copied.deinit(gpa);
    }
    for (paths) |p| {
        const own = try gpa.dupe(u8, p);
        errdefer gpa.free(own);
        try copied.append(gpa, own);
    }
    return copied.toOwnedSlice(gpa);
}

fn copyStates(s: *State, gpa: Allocator) ![]archive.FileState {
    var states: std.ArrayList(archive.FileState) = .empty;
    errdefer {
        for (states.items) |st| gpa.free(st.entry);
        states.deinit(gpa);
    }
    for (s.doc.files.items) |f| {
        const entry = try gpa.dupe(u8, f.entry);
        errdefer gpa.free(entry);
        try states.append(gpa, .{
            .entry = entry,
            .size = f.size,
            .mtime = f.mtime,
            .digest = f.digest,
        });
    }
    return states.toOwnedSlice(gpa);
}

// -------------------------------------------------------------------- worker

fn work(task: *Task) void {
    defer task.done.store(true, .release);
    switch (task.mode) {
        .add => workAdd(task),
        .repack => workRepack(task),
        .sync => workSync(task),
    }
}

fn cacheFor(task: *Task) !archive.Cache {
    var c = try archive.Cache.init(task.gpa, task.io, task.cache_root, task.db_path, task.project_id);
    errdefer c.deinit();
    try c.ensureDir();
    return c;
}

/// File copies, compression and the package file only.
fn workAdd(task: *Task) void {
    const gpa = task.gpa;
    var cache = cacheFor(task) catch {
        task.failed = .save;
        return;
    };
    defer cache.deinit();

    var taken: std.ArrayList([]const u8) = .empty;
    defer taken.deinit(gpa);
    for (task.existing) |st| taken.append(gpa, st.entry) catch {};

    for (task.paths) |path| {
        const added = cache.addFile(path, taken.items) catch |e| {
            task.failed = switch (e) {
                error.PackageTooLarge => .too_large,
                error.CorruptPackage => .corrupt,
                else => .unreadable,
            };
            continue;
        };
        task.addeds.append(gpa, added) catch {
            gpa.free(added.name);
            gpa.free(added.entry);
            continue;
        };
        taken.append(gpa, added.entry) catch {};
    }
    if (task.addeds.items.len == 0) return;

    // One incremental pack for the whole batch: every unchanged entry keeps
    // its compressed stream, and only the new files are compressed.
    const blob = file_pack.pack(&cache, gpa, task.io, task.data_root, task.db_path, task.project_id, task.existing, task.addeds.items) catch |e| {
        task.failed = switch (e) {
            error.PackageTooLarge => .too_large,
            else => .corrupt,
        };
        return;
    };
    defer gpa.free(blob);

    package_store.save(gpa, task.io, task.data_root, task.db_path, task.project_id, blob) catch {
        task.failed = .save;
        return;
    };
    task.failed = .none;
}

/// Drops the entries from the working copy and the package. The surviving
/// entries are copied as compressed streams straight from the old ZIP.
fn workRepack(task: *Task) void {
    const gpa = task.gpa;
    var cache = cacheFor(task) catch {
        task.failed = .save;
        return;
    };
    defer cache.deinit();
    for (task.entries) |e| cache.remove(e) catch {};

    const old = package_store.load(gpa, task.io, task.data_root, task.db_path, task.project_id) catch null;
    defer if (old) |b| gpa.free(b);
    if (old) |bytes| {
        if (archive_zip.isZip(bytes)) {
            if (archive_sync.withoutEntries(gpa, bytes, task.entries, cache.limit)) |blob| {
                if (blob) |fresh| {
                    defer gpa.free(fresh);
                    package_store.save(gpa, task.io, task.data_root, task.db_path, task.project_id, fresh) catch {
                        task.failed = .save;
                        return;
                    };
                }
                task.failed = .none;
                return;
            } else |_| {
                // A damaged ZIP: rebuild it from the working copy below.
            }
        }
    }
    // No package, or one from before ZIP: rebuild it from what is left.
    const blob = cache.pack() catch |e| {
        task.failed = classify(e);
        return;
    };
    defer gpa.free(blob);
    package_store.save(gpa, task.io, task.data_root, task.db_path, task.project_id, blob) catch {
        task.failed = .save;
        return;
    };
    task.failed = .none;
}

fn workSync(task: *Task) void {
    var cache = cacheFor(task) catch {
        task.failed = .save;
        return;
    };
    defer cache.deinit();
    task.wrote = file_pack.sync(
        task.gpa,
        task.io,
        task.data_root,
        task.db_path,
        task.project_id,
        &cache,
        task.existing,
        &task.stamps,
    ) catch |e| {
        task.failed = classify(e);
        return;
    };
    task.failed = .none;
}

fn classify(e: anyerror) Failed {
    return switch (e) {
        error.PackageTooLarge => .too_large,
        error.CorruptPackage => .corrupt,
        else => .save,
    };
}

// --------------------------------------------------------------------- apply

/// Joins a finished worker and applies its result. Called once a frame while
/// `busy`. True while the worker owns the frame (running or just applied).
pub fn poll(s: *State) bool {
    const task = current orelse return false;
    if (!task.done.load(.acquire)) return true;
    if (task.thread) |t| t.join();
    current = null;
    apply(s, task);
    freeTask(task);
    return true;
}

fn apply(s: *State, task: *Task) void {
    switch (task.mode) {
        .add => applyAdd(s, task),
        .repack => {
            if (task.failed != .none) {
                s.status = .failed;
                s.setToast(failureMessage(task.failed));
                return;
            }
            s.setToast("已删除节点");
        },
        .sync => {
            if (task.failed != .none) {
                s.status = .failed;
                s.setToast(failureMessage(task.failed));
                return;
            }
            app_files.applySync(s, task.stamps.items, task.wrote);
        },
    }
}

fn applyAdd(s: *State, task: *Task) void {
    if (task.addeds.items.len == 0) {
        s.setToast(switch (task.failed) {
            .too_large => "文件包超过 256 MB，没有打包",
            .save => "打包失败，文件没有保存",
            else => "这个文件打不开",
        });
        return;
    }
    const st = s.db() orelse return;
    const parent = s.doc.findNode(task.parent_id) orelse return;
    var last: ?i64 = null;
    var inserted: usize = 0;
    for (task.addeds.items) |a| {
        const node_id = app_files.insertFileNode(s, st, parent, a) orelse break;
        last = node_id;
        inserted += 1;
    }
    if (inserted == 0) {
        s.setToast("文件没有保存");
        return;
    }
    s.refresh();
    if (last) |id| s.select(id);
    if (inserted > 1) {
        var buf: [48]u8 = undefined;
        s.setToast(std.fmt.bufPrint(&buf, "已添加 {d} 个文件节点", .{inserted}) catch "已添加文件");
    } else s.setToast("已添加文件");
}

fn failureMessage(failed: Failed) []const u8 {
    return switch (failed) {
        .too_large => "文件包超过 256 MB，没有更新",
        .corrupt => "文件包已损坏，没有更新",
        else => "文件包没有更新",
    };
}

fn freeTask(task: *Task) void {
    const gpa = std.heap.page_allocator;
    for (task.paths) |p| gpa.free(p);
    gpa.free(task.paths);
    for (task.existing) |st| gpa.free(st.entry);
    gpa.free(task.existing);
    for (task.entries) |e| gpa.free(e);
    gpa.free(task.entries);
    gpa.free(task.cache_root);
    gpa.free(task.db_path);
    gpa.free(task.data_root);
    for (task.addeds.items) |a| {
        gpa.free(a.name);
        gpa.free(a.entry);
    }
    task.addeds.deinit(gpa);
    task.stamps.deinit(gpa);
    gpa.destroy(task);
}

/// Joins the worker without applying (the window is closing).
pub fn cancel() void {
    const task = current orelse return;
    current = null;
    if (task.thread) |t| t.join();
    freeTask(task);
}
