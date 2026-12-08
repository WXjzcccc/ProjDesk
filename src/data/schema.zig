//! The database's shape and everything that reads or writes it: the
//! project/node/edge/file CRUD, loading a whole project into a
//! `model.ProjectDoc`, the attachment package's BLOB, and the demo project the
//! first run seeds. The tables and their version live in `src/data/migrate.zig`.
//!
//! Every value is bound; no user text is ever spliced into SQL.
const std = @import("std");
const model = @import("model.zig");
const store_mod = @import("store.zig");
const migrate_mod = @import("migrate.zig");
const store_read = @import("read.zig");
const kinds_mod = @import("kinds.zig");
const archive = @import("../files/archive.zig");
const Allocator = std.mem.Allocator;
const Store = store_mod.Store;

// The migration itself lives in `src/data/migrate.zig`: it has to read the
// version before any DDL runs, which is a different concern from the CRUD
// below. Re-exported so callers keep saying `schema.migrate`.
pub const current_version = migrate_mod.current_version;
pub const migrate = migrate_mod.migrate;
pub const versionOf = migrate_mod.versionOf;
pub const compact = migrate_mod.compact;

pub const ProjectSummary = struct {
    id: i64,
    name: []const u8,
    updated_at: []const u8,
    /// The group it sits in, if any.
    group_id: ?i64,
};

pub fn listProjects(s: *Store, gpa: Allocator) !std.ArrayList(ProjectSummary) {
    var out: std.ArrayList(ProjectSummary) = .empty;
    errdefer summaryDeinit(gpa, &out);
    const Row = struct { id: i64, name: []const u8, updated_at: []const u8, group_id: ?i64 };
    var rows = try s.rows(Row, gpa, "SELECT id, name, updated_at, group_id FROM projects ORDER BY updated_at DESC, id;", .{});
    defer rows.deinit();
    while (try rows.next()) |row| try out.append(gpa, .{
        .id = row.id,
        .name = row.name,
        .updated_at = row.updated_at,
        .group_id = row.group_id,
    });
    return out;
}

pub fn summaryDeinit(gpa: Allocator, list: *std.ArrayList(ProjectSummary)) void {
    for (list.items) |p| {
        gpa.free(p.name);
        gpa.free(p.updated_at);
    }
    list.deinit(gpa);
}

fn stamp(io: std.Io) [16]u8 {
    var buf: [16]u8 = undefined;
    _ = model.nowStamp(&buf, io);
    return buf;
}

/// A new project with `model.default_kinds`. The caller's `io` supplies the
/// timestamp. Stages are gone: the tree's own levels are the stages now.
pub fn createProject(s: *Store, io: std.Io, name: []const u8, goal: []const u8) !i64 {
    const now = stamp(io);
    try s.begin();
    errdefer s.rollback();
    try s.run("INSERT INTO projects(name, goal, created_at, updated_at) VALUES(?1,?2,?3,?3);", .{ name, goal, &now });
    const id = s.lastInsertId();
    for (model.default_kinds, 0..) |seed, i| {
        _ = try insertKind(s, .{
            .project_id = id,
            .name = seed.name,
            .color = seed.color,
            .ord = @intCast(i),
        });
    }
    try s.commit();
    return id;
}

pub fn renameProject(s: *Store, io: std.Io, id: i64, name: []const u8) !void {
    const now = stamp(io);
    try s.run("UPDATE projects SET name=?1, updated_at=?2 WHERE id=?3;", .{ name, &now, id });
    try requireRow(s);
}

pub fn setGoal(s: *Store, io: std.Io, id: i64, goal: []const u8) !void {
    const now = stamp(io);
    try s.run("UPDATE projects SET goal=?1, updated_at=?2 WHERE id=?3;", .{ goal, &now, id });
    try requireRow(s);
}

pub fn deleteProject(s: *Store, id: i64) !void {
    try s.run("DELETE FROM projects WHERE id=?1;", .{id});
}

/// Every write that only touches one project bumps its `updated_at`; the
/// top bar's 已保存 pill reads this.
pub fn touch(s: *Store, io: std.Io, project_id: i64) !void {
    const now = stamp(io);
    try s.run("UPDATE projects SET updated_at=?1 WHERE id=?2;", .{ &now, project_id });
}

fn requireRow(s: *Store) !void {
    if (s.changes() == 0) {
        s.setErrText("没有找到要改动的记录");
        return error.NotFound;
    }
}

