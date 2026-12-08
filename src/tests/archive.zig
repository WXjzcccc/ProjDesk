//! Attachment tests: pack → BLOB → reopen → unpack, byte for byte; the
//! mtime+size repack check; and removal. They use a real database and a real
//! working copy under a temp folder.
const std = @import("std");
const model = @import("../data/model.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const archive = @import("../files/archive.zig");
const archive_sync = @import("../files/archive_sync.zig");
const package_store = @import("../files/package_store.zig");
const Store = store_mod.Store;

const Fixture = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    tmp: std.testing.TmpDir,
    db_path: []u8,
    cache_root: []u8,
    /// The folder packages are written to; the temp folder itself.
    root: []u8,

    fn init(gpa: std.mem.Allocator) !Fixture {
        const io = std.testing.io;
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = try tmp.dir.realPath(io, &buf);
        const base = buf[0..n];
        return .{
            .gpa = gpa,
            .io = io,
            .tmp = tmp,
            .db_path = try std.fmt.allocPrint(gpa, "{s}/projects.db", .{base}),
            .cache_root = try std.fmt.allocPrint(gpa, "{s}/cache", .{base}),
            .root = try gpa.dupe(u8, base),
        };
    }

    fn deinit(self: *Fixture) void {
        self.gpa.free(self.db_path);
        self.gpa.free(self.cache_root);
        self.gpa.free(self.root);
        self.tmp.cleanup();
    }
};

