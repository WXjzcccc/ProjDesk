//! Opening a library: the root it lives in, the legacy package export, and
//! the demo the test fixtures start from. A fresh install opens empty — the
//! app ships no data of its own.
const std = @import("std");
const builtin = @import("builtin");
const app = @import("state.zig");
const model = @import("../data/model.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const seed = @import("seed.zig");
const data_paths = @import("paths.zig");
const package_store = @import("../files/package_store.zig");
const palette = @import("../ui/palette.zig");
const State = app.State;

/// Swaps in a document just read, retiring the one it replaces: views built
/// earlier in this frame may still be reading the old one. The retired copy
/// is freed by the next swap, so a node taken from it stays readable.
pub fn adoptDoc(s: *State, doc: model.ProjectDoc) void {
    if (s.retired) |*old| old.deinit();
    s.retired = s.doc;
    s.doc = doc;
}

/// Opens the default library, seeding it on the first run. The root is
/// `%LOCALAPPDATA%\ProjDesk` or, when the user moved it, the folder beside
/// the executable.
pub fn open(gpa: std.mem.Allocator) State {
    const io = State.defaultIo();
    const chosen = data_paths.loadLocation(gpa, io);
    // Beside the executable is only offered if it can be written: a copy of
    // the app in Program Files has to fall back rather than refuse to start.
    const loc: data_paths.Location = if (chosen == .appdir and !writableRoot(gpa, io, .appdir)) .appdata else chosen;
    const root = data_paths.rootFor(gpa, io, loc) catch return broken(gpa);
    defer gpa.free(root);
    const path = data_paths.dbPathIn(root, gpa) catch return broken(gpa);
    defer gpa.free(path);
    var s = initAtRoot(gpa, path, root, null) catch return broken(gpa);
    s.data_location = loc;
    if (loc != chosen) s.setToast("程序目录不可写，数据放回用户数据目录");
    return s;
}

/// Whether the root for `loc` can be created (and so written to).
fn writableRoot(gpa: std.mem.Allocator, io: std.Io, loc: data_paths.Location) bool {
    const root = data_paths.rootFor(gpa, io, loc) catch return false;
    defer gpa.free(root);
    std.Io.Dir.cwd().createDirPath(io, root) catch return false;
    return true;
}

fn broken(gpa: std.mem.Allocator) State {
    var s = State{
        .gpa = gpa,
        .io = State.defaultIo(),
        .db_path = &.{},
        .data_root = &.{},
        .cache_root = &.{},
        .doc = model.ProjectDoc.init(gpa),
        .today = model.today(State.defaultIo()),
    };
    s.setToast("打不开项目库，改动不会保存");
    s.status = .failed;
    palette.applyTheme(.midnight);
    return s;
}

/// Opens `path` in its own folder, creating and seeding it when new.
/// `data_root` is where packages and working copies go; a test passes its
/// temp folder as both, so nothing lands in the real appdata.
pub fn initAt(gpa: std.mem.Allocator, path: []const u8, cache_root_override: ?[]const u8) !State {
    const dir = std.fs.path.dirname(path) orelse ".";
    return initAtRoot(gpa, path, dir, cache_root_override);
}

pub fn initAtRoot(gpa: std.mem.Allocator, path: []const u8, root: []const u8, cache_root_override: ?[]const u8) !State {
    var s = State{
        .gpa = gpa,
        .io = State.defaultIo(),
        .db_path = try gpa.dupe(u8, path),
        .data_root = try gpa.dupe(u8, root),
        .cache_root = try gpa.dupe(u8, ""),
        .doc = model.ProjectDoc.init(gpa),
        .today = model.today(State.defaultIo()),
    };
    errdefer s.deinit();
    s.store = try store_mod.Store.open(gpa, path);
    // A version 6 library still holds its packages as BLOBs: export them
    // to files before the migration drops the table.
    try exportLegacyPackages(&s);
    try schema.migrate(&s.store.?);
    schema.compact(&s.store.?);
    s.applyStoredTheme();
    gpa.free(s.cache_root);
    s.cache_root = if (cache_root_override) |cache|
        try gpa.dupe(u8, cache)
    else
        data_paths.filesRootIn(root, gpa) catch try gpa.dupe(u8, ".");
    try s.reloadProjects();
    if (s.projects.items.len == 0 and builtin.is_test) {
        // Only the test fixtures get a demo library. The app itself opens
        // empty on a fresh install: no sample project, no sample files.
        s.project_id = try seed.seedDemo(&s.store.?, gpa, s.io, s.cache_root, s.db_path, root);
        try s.reloadProjects();
        // The seed's coordinates are the pre-layout initials; the demo
        // opens as the tree layout draws it.
        try s.loadCurrent();
        s.autoLayout();
    } else if (s.projects.items.len > 0) s.project_id = s.projects.items[0].id;
    try s.loadCurrent();
    s.selectFirst();
    s.fitted = false;
    return s;
}

/// Writes every `packages` BLOB of an old library to its ZIP file. Runs
/// before `migrate`; a library that already has no such table is fine.
/// One blob at a time: the bytes go straight to disk instead of a list in
/// memory that a big library would make tens of megabytes long.
fn exportLegacyPackages(s: *State) !void {
    const st = s.db() orelse return;
    var rows = schema.legacyPackages(st) orelse return;
    defer rows.deinit();
    while (try rows.next()) |row| {
        defer s.gpa.free(row.blob);
        package_store.save(s.gpa, s.io, s.data_root, s.db_path, row.project_id, row.blob) catch {};
    }
}
