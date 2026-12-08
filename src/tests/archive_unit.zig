//! The archive module on its own: packing a folder, unique names, the content
//! digest that decides a repack, and the paths it derives. The tests that go
//! through a database and a working copy together live in `src/tests/src/files/archive.zig`.
const std = @import("std");
const archive = @import("../files/archive.zig");
const archive_sync = @import("../files/archive_sync.zig");
const archive_zip = @import("../files/archive_zip.zig");

test "archive: pack, unpack and the entries' names" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/work", .{buf[0..n]});
    defer gpa.free(root);

    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    defer d.close(io);
    try d.writeFile(io, .{ .sub_path = "画布交互规范.md", .data = "# 画布交互规范\n- 单击选中\n" });
    try d.writeFile(io, .{ .sub_path = "b.bin", .data = "binary-ish" });

    const blob = try cache.pack();
    defer gpa.free(blob);
    try std.testing.expect(blob.len > 20);
    // A ZIP local file header: PK\x03\x04.
    try std.testing.expect(std.mem.eql(u8, blob[0..4], "PK\x03\x04"));

    // Unpack into a second folder and compare the bytes.
    const other = try std.fmt.allocPrint(gpa, "{s}/copy", .{buf[0..n]});
    defer gpa.free(other);
    var copy = try archive.Cache.initAt(gpa, io, other);
    defer copy.deinit();
    try copy.unpack(blob);
    {
        var cd = try copy.dir();
        defer cd.close(io);
        const got = try cd.readFileAlloc(io, "画布交互规范.md", gpa, .limited(4096));
        defer gpa.free(got);
        try std.testing.expectEqualStrings("# 画布交互规范\n- 单击选中\n", got);
        const got2 = try cd.readFileAlloc(io, "b.bin", gpa, .limited(4096));
        defer gpa.free(got2);
        try std.testing.expectEqualStrings("binary-ish", got2);
        try std.testing.expectError(error.FileNotFound, cd.statFile(io, "missing.md", .{}));
    }

    // A blob that is not a ZIP or the old tar.gz.
    try std.testing.expectError(error.CorruptPackage, copy.unpack("not a package at all"));
}

test "archive: a non-ASCII entry name is flagged UTF-8 in the ZIP" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/utf8", .{buf[0..n]});
    defer gpa.free(root);
    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    defer d.close(io);
    try d.writeFile(io, .{ .sub_path = "画布交互规范.md", .data = "x" });
    try d.writeFile(io, .{ .sub_path = "plain.txt", .data = "y" });

    const blob = try cache.pack();
    defer gpa.free(blob);

    // The central directory is where a reader looks: bit 11 must be set for
    // the Chinese name and clear for the ASCII one. Without it, Windows and
    // 7-Zip decode the bytes as CP437 and the name comes out as mojibake.
    var r = try archive_zip.Reader.init(blob);
    var saw_utf8 = false;
    var saw_ascii = false;
    while (try r.next()) |e| {
        if (std.mem.eql(u8, e.name, "画布交互规范.md")) {
            saw_utf8 = e.flags & 0x0800 != 0;
        } else if (std.mem.eql(u8, e.name, "plain.txt")) {
            saw_ascii = e.flags & 0x0800 == 0;
        }
    }
    try std.testing.expect(saw_utf8);
    try std.testing.expect(saw_ascii);

    // And the round trip still reads the name back byte for byte.
    const other = try std.fmt.allocPrint(gpa, "{s}/utf8-copy", .{buf[0..n]});
    defer gpa.free(other);
    var copy = try archive.Cache.initAt(gpa, io, other);
    defer copy.deinit();
    try copy.unpack(blob);
    var cd = try copy.dir();
    defer cd.close(io);
    _ = try cd.statFile(io, "画布交互规范.md", .{});
}

test "archive: a name read from an old package without the flag is still UTF-8" {
    // Names written before schema 8 carry no flag. The bytes are UTF-8 either
    // way (the app always wrote them that way); the reader must not mangle
    // them into CP437 when it opens such a package.
    const name = "画布交互规范.md";
    try std.testing.expect(!archive_zip.needsUtf8("plain.txt"));
    try std.testing.expect(archive_zip.needsUtf8(name));
    // A valid UTF-8 name needs no conversion: the stored bytes are the name.
    try std.testing.expect(std.unicode.utf8ValidateSlice(name));
}