/// A number from a file this app did not write: clamped into the range the
/// model allows rather than cast (an `@intCast` on `-1` panics in a safe
/// build, and `ord = 2^32` does not fit an `i32`).
fn clampU8(v: i64, lo: u8, hi: u8) u8 {
    return @intCast(std.math.clamp(v, @as(i64, lo), @as(i64, hi)));
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

// ----------------------------------------------------------------- nodes

/// The `kind_id` a write should store.
///
/// `kind_id` is the truth. The deprecated `kind` enum is only a fallback for
/// a row written before type ids existed: a user picking a different default
/// type sets `kind_id` alone, and the enum must not drag it back.
fn resolveKindId(s: *Store, n: model.Node) !i64 {
    if (n.kind_id != 0) return n.kind_id;
    const wanted = n.kind.label();
    return (try s.one(i64, s.gpa, "SELECT id FROM kinds WHERE project_id=?1 AND name=?2 ORDER BY ord, id LIMIT 1;", .{ n.project_id, wanted })) orelse 0;
}

/// A node's parent is the one row the views take from elsewhere, and
/// SQLite's foreign keys only say "that row exists", not "it is this
/// project's". A group's document holds several projects at once, so a write
/// could pick the parent from another tree; that is refused here rather than
/// stored as a row no view can draw.
pub const CrossProject = error{CrossProject};

fn checkSameProject(s: *Store, n: model.Node) !void {
    if (n.parent_id) |p| {
        const owner = (try s.one(i64, s.gpa, "SELECT project_id FROM nodes WHERE id=?1;", .{p})) orelse return;
        if (owner != n.project_id) return error.CrossProject;
    }
}

pub fn insertNode(s: *Store, io: std.Io, n: model.Node) !i64 {
    try checkSameProject(s, n);
    const now = stamp(io);
    try s.run(
        \\INSERT INTO nodes(project_id, parent_id, title, kind_id, prio,
        \\  start_at, due_at, notes, x, y, collapsed, ord, updated_at)
        \\VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13);
    , .{
        n.project_id,
        n.parent_id,
        n.title,
        try resolveKindId(s, n),
        @backingInt(n.prio),
        n.start_at,
        n.due_at,
        n.notes,
        n.x,
        n.y,
        n.collapsed,
        n.ord,
        &now,
    });
    return s.lastInsertId();
}

/// Everything the inspector edits. `parent_id` moves through `moveNode`,
/// which is where the cycle check lives.
pub fn updateNode(s: *Store, io: std.Io, n: model.Node) !void {
    try checkSameProject(s, n);
    const now = stamp(io);
    try s.run(
        \\UPDATE nodes SET title=?1, kind_id=?2, prio=?3, start_at=?4,
        \\  due_at=?5, notes=?6, x=?7, y=?8, collapsed=?9, ord=?10, updated_at=?11
        \\WHERE id=?12;
    , .{
        n.title,
        try resolveKindId(s, n),
        @backingInt(n.prio),
        n.start_at,
        n.due_at,
        n.notes,
        n.x,
        n.y,
        n.collapsed,
        n.ord,
        &now,
        n.id,
    });
    try requireRow(s);
}

/// Re-parents a node. The caller has already checked `ProjectDoc.canReparent`
/// in memory; the database refuses a cycle too (`id` inside its own subtree).
pub fn moveNode(s: *Store, io: std.Io, project_id: i64, id: i64, new_parent: ?i64, ord: i32) !void {
    if (new_parent) |p| {
        if (p == id) return error.Cycle;
        // Walk up from the new parent: reaching `id` would close a loop.
        var cur: ?i64 = p;
        var guard: u8 = 0;
        const Parent = struct { parent_id: ?i64 };
        while (cur) |node_id| {
            const found = (try s.one(Parent, s.gpa, "SELECT parent_id FROM nodes WHERE id=?1 AND project_id=?2;", .{ node_id, project_id })) orelse break;
            cur = found.parent_id;
            if (cur != null and cur.? == id) return error.Cycle;
            guard += 1;
            if (guard > 64) return error.Cycle;
        }
    }
    const now = stamp(io);
    try s.run("UPDATE nodes SET parent_id=?1, ord=?2, updated_at=?3 WHERE id=?4;", .{ new_parent, ord, &now, id });
    try requireRow(s);
}

