//! End to end: what a change does after the app is closed and opened again.
//! The database file is the only thing carried across, as for a real run.
const std = @import("std");
const model = @import("../data/model.zig");
const app = @import("../app/state.zig");

fn tempDb(gpa: std.mem.Allocator, tmp: *std.testing.TmpDir, name: []const u8) ![]u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &buf);
    return std.fmt.allocPrint(gpa, "{s}/{s}", .{ buf[0..n], name });
}

/// The attachment working copies go beside the test's own database, not in
/// the real `%LOCALAPPDATA%` (a run must leave nothing behind there).
fn tempCache(gpa: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &buf);
    return std.fmt.allocPrint(gpa, "{s}/cache", .{buf[0..n]});
}

test "app: a rename survives closing and opening the library" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tempDb(gpa, &tmp, "first.db");
    defer gpa.free(path);
    const cache = try tempCache(gpa, &tmp);
    defer gpa.free(cache);

    var id: i64 = 0;
    {
        var s = try app.State.initAt(gpa, path, cache);
        defer s.deinit();
        const root = s.doc.nodes.items[0];
        id = root.id;
        s.renameNode(root.id, "Atlas 客户端 1.0（改）");
        try std.testing.expectEqualStrings("Atlas 客户端 1.0（改）", s.doc.findNode(id).?.title);
    }
    {
        var s = try app.State.initAt(gpa, path, cache);
        defer s.deinit();
        try std.testing.expectEqualStrings("Atlas 客户端 1.0（改）", s.doc.findNode(id).?.title);
    }
}

test "app: a file node and its note survive a reopen" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tempDb(gpa, &tmp, "files.db");
    defer gpa.free(path);
    const cache = try tempCache(gpa, &tmp);
    defer gpa.free(cache);

    // A file to attach, outside the project's working copy.
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "笔记 二.md", .data = "# 笔记二\n第二份附件。\n" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/笔记 二.md", .{buf[0..n]});
    defer gpa.free(source);

    var node_id: i64 = 0;
    {
        var s = try app.State.initAt(gpa, path, cache);
        defer s.deinit();
        node_id = s.doc.nodes.items[0].id;
        app.files.attach(&s, node_id, source);
        try std.testing.expectEqual(@as(usize, 3), s.doc.files.items.len);
        // The package is a file beside the library, and it grew.
        const info = (try @import("../files/package_store.zig").info(gpa, s.io, s.data_root, s.db_path, s.project_id)).?;
        try std.testing.expect(info.bytes > 0);
        try std.testing.expectEqual(node_id, s.doc.findNode(s.selection.?).?.parent_id);
    }
    {
        var s = try app.State.initAt(gpa, path, cache);
        defer s.deinit();
        try std.testing.expectEqual(@as(usize, 3), s.doc.files.items.len);
        var found = false;
        for (s.doc.files.items) |f| {
            if (std.mem.eql(u8, f.name, "笔记 二.md")) {
                const fn_ = s.doc.findNode(f.node_id).?;
                found = true;
                try std.testing.expectEqual(node_id, fn_.parent_id.?);
                try std.testing.expect(std.mem.eql(u8, fn_.title, "笔记 二.md"));
                try std.testing.expect(f.size > 0);
            }
        }
        try std.testing.expect(found);
    }
}

test "app: a second project opens on its own tree" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tempDb(gpa, &tmp, "two.db");
    defer gpa.free(path);
    const cache = try tempCache(gpa, &tmp);
    defer gpa.free(cache);

    var s = try app.State.initAt(gpa, path, cache);
    defer s.deinit();
    const demo_id = s.project_id;
    try std.testing.expectEqual(@as(usize, 21), s.doc.nodes.items.len);

    s.newProject("二号项目");
    try std.testing.expect(s.project_id != demo_id);
    try std.testing.expect(s.doc.nodes.items.len <= 1);
    try std.testing.expectEqualStrings("二号项目", s.doc.project.name);

    // Back to the demo: its tree is intact.
    s.switchProject(demo_id);
    try std.testing.expectEqual(@as(usize, 21), s.doc.nodes.items.len);
    try std.testing.expectEqualStrings("Atlas 客户端 1.0", s.doc.project.name);
}

// ------------------------------------------------- audit regressions

/// A library whose working copy is in the temp folder.
const Fixed = struct {
    gpa: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    path: []u8,
    cache: []u8,

    fn init(gpa: std.mem.Allocator, name: []const u8) !Fixed {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(std.testing.io, &buf);
        return .{
            .gpa = gpa,
            .tmp = tmp,
            .path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ buf[0..n], name }),
            .cache = try std.fmt.allocPrint(gpa, "{s}/cache", .{buf[0..n]}),
        };
    }

    fn deinit(self: *Fixed) void {
        self.gpa.free(self.path);
        self.gpa.free(self.cache);
        self.tmp.cleanup();
    }
};

