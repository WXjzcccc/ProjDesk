//! Store, migration, CRUD, cascade and seed tests. Each test opens a
//! database in a temp folder, so a run leaves nothing behind.
const std = @import("std");
const model = @import("../data/model.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const seed = @import("../app/seed.zig");
const archive = @import("../files/archive.zig");
const package_store = @import("../files/package_store.zig");
const Store = store_mod.Store;

/// A temp folder with a path inside it; the caller frees `path`.
const Tmp = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn init(gpa: std.mem.Allocator) !Tmp {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        try tmp.dir.createDirPath(std.testing.io, "cache");
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(std.testing.io, &buf);
        return .{ .tmp = tmp, .path = try std.fmt.allocPrint(gpa, "{s}/projects.db", .{buf[0..n]}) };
    }

    fn cacheRoot(self: *Tmp, gpa: std.mem.Allocator) ![]u8 {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try self.tmp.dir.realPath(std.testing.io, &buf);
        return std.fmt.allocPrint(gpa, "{s}/cache", .{buf[0..n]});
    }

    /// The folder the library lives in: packages go under it.
    fn root(self: *Tmp, gpa: std.mem.Allocator) ![]u8 {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try self.tmp.dir.realPath(std.testing.io, &buf);
        return gpa.dupe(u8, buf[0..n]);
    }

    fn deinit(self: *Tmp, gpa: std.mem.Allocator) void {
        gpa.free(self.path);
        self.tmp.cleanup();
    }
};

test "store: creating the schema twice changes nothing" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    {
        var s = try Store.open(gpa, t.path);
        defer s.close();
        try schema.migrate(&s);
        try schema.migrate(&s);
        const v = (try s.value([]u8, "SELECT value FROM meta WHERE key='schema_version';", .{})).?;
        defer gpa.free(v);
        try std.testing.expectEqual(schema.current_version, std.fmt.parseInt(i64, v, 10) catch -1);
        // One project row proves a second createProject works on the same file.
        const id = try schema.createProject(&s, std.testing.io, "第一", "目标");
        try std.testing.expect(id > 0);
    }
    // Reopening the same file: migrate is a no-op, the project is there.
    {
        var s = try Store.open(gpa, t.path);
        defer s.close();
        try schema.migrate(&s);
        var list = try schema.listProjects(&s, gpa);
        defer schema.summaryDeinit(gpa, &list);
        try std.testing.expectEqual(@as(usize, 1), list.items.len);
        try std.testing.expectEqualStrings("第一", list.items[0].name);
    }
}

test "store: opening creates the missing folder" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    const nested = try std.fmt.allocPrint(gpa, "{s}/new/folder/p.db", .{std.Io.Dir.path.dirname(t.path).?});
    defer gpa.free(nested);
    var s = try Store.open(gpa, nested);
    defer s.close();
    try schema.migrate(&s);
    try std.testing.expectEqual(@as(i64, schema.current_version), try readVersion(&s));
}

fn readVersion(s: *Store) !i64 {
    const v = (try s.value([]u8, "SELECT value FROM meta WHERE key='schema_version';", .{})) orelse return 0;
    defer s.gpa.free(v);
    return std.fmt.parseInt(i64, v, 10) catch -1;
}

