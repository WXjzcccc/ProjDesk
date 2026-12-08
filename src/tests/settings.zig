//! The 设置 dialog and the long jobs behind it: the data location, the copy
//! it makes, and the spinner a job shows before it blocks the frame.
const std = @import("std");
const app = @import("../app/state.zig");
const app_jobs = @import("../app/jobs.zig");
const data_paths = @import("../app/paths.zig");
const package_store = @import("../files/package_store.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const Harness = @import("canvas.zig").Harness;
const ui = @import("nanoui").ui;

test "settings: the dialog offers both roots and cancels without moving" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    try h.clickIcon("gearshape");
    h.t.settle(0.3);
    try std.testing.expectEqual(app.Confirm.settings, h.s.confirm.?);
    // The dialog opens on 外观; 数据 is its own page.
    try std.testing.expect(h.t.hasText("外观"));
    try std.testing.expect(h.t.hasText("数据"));
    try h.t.clickText("数据");
    h.t.settle(0.2);
    try std.testing.expectEqual(app.SettingsTab.data, h.s.settings_tab);
    try std.testing.expect(h.t.hasText("数据位置"));
    try std.testing.expect(h.t.hasText("用户数据目录"));
    try std.testing.expect(h.t.hasText("程序所在目录"));
    try std.testing.expectEqual(data_paths.Location.appdata, h.s.settings_location.?);

    // Picking the other root only arms the move: the footer says so and the
    // library has not been touched yet.
    try h.t.clickText("程序所在目录");
    h.t.settle(0.2);
    try std.testing.expectEqual(data_paths.Location.appdir, h.s.settings_location.?);
    try std.testing.expect(h.t.hasText("移动数据"));

    try h.t.clickText("取消");
    h.t.settle(0.2);
    try std.testing.expect(h.s.confirm == null);
    try std.testing.expectEqual(data_paths.Location.appdata, h.s.data_location);
}

test "settings: moving the library copies it and reopens from the new root" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);
    const old_db = try gpa.dupe(u8, h.s.db_path);
    defer gpa.free(old_db);
    const nodes_before = h.s.doc.nodes.items.len;

    // A second root inside the temp folder (the real one is beside the exe).
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/moved", .{buf[0..n]});
    defer gpa.free(root);

    h.s.moveTo(.appdir, root);
    h.t.settle(0.2);
    try std.testing.expectEqualStrings(root, h.s.data_root);
    try std.testing.expect(!std.mem.eql(u8, old_db, h.s.db_path));
    try std.testing.expectEqual(data_paths.Location.appdir, h.s.data_location);

    // The package went with the database, under the new path's tag, and the
    // library still reads.
    const info = (try package_store.info(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id)).?;
    try std.testing.expect(info.bytes > 0);
    try std.testing.expectEqual(nodes_before, h.s.doc.nodes.items.len);
    try std.testing.expectEqual(@as(usize, 2), h.s.doc.files.items.len);
    // The working copy is where the new root says it is, and holds the files.
    try std.testing.expect(std.mem.startsWith(u8, h.s.cache_root, root));
    var c = app.files.cache(&h.s) orelse return error.NoCache;
    defer c.deinit();
    try std.testing.expect((try c.stamp(h.s.doc.files.items[0].entry)) != null);

    // The old copy is still there: a move that turned out wrong is undoable.
    var d = try std.Io.Dir.cwd().openDir(h.s.io, std.Io.Dir.path.dirname(old_db).?, .{});
    defer d.close(h.s.io);
    _ = try d.statFile(h.s.io, std.Io.Dir.path.basename(old_db), .{});
}