test "app: 重新同步 settles — the second press finds nothing to do" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "sync.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    // A file of the user's, edited after it was packed.
    try f.tmp.dir.createDirPath(std.testing.io, "cache");
    try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "笔记.md", .data = "first" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try f.tmp.dir.realPath(std.testing.io, &buf);
    const src = try std.fmt.allocPrint(gpa, "{s}/笔记.md", .{buf[0..n]});
    defer gpa.free(src);
    const root = s.doc.nodes.items[0].id;
    app.files.attach(&s, root, src);
    try std.testing.expectEqual(@as(usize, 3), s.doc.files.items.len);

    // Change the working copy's bytes behind the app's back.
    var c = app.files.cache(&s).?;
    defer c.deinit();
    const f0 = s.doc.files.items[2];
    {
        var d = try c.dir();
        defer d.close(s.io);
        try d.writeFile(s.io, .{ .sub_path = f0.entry, .data = "second, longer" });
    }
    app.files.sync(&s);
    try std.testing.expectEqualStrings("文件已重新打包", s.toastText());
    // The row now describes what was packed, so the next press has nothing
    // left to find: this is the case the audit measured as never converging.
    app.files.sync(&s);
    try std.testing.expectEqualStrings("文件没有改动", s.toastText());
    try std.testing.expectEqual(@as(i64, @intCast("second, longer".len)), s.doc.files.items[2].size);
}

test "app: deleting a node takes its files out of the package" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "orphan.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    // 画布交互规范 is the parent of the demo's two file nodes.
    var owner: i64 = 0;
    for (s.doc.nodes.items) |n| {
        if (std.mem.eql(u8, n.title, "画布交互规范")) owner = n.id;
    }
    try std.testing.expect(owner != 0);
    try std.testing.expectEqual(@as(usize, 2), s.doc.files.items.len);
    s.deleteNode(owner);
    try std.testing.expectEqual(@as(usize, 0), s.doc.files.items.len);

    // The blob no longer carries either entry.
    const blob = (try @import("../files/package_store.zig").load(gpa, s.io, s.data_root, s.db_path, s.project_id)).?;
    defer gpa.free(blob);
    var out = try @import("../files/archive.zig").Cache.initAt(gpa, s.io, f.cache);
    defer out.deinit();
    try out.unpack(blob);
    var d = try out.dir();
    defer d.close(s.io);
    try std.testing.expectError(error.FileNotFound, d.statFile(s.io, "竞品要点.md", .{}));
    try std.testing.expectError(error.FileNotFound, d.statFile(s.io, "画布交互规范.md", .{}));
}

test "app: 打开库 refuses a database that is not ours" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "mine.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    // Another program's database, with one table of its own.
    const store_mod = @import("../data/store.zig");
    const other_path = try std.fmt.allocPrint(gpa, "{s}/customers.db", .{f.cache});
    defer gpa.free(other_path);
    try f.tmp.dir.createDirPath(std.testing.io, "cache");
    {
        var other = try store_mod.Store.open(gpa, other_path);
        defer other.close();
        try other.exec("CREATE TABLE customers(id INTEGER PRIMARY KEY, name TEXT);");
    }

    s.openDb(other_path);
    try std.testing.expectEqualStrings("这不是 ProjDesk 项目库", s.toastText());
    // And nothing of ours was written into it.
    var again = try store_mod.Store.open(gpa, other_path);
    defer again.close();
    try std.testing.expectEqual(@as(i64, 0), try again.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('projects','nodes','meta');", .{}));
}

test "app: a write that fails is not reported as saved" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "broken.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    // The table the auto-layout writes to is gone: every update fails.
    try s.db().?.exec("DROP TABLE nodes;");
    s.autoLayout();
    try std.testing.expectEqual(app.Status.failed, s.status);
    try std.testing.expect(s.toastText().len > 0);
}

test "app: a file node that cannot be packed leaves no row behind" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "nopack.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    try f.tmp.dir.createDirPath(std.testing.io, "cache");
    try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "笔记.md", .data = "hello" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try f.tmp.dir.realPath(std.testing.io, &buf);
    const src = try std.fmt.allocPrint(gpa, "{s}/笔记.md", .{buf[0..n]});
    defer gpa.free(src);

    // A plain file where the package's folder should be: the ZIP cannot be
    // written, so the attach has to fail.
    const pkg = try @import("../files/package_store.zig").path(gpa, s.data_root, s.db_path, s.project_id);
    defer gpa.free(pkg);
    const pkg_dir = std.Io.Dir.path.dirname(pkg).?;
    // Take the folder away first: the seed already made it.
    try std.Io.Dir.cwd().deleteTree(std.testing.io, pkg_dir);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = pkg_dir, .data = "not a folder" });
    app.files.attach(&s, s.doc.nodes.items[0].id, src);
    // No row claims a file the package does not hold.
    try std.testing.expectEqual(@as(usize, 2), s.doc.files.items.len);
    try std.testing.expectEqual(app.Status.failed, s.status);
    // And the bytes were taken back out of the working copy.
    var c = app.files.cache(&s).?;
    defer c.deinit();
    try std.testing.expect((try c.stamp("笔记.md")) == null);
}

