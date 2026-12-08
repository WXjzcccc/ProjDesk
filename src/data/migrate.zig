//! The schema and its version: what tables a library has, which version the
//! file is, and the one place that brings an older file up to date.
//!
//! Kept apart from `src/data/schema.zig` (the CRUD) because the order here is
//! load-bearing: the version is read **before** any DDL runs, and a file
//! written by a newer app is left untouched rather than half-migrated.
//!
//! Version history:
//! - 1: the first shape (nodes carry `kind` as text).
//! - 2: `files.digest` (the content hash that decides a stale package).
//! - 3: node types became a table per project (`kinds`, `nodes.kind_id`), and
//!   projects gained a group (`groups`, `projects.group_id`).
//! - 4: stages are gone. A tree's own levels are the stages; `stages` and
//!   `nodes.stage_id` are dropped.
//! - 5: attachments became nodes: each `files` row gets a file node under
//!   the node it used to belong to, and points at that node instead.
//! - 6: artifacts are gone. The table and the rows in it are dropped; a
//!   node is only its own fields and its subtree.
//! - 7: file packages are ZIP files beside the library, not BLOBs inside it.
//!   The app exports every `packages` row to disk before this runs; the
//!   table is then dropped.
//! - 8: `files.sha256` (the content hash the file panel shows). Rows written
//!   before it hold "", and the next `重新同步` fills them in.
const std = @import("std");
const Store = @import("store.zig").Store;

/// Bump when a statement in `src/data/schema.zig` changes shape, and add its step
/// to `migrate`.
pub const current_version: i64 = 8;

pub const Error = error{
    /// The file says it is a newer version than this build understands.
    VersionTooNew,
    /// `meta.schema_version` holds something that is not a number.
    BadSchemaVersion,
};

/// Every table the current version has. `IF NOT EXISTS`, so a same-version
/// file that lost a table is repaired rather than rejected.
///
/// `nodes` has `kind_id` (not the old `kind` text) and `projects` has
/// `group_id`: this is the shape version 3 introduced, carried forward.
const ddl =
    \\CREATE TABLE IF NOT EXISTS meta(
    \\  key TEXT PRIMARY KEY, value TEXT
    \\);
    \\CREATE TABLE IF NOT EXISTS groups(
    \\  id INTEGER PRIMARY KEY, name TEXT NOT NULL, ord INTEGER NOT NULL DEFAULT 0
    \\);
    \\CREATE TABLE IF NOT EXISTS projects(
    \\  id INTEGER PRIMARY KEY, name TEXT NOT NULL, goal TEXT NOT NULL DEFAULT '',
    \\  created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
    \\  group_id INTEGER REFERENCES groups(id) ON DELETE SET NULL
    \\);
    \\CREATE TABLE IF NOT EXISTS kinds(
    \\  id INTEGER PRIMARY KEY,
    \\  project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    \\  name TEXT NOT NULL, color TEXT NOT NULL,
    \\  ord INTEGER NOT NULL DEFAULT 0
    \\);
    \\CREATE TABLE IF NOT EXISTS nodes(
    \\  id INTEGER PRIMARY KEY,
    \\  project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    \\  parent_id INTEGER REFERENCES nodes(id) ON DELETE CASCADE,
    \\  title TEXT NOT NULL, kind_id INTEGER NOT NULL DEFAULT 0,
    \\  prio INTEGER NOT NULL DEFAULT 1,
    \\  start_at TEXT NOT NULL DEFAULT '', due_at TEXT NOT NULL DEFAULT '',
    \\  notes TEXT NOT NULL DEFAULT '',
    \\  x REAL NOT NULL DEFAULT 0, y REAL NOT NULL DEFAULT 0,
    \\  collapsed INTEGER NOT NULL DEFAULT 0, ord INTEGER NOT NULL DEFAULT 0,
    \\  updated_at TEXT NOT NULL DEFAULT ''
    \\);
    \\CREATE INDEX IF NOT EXISTS nodes_by_parent ON nodes(parent_id);
    \\CREATE TABLE IF NOT EXISTS edges(
    \\  id INTEGER PRIMARY KEY,
    \\  project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    \\  from_node INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    \\  to_node INTEGER NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    \\  label TEXT NOT NULL DEFAULT ''
    \\);
    \\CREATE TABLE IF NOT EXISTS files(
    \\  id INTEGER PRIMARY KEY,
    \\  project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    \\  node_id INTEGER REFERENCES nodes(id) ON DELETE CASCADE,
    \\  name TEXT NOT NULL, entry TEXT NOT NULL, size INTEGER NOT NULL DEFAULT 0,
    \\  mtime INTEGER NOT NULL DEFAULT 0, added_at TEXT NOT NULL DEFAULT '',
    \\  digest INTEGER NOT NULL DEFAULT 0,
    \\  sha256 TEXT NOT NULL DEFAULT ''
    \\);
;