/// Deletes a node and, through the foreign keys, its subtree, edges and
/// file rows.
pub fn deleteNode(s: *Store, id: i64) !void {
    try s.run("DELETE FROM nodes WHERE id=?1;", .{id});
}

// ---------------------------------------------------------------- edges

pub fn insertEdge(s: *Store, project_id: i64, from_node: i64, to_node: i64, label: []const u8) !i64 {
    try s.run("INSERT INTO edges(project_id, from_node, to_node, label) VALUES(?1,?2,?3,?4);", .{ project_id, from_node, to_node, label });
    return s.lastInsertId();
}

pub fn deleteEdge(s: *Store, id: i64) !void {
    try s.run("DELETE FROM edges WHERE id=?1;", .{id});
}

// ----------------------------------------------------------------- files

pub fn insertFile(s: *Store, io: std.Io, project_id: i64, node_id: i64, added: archive.Added) !i64 {
    const now = stamp(io);
    try s.run(
        "INSERT INTO files(project_id, node_id, name, entry, size, mtime, added_at, digest, sha256) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9);",
        .{ project_id, node_id, added.name, added.entry, added.size, added.mtime, &now, added.digest, added.sha256 },
    );
    return s.lastInsertId();
}

/// A file that was renamed: its display name and the entry the package and
/// the working copy now use.
pub fn updateFileEntry(s: *Store, id: i64, name: []const u8, entry: []const u8) !void {
    try s.run("UPDATE files SET name=?1, entry=?2 WHERE id=?3;", .{ name, entry, id });
}

/// Records what was just packed: a file that stayed where it is but whose
/// bytes (or size, or stamp) moved.
pub fn updateFileStamp(s: *Store, id: i64, now: archive.Stamp) !void {
    try s.run("UPDATE files SET size=?1, mtime=?2, digest=?3, sha256=?4 WHERE id=?5;", .{ now.size, now.mtime, now.digest, now.sha256, id });
}

// --------------------------------------------------------------- packages

/// The rows a package used to leave behind (schema 7 moved the bytes to
/// files). Read one at a time: a library with many packages would otherwise
/// hold every ZIP in memory at once, just to write them to disk.
pub const LegacyPackageRow = struct { project_id: i64, blob: []const u8 };

pub const LegacyPackageIter = struct {
    rows: store_mod.Rows(LegacyPackageRow),
    project_id: i64 = 0,

    /// The next row, its bytes allocated from the store's allocator (the
    /// caller frees them). Null at the end.
    pub fn next(self: *LegacyPackageIter) !?LegacyPackageRow {
        const row = (try self.rows.next()) orelse return null;
        self.project_id = row.project_id;
        return row;
    }

    pub fn deinit(self: *LegacyPackageIter) void {
        self.rows.deinit();
    }
};

/// The iterator, or null when the table is already gone (a library from
/// schema 7 on).
pub fn legacyPackages(s: *Store) ?LegacyPackageIter {
    const rows = s.rows(LegacyPackageRow, s.gpa, "SELECT project_id, blob FROM packages;", .{}) catch return null;
    return .{ .rows = rows };
}

/// One value from the library's `meta` table, copied for the caller.
pub fn readMeta(s: *Store, gpa: Allocator, key: []const u8) !?[]u8 {
    return s.one([]u8, gpa, "SELECT value FROM meta WHERE key=?1;", .{key});
}

/// Writes one `meta` value, leaving every other key alone.
pub fn writeMeta(s: *Store, key: []const u8, value: []const u8) !void {
    try s.run("INSERT INTO meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value;", .{ key, value });
}

// The read side (a project, a whole group) lives in `src/data/read.zig`.
pub const loadProject = store_read.loadProject;
pub const loadGroup = store_read.loadGroup;

// Node types and groups live in `src/data/kinds.zig`.
pub const insertKind = kinds_mod.insertKind;
pub const updateKind = kinds_mod.updateKind;
pub const deleteKind = kinds_mod.deleteKind;
pub const listKinds = kinds_mod.listKinds;
pub const kindsDeinit = kinds_mod.kindsDeinit;
pub const listGroups = kinds_mod.listGroups;
pub const groupsDeinit = kinds_mod.groupsDeinit;
pub const createGroup = kinds_mod.createGroup;
pub const renameGroup = kinds_mod.renameGroup;
pub const deleteGroup = kinds_mod.deleteGroup;
pub const setProjectGroup = kinds_mod.setProjectGroup;