test "app: 打开库 refuses a file that has a meta table of its own" {
    const gpa = std.testing.allocator;
    var f = try Fixed.init(gpa, "meta.db");
    defer f.deinit();
    var s = try app.State.initAt(gpa, f.path, f.cache);
    defer s.deinit();

    // Another tool's database with a `meta` table but no `schema_version` row:
    // the old check ("is there a meta table?") would have migrated into it.
    const store_mod = @import("../data/store.zig");
    const other_path = try std.fmt.allocPrint(gpa, "{s}/other.db", .{f.cache});
    defer gpa.free(other_path);
    try f.tmp.dir.createDirPath(std.testing.io, "cache");
    {
        var other = try store_mod.Store.open(gpa, other_path);
        defer other.close();
        try other.exec("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);");
        try other.exec("INSERT INTO meta(key,value) VALUES('author','someone');");
        try other.exec("CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT);");
    }

    s.openDb(other_path);
    try std.testing.expectEqualStrings("这不是 ProjDesk 项目库", s.toastText());
    var again = try store_mod.Store.open(gpa, other_path);
    defer again.close();
    try std.testing.expectEqual(@as(i64, 0), try again.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('projects','nodes','stages','packages');", .{}));
    try std.testing.expectEqual(@as(i64, 0), try again.count("SELECT count(*) FROM notes;", .{}));
}

test "files: a dropped file is added on the worker thread with a spinner up" {
    const Harness = @import("canvas.zig").Harness;
    const app_filework = @import("../app/file_work.zig");
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    defer app_filework.force_thread = false;
    app_filework.force_thread = true;

    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "后台加入.md", .data = "# 后台\n" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const src = try std.fmt.allocPrint(gpa, "{s}/后台加入.md", .{buf[0..n]});
    defer gpa.free(src);

    const before = h.s.doc.files.items.len;
    const parent = h.s.doc.nodes.items[0].id;
    app_filework.beginAdd(&h.s, parent, &.{src});
    try std.testing.expect(app_filework.busy());
    // The frame after the press draws the spinner while the worker copies.
    h.t.frame();
    try std.testing.expect(h.t.hasText("正在加入文件"));

    // Let the worker finish; each frame polls it.
    var i: usize = 0;
    while (app_filework.busy() and i < 4000) : (i += 1) h.t.frame();
    try std.testing.expect(!app_filework.busy());
    h.t.settle(0.3);
    try std.testing.expectEqual(before + 1, h.s.doc.files.items.len);

    // The package holds it: unpack it and read the bytes back.
    const blob = (try @import("../files/package_store.zig").load(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id)).?;
    defer gpa.free(blob);
    const out_root = try std.fmt.allocPrint(gpa, "{s}/worker-check", .{h.s.cache_root});
    defer gpa.free(out_root);
    var out = try @import("../files/archive.zig").Cache.initAt(gpa, h.s.io, out_root);
    defer out.deinit();
    try out.unpack(blob);
    var d = try out.dir();
    defer d.close(h.s.io);
    const got = try d.readFileAlloc(h.s.io, "后台加入.md", gpa, .limited(4096));
    defer gpa.free(got);
    try std.testing.expectEqualStrings("# 后台\n", got);
}

test "files: three files added at once land on their own rows" {
    const Harness = @import("canvas.zig").Harness;
    const layout = @import("../canvas/layout.zig");
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const names = [_][]const u8{ "三连一.md", "三连二.md", "三连三.md" };
    var paths: [3][]u8 = undefined;
    var made: usize = 0;
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    defer for (paths[0..made]) |p| gpa.free(p);
    for (names) |name| {
        try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = name });
        paths[made] = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ buf[0..n], name });
        made += 1;
    }

    const before = h.s.doc.files.items.len;
    const parent = h.s.doc.nodes.items[0].id;
    const added = app.files.attachFiles(&h.s, parent, paths[0..made]);
    try std.testing.expectEqual(@as(usize, 3), added);
    try std.testing.expectEqual(before + 3, h.s.doc.files.items.len);

    // Collect the three new cards and check that no two overlap: stacked
    // cards were the bug — every one of them computed the same empty spot.
    var rects: [3]layout.Footprint = undefined;
    var seen: usize = 0;
    for (h.s.doc.nodes.items) |node| {
        if (node.parent_id == null or node.parent_id.? != parent) continue;
        if (h.s.doc.fileOfNode(node.id) == null) continue;
        var is_new = false;
        for (names) |name| if (std.mem.eql(u8, node.title, name)) {
            is_new = true;
        };
        if (!is_new or seen == rects.len) continue;
        const size = layout.nodeSize(&h.s.doc, node.id);
        rects[seen] = .{ .x = node.x, .y = node.y, .w = size.w, .h = size.h };
        seen += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), seen);
    for (rects, 0..) |a, i| {
        for (rects[i + 1 ..]) |b| {
            const apart = a.x + a.w <= b.x or b.x + b.w <= a.x or
                a.y + a.h <= b.y or b.y + b.h <= a.y;
            try std.testing.expect(apart);
        }
    }

    // And the rows on disk agree after a reopen.
    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    var ys: [3]f32 = .{ 0, 0, 0 };
    var filled: usize = 0;
    for (again.doc.nodes.items) |node| {
        if (again.doc.fileOfNode(node.id) == null) continue;
        var is_new = false;
        for (names) |name| if (std.mem.eql(u8, node.title, name)) {
            is_new = true;
        };
        if (!is_new or filled == ys.len) continue;
        ys[filled] = node.y;
        filled += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), filled);
    try std.testing.expect(!(ys[0] == ys[1] and ys[1] == ys[2]));
}