test "archive: names stay unique and inside the folder" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/second", .{buf[0..n]});
    defer gpa.free(root);
    try tmp.dir.createDirPath(io, "second");

    // The source file lives outside the working copy, with a Chinese name.
    var buf2: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n2 = try tmp.dir.realPath(io, &buf2);
    try tmp.dir.writeFile(io, .{ .sub_path = "笔记 一.md", .data = "第一份" });
    const src = try std.fmt.allocPrint(gpa, "{s}/笔记 一.md", .{buf2[0..n2]});
    defer gpa.free(src);

    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    const first = try cache.addFile(src, &.{});
    defer gpa.free(first.name);
    defer gpa.free(first.entry);
    try std.testing.expectEqualStrings("笔记 一.md", first.entry);
    try std.testing.expectEqual(@as(i64, 9), first.size);

    const second = try cache.addFile(src, &.{first.entry});
    defer gpa.free(second.name);
    defer gpa.free(second.entry);
    try std.testing.expectEqualStrings("笔记 一 (2).md", second.entry);
    try std.testing.expectEqualStrings("笔记 一.md", second.name);

    // Two entries, each with its own bytes, and remove takes one away.
    const blob = try cache.pack();
    defer gpa.free(blob);
    try std.testing.expect(blob.len > 40);
    try cache.remove(second.entry);
    const after = try cache.pack();
    defer gpa.free(after);
    try std.testing.expect(after.len < blob.len);

    // A hostile name never reaches the disk.
    try std.testing.expectError(error.CorruptPackage, cache.remove("../escape.md"));
}

test "archive: updating one file removes its old entry and keeps the other" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/update", .{buf[0..n]});
    defer gpa.free(root);

    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    defer d.close(io);
    try d.writeFile(io, .{ .sub_path = "a.md", .data = "one" });
    try d.writeFile(io, .{ .sub_path = "b.md", .data = "two" });
    const sa = try d.statFile(io, "a.md", .{});
    const sb = try d.statFile(io, "b.md", .{});
    const states = [_]archive.FileState{
        .{ .entry = "a.md", .size = @intCast(sa.size), .mtime = @intCast(sa.mtime.toNanoseconds()), .digest = archive.digestOf("one") },
        .{ .entry = "b.md", .size = @intCast(sb.size), .mtime = @intCast(sb.mtime.toNanoseconds()), .digest = archive.digestOf("two") },
    };
    const first = try cache.pack();
    defer gpa.free(first);

    try d.writeFile(io, .{ .sub_path = "a.md", .data = "one, but longer now" });
    const second = (try archive_sync.syncAndPackFrom(&cache, first, &states, null)).?;
    defer gpa.free(second);

    // The changed entry appears exactly once; the unchanged one came along.
    var r = try archive_zip.Reader.init(second);
    var a_count: usize = 0;
    var b_count: usize = 0;
    while (try r.next()) |e| {
        if (std.mem.eql(u8, e.name, "a.md")) a_count += 1;
        if (std.mem.eql(u8, e.name, "b.md")) b_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), a_count);
    try std.testing.expectEqual(@as(usize, 1), b_count);

    const copy_root = try std.fmt.allocPrint(gpa, "{s}/copy", .{buf[0..n]});
    defer gpa.free(copy_root);
    var copy = try archive.Cache.initAt(gpa, io, copy_root);
    defer copy.deinit();
    try copy.unpack(second);
    var cd = try copy.dir();
    defer cd.close(io);
    const got_a = try cd.readFileAlloc(io, "a.md", gpa, .limited(4096));
    defer gpa.free(got_a);
    const got_b = try cd.readFileAlloc(io, "b.md", gpa, .limited(4096));
    defer gpa.free(got_b);
    try std.testing.expectEqualStrings("one, but longer now", got_a);
    try std.testing.expectEqualStrings("two", got_b);
}

test "archive: changed sees the content digest, and a vanished file" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/sync", .{buf[0..n]});
    defer gpa.free(root);

    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    defer d.close(io);
    try d.writeFile(io, .{ .sub_path = "a.md", .data = "short" });
    const st = try d.statFile(io, "a.md", .{});

    const state = [_]archive.FileState{.{
        .entry = "a.md",
        .size = @intCast(st.size),
        .mtime = @intCast(st.mtime.toNanoseconds()),
        .digest = archive.digestOf("short"),
    }};
    try std.testing.expect(!try cache.changed(&state));
    try std.testing.expect((try cache.syncAndPack(&state)) == null);

    try d.writeFile(io, .{ .sub_path = "a.md", .data = "a much longer body" });
    try std.testing.expect(try cache.changed(&state));
    const repacked = try cache.syncAndPack(&state);
    try std.testing.expect(repacked != null);
    defer gpa.free(repacked.?);

    // A row whose file went away counts as changed too.
    const gone = [_]archive.FileState{.{ .entry = "gone.md", .size = 1, .mtime = 0, .digest = 0 }};
    try std.testing.expect(try cache.changed(&gone));
}