test "settings: the move to another root copies on the worker" {
    const data_move = @import("../app/move.zig");
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);
    const old_db = try gpa.dupe(u8, h.s.db_path);
    defer gpa.free(old_db);

    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/moved-worker", .{buf[0..n]});
    defer gpa.free(root);

    data_move.startAt(&h.s, .appdir, root);
    try std.testing.expect(data_move.busy());
    try std.testing.expectEqualStrings("正在移动数据", data_move.label());

    var i: usize = 0;
    while (data_move.busy() and i < 4000) : (i += 1) h.t.frame();
    try std.testing.expect(!data_move.busy());
    try std.testing.expectEqualStrings(root, h.s.data_root);
    try std.testing.expect(!std.mem.eql(u8, old_db, h.s.db_path));
    // The reopened library still reads.
    try std.testing.expectEqual(@as(usize, 2), h.s.doc.files.items.len);
    try std.testing.expectEqual(data_paths.Location.appdir, h.s.data_location);
}

test "jobs: a queued job paints its spinner, then runs on the next frame" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    app_jobs.push(&h.s, .sync_files);
    try std.testing.expect(app_jobs.busy(&h.s));
    // Nothing ran yet: the frame that paints the spinner comes first.
    h.t.frame();
    try std.testing.expect(h.s.job_painted);
    try std.testing.expect(h.t.hasText("正在重新打包文件"));
    try std.testing.expect(h.t.hasText("请稍候，正在处理文件…"));
    try std.testing.expect(app_jobs.busy(&h.s));

    // The next frame runs it. Nothing changed in the working copy, so the
    // sync says so and the spinner is gone.
    h.t.frame();
    try std.testing.expect(!app_jobs.busy(&h.s));
    try std.testing.expectEqualStrings("文件没有改动", h.s.toastText());
}

test "jobs: the 重新同步 button goes through the queue, not the click" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);
    try h.t.clickText("文件");
    h.t.settle(0.3);

    try h.t.clickText("重新同步");
    // The press only queued the work; the frame after it runs the sync.
    try std.testing.expect(app_jobs.busy(&h.s));
    h.t.settle(0.3);
    try std.testing.expect(!app_jobs.busy(&h.s));
    try std.testing.expectEqualStrings("文件没有改动", h.s.toastText());
}

test "jobs: the queue keeps every job, in order" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    app_jobs.push(&h.s, .sync_files);
    app_jobs.push(&h.s, .{ .move_data = .appdir });
    // Both are kept, in order: a drop of two files is two jobs, not one lost.
    try std.testing.expectEqual(@as(usize, 2), h.s.jobs.items.len);
    try std.testing.expectEqual(app.Job.sync_files, h.s.jobs.items[0]);

    // The window draws one spinner for the queue, and it goes away when the
    // queue is cleared (the window closing mid-job).
    h.t.frame();
    try std.testing.expect(h.t.hasText("正在重新打包文件"));
    app_jobs.clear(&h.s);
    try std.testing.expect(!app_jobs.busy(&h.s));
    h.t.frame();
    try std.testing.expect(!h.t.hasText("正在重新打包文件"));
}

/// The last box drawing `text` whose left edge is at or past `min_x`: the
/// inspector's copy of a label the panels to its left also draw.
fn lastTextIn(h: *Harness, text: []const u8, min_x: f32) ?ui.Rect {
    var found: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            if (!std.mem.eql(u8, tx.str, text)) continue;
            if (n.rect.x >= min_x) found = n.rect;
        },
        else => {},
    };
    return found;
}