test "seed: 21 nodes (2 file nodes) and a package" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    const cache_root = try t.cacheRoot(gpa);
    defer gpa.free(cache_root);
    const lib_root = try t.root(gpa);
    defer gpa.free(lib_root);

    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const id = try seed.seedDemo(&s, gpa, io, cache_root, t.path, lib_root);

    var doc = try schema.loadProject(&s, gpa, id);
    defer doc.deinit();
    try std.testing.expectEqualStrings(seed.project_name, doc.project.name);
    try std.testing.expectEqualStrings(seed.project_goal, doc.project.goal);
    try std.testing.expectEqual(@as(usize, 21), doc.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 2), doc.files.items.len);
    // The package is a file beside the library, not a row in it.
    const info = (try package_store.info(gpa, io, lib_root, t.path, id)).?;
    try std.testing.expect(info.bytes > 0);
    try std.testing.expectEqual(@as(usize, 16), info.builtAt().len);
    // `2026-12-05 04:02`: the shape the database used before the move.
    try std.testing.expectEqual(@as(u8, '-'), info.builtAt()[4]);

    // Tree: one root, six groups under it, leaves below those.
    try std.testing.expectEqual(@as(usize, 1), countRoots(&doc));
    const root = doc.nodes.items[0];
    try std.testing.expectEqual(model.Kind.milestone, root.kind);
    try std.testing.expectEqualStrings("Atlas 客户端 1.0", root.title);
    try std.testing.expectEqual(@as(usize, 6), doc.childCount(root.id));
    try std.testing.expectEqualStrings("目标：12 月 31 日前发布内测版；风险：画布拖拽与缩放的手感需要反复打磨。", root.notes);

    // The tree order is the seed's reading order and every child knows its parent.
    var order = try doc.treeOrder(gpa, false);
    defer order.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 21), order.items.len);
    const canvas_spec = findNode(&doc, "画布交互规范").?;
    try std.testing.expectEqualStrings("交互设计", doc.findNode(canvas_spec.parent_id.?).?.title);
    try std.testing.expectEqual(model.Kind.task, canvas_spec.kind);

    // The dates are relative to the day the library was created: the demo has
    // run for a while and has work ahead of it, whichever day that is.
    const today = model.today(io);
    const root_due = model.Date.parse(root.due_at).?;
    try std.testing.expect(model.Date.compare(root_due, today) == .gt);
    const sqlite = findNode(&doc, "SQLite 封装").?;
    const sqlite_due = model.Date.parse(sqlite.due_at).?;
    try std.testing.expect(model.Date.compare(sqlite_due, today) == .lt);
    // Past due is past due: the tree has no finished stages to exempt.
    var overdue: usize = 0;
    for (doc.nodes.items) |n| {
        if (doc.isOverdue(n, today)) overdue += 1;
    }
    try std.testing.expect(overdue > 1);
    try std.testing.expect(doc.isOverdue(sqlite, today));
    try std.testing.expect(!doc.isOverdue(root, today));

    // The two file nodes have rows and their bytes are in the package.
    const blob = (try package_store.load(gpa, io, lib_root, t.path, id)).?;
    defer gpa.free(blob);
    var cache = try archive.Cache.init(gpa, io, cache_root, t.path, id);
    defer cache.deinit();
    try std.testing.expect(!try cache.sync(&.{
        .{
            .entry = doc.files.items[0].entry,
            .size = doc.files.items[0].size,
            .mtime = doc.files.items[0].mtime,
            .digest = doc.files.items[0].digest,
        },
        .{
            .entry = doc.files.items[1].entry,
            .size = doc.files.items[1].size,
            .mtime = doc.files.items[1].mtime,
            .digest = doc.files.items[1].digest,
        },
    }));
}

fn countRoots(doc: *const model.ProjectDoc) usize {
    var n: usize = 0;
    for (doc.nodes.items) |node_| {
        if (node_.parent_id == null) n += 1;
    }
    return n;
}

fn findNode(doc: *const model.ProjectDoc, title: []const u8) ?model.Node {
    for (doc.nodes.items) |n| {
        if (std.mem.eql(u8, n.title, title)) return n;
    }
    return null;
}

