//! Schema 3: node types as rows, project groups, and the migration from 2.
//! Split from `src/tests/src/data/store.zig` so both stay under the 600-line ceiling.
const std = @import("std");
const model = @import("../data/model.zig");
const schema = @import("../data/schema.zig");
const store_mod = @import("../data/store.zig");
const Store = store_mod.Store;

/// A temp folder with a database path and a cache root inside it.
const Tmp = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn init(gpa: std.mem.Allocator) !Tmp {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(std.testing.io, &buf);
        return .{ .tmp = tmp, .path = try std.fmt.allocPrint(gpa, "{s}/v3.db", .{buf[0..n]}) };
    }

    fn deinit(self: *Tmp, gpa: std.mem.Allocator) void {
        gpa.free(self.path);
        self.tmp.cleanup();
    }
};

test "loadProject: out-of-range prio and ord from another tool are clamped" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "坏行", "");
    var seed_doc = try schema.loadProject(&s, gpa, pid);
    const nid = try schema.insertNode(&s, io, .{
        .project_id = pid,
        .title = "x",
    });
    seed_doc.deinit();
    try s.run("UPDATE nodes SET prio=-1, ord=4294967296 WHERE id=?1;", .{nid});
    // No panic: the row is read back as the nearest legal value.
    var doc = try schema.loadProject(&s, gpa, pid);
    defer doc.deinit();
    const n = doc.findNode(nid).?;
    try std.testing.expectEqual(model.Priority.low, n.prio);
    try std.testing.expectEqual(std.math.maxInt(i32), n.ord);
}