test "files: the panel shows the size, both times and the SHA-256" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    try h.t.clickText("文件");
    h.t.settle(0.3);
    try h.t.clickText("竞品要点.md");
    h.t.settle(0.3);

    try std.testing.expect(h.t.hasText("所属节点"));
    try std.testing.expect(h.t.hasText("加入时间"));
    try std.testing.expect(h.t.hasText("修改时间"));
    try std.testing.expect(h.t.hasText("SHA-256"));
    // The panel no longer offers the Explorer hand-off.
    try std.testing.expect(!h.t.hasText("在资源管理器中显示"));

    const f = h.s.doc.fileOfNode(h.s.selection.?).?;
    // The hash is the file's bytes, in the shape `sha256sum` prints.
    const expected = @import("../files/archive.zig").sha256Of("# 竞品要点\nFigma FigJam：连线手势顺滑，节点分组清晰。\nObsidian Canvas：文件即节点，双向链接直观。\nHeptabase：卡片与时间轴结合，适合研究型项目。\n");
    try std.testing.expectEqualStrings(&expected, f.sha256);
    // The panel draws it in two 32-character halves.
    try std.testing.expect(h.t.hasText(f.sha256[0..32]));
    try std.testing.expect(h.t.hasText(f.sha256[32..64]));

    // The hash sits in the value column beside its label, like every other
    // fact, and *starts on the label's line* — not under it.
    const sha1 = h.t.findText(f.sha256[0..32]) orelse return error.MissingElement;
    const sha2 = h.t.findText(f.sha256[32..64]) orelse return error.MissingElement;
    try std.testing.expectApproxEqAbs(sha1.x, sha2.x, 0.5);
    const label = lastTextIn(h, "SHA-256", 1100) orelse return error.MissingElement;
    try std.testing.expect(sha1.x > label.x + label.w);
    try std.testing.expectApproxEqAbs(label.y, sha1.y, 2);
    try std.testing.expect(sha1.x + sha1.w <= 1440);
    // The two lines belong to one block: they are 14 points apart, not one
    // wrapped run.
    try std.testing.expectApproxEqAbs(@as(f32, 15), sha2.y - sha1.y, 3);
    // 复制 is on that same first line, at the panel's right edge.
    const copy = lastTextIn(h, "复制", 1100) orelse return error.MissingElement;
    try std.testing.expectApproxEqAbs(label.y, copy.y, 3);

    // 打开 and 删除 sit on one row: the file's two actions together. The
    // files table has its own 打开 buttons, so the panel's is the one on the
    // right-hand side of the window.
    const open = lastTextIn(h, "打开", 1100) orelse return error.MissingElement;
    const del = h.t.findText("删除文件节点") orelse return error.MissingElement;
    try std.testing.expectApproxEqAbs(open.y + open.h / 2, del.y + del.h / 2, 3);
    try std.testing.expect(del.x > open.x);
}

test "files: 重新同步 fills a SHA-256 on a row that has none" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    // A row from before schema 8: the hash column holds "".
    try h.s.db().?.exec("UPDATE files SET sha256='';");
    h.s.refresh();
    h.t.settle(0.2);
    try std.testing.expectEqualStrings("", h.s.doc.files.items[0].sha256);

    app.files.sync(&h.s);
    try std.testing.expectEqual(@as(usize, 64), h.s.doc.files.items[0].sha256.len);
    try std.testing.expectEqualStrings("文件没有改动，已补全 SHA-256", h.s.toastText());
    // A second press has nothing left to fill in.
    app.files.sync(&h.s);
    try std.testing.expectEqualStrings("文件没有改动", h.s.toastText());
}

test "files: an old package without the UTF-8 flag is rewritten by 重新同步" {
    const gpa = std.testing.allocator;
    const archive_zip = @import("../files/archive_zip.zig");
    const archive = @import("../files/archive.zig");
    var h = try Harness.init(gpa);
    defer h.deinit();

    // Write a package the way the app used to: the same bytes, but the
    // general-purpose flag left clear on the Chinese names.
    var c = app.files.cache(&h.s) orelse return error.NoCache;
    defer c.deinit();
    const old = try c.pack();
    defer gpa.free(old);
    const stripped = try archive_zip.clearUtf8Flags(gpa, old);
    defer gpa.free(stripped);
    try package_store.save(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id, stripped);

    var r = try archive_zip.Reader.init(stripped);
    while (try r.next()) |e| {
        if (archive_zip.needsUtf8(e.name)) try std.testing.expect(e.flags & 0x0800 == 0);
    }

    app.files.sync(&h.s);
    try std.testing.expectEqualStrings("文件已重新打包", h.s.toastText());
    const fresh = (try package_store.load(gpa, h.s.io, h.s.data_root, h.s.db_path, h.s.project_id)).?;
    defer gpa.free(fresh);
    var r2 = try archive_zip.Reader.init(fresh);
    var saw = false;
    while (try r2.next()) |e| {
        if (!archive_zip.needsUtf8(e.name)) continue;
        saw = true;
        try std.testing.expect(e.flags & 0x0800 != 0);
    }
    try std.testing.expect(saw);
    _ = archive.sha256Of;
}