test "nodes: insert, edit, reopen; delete cascades the subtree" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);

    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "级联", "");
    var doc = try schema.loadProject(&s, gpa, pid);
    defer doc.deinit();
    const parent_id = try schema.insertNode(&s, io, .{
        .project_id = pid,
        .title = "父",
        .kind = .group,
        .ord = 0,
    });
    const child_id = try schema.insertNode(&s, io, .{
        .project_id = pid,
        .parent_id = parent_id,
        .title = "子",
        .kind = .task,
        .ord = 0,
    });
    const grand_id = try schema.insertNode(&s, io, .{
        .project_id = pid,
        .parent_id = child_id,
        .title = "孙",
        .ord = 0,
    });
    // Edit the child: title, both dates, a note.
    {
        var edit = try schema.loadProject(&s, gpa, pid);
        defer edit.deinit();
        var child = edit.node(child_id).?.*;
        child.title = "子（改）";
        child.start_at = "2026-12-01";
        child.due_at = "2026-12-20";
        child.notes = "改过的备注";
        try schema.updateNode(&s, io, child);
    }

    // Reopen, as the app does after a restart.
    var again = try schema.loadProject(&s, gpa, pid);
    defer again.deinit();
    const read = again.node(child_id).?.*;
    try std.testing.expectEqualStrings("子（改）", read.title);
    try std.testing.expectEqualStrings("2026-12-01", read.start_at);
    try std.testing.expectEqualStrings("2026-12-20", read.due_at);
    try std.testing.expectEqualStrings("改过的备注", read.notes);

    // Deleting the parent takes the child and the grandchild.
    try schema.deleteNode(&s, parent_id);
    var after = try schema.loadProject(&s, gpa, pid);
    defer after.deinit();
    try std.testing.expectEqual(@as(usize, 0), after.nodes.items.len);
    _ = grand_id;
}

test "nodes: a reparent cannot close a cycle" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "环", "");

    const a = try schema.insertNode(&s, io, .{ .project_id = pid, .title = "A", .kind = .group });
    const b = try schema.insertNode(&s, io, .{ .project_id = pid, .parent_id = a, .title = "B" });
    const c = try schema.insertNode(&s, io, .{ .project_id = pid, .parent_id = b, .title = "C" });

    var fresh = try schema.loadProject(&s, gpa, pid);
    defer fresh.deinit();
    // In memory: A under C would loop; C under A does not.
    try std.testing.expect(!fresh.canReparent(a, c));
    try std.testing.expect(fresh.canReparent(c, a));
    try std.testing.expect(!fresh.canReparent(a, a));

    // The database refuses the same move on its own.
    try std.testing.expectError(error.Cycle, schema.moveNode(&s, io, pid, a, c, 0));
    try schema.moveNode(&s, io, pid, c, a, 1);
    var moved = try schema.loadProject(&s, gpa, pid);
    defer moved.deinit();
    try std.testing.expectEqual(a, moved.node(c).?.parent_id.?);
}

test "dates: overdue with an injected today" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, io, "日期", "");

    _ = try schema.insertNode(&s, io, .{ .project_id = pid, .title = "逾期", .start_at = "2026-11-01", .due_at = "2026-12-01" });
    _ = try schema.insertNode(&s, io, .{ .project_id = pid, .title = "将来", .start_at = "2026-12-02", .due_at = "2026-12-31" });

    var fresh = try schema.loadProject(&s, gpa, pid);
    defer fresh.deinit();
    const today = model.Date.parse("2026-12-03").?;
    try std.testing.expect(fresh.isOverdue(findNode(&fresh, "逾期").?, today));
    try std.testing.expect(!fresh.isOverdue(findNode(&fresh, "将来").?, today));
    // Due today is not late either.
    try std.testing.expect(!fresh.isOverdue(.{ .due_at = "2026-12-03" }, today));
}

test "projects: two projects in one file stay separate" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    const one = try schema.createProject(&s, io, "一号", "目标一");
    const two = try schema.createProject(&s, io, "二号", "目标二");
    {
        var d1 = try schema.loadProject(&s, gpa, one);
        defer d1.deinit();
        _ = try schema.insertNode(&s, io, .{ .project_id = one, .title = "只属于一号" });
    }

    var d1 = try schema.loadProject(&s, gpa, one);
    defer d1.deinit();
    var d2 = try schema.loadProject(&s, gpa, two);
    defer d2.deinit();
    try std.testing.expectEqual(@as(usize, 1), d1.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 0), d2.nodes.items.len);

    var list = try schema.listProjects(&s, gpa);
    defer schema.summaryDeinit(gpa, &list);
    try std.testing.expectEqual(@as(usize, 2), list.items.len);

    try schema.deleteProject(&s, one);
    var list2 = try schema.listProjects(&s, gpa);
    defer schema.summaryDeinit(gpa, &list2);
    try std.testing.expectEqual(@as(usize, 1), list2.items.len);
    try std.testing.expectError(error.NotFound, schema.loadProject(&s, gpa, one));
}