test "migrate: a version 1 library gains the digest column" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();

    // A file exactly as version 1 wrote it: no `kinds`, no `group_id`, no
    // `kind_id`, `nodes.kind` still text, version 1.
    try s.exec(
        \\CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        \\CREATE TABLE projects(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
        \\  goal TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        \\CREATE TABLE stages(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  name TEXT NOT NULL, ord INTEGER NOT NULL, color TEXT NOT NULL,
        \\  is_done INTEGER NOT NULL DEFAULT 0);
        \\CREATE TABLE nodes(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  parent_id INTEGER, title TEXT NOT NULL, kind TEXT NOT NULL,
        \\  stage_id INTEGER NOT NULL, prio INTEGER NOT NULL DEFAULT 1,
        \\  start_at TEXT NOT NULL DEFAULT '', due_at TEXT NOT NULL DEFAULT '',
        \\  notes TEXT NOT NULL DEFAULT '', x REAL NOT NULL DEFAULT 0,
        \\  y REAL NOT NULL DEFAULT 0, collapsed INTEGER NOT NULL DEFAULT 0,
        \\  ord INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '');
        \\CREATE TABLE artifacts(id INTEGER PRIMARY KEY, node_id INTEGER NOT NULL,
        \\  title TEXT NOT NULL, kind TEXT NOT NULL, uri TEXT NOT NULL DEFAULT '',
        \\  state TEXT NOT NULL DEFAULT 'draft', updated_at TEXT NOT NULL DEFAULT '');
        \\CREATE TABLE files(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  node_id INTEGER, name TEXT NOT NULL, entry TEXT NOT NULL,
        \\  size INTEGER NOT NULL DEFAULT 0, mtime INTEGER NOT NULL DEFAULT 0,
        \\  added_at TEXT NOT NULL DEFAULT '');
        \\CREATE TABLE packages(project_id INTEGER PRIMARY KEY, blob BLOB NOT NULL,
        \\  built_at TEXT NOT NULL DEFAULT '');
        \\INSERT INTO meta(key,value) VALUES('schema_version','1');
    );
    try schema.migrate(&s);

    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM pragma_table_info('files') WHERE name='digest';", .{}));
    {
        const v = (try s.value([]u8, "SELECT value FROM meta WHERE key='schema_version';", .{})).?;
        defer gpa.free(v);
        try std.testing.expectEqualStrings("8", v);
    }
    // Stages are gone: neither the table nor the column survives the upgrade.
    try std.testing.expectEqual(@as(i64, 0), try s.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='stages';", .{}));
    try std.testing.expectEqual(@as(i64, 0), try s.count("SELECT count(*) FROM pragma_table_info('nodes') WHERE name='stage_id';", .{}));
    // Version 6 removed the artifact concept; an old table is dropped.
    try std.testing.expectEqual(@as(i64, 0), try s.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='artifacts';", .{}));
}

// ------------------------------------------------------ v2 → v3 migration

/// A file as version 2 wrote it: `nodes.kind` is text, no `kinds`, no
/// `projects.group_id`, no `nodes.kind_id`, version 2.
fn makeV2(s: *Store) !void {
    try s.exec(
        \\CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        \\CREATE TABLE projects(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
        \\  goal TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
        \\CREATE TABLE stages(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  name TEXT NOT NULL, ord INTEGER NOT NULL, color TEXT NOT NULL,
        \\  is_done INTEGER NOT NULL DEFAULT 0);
        \\CREATE TABLE nodes(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  parent_id INTEGER, title TEXT NOT NULL, kind TEXT NOT NULL,
        \\  stage_id INTEGER NOT NULL, prio INTEGER NOT NULL DEFAULT 1,
        \\  start_at TEXT NOT NULL DEFAULT '', due_at TEXT NOT NULL DEFAULT '',
        \\  notes TEXT NOT NULL DEFAULT '', x REAL NOT NULL DEFAULT 0,
        \\  y REAL NOT NULL DEFAULT 0, collapsed INTEGER NOT NULL DEFAULT 0,
        \\  ord INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '');
        \\CREATE TABLE artifacts(id INTEGER PRIMARY KEY, node_id INTEGER NOT NULL,
        \\  title TEXT NOT NULL, kind TEXT NOT NULL, uri TEXT NOT NULL DEFAULT '',
        \\  state TEXT NOT NULL DEFAULT 'draft', updated_at TEXT NOT NULL DEFAULT '');
        \\CREATE TABLE files(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
        \\  node_id INTEGER, name TEXT NOT NULL, entry TEXT NOT NULL,
        \\  size INTEGER NOT NULL DEFAULT 0, mtime INTEGER NOT NULL DEFAULT 0,
        \\  added_at TEXT NOT NULL DEFAULT '', digest INTEGER NOT NULL DEFAULT 0);
        \\CREATE TABLE packages(project_id INTEGER PRIMARY KEY, blob BLOB NOT NULL,
        \\  built_at TEXT NOT NULL DEFAULT '');
        \\INSERT INTO meta(key,value) VALUES('schema_version','2');
        \\INSERT INTO projects(id,name,goal,created_at,updated_at)
        \\  VALUES(1,'旧项目','目标','2026-01-01 00:00','2026-01-01 00:00');
        \\INSERT INTO stages(id,project_id,name,ord,color,is_done)
        \\  VALUES(1,1,'开发',0,'#3E9BF0',0);
        \\INSERT INTO nodes(id,project_id,parent_id,title,kind,stage_id)
        \\  VALUES(1,1,NULL,'里程碑节点','里程碑',1);
        \\INSERT INTO nodes(id,project_id,parent_id,title,kind,stage_id)
        \\  VALUES(2,1,NULL,'分组节点','分组',1);
        \\INSERT INTO nodes(id,project_id,parent_id,title,kind,stage_id)
        \\  VALUES(3,1,2,'任务节点','任务',1);
    );
}

test "migrate: a version 2 library gains kinds, groups and kind_id" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try makeV2(&s);
    try schema.migrate(&s);

    // Three default types for the one project.
    try std.testing.expectEqual(@as(i64, 3), try s.count("SELECT count(*) FROM kinds WHERE project_id=1;", .{}));

    // The text column is gone and the id column is there.
    try std.testing.expectEqual(@as(i64, 0), try s.count("SELECT count(*) FROM pragma_table_info('nodes') WHERE name='kind';", .{}));
    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM pragma_table_info('nodes') WHERE name='kind_id';", .{}));

    // The groups table and the column exist.
    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='groups';", .{}));
    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM pragma_table_info('projects') WHERE name='group_id';", .{}));

    // Every node points at the row of its own old text.
    var doc = try schema.loadProject(&s, gpa, 1);
    defer doc.deinit();
    const by_id = [_]struct { id: i64, name: []const u8 }{
        .{ .id = 1, .name = "里程碑" },
        .{ .id = 2, .name = "分组" },
        .{ .id = 3, .name = "任务" },
    };
    for (by_id) |want| {
        const n = doc.findNode(want.id).?;
        try std.testing.expect(n.kind_id != 0);
        try std.testing.expectEqualStrings(want.name, doc.kindName(n.kind_id));
    }
    // Version 3.
    {
        const v = (try s.value([]u8, "SELECT value FROM meta WHERE key='schema_version';", .{})).?;
        defer gpa.free(v);
        try std.testing.expectEqualStrings("8", v);
    }
}

test "migrate: a version 2 library whose nodes were 分组 keeps them 分组" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try makeV2(&s);
    try schema.migrate(&s);

    // By name, not by id: the ids are whatever the insert produced.
    var doc = try schema.loadProject(&s, gpa, 1);
    defer doc.deinit();
    const group = doc.findNode(2).?;
    try std.testing.expectEqualStrings("分组", doc.kindName(group.kind_id));
    try std.testing.expectEqualStrings("#7C6CF0", doc.kindColor(group.kind_id));
    // And the enum mirror the views still read agrees.
    try std.testing.expectEqual(model.Kind.group, group.kind);
}

// ---------------------------------------------------------------- groups

test "groups: creating, renaming, deleting and grouping projects" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);

    const a = try schema.createProject(&s, io, "甲", "");
    const b = try schema.createProject(&s, io, "乙", "");
    const gid = try schema.createGroup(&s, io, "一组");

    try schema.setProjectGroup(&s, a, gid);
    try schema.setProjectGroup(&s, b, gid);

    var groups = try schema.listGroups(&s, gpa);
    defer schema.groupsDeinit(gpa, &groups);
    try std.testing.expectEqual(@as(usize, 1), groups.items.len);
    try std.testing.expectEqualStrings("一组", groups.items[0].name);

    var list = try schema.listProjects(&s, gpa);
    defer schema.summaryDeinit(gpa, &list);
    for (list.items) |p| try std.testing.expectEqual(@as(?i64, gid), p.group_id);

    try schema.renameGroup(&s, gid, "改过的组");
    var renamed = try schema.listGroups(&s, gpa);
    defer schema.groupsDeinit(gpa, &renamed);
    try std.testing.expectEqualStrings("改过的组", renamed.items[0].name);

    // Deleting the group keeps its projects; they are simply ungrouped.
    try schema.deleteGroup(&s, gid);
    var after = try schema.listGroups(&s, gpa);
    defer schema.groupsDeinit(gpa, &after);
    try std.testing.expectEqual(@as(usize, 0), after.items.len);
    var left = try schema.listProjects(&s, gpa);
    defer schema.summaryDeinit(gpa, &left);
    try std.testing.expectEqual(@as(usize, 2), left.items.len);
    for (left.items) |p| try std.testing.expect(p.group_id == null);
}