test "files: the summary line carries the package's size and stamp" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    try h.t.clickText("文件");
    h.t.settle(0.3);
    var buf: [160]u8 = undefined;
    var size_buf: [24]u8 = undefined;
    const line = app.files.summary(&h.s, &buf, &size_buf);
    try std.testing.expect(std.mem.startsWith(u8, line, "2 个文件 · "));
    try std.testing.expect(std.mem.indexOf(u8, line, "625 B") != null);
    // The stamp is the file's own mtime, so the line says when it was packed.
    try std.testing.expect(std.mem.indexOf(u8, line, "打包于 —") == null);
    // And the frame draws the same line, not a dangling copy of it.
    try std.testing.expect(h.t.hasText(line));
}

test "data paths: the two roots, and the pointer file's grammar" {
    const io = std.testing.io;
    try std.testing.expectEqual(data_paths.Location.appdir, data_paths.parse("appdir"));
    try std.testing.expectEqual(data_paths.Location.appdata, data_paths.parse("appdata\r\n"));
    // An unknown word is the default, not an error: a hand-edited file must
    // not stop the app from starting.
    try std.testing.expectEqual(data_paths.Location.appdata, data_paths.parse("elsewhere"));

    const root = try data_paths.rootFor(std.testing.allocator, io, .appdir);
    defer std.testing.allocator.free(root);
    try std.testing.expect(std.mem.endsWith(u8, root, "ProjDeskData"));
    const db = try data_paths.dbPathIn(root, std.testing.allocator);
    defer std.testing.allocator.free(db);
    try std.testing.expect(std.mem.endsWith(u8, db, "projects.db"));
}

test "migrate: a version 6 library's packages become ZIP files beside it" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(std.testing.io, &buf);
    const base = buf[0..n];
    const db_path = try std.fmt.allocPrint(gpa, "{s}/v6.db", .{base});
    defer gpa.free(db_path);
    const root = try gpa.dupe(u8, base);
    defer gpa.free(root);

    // A version 6 library: packages were BLOBs in the database, with no
    // `packages` table in the current DDL at all.
    const blob = [_]u8{ 'P', 'K', 5, 6 } ++ [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    {
        var s = try store_mod.Store.open(gpa, db_path);
        defer s.close();
        try schema.migrate(&s);
        const pid = try schema.createProject(&s, std.testing.io, "旧项目", "");
        try s.exec("CREATE TABLE packages(project_id INTEGER PRIMARY KEY, blob BLOB NOT NULL, built_at TEXT NOT NULL DEFAULT '');");
        try s.run("INSERT INTO packages(project_id, blob, built_at) VALUES(?1,?2,'2026-01-02 03:04');", .{ pid, &blob });
        try s.exec("UPDATE meta SET value='6' WHERE key='schema_version';");
    }

    // Opening it exports the BLOB before the upgrade drops the table.
    var s = try app.State.initAtRoot(gpa, db_path, root, null);
    defer s.deinit();
    const pid = s.projects.items[0].id;
    const found = (try package_store.load(gpa, s.io, root, db_path, pid)).?;
    defer gpa.free(found);
    try std.testing.expectEqualSlices(u8, &blob, found);
    try std.testing.expectEqual(@as(i64, 0), try s.db().?.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='packages';", .{}));
}