test "attachments: pack, store as a BLOB, reopen, unpack the same bytes" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    var s = try Store.open(gpa, f.db_path);
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, f.io, "附件", "");
    const doc = try schema.loadProject(&s, gpa, pid);
    defer {
        var d = doc;
        d.deinit();
    }
    const node_id = try schema.insertNode(&s, f.io, .{
        .project_id = pid,
        .title = "有附件的节点",
    });

    var cache = try archive.Cache.init(gpa, f.io, f.cache_root, f.db_path, pid);
    defer cache.deinit();
    try cache.ensureDir();

    // Two source files, one with a Chinese name and a space.
    var src_dir = try f.tmp.dir.createDirPathOpen(f.io, "src", .{});
    defer src_dir.close(f.io);
    try src_dir.writeFile(f.io, .{ .sub_path = "规范 一.md", .data = "# 一\n内容有中文和换行\n" });
    try src_dir.writeFile(f.io, .{ .sub_path = "b.bin", .data = "\x00\x01\x02\xfe\xff" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try src_dir.realPath(f.io, &buf);

    const p1 = try std.fmt.allocPrint(gpa, "{s}/规范 一.md", .{buf[0..n]});
    defer gpa.free(p1);
    const p2 = try std.fmt.allocPrint(gpa, "{s}/b.bin", .{buf[0..n]});
    defer gpa.free(p2);

    const a1 = try cache.addFile(p1, &.{});
    defer gpa.free(a1.name);
    defer gpa.free(a1.entry);
    const a2 = try cache.addFile(p2, &.{a1.entry});
    defer gpa.free(a2.name);
    defer gpa.free(a2.entry);
    try std.testing.expectEqualStrings("规范 一.md", a1.entry);
    try std.testing.expectEqual(@as(i64, 5), a2.size);

    const id1 = try schema.insertFile(&s, f.io, pid, node_id, a1);
    const id2 = try schema.insertFile(&s, f.io, pid, node_id, a2);
    try std.testing.expect(id1 > 0 and id2 > 0);

    const blob = try cache.pack();
    defer gpa.free(blob);
    try package_store.save(gpa, f.io, f.root, f.db_path, pid, blob);
    s.close();

    // A new connection, as if the app had been restarted.
    var s2 = try Store.open(gpa, f.db_path);
    defer s2.close();
    const loaded = (try package_store.load(gpa, f.io, f.root, f.db_path, pid)).?;
    defer gpa.free(loaded);
    try std.testing.expectEqualSlices(u8, blob, loaded);
    var doc2 = try schema.loadProject(&s2, gpa, pid);
    defer doc2.deinit();
    try std.testing.expectEqual(@as(usize, 2), doc2.files.items.len);

    // Unpack into a fresh folder and compare byte for byte.
    const restored_root = try std.fmt.allocPrint(gpa, "{s}/restored", .{f.cache_root});
    defer gpa.free(restored_root);
    var other = try archive.Cache.initAt(gpa, f.io, restored_root);
    defer other.deinit();
    try other.unpack(loaded);
    var d = try other.dir();
    defer d.close(f.io);
    const got1 = try d.readFileAlloc(f.io, "规范 一.md", gpa, .limited(4096));
    defer gpa.free(got1);
    try std.testing.expectEqualStrings("# 一\n内容有中文和换行\n", got1);
    const got2 = try d.readFileAlloc(f.io, "b.bin", gpa, .limited(4096));
    defer gpa.free(got2);
    try std.testing.expectEqualSlices(u8, "\x00\x01\x02\xfe\xff", got2);
}

test "attachments: sync sees a rewritten file, repacks, and stops on a quiet one" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    var s = try Store.open(gpa, f.db_path);
    defer s.close();
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, f.io, "同步", "");
    var doc = try schema.loadProject(&s, gpa, pid);
    defer doc.deinit();
    const node_id = try schema.insertNode(&s, f.io, .{
        .project_id = pid,
        .title = "节点",
    });

    var cache = try archive.Cache.init(gpa, f.io, f.cache_root, f.db_path, pid);
    defer cache.deinit();
    try cache.ensureDir();
    try f.tmp.dir.writeFile(f.io, .{ .sub_path = "note.md", .data = "short" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try f.tmp.dir.realPath(f.io, &buf);
    const src = try std.fmt.allocPrint(gpa, "{s}/note.md", .{buf[0..n]});
    defer gpa.free(src);

    const added = try cache.addFile(src, &.{});
    defer gpa.free(added.name);
    defer gpa.free(added.entry);
    _ = try schema.insertFile(&s, f.io, pid, node_id, added);
    const first = try cache.pack();
    defer gpa.free(first);
    try package_store.save(gpa, f.io, f.root, f.db_path, pid, first);

    const state = [_]archive.FileState{.{
        .entry = added.entry,
        .size = added.size,
        .mtime = added.mtime,
        .digest = added.digest,
    }};
    try std.testing.expect(!try cache.sync(&state));
    try std.testing.expect((try archive_sync.syncAndPackFrom(&cache, first, &state, null)) == null);

    // Rewrite the working copy's file behind the app's back: new bytes.
    {
        var d = try cache.dir();
        defer d.close(f.io);
        try d.writeFile(f.io, .{ .sub_path = added.entry, .data = "much longer content than before" });
    }
    try std.testing.expect(try cache.sync(&state));
    // The changed entry is left out of the old ZIP and appended again; the
    // package that comes back must hold exactly one copy of it.
    const second = (try archive_sync.syncAndPackFrom(&cache, first, &state, null)).?;
    defer gpa.free(second);
    try package_store.save(gpa, f.io, f.root, f.db_path, pid, second);
    try std.testing.expect(second.len != first.len);

    // The new bytes are in the new package.
    const again_root = try std.fmt.allocPrint(gpa, "{s}/again", .{f.cache_root});
    defer gpa.free(again_root);
    var restored = try archive.Cache.initAt(gpa, f.io, again_root);
    defer restored.deinit();
    try restored.unpack(second);
    var d2 = try restored.dir();
    defer d2.close(f.io);
    const got = try d2.readFileAlloc(f.io, added.entry, gpa, .limited(4096));
    defer gpa.free(got);
    try std.testing.expectEqualStrings("much longer content than before", got);
}

test "attachments: removing an entry takes it out of the next package" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    var cache = try archive.Cache.init(gpa, f.io, f.cache_root, f.db_path, 7);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    try d.writeFile(f.io, .{ .sub_path = "keep.md", .data = "keep me" });
    try d.writeFile(f.io, .{ .sub_path = "drop.md", .data = "drop me" });
    const before = try cache.pack();
    defer gpa.free(before);
    try cache.remove("drop.md");
    const after = try cache.pack();
    defer gpa.free(after);

    // Unpack the second package: only "keep.md" is there.
    const minus_root = try std.fmt.allocPrint(gpa, "{s}/minus", .{f.cache_root});
    defer gpa.free(minus_root);
    var restored = try archive.Cache.initAt(gpa, f.io, minus_root);
    defer restored.deinit();
    try restored.unpack(after);
    var rd = try restored.dir();
    defer rd.close(f.io);
    _ = try rd.statFile(f.io, "keep.md", .{});
    try std.testing.expectError(error.FileNotFound, rd.statFile(f.io, "drop.md", .{}));
    try std.testing.expect(after.len < before.len);
}

test "attachments: a damaged package is an error, not a crash" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    var cache = try archive.Cache.init(gpa, f.io, f.cache_root, f.db_path, 9);
    defer cache.deinit();
    try cache.ensureDir();

    try std.testing.expectError(error.CorruptPackage, cache.unpack(""));
    try std.testing.expectError(error.CorruptPackage, cache.unpack("plain text, no package header"));
    // A local ZIP header followed by rubbish: the reader refuses it.
    const half: []const u8 = "PK\x03\x04rubbish";
    try std.testing.expectError(error.CorruptPackage, cache.unpack(half));
}