test "files: deleting a file node rewrites the package on the worker" {
    const Harness = @import("canvas.zig").Harness;
    const app_filework = @import("../app/file_work.zig");
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    defer app_filework.force_thread = false;
    app_filework.force_thread = true;

    var owner: i64 = 0;
    for (h.s.doc.nodes.items) |n| {
        if (std.mem.eql(u8, n.title, "画布交互规范")) owner = n.id;
    }
    try std.testing.expect(owner != 0);
    try std.testing.expectEqual(@as(usize, 2), h.s.doc.files.items.len);

    h.s.deleteNode(owner);
    // The rows are gone at once; the package rewrite is the worker's, and the
    // spinner names it while it runs.
    try std.testing.expectEqual(@as(usize, 0), h.s.doc.files.items.len);
    try std.testing.expect(app_filework.busy());
    try std.testing.expectEqualStrings("正在更新文件包", app_filework.label());

    var i: usize = 0;
    while (app_filework.busy() and i < 4000) : (i += 1) h.t.frame();
    try std.testing.expect(!app_filework.busy());
    try std.testing.expectEqualStrings("已删除节点", h.s.toastText());

    // The package no longer carries either entry.
    const blob = (try @import("../files/package_store.zig").load(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id)).?;
    defer gpa.free(blob);
    var out = try @import("../files/archive.zig").Cache.initAt(gpa, std.testing.io, h.s.cache_root);
    defer out.deinit();
    try out.unpack(blob);
    var d = try out.dir();
    defer d.close(std.testing.io);
    try std.testing.expectError(error.FileNotFound, d.statFile(std.testing.io, "竞品要点.md", .{}));
    try std.testing.expectError(error.FileNotFound, d.statFile(std.testing.io, "画布交互规范.md", .{}));
}

test "files: 重新同步 runs on the worker and updates the row" {
    const Harness = @import("canvas.zig").Harness;
    const app_filework = @import("../app/file_work.zig");
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    defer app_filework.force_thread = false;
    app_filework.force_thread = true;

    // Change one file behind the app's back; the worker must pack it and the
    // main thread must write the new size from the stamp it read.
    const f0 = h.s.doc.files.items[h.s.doc.files.items.len - 1];
    // The name outlives the refresh below; the document's slices do not.
    const entry = try gpa.dupe(u8, f0.entry);
    defer gpa.free(entry);
    {
        var c = app.files.cache(&h.s) orelse return error.NoCache;
        defer c.deinit();
        var d = try c.dir();
        defer d.close(h.s.io);
        try d.writeFile(h.s.io, .{ .sub_path = f0.entry, .data = "worker, longer" });
    }

    app_filework.beginSync(&h.s);
    try std.testing.expect(app_filework.busy());
    try std.testing.expectEqualStrings("正在重新打包文件", app_filework.label());

    var i: usize = 0;
    while (app_filework.busy() and i < 4000) : (i += 1) h.t.frame();
    try std.testing.expect(!app_filework.busy());
    try std.testing.expectEqualStrings("文件已重新打包", h.s.toastText());
    var size: i64 = -1;
    for (h.s.doc.files.items) |f| {
        if (std.mem.eql(u8, f.entry, entry)) size = f.size;
    }
    try std.testing.expectEqual(@as(i64, "worker, longer".len), size);

    // And the package now reports what the row does.
    const blob = (try @import("../files/package_store.zig").load(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id)).?;
    defer gpa.free(blob);
    try std.testing.expect(blob.len > 0);
}