// ----------------------------------------------------------------- kinds

test "migrate: an old file row becomes a file node" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try makeV2(&s);
    try s.exec("INSERT INTO files(project_id,node_id,name,entry,size,mtime,added_at) VALUES(1,3,'a.md','a.md',4,0,'');");
    try schema.migrate(&s);

    var doc = try schema.loadProject(&s, gpa, 1);
    defer doc.deinit();
    try std.testing.expectEqual(@as(usize, 1), doc.files.items.len);
    const f = doc.files.items[0];
    const file_node = doc.findNode(f.node_id) orelse return error.MissingFileNode;
    try std.testing.expectEqualStrings("a.md", file_node.title);
    try std.testing.expectEqual(@as(?i64, 3), file_node.parent_id);
    var ext_buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings(".md", @import("../files/icons.zig").extension(file_node.title, &ext_buf));
}

test "kinds: switching a node between default types sticks" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "类型切换", "");
    var doc = try schema.loadProject(&s, gpa, pid);
    defer doc.deinit();
    const first = doc.kinds.items[0].id;
    const second = doc.kinds.items[1].id;
    try std.testing.expect(first != second);
    const nid = try schema.insertNode(&s, io, .{ .project_id = pid, .title = "节点", .kind_id = first });

    var edit = try schema.loadProject(&s, gpa, pid);
    defer edit.deinit();
    var n = edit.node(nid).?.*;
    n.kind_id = second;
    try schema.updateNode(&s, io, n);

    var again = try schema.loadProject(&s, gpa, pid);
    defer again.deinit();
    try std.testing.expectEqual(second, again.node(nid).?.kind_id);
}

test "kinds: add, rename, recolor and delete with fallback" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "类型", "");
    var doc = try schema.loadProject(&s, gpa, pid);
    const fallback = doc.defaultKindId(pid);
    try std.testing.expect(fallback != 0);
    doc.deinit();

    const extra = try schema.insertKind(&s, .{
        .project_id = pid,
        .name = "评审",
        .color = "#E5484D",
        .ord = 9,
    });
    var kinds = try schema.listKinds(&s, gpa, pid);
    defer schema.kindsDeinit(gpa, &kinds);
    try std.testing.expectEqual(@as(usize, 4), kinds.items.len);

    try schema.updateKind(&s, .{ .id = extra, .project_id = pid, .name = "评审中", .color = "#3FBF7F", .ord = 9 });
    var changed = try schema.listKinds(&s, gpa, pid);
    defer schema.kindsDeinit(gpa, &changed);
    var found = false;
    for (changed.items) |k| {
        if (k.id != extra) continue;
        found = true;
        try std.testing.expectEqualStrings("评审中", k.name);
        try std.testing.expectEqualStrings("#3FBF7F", k.color);
    }
    try std.testing.expect(found);

    // A node on the custom kind, then the kind goes: the node moves to the
    // fallback and stays.
    const nid = try schema.insertNode(&s, io, .{
        .project_id = pid,
        .title = "用自定义类型的节点",
        .kind_id = extra,
    });
    try schema.deleteKind(&s, extra, fallback);
    var after = try schema.loadProject(&s, gpa, pid);
    defer after.deinit();
    const n = after.findNode(nid).?;
    try std.testing.expectEqual(fallback, n.kind_id);
    try std.testing.expectEqualStrings("里程碑", after.kindName(n.kind_id));
    try std.testing.expectEqual(@as(usize, 1), after.nodes.items.len);
}