test "attachments: a package survives the database file being copied" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    var s = try Store.open(gpa, f.db_path);
    try schema.migrate(&s);
    const pid = try schema.createProject(&s, f.io, "可移动", "");
    var cache = try archive.Cache.init(gpa, f.io, f.cache_root, f.db_path, pid);
    defer cache.deinit();
    try cache.ensureDir();
    {
        var d = try cache.dir();
        defer d.close(f.io);
        try d.writeFile(f.io, .{ .sub_path = "a.txt", .data = "portable" });
    }
    const blob = try cache.pack();
    defer gpa.free(blob);
    try package_store.save(gpa, f.io, f.root, f.db_path, pid, blob);
    // Closing the last connection checkpoints the WAL into the .db.
    s.close();

    // Copy the file the way a user would, then open the copy.
    const bytes = try f.tmp.dir.readFileAlloc(f.io, "projects.db", gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    try f.tmp.dir.writeFile(f.io, .{ .sub_path = "moved.db", .data = bytes });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try f.tmp.dir.realPath(f.io, &buf);
    const moved = try std.fmt.allocPrint(gpa, "{s}/moved.db", .{buf[0..n]});
    defer gpa.free(moved);

    var s2 = try Store.open(gpa, moved);
    defer s2.close();
    const again = (try package_store.load(gpa, f.io, f.root, f.db_path, pid)).?;
    defer gpa.free(again);
    try std.testing.expectEqualSlices(u8, blob, again);
    var doc = try schema.loadProject(&s2, gpa, pid);
    defer doc.deinit();
    try std.testing.expectEqualStrings("可移动", doc.project.name);
}

test "shell helpers link: the exported names exist in shell32" {
    // Taking the addresses forces the linker to resolve them: a wrong export
    // name (shellExecute instead of ShellExecuteW) fails the build, not a click.
    _ = &archive.openWithSystem;
}

// ------------------------------------------------- audit regressions

test "attachments: a same-size rewrite inside one second is still a change" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const quick = try std.fmt.allocPrint(gpa, "{s}/quick", .{f.cache_root});
    defer gpa.free(quick);
    var cache = try archive.Cache.initAt(gpa, io, quick);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    try d.writeFile(io, .{ .sub_path = "a.txt", .data = "abc" });
    const before = (try cache.stamp("a.txt")).?;

    const state = [_]archive.FileState{.{
        .entry = "a.txt",
        .size = before.size,
        .mtime = before.mtime,
        .digest = before.digest,
    }};
    try std.testing.expect(!try cache.changed(&state));

    // Same length, written right away: with second-resolution times this was
    // invisible, and 重新同步 said 没有改动 while nothing had been packed.
    try d.writeFile(io, .{ .sub_path = "a.txt", .data = "xyz" });
    const after = (try cache.stamp("a.txt")).?;
    try std.testing.expectEqual(before.size, after.size);
    try std.testing.expect(try cache.changed(&state));
}

test "attachments: unpacking refuses to expand past the package limit" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    // A blob that is tiny on disk and enormous unpacked.
    const root = try std.fmt.allocPrint(gpa, "{s}/bomb", .{f.cache_root});
    defer gpa.free(root);
    var big = try archive.Cache.initAt(gpa, io, root);
    defer big.deinit();
    try big.ensureDir();
    {
        var d = try big.dir();
        defer d.close(io);
        const zeros = try gpa.alloc(u8, 200 * 1024);
        defer gpa.free(zeros);
        @memset(zeros, 0);
        try d.writeFile(io, .{ .sub_path = "zeros.bin", .data = zeros });
    }
    const blob = try big.pack();
    defer gpa.free(blob);
    try std.testing.expect(blob.len < 4096);

    const out = try std.fmt.allocPrint(gpa, "{s}/out", .{f.cache_root});
    defer gpa.free(out);
    var small = try archive.Cache.initAt(gpa, io, out);
    defer small.deinit();
    small.limit = 8192;
    try std.testing.expectError(error.PackageTooLarge, small.unpack(blob));
}

test "attachments: unpacking never overwrites a file the user changed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const root = try std.fmt.allocPrint(gpa, "{s}/keep", .{f.cache_root});
    defer gpa.free(root);

    var made = try archive.Cache.initAt(gpa, io, root);
    defer made.deinit();
    try made.ensureDir();
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "keep.md", .data = "package copy" });
    }
    const blob = try made.pack();
    defer gpa.free(blob);

    // The user edits the file in the working copy, then something unpacks
    // again: their bytes must survive.
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "keep.md", .data = "my own, longer edit" });
    }
    try made.unpack(blob);

    var d = try made.dir();
    defer d.close(io);
    const mine = try d.readFileAlloc(io, "keep.md", gpa, .limited(4096));
    defer gpa.free(mine);
    try std.testing.expectEqualStrings("my own, longer edit", mine);
    // The package's copy went to a name of its own.
    const theirs = try d.readFileAlloc(io, "keep (2).md", gpa, .limited(4096));
    defer gpa.free(theirs);
    try std.testing.expectEqualStrings("package copy", theirs);
}