/// Creates what is missing and brings an older file up to date. Running it on
/// a database that is already current changes nothing.
pub fn migrate(s: *Store) !void {
    const have = try versionOf(s);
    const version = have orelse 0;
    if (version > current_version) {
        // A newer app wrote this file; running this version's DDL in it would
        // leave traces of an old schema behind, so nothing is written at all.
        s.setErrText("这个库是新版本写的，当前程序打不开");
        return error.VersionTooNew;
    }
    // One transaction: a disk-full halfway through leaves the file at its old
    // version rather than with half a schema and a version number that says
    // the upgrade finished.
    try s.begin();
    errdefer s.rollback();
    try s.exec(ddl);
    if (version == 1) try s.exec("ALTER TABLE files ADD COLUMN digest INTEGER NOT NULL DEFAULT 0;");
    if (version >= 1 and version < 3) try upgradeTo3(s);
    if (version >= 1 and version < 4) try upgradeTo4(s);
    if (version >= 1 and version < 5) try upgradeTo5(s);
    if (version >= 1 and version < 6) try upgradeTo6(s);
    if (version >= 1 and version < 7) try upgradeTo7(s);
    if (version >= 1 and version < 8) try upgradeTo8(s);
    if (version < current_version) try writeVersion(s, current_version);
    try s.commit();
    // An upgrade that dropped a table (the packages were BLOBs) leaves the
    // pages behind: the file keeps its old size until it is rebuilt. Done
    // outside the transaction, because SQLite refuses to VACUUM inside one.
    if (version != 0 and version < current_version) s.exec("VACUUM;") catch {};
}

/// Version 2 → 3, inside the caller's transaction.
///
/// Node types become rows: every project gets the three defaults, each node's
/// old `kind` text becomes the id of that project's row, and the text column
/// goes away. Groups arrive with the `projects.group_id` column the DDL could
/// not add to an existing table.
fn upgradeTo3(s: *Store) !void {
    try s.exec("ALTER TABLE projects ADD COLUMN group_id INTEGER REFERENCES groups(id) ON DELETE SET NULL;");
    try s.exec("ALTER TABLE nodes ADD COLUMN kind_id INTEGER NOT NULL DEFAULT 0;");

    // The three defaults for every project that has no types yet.
    {
        var ids: std.ArrayList(i64) = .empty;
        defer ids.deinit(s.gpa);
        {
            const Row = struct { id: i64 };
            var rows = try s.rows(Row, s.gpa, "SELECT id FROM projects;", .{});
            defer rows.deinit();
            while (try rows.next()) |row| try ids.append(s.gpa, row.id);
        }
        for (ids.items) |pid| {
            const have = (try s.one(i64, s.gpa, "SELECT count(*) FROM kinds WHERE project_id=?1;", .{pid})) orelse continue;
            if (have > 0) continue;
            const defaults = [_]struct { name: []const u8, color: []const u8 }{
                .{ .name = "里程碑", .color = "#F0A93E" },
                .{ .name = "分组", .color = "#7C6CF0" },
                .{ .name = "任务", .color = "#3E9BF0" },
            };
            for (defaults, 0..) |d, i| {
                try s.run("INSERT INTO kinds(project_id, name, color, ord) VALUES(?1,?2,?3,?4);", .{ pid, d.name, d.color, @as(i64, @intCast(i)) });
            }
        }
    }

    // Each node's text to its own project's row of that name. A node whose
    // text matches nothing keeps 0 and shows as the neutral colour.
    try s.exec(
        \\UPDATE nodes SET kind_id = (
        \\  SELECT k.id FROM kinds k
        \\  WHERE k.project_id = nodes.project_id AND k.name = nodes.kind
        \\  LIMIT 1
        \\)
        \\WHERE kind_id = 0;
    );
    try s.exec("ALTER TABLE nodes DROP COLUMN kind;");
}

/// Version 3 → 4: the stage table and the column that pointed into it go
/// away. A node's place in the tree is its stage now, so the rows carried no
/// information the tree did not already have.
fn upgradeTo4(s: *Store) !void {
    try s.exec("DROP TABLE IF EXISTS stages;");
    try s.exec("ALTER TABLE nodes DROP COLUMN stage_id;");
}