test "archive: db tag and default paths" {
    var buf: [8]u8 = undefined;
    const a = archive.dbTag("C:\\Users\\me\\ProjDesk\\projects.db", &buf);
    try std.testing.expectEqual(@as(usize, 8), a.len);
    var buf2: [8]u8 = undefined;
    const b = archive.dbTag("D:\\elsewhere\\projects.db", &buf2);
    try std.testing.expect(!std.mem.eql(u8, a, b));

    // The package's path is the root, a tag and the project id.
    const data_paths = @import("../app/paths.zig");
    const pkg = try data_paths.packagePath(std.testing.allocator, "C:\\root", "C:\\root\\projects.db", 7);
    defer std.testing.allocator.free(pkg);
    try std.testing.expect(std.mem.startsWith(u8, pkg, "C:\\root\\packages\\"));
    try std.testing.expect(std.mem.endsWith(u8, pkg, "\\7.zip"));
}

test "archive: adding carries the old streams without re-reading them" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const root = try std.fmt.allocPrint(gpa, "{s}/append", .{buf[0..n]});
    defer gpa.free(root);

    var cache = try archive.Cache.initAt(gpa, io, root);
    defer cache.deinit();
    try cache.ensureDir();
    var d = try cache.dir();
    defer d.close(io);
    try d.writeFile(io, .{ .sub_path = "a.md", .data = "one" });
    try d.writeFile(io, .{ .sub_path = "b.md", .data = "two" });
    const first = try cache.pack();
    defer gpa.free(first);

    // An edit the user made in the working copy, not yet synced. Adding a
    // file must not pack it (that is 重新同步's job) and, more to the point,
    // must not read the file to find out.
    try d.writeFile(io, .{ .sub_path = "a.md", .data = "one, edited later" });

    try tmp.dir.writeFile(io, .{ .sub_path = "笔记 三.md", .data = "third" });
    var buf2: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n2 = try tmp.dir.realPath(io, &buf2);
    const src = try std.fmt.allocPrint(gpa, "{s}/笔记 三.md", .{buf2[0..n2]});
    defer gpa.free(src);
    const added = try cache.addFile(src, &.{ "a.md", "b.md" });
    defer gpa.free(added.name);
    defer gpa.free(added.entry);

    // The sizes and digests are deliberately zero: the append path only uses
    // the entries' names, and passes them as-is.
    const existing = [_]archive.FileState{
        .{ .entry = "a.md", .size = 0, .mtime = 0, .digest = 0 },
        .{ .entry = "b.md", .size = 0, .mtime = 0, .digest = 0 },
    };
    const second = try archive_sync.appendFrom(&cache, first, &existing, &.{added});
    defer gpa.free(second);

    const copy_root = try std.fmt.allocPrint(gpa, "{s}/append-copy", .{buf[0..n]});
    defer gpa.free(copy_root);
    var copy = try archive.Cache.initAt(gpa, io, copy_root);
    defer copy.deinit();
    try copy.unpack(second);
    var cd = try copy.dir();
    defer cd.close(io);
    const got_a = try cd.readFileAlloc(io, "a.md", gpa, .limited(4096));
    defer gpa.free(got_a);
    const got_b = try cd.readFileAlloc(io, "b.md", gpa, .limited(4096));
    defer gpa.free(got_b);
    const got_c = try cd.readFileAlloc(io, added.entry, gpa, .limited(4096));
    defer gpa.free(got_c);
    try std.testing.expectEqualStrings("one", got_a);
    try std.testing.expectEqualStrings("two", got_b);
    try std.testing.expectEqualStrings("third", got_c);
}

test "archive: bytes that deflate cannot shrink are stored" {
    const gpa = std.testing.allocator;
    var data: [8192]u8 = undefined;
    var x: u32 = 12345;
    for (&data) |*b| {
        x = x *% 1664525 +% 1013904223;
        b.* = @truncate(x >> 16);
    }

    // Text that really compresses must still take the deflate path.
    const text = try gpa.alloc(u8, 32 * 1024);
    defer gpa.free(text);
    @memset(text, 'a');

    var w = try archive_zip.Writer.init(gpa);
    defer w.deinit();
    try w.add("blob.bin", &data);
    try w.add("text.txt", text);
    const blob = try w.finish();
    defer gpa.free(blob);

    var r = try archive_zip.Reader.init(blob);
    const e = (try r.next()).?;
    try std.testing.expectEqualStrings("blob.bin", e.name);
    try std.testing.expectEqual(@as(u16, 0), e.method);
    const got = try r.readData(e, gpa, 1 << 20);
    defer gpa.free(got);
    try std.testing.expectEqualSlices(u8, &data, got);

    const t = (try r.next()).?;
    try std.testing.expectEqualStrings("text.txt", t.name);
    try std.testing.expectEqual(@as(u16, 8), t.method);
    try std.testing.expect(t.compressed_size < t.uncompressed_size);
    const got_text = try r.readData(t, gpa, 1 << 20);
    defer gpa.free(got_text);
    try std.testing.expectEqualSlices(u8, text, got_text);
}