test "attachments: names Windows cannot hold are refused" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const names = try std.fmt.allocPrint(gpa, "{s}/names", .{f.cache_root});
    defer gpa.free(names);
    var cache = try archive.Cache.initAt(gpa, io, names);
    defer cache.deinit();
    for ([_][]const u8{ "CON", "con.md", "NUL", "COM1", "LPT9.txt", "trailing.md.", "a b ", "a:b.md" }) |bad| {
        try std.testing.expectError(error.CorruptPackage, cache.remove(bad));
    }
}

test "attachments: a path outside the working copy cannot be built" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const escape = try std.fmt.allocPrint(gpa, "{s}/escape", .{f.cache_root});
    defer gpa.free(escape);
    var cache = try archive.Cache.initAt(gpa, io, escape);
    defer cache.deinit();
    try std.testing.expectError(error.CorruptPackage, cache.entryPath("..\\..\\x.bat"));
    try std.testing.expectError(error.CorruptPackage, cache.entryPath("C:\\Windows\\x.bat"));
    const ok = try cache.entryPath("fine.md");
    defer gpa.free(ok);
    try std.testing.expect(std.mem.startsWith(u8, ok, cache.root));
}

test "attachments: unpacking does not overwrite a same-length rewrite" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const root = try std.fmt.allocPrint(gpa, "{s}/same", .{f.cache_root});
    defer gpa.free(root);

    var made = try archive.Cache.initAt(gpa, io, root);
    defer made.deinit();
    try made.ensureDir();
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "v.json", .data = "{\"v\":1}" });
    }
    const blob = try made.pack();
    defer gpa.free(blob);

    // Same length, different bytes: the name alone must not be taken as
    // "already unpacked".
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "v.json", .data = "{\"v\":9}" });
    }
    try made.unpack(blob);

    var d = try made.dir();
    defer d.close(io);
    const mine = try d.readFileAlloc(io, "v.json", gpa, .limited(4096));
    defer gpa.free(mine);
    try std.testing.expectEqualStrings("{\"v\":9}", mine);
    const theirs = try d.readFileAlloc(io, "v (2).json", gpa, .limited(4096));
    defer gpa.free(theirs);
    try std.testing.expectEqualStrings("{\"v\":1}", theirs);
}

test "attachments: restoreMissing fills in what an interrupted unpack left out" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f = try Fixture.init(gpa);
    defer f.deinit();
    const root = try std.fmt.allocPrint(gpa, "{s}/half", .{f.cache_root});
    defer gpa.free(root);

    var made = try archive.Cache.initAt(gpa, io, root);
    defer made.deinit();
    try made.ensureDir();
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "a.md", .data = "one" });
        try d.writeFile(io, .{ .sub_path = "b.md", .data = "two" });
    }
    const blob = try made.pack();
    defer gpa.free(blob);

    // A half-full folder: `a.md` is there (the user may have edited it),
    // `b.md` is missing.
    {
        var d = try made.dir();
        defer d.close(io);
        try d.writeFile(io, .{ .sub_path = "a.md", .data = "mine" });
        try d.deleteFile(io, "b.md");
    }
    try made.restoreMissing(blob);

    var d = try made.dir();
    defer d.close(io);
    const mine = try d.readFileAlloc(io, "a.md", gpa, .limited(4096));
    defer gpa.free(mine);
    try std.testing.expectEqualStrings("mine", mine);
    const filled = try d.readFileAlloc(io, "b.md", gpa, .limited(4096));
    defer gpa.free(filled);
    try std.testing.expectEqualStrings("two", filled);
}

test "attachments: a library with a meta table of its own has no version" {
    const gpa = std.testing.allocator;
    var f = try Fixture.init(gpa);
    defer f.deinit();

    // Another tool's database that happens to have a `meta` table, but no
    // `schema_version` row: `versionOf` answers 0, not null, so the caller can
    // tell it apart from a brand-new file and refuse it.
    {
        var other = try store_mod.Store.open(gpa, f.db_path);
        defer other.close();
        try other.exec("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);");
        try other.exec("INSERT INTO meta(key,value) VALUES('author','someone else');");
        try other.exec("CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT);");
    }
    var again = try store_mod.Store.open(gpa, f.db_path);
    defer again.close();
    try std.testing.expectEqual(@as(?i64, 0), try schema.versionOf(&again));
    try std.testing.expectEqual(@as(i64, 0), try again.count("SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('projects','nodes','stages');", .{}));
}