// ------------------------------------------------------------ loading a group

test "group: loading a group yields one root per project" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);

    const gid = try schema.createGroup(&s, io, "多项目组");
    const one = try schema.createProject(&s, io, "一号", "");
    const two = try schema.createProject(&s, io, "二号", "");
    try schema.setProjectGroup(&s, one, gid);
    try schema.setProjectGroup(&s, two, gid);

    var roots: [2]i64 = undefined;
    for ([_]i64{ one, two }, 0..) |pid, i| {
        var doc = try schema.loadProject(&s, gpa, pid);
        defer doc.deinit();
        const root = try schema.insertNode(&s, io, .{
            .project_id = pid,
            .title = "根",
            .kind_id = doc.defaultKindId(pid),
        });
        roots[i] = root;
        _ = try schema.insertNode(&s, io, .{
            .project_id = pid,
            .parent_id = root,
            .title = "子",
            .kind_id = doc.defaultKindId(pid),
        });
    }

    var group = try schema.loadGroup(&s, gpa, gid);
    defer group.deinit();
    try std.testing.expectEqual(@as(usize, 2), group.projects.items.len);
    try std.testing.expectEqualStrings("多项目组", group.project.name);

    var order = try group.treeOrder(gpa, false);
    defer order.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 4), order.items.len);
    var root_count: usize = 0;
    for (group.nodes.items) |n| {
        if (n.parent_id == null) root_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), root_count);
    for (roots) |r| try std.testing.expect(group.findNode(r) != null);

    // Both projects' types are in the one document.
    try std.testing.expectEqual(@as(usize, model.default_kinds.len * 2), group.kinds.items.len);
    try std.testing.expect(group.defaultKindId(one) != group.defaultKindId(two));
    try std.testing.expectEqualStrings("里程碑", group.kindName(group.defaultKindId(one)));
}

test "group: an unknown or empty group loads as an empty document" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const gid = try schema.createGroup(&s, io, "空组");

    var empty = try schema.loadGroup(&s, gpa, gid);
    defer empty.deinit();
    try std.testing.expectEqual(@as(usize, 0), empty.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 0), empty.projects.items.len);
    try std.testing.expectEqualStrings("空组", empty.project.name);

    var missing = try schema.loadGroup(&s, gpa, 9999);
    defer missing.deinit();
    try std.testing.expectEqual(@as(usize, 0), missing.nodes.items.len);
    try std.testing.expectEqualStrings("", missing.project.name);
}

test "seed: the demo project sits in a group" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const seed = @import("../app/seed.zig");
    const archive = @import("../files/archive.zig");
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var cache_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try t.tmp.dir.realPath(std.testing.io, &cache_buf);
    const cache_root = try std.fmt.allocPrint(gpa, "{s}/cache", .{cache_buf[0..n]});
    defer gpa.free(cache_root);
    const root = try gpa.dupe(u8, cache_buf[0..n]);
    defer gpa.free(root);
    try t.tmp.dir.createDirPath(std.testing.io, "cache");

    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try seed.seedDemo(&s, gpa, io, cache_root, t.path, root);

    var groups = try schema.listGroups(&s, gpa);
    defer schema.groupsDeinit(gpa, &groups);
    try std.testing.expectEqual(@as(usize, 1), groups.items.len);
    try std.testing.expectEqualStrings(seed.group_name, groups.items[0].name);

    var list = try schema.listProjects(&s, gpa);
    defer schema.summaryDeinit(gpa, &list);
    try std.testing.expectEqual(@as(usize, 1), list.items.len);
    try std.testing.expectEqual(@as(?i64, groups.items[0].id), list.items[0].group_id);

    // The demo's nodes point at its three kinds.
    var doc = try schema.loadProject(&s, gpa, pid);
    defer doc.deinit();
    try std.testing.expectEqual(@as(usize, 3), doc.kinds.items.len);
    try std.testing.expectEqualStrings("里程碑", doc.kindName(doc.nodes.items[0].kind_id));

    // And the whole group reads back as the one project it holds.
    var group = try schema.loadGroup(&s, gpa, groups.items[0].id);
    defer group.deinit();
    try std.testing.expectEqual(@as(usize, 21), group.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 1), group.projects.items.len);
    _ = archive;
}