// ---------------------------------------------------------------- model
// The date arithmetic and tree helpers `src/data/model.zig` provides; kept here so
// that file stays under the 600-line ceiling.
test "store: closing folds the log in, so a copied .db is the whole library" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);

    var id: i64 = 0;
    {
        var s = try Store.open(gpa, t.path);
        try schema.migrate(&s);
        id = try schema.createProject(&s, io, "备份", "目标");
        _ = try schema.insertNode(&s, io, .{
            .project_id = id,
            .title = "一条",
        });
        // Closing checkpoints the WAL; the file below is what a user copies.
        s.close();
    }
    const bytes = try t.tmp.dir.readFileAlloc(io, "projects.db", gpa, .limited(1 << 26));
    defer gpa.free(bytes);
    try t.tmp.dir.writeFile(io, .{ .sub_path = "copy.db", .data = bytes });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try t.tmp.dir.realPath(io, &buf);
    const copy = try std.fmt.allocPrint(gpa, "{s}/copy.db", .{buf[0..n]});
    defer gpa.free(copy);

    var s2 = try Store.open(gpa, copy);
    defer s2.close();
    try std.testing.expectEqual(@as(i64, 1), try s2.count("SELECT count(*) FROM projects;", .{}));
    var doc = try schema.loadProject(&s2, gpa, id);
    defer doc.deinit();
    try std.testing.expectEqual(@as(usize, 1), doc.nodes.items.len);
    try std.testing.expectEqualStrings("备份", doc.project.name);
}

test "migrate: a newer library is refused before any DDL runs" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    // One above what this build knows, and the `files` table is taken away to
    // see whether the refusal comes before any DDL.
    try s.exec("UPDATE meta SET value='9' WHERE key='schema_version';");
    try s.exec("DROP TABLE files;");

    try std.testing.expectError(error.VersionTooNew, schema.migrate(&s));
    // Nothing was recreated: the DDL must not run for a library this build
    // does not understand.
    try std.testing.expectEqual(@as(i64, 0), try s.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='files';", .{}));
}

test "migrate: a version that is not a number is reported, not overwritten" {
    const gpa = std.testing.allocator;
    var t = try Tmp.init(gpa);
    defer t.deinit(gpa);
    var s = try Store.open(gpa, t.path);
    defer s.close();
    try schema.migrate(&s);
    try s.exec("UPDATE meta SET value='garbage' WHERE key='schema_version';");
    try std.testing.expectError(error.BadSchemaVersion, schema.migrate(&s));
    // And the value is still the garbage that was there: nothing wrote over it.
    const v = (try s.value([]u8, "SELECT value FROM meta WHERE key='schema_version';", .{})).?;
    defer gpa.free(v);
    try std.testing.expectEqualStrings("garbage", v);
}

test "store: a checkpoint while another connection is open still copies whole" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const path = try std.fmt.allocPrint(gpa, "{s}/two.db", .{buf[0..n]});
    defer gpa.free(path);

    // The app's own case: `openDb` closes the old store only after the new one
    // is open, so two connections overlap. Closing one of two is *not* the
    // last close, so SQLite does not fold the log in by itself — only the
    // explicit checkpoint in `close` does. A copy taken then must hold the
    // schema and the rows.
    var first = try Store.open(gpa, path);
    try schema.migrate(&first);
    const pid = try schema.createProject(&first, io, "两个连接", "目标");
    _ = try schema.insertNode(&first, io, .{ .project_id = pid, .title = "一" });

    var second = try Store.open(gpa, path);
    defer second.close();
    first.close();

    const bytes = try tmp.dir.readFileAlloc(io, "two.db", gpa, .limited(1 << 26));
    defer gpa.free(bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "copy2.db", .data = bytes });
    const copy = try std.fmt.allocPrint(gpa, "{s}/copy2.db", .{buf[0..n]});
    defer gpa.free(copy);

    var third = try Store.open(gpa, copy);
    defer third.close();
    try std.testing.expectEqual(@as(i64, 1), try third.count("SELECT count(*) FROM projects;", .{}));
    try std.testing.expectEqual(@as(i64, 1), try third.count("SELECT count(*) FROM nodes;", .{}));
}