/// Version 4 → 5: a file becomes a node of its own.
///
/// For every `files` row, insert a child node under the row's old owner and
/// point the row at that node. The package entries do not move; what changes
/// is who the row names: the node that *is* the file, not the node it was
/// attached to.
fn upgradeTo5(s: *Store) !void {
    const Old = struct { id: i64, owner: i64, name: []const u8 };
    var files: std.ArrayList(Old) = .empty;
    defer {
        for (files.items) |r| s.gpa.free(r.name);
        files.deinit(s.gpa);
    }
    {
        var rows = try s.rows(Old, s.gpa, "SELECT id, node_id, name FROM files WHERE node_id IS NOT NULL ORDER BY id;", .{});
        defer rows.deinit();
        while (try rows.next()) |row| try files.append(s.gpa, row);
    }
    for (files.items) |row| {
        const Owner = struct { project_id: i64, x: f64, y: f64 };
        const owner = (try s.one(Owner, s.gpa, "SELECT project_id, x, y FROM nodes WHERE id=?1;", .{row.owner})) orelse continue;
        const ord = (try s.one(i64, s.gpa, "SELECT COALESCE(MAX(ord),-1)+1 FROM nodes WHERE parent_id=?1;", .{row.owner})) orelse 0;
        const kind_id = (try s.one(i64, s.gpa, "SELECT id FROM kinds WHERE project_id=?1 ORDER BY ord, id LIMIT 1;", .{owner.project_id})) orelse 0;
        const x: f32 = @floatCast(owner.x + 288);
        const y: f32 = @floatCast(owner.y + @as(f64, @floatFromInt(ord)) * 76);
        try s.run(
            \\INSERT INTO nodes(project_id, parent_id, title, kind_id, prio,
            \\  start_at, due_at, notes, x, y, collapsed, ord, updated_at)
            \\VALUES(?1,?2,?3,?4,1,'','','',?5,?6,0,?7,'');
        , .{ owner.project_id, row.owner, row.name, kind_id, x, y, ord });
        const file_node = s.lastInsertId();
        try s.run("UPDATE files SET node_id=?1 WHERE id=?2;", .{ file_node, row.id });
    }
}

/// Version 5 → 6: the artifact table and its rows go away. Nothing else
/// referred to them, so the rest of the library is untouched.
fn upgradeTo6(s: *Store) !void {
    try s.exec("DROP TABLE IF EXISTS artifacts;");
}

/// Version 6 → 7: packages moved to files beside the library. The app has
/// already written them out (it knows the root, the migration does not), so
/// only the table goes.
fn upgradeTo7(s: *Store) !void {
    try s.exec("DROP TABLE IF EXISTS packages;");
}

/// Version 7 → 8: a file's SHA-256, shown in its panel. Existing rows keep
/// the empty default: hashing every package at startup would make opening a
/// library wait on files nobody asked about, and `重新同步` fills them in.
fn upgradeTo8(s: *Store) !void {
    s.exec("ALTER TABLE files ADD COLUMN sha256 TEXT NOT NULL DEFAULT '';") catch |e| switch (e) {
        // The column is already there (a file that ran this step and then
        // had its version row rewritten): nothing to do.
        error.Sqlite => if (!try hasColumn(s, "files", "sha256")) return e,
        else => return e,
    };
}

fn hasColumn(s: *Store, table: []const u8, column: []const u8) !bool {
    // The table-valued pragma takes both names as bound parameters, so a
    // table or column never has to be quoted into the SQL text.
    const n = (try s.one(i64, s.gpa, "SELECT count(*) FROM pragma_table_info(?1) WHERE name=?2;", .{ table, column })) orelse 0;
    return n > 0;
}

/// Rebuilds the file when most of it is free pages. A library that held its
/// packages as BLOBs keeps their pages after the table is dropped: a 50 MB
/// file for a 200 KB project. Called once at startup; a compact file is left
/// alone, so this is one cheap query on every run after the first.
pub fn compact(s: *Store) void {
    const pages = (s.one(i64, s.gpa, "PRAGMA page_count;", .{}) catch return) orelse return;
    const free = (s.one(i64, s.gpa, "PRAGMA freelist_count;", .{}) catch return) orelse return;
    // A quarter of the file, and more than a few pages: below that the copy
    // costs more than the space it gives back.
    if (free < 256 or free * 4 < pages) return;
    s.exec("VACUUM;") catch {};
}

/// The version the file declares: `null` when it has no `meta` table at all
/// (a new file, or another program's database), 0 when the table is there but
/// the row is not. A value that is not a number is an error, not a fresh
/// library: silently migrating over it would hide a damaged file.
pub fn versionOf(s: *Store) !?i64 {
    {
        const n = (try s.one(i64, s.gpa, "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='meta';", .{})) orelse return null;
        if (n == 0) return null;
    }
    const value = (try s.one([]u8, s.gpa, "SELECT value FROM meta WHERE key='schema_version';", .{})) orelse return 0;
    defer s.gpa.free(value);
    return std.fmt.parseInt(i64, value, 10) catch {
        s.setErrText("库文件的版本号无法识别，文件可能已损坏");
        return error.BadSchemaVersion;
    };
}

fn writeVersion(s: *Store, v: i64) !void {
    try s.run("INSERT INTO meta(key,value) VALUES('schema_version',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value;", .{v});
}

test "version: a file without a meta table has no version" {
    const store_mod = @import("store.zig");
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &buf);
    const path = try std.fmt.allocPrint(gpa, "{s}/v.db", .{buf[0..n]});
    defer gpa.free(path);
    var s = try store_mod.Store.open(gpa, path);
    defer s.close();
    try std.testing.expect((try versionOf(&s)) == null);
    try migrate(&s);
    try std.testing.expectEqual(@as(?i64, current_version), try versionOf(&s));
    // Twice: the second pass writes nothing and reports nothing.
    try migrate(&s);
    try std.testing.expectEqual(@as(?i64, current_version), try versionOf(&s));
}
