//! One project's files: a ZIP beside the library (`src/files/package_src/data/store.zig` writes
//! it), plus the working copy they are unpacked into.
//!
//! Working copy: `<data root>\files\<db tag>\<project id>\`.
//! Every entry is a plain file name in that one folder (no nesting), which
//! is what makes `entry` safe to join and what the file list shows.
//!
//! New packages are ZIP (deflate per entry). Old tar.gz blobs are still read
//! as a fallback; the first repack after opening an old library writes ZIP.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zip = @import("archive_zip.zig");

pub const Error = error{
    /// The package would exceed `max_package_bytes`.
    PackageTooLarge,
    /// Not a valid ZIP (or old tar.gz), or an entry's name escapes the folder.
    CorruptPackage,
    OutOfMemory,
};

/// 256 MB, as the plan says; the packer reads the whole thing into memory.
pub const max_package_bytes: usize = 256 << 20;

/// The compressed stream's window: `flate` wants exactly this much.
const flate_window = std.compress.flate.max_window_len;

/// A SHA-256 in lowercase hex: 64 characters, no terminator.
pub const Sha256Hex = [64]u8;

/// The file's content hash, as the file panel shows it.
pub fn sha256Of(bytes: []const u8) Sha256Hex {
    var raw: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &raw, .{});
    return std.fmt.bytesToHex(raw, .lower);
}

pub const Added = struct {
    /// The file's own name.
    name: []const u8,
    /// Its name inside the package, unique (`名称 (2).md`).
    entry: []const u8,
    size: i64,
    /// Nanoseconds since the epoch. Kept for the file list; the digest below
    /// is what decides whether the package is stale.
    mtime: i64,
    /// Wyhash of the bytes written into the working copy. Cheap, and the
    /// comparison `重新同步` makes on every file.
    digest: i64,
    /// SHA-256 of the same bytes, for the file panel: what a person checks a
    /// download or a shared copy against.
    sha256: Sha256Hex = @splat('0'),
};

/// What a file says on disk, in the units the `files` table records.
pub const Stamp = struct {
    size: i64,
    mtime: i64,
    digest: i64,
    sha256: Sha256Hex,
};

/// A project's working copy: the folder the package is packed from and
/// unpacked into.
pub const Cache = struct {
    gpa: Allocator,
    io: Io,
    root: []u8,
    /// The most a package may hold: packing refuses to grow past it, and
    /// unpacking refuses to expand past it (a compressible blob could
    /// otherwise make the app allocate until it dies).
    limit: usize = max_package_bytes,

    /// `<cache_root>/<db tag>/<project id>`; nothing is created until
    /// `ensureDir`.
    pub fn init(gpa: Allocator, io: Io, cache_root: []const u8, db_path: []const u8, project_id: i64) !Cache {
        var tag_buf: [8]u8 = undefined;
        const tag = dbTag(db_path, &tag_buf);
        const id_buf = try std.fmt.allocPrint(gpa, "{d}", .{project_id});
        defer gpa.free(id_buf);
        const root = try Io.Dir.path.join(gpa, &.{ cache_root, tag, id_buf });
        return .{ .gpa = gpa, .io = io, .root = root };
    }

    /// A working copy at an explicit folder (the tests' temp dirs).
    pub fn initAt(gpa: Allocator, io: Io, root_path: []const u8) !Cache {
        return .{ .gpa = gpa, .io = io, .root = try gpa.dupe(u8, root_path) };
    }

    pub fn deinit(c: *Cache) void {
        c.gpa.free(c.root);
        c.* = undefined;
    }

    pub fn ensureDir(c: *Cache) !void {
        try Io.Dir.cwd().createDirPath(c.io, c.root);
    }

    pub fn dir(c: *Cache) !Io.Dir {
        return Io.Dir.cwd().openDir(c.io, c.root, .{ .iterate = true });
    }

    /// The full path of one entry, ready for `openWithSystem`. The entry is
    /// checked on the way in: a library made elsewhere can name an entry
    /// `..\..\x.bat`, and the path would be handed to the system to run.
    pub fn entryPath(c: *Cache, entry: []const u8) ![]u8 {
        if (!isSafeEntry(entry)) return error.CorruptPackage;
        const path = try Io.Dir.path.join(c.gpa, &.{ c.root, entry });
        if (!std.mem.startsWith(u8, path, c.root)) {
            c.gpa.free(path);
            return error.CorruptPackage;
        }
        return path;
    }

    /// One entry as it is on disk now: size, stamp, and the hash of its bytes.
    pub fn stamp(c: *Cache, entry: []const u8) !?Stamp {
        if (!isSafeEntry(entry)) return error.CorruptPackage;
        var d = try c.dir();
        defer d.close(c.io);
        const st = d.statFile(c.io, entry, .{}) catch |e| switch (e) {
            error.FileNotFound => return null,
            else => return e,
        };
        const bytes = d.readFileAlloc(c.io, entry, c.gpa, .limited(c.limit)) catch |e| switch (e) {
            error.FileNotFound => return null,
            else => return e,
        };
        defer c.gpa.free(bytes);
        return .{
            .size = @intCast(st.size),
            .mtime = @intCast(st.mtime.toNanoseconds()),
            .digest = digestOf(bytes),
            .sha256 = sha256Of(bytes),
        };
    }

    /// Packs every file in the working copy, in name order so the same folder
    /// always makes the same bytes.
    pub fn pack(c: *Cache) ![]u8 {
        c.ensureDir() catch |e| return e;
        var d = try c.dir();
        defer d.close(c.io);

        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |n| c.gpa.free(n);
            names.deinit(c.gpa);
        }
        var it = d.iterate();
        while (try it.next(c.io)) |entry| {
            if (entry.kind != .file) continue;
            try names.append(c.gpa, try c.gpa.dupe(u8, entry.name));
        }
        std.mem.sort([]u8, names.items, {}, lessThan);

        var zw = try zip.Writer.init(c.gpa);
        defer zw.deinit();
        var total: usize = 0;
        for (names.items) |name| {
            const data = try d.readFileAlloc(c.io, name, c.gpa, .limited(max_package_bytes));
            defer c.gpa.free(data);
            total += data.len;
            if (total > max_package_bytes) return error.PackageTooLarge;
            try zw.add(name, data);
        }
        return zw.finish();
    }

    /// Writes every entry of `blob` into the working copy.
    /// Two limits: an entry that would land outside the folder is refused, and
    /// the bytes written must stay under `limit` (a 65 KB blob can otherwise
    /// expand to gigabytes). A file already in the folder is left alone — the
    /// same copy skips, a different one gets a fresh name — because the
    /// working copy may hold an edit the user made after unpacking.
    pub fn unpack(c: *Cache, blob: []const u8) !void {
        if (zip.isZip(blob)) return c.unpackZip(blob);
        return c.unpackTar(blob);
    }

    /// The pre-ZIP format, read so an existing library keeps opening. New
    /// packs never write this.
    fn unpackTar(c: *Cache, blob: []const u8) !void {
        if (blob.len < 2 or blob[0] != 0x1f or blob[1] != 0x8b) return error.CorruptPackage;
        try c.ensureDir();
        var d = try c.dir();
        defer d.close(c.io);

        var in: Io.Reader = .fixed(blob);
        var dec_buf: [flate_window]u8 = undefined;
        var dec = std.compress.flate.Decompress.init(&in, .gzip, &dec_buf);
        var name_buf: [Io.Dir.max_path_bytes]u8 = undefined;
        var link_buf: [Io.Dir.max_path_bytes]u8 = undefined;
        var it: std.tar.Iterator = .init(&dec.reader, .{
            .file_name_buffer = &name_buf,
            .link_name_buffer = &link_buf,
        });
        var written: usize = 0;
        while (it.next() catch return error.CorruptPackage) |file| {
            if (file.kind != .file) continue;
            if (!isSafeEntry(file.name)) return error.CorruptPackage;
            var content: Io.Writer.Allocating = try .initCapacity(c.gpa, 4096);
            defer content.deinit();
            it.streamRemaining(file, &content.writer) catch return error.CorruptPackage;
            const bytes = content.written();
            written += bytes.len;
            if (written > c.limit) return error.PackageTooLarge;

            const target = try freeName(c.gpa, d, c.io, file.name, bytes);
            defer if (target.ptr != file.name.ptr) c.gpa.free(target);
            try d.writeFile(c.io, .{ .sub_path = target, .data = bytes });
        }
    }

    /// Makes sure the working copy is there: unpacks when the folder is
    /// missing or empty, otherwise leaves the files alone.
    pub fn restore(c: *Cache, blob: []const u8) !void {
        c.ensureDir() catch |e| return e;
        var d = try c.dir();
        defer d.close(c.io);
        var it = d.iterate();
        while (try it.next(c.io)) |entry| {
            if (entry.kind == .file) return;
        }
        try c.unpack(blob);
    }

    /// Unpacks whatever the package holds and the folder does not: a folder
    /// left half-full by an interrupted unpack is filled in rather than
    /// skipped for good. Entries already there are not touched.
    pub fn restoreMissing(c: *Cache, blob: []const u8) !void {
        if (zip.isZip(blob)) return c.restoreMissingZip(blob);
        return c.restoreMissingTar(blob);
    }

    /// The pre-ZIP format, read so an existing library keeps opening.
    fn restoreMissingTar(c: *Cache, blob: []const u8) !void {
        if (blob.len < 2 or blob[0] != 0x1f or blob[1] != 0x8b) return error.CorruptPackage;
        try c.ensureDir();
        var d = try c.dir();
        defer d.close(c.io);

        var in: Io.Reader = .fixed(blob);
        var dec_buf: [flate_window]u8 = undefined;
        var dec = std.compress.flate.Decompress.init(&in, .gzip, &dec_buf);
        var name_buf: [Io.Dir.max_path_bytes]u8 = undefined;
        var link_buf: [Io.Dir.max_path_bytes]u8 = undefined;
        var it: std.tar.Iterator = .init(&dec.reader, .{
            .file_name_buffer = &name_buf,
            .link_name_buffer = &link_buf,
        });
        var written: usize = 0;
        while (it.next() catch return error.CorruptPackage) |file| {
            if (file.kind != .file) continue;
            if (!isSafeEntry(file.name)) return error.CorruptPackage;
            if (d.statFile(c.io, file.name, .{})) |_| {
                // There already: the user may have changed it, so leave it.
                // The iterator seeks past this entry by itself.
                continue;
            } else |e| switch (e) {
                error.FileNotFound => {},
                else => return e,
            }
            var content: Io.Writer.Allocating = try .initCapacity(c.gpa, 4096);
            defer content.deinit();
            it.streamRemaining(file, &content.writer) catch return error.CorruptPackage;
            const bytes = content.written();
            written += bytes.len;
            if (written > c.limit) return error.PackageTooLarge;
            try d.writeFile(c.io, .{ .sub_path = file.name, .data = bytes });
        }
    }

    fn unpackZip(c: *Cache, blob: []const u8) !void {
        var r = try zip.Reader.init(blob);
        try c.ensureDir();
        var d = try c.dir();
        defer d.close(c.io);

        var written: usize = 0;
        while (try r.next()) |e| {
            if (!isSafeEntry(e.name)) return error.CorruptPackage;
            const bytes = try r.readData(e, c.gpa, c.limit);
            defer c.gpa.free(bytes);
            written += bytes.len;
            if (written > c.limit) return error.PackageTooLarge;
            const target = try freeName(c.gpa, d, c.io, e.name, bytes);
            defer if (target.ptr != e.name.ptr) c.gpa.free(target);
            try d.writeFile(c.io, .{ .sub_path = target, .data = bytes });
        }
    }

    fn restoreMissingZip(c: *Cache, blob: []const u8) !void {
        var r = try zip.Reader.init(blob);
        try c.ensureDir();
        var d = try c.dir();
        defer d.close(c.io);

        var written: usize = 0;
        while (try r.next()) |e| {
            if (!isSafeEntry(e.name)) return error.CorruptPackage;
            if (d.statFile(c.io, e.name, .{})) |_| {
                // There already: the user may have changed it, so leave it.
                continue;
            } else |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            }
            const bytes = try r.readData(e, c.gpa, c.limit);
            defer c.gpa.free(bytes);
            written += bytes.len;
            if (written > c.limit) return error.PackageTooLarge;
            try d.writeFile(c.io, .{ .sub_path = e.name, .data = bytes });
        }
    }

    /// Copies `src_path` into the working copy under a name no other entry
    /// uses, and reports what the database row needs. `taken` are the entries
    /// the project already has (the folder's own files are checked too).
    pub fn addFile(c: *Cache, src_path: []const u8, taken: []const []const u8) !Added {
        try c.ensureDir();
        const src = try Io.Dir.cwd().openFile(c.io, src_path, .{});
        defer src.close(c.io);
        const stat = try src.stat(c.io);
        if (stat.size > c.limit) return error.PackageTooLarge;
        const base = Io.Dir.path.basename(src_path);
        if (base.len == 0 or !isSafeEntry(base)) return error.CorruptPackage;

        var d = try c.dir();
        defer d.close(c.io);
        const entry = try uniqueName(c.gpa, d, c.io, base, taken);
        errdefer c.gpa.free(entry);

        const bytes = blk: {
            var buf: [4096]u8 = undefined;
            var r = src.readerStreaming(c.io, &buf);
            break :blk r.interface.allocRemaining(c.gpa, .limited(max_package_bytes)) catch |e| switch (e) {
                error.StreamTooLong => return error.PackageTooLarge,
                error.OutOfMemory => return error.OutOfMemory,
                else => return e,
            };
        };
        defer c.gpa.free(bytes);
        try d.writeFile(c.io, .{ .sub_path = entry, .data = bytes });
        // The row describes the copy in the working copy, not the file it came
        // from: writing it gives it a stat of its own, and `sync` compares
        // against what is on disk here.
        const copy = try d.statFile(c.io, entry, .{});
        return .{
            .name = try c.gpa.dupe(u8, base),
            .entry = entry,
            .size = @intCast(copy.size),
            .mtime = @intCast(copy.mtime.toNanoseconds()),
            .digest = digestOf(bytes),
            .sha256 = sha256Of(bytes),
        };
    }

    /// Writes `bytes` as a new entry under `name`, and reports what the row
    /// needs. A name already taken gets ` (2)` beside it.
    pub fn addBytes(c: *Cache, name: []const u8, bytes: []const u8, taken: []const []const u8) !Added {
        if (bytes.len > c.limit) return error.PackageTooLarge;
        const entry = try c.entryFor(name, taken);
        errdefer c.gpa.free(entry);
        var d = try c.dir();
        defer d.close(c.io);
        try d.writeFile(c.io, .{ .sub_path = entry, .data = bytes });
        const copy = try d.statFile(c.io, entry, .{});
        return .{
            .name = try c.gpa.dupe(u8, Io.Dir.path.basename(name)),
            .entry = entry,
            .size = @intCast(copy.size),
            .mtime = @intCast(copy.mtime.toNanoseconds()),
            .digest = digestOf(bytes),
            .sha256 = sha256Of(bytes),
        };
    }

    /// The entry name `name` would take here: itself, or ` (2)` beside it.
    pub fn entryFor(c: *Cache, name: []const u8, taken: []const []const u8) ![]u8 {
        try c.ensureDir();
        const base = Io.Dir.path.basename(name);
        if (base.len == 0 or !isSafeEntry(base)) return error.CorruptPackage;
        var d = try c.dir();
        defer d.close(c.io);
        return uniqueName(c.gpa, d, c.io, base, taken);
    }

    /// Renames one entry of the working copy. A missing source is an error.
    pub fn renameInCopy(c: *Cache, from: []const u8, to: []const u8) !void {
        if (!isSafeEntry(from) or !isSafeEntry(to)) return error.CorruptPackage;
        var d = try c.dir();
        defer d.close(c.io);
        try Io.Dir.rename(d, from, d, to, c.io);
    }

    /// Deletes one entry from the working copy (a missing file is fine).
    pub fn remove(c: *Cache, entry: []const u8) !void {
        if (!isSafeEntry(entry)) return error.CorruptPackage;
        var d = try c.dir();
        defer d.close(c.io);
        d.deleteFile(c.io, entry) catch |e| switch (e) {
            error.FileNotFound => {},
            else => return e,
        };
    }

    /// Whether any entry's size or modification time differs from what the
    /// database recorded — the check that decides whether to repack. A file
    /// that has disappeared counts as changed.
    pub fn sync(c: *Cache, files: []const FileState) !bool {
        return c.changed(files);
    }

    /// `sync`, then a fresh package: `null` when nothing changed.
    pub fn syncAndPack(c: *Cache, files: []const FileState) !?[]u8 {
        if (!try c.changed(files)) return null;
        return try c.pack();
    }

    /// The per-file half of `sync`: are these rows still true on disk?
    pub fn changed(c: *Cache, files: []const FileState) !bool {
        var d = try c.dir();
        defer d.close(c.io);
        for (files) |f| {
            if (try changedEntry(c, d, f)) return true;
        }
        return false;
    }

    pub fn changedEntry(c: *Cache, d: Io.Dir, f: FileState) !bool {
        if (!isSafeEntry(f.entry)) return error.CorruptPackage;
        const st = d.statFile(c.io, f.entry, .{}) catch |e| switch (e) {
            error.FileNotFound => return true,
            else => return e,
        };
        if (@as(i64, @intCast(st.size)) != f.size) return true;
        // The bytes decide. A timestamp cannot: Windows defers a file's
        // stamp while a handle is open, so an edit made a moment ago looks
        // unchanged and 重新同步 would skip the pack.
        if (f.digest != 0) {
            const now = (try c.stamp(f.entry)) orelse return true;
            if (now.digest != f.digest) return true;
            return false;
        }
        // Recorded before digests existed: fall back to the stamp.
        if (@as(i64, @intCast(st.mtime.toNanoseconds())) != f.mtime) return true;
        return false;
    }
};

/// Opens `path` (an absolute path, a working-copy entry e.g.) with whatever
/// program the system has for it: `ShellExecuteW` reads the wide string
/// itself, so spaces and Chinese names need no quoting.
///
/// The app itself opens files through `nanoui.shell.openPath` (one handler,
/// no second copy of the system's plumbing); this stays for a build without
/// nanoui, and for the link guard in `src/tests/src/files/archive.zig`.
pub fn openWithSystem(gpa: Allocator, path: []const u8) !void {
    if (comptime builtin.os.tag != .windows) return error.Unsupported;
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, path);
    defer gpa.free(wide);
    const verb = try std.unicode.utf8ToUtf16LeAllocZ(gpa, "open");
    defer gpa.free(verb);
    const rc = ShellExecuteW(null, verb.ptr, wide.ptr, null, null, sw_shownormal);
    // ShellExecuteW answers with a value above 32 on success.
    if (rc <= 32) return error.OpenFailed;
}

/// What `changed` compares against: the columns of `model.FileRef` its
/// decision needs, so the archive module need not import the model.
pub const FileState = struct {
    entry: []const u8,
    size: i64,
    mtime: i64,
    digest: i64,
};

/// The hash `changed` compares: the file's bytes, cheap enough to take while
/// `pack` is reading them anyway.
pub fn digestOf(bytes: []const u8) i64 {
    return @bitCast(std.hash.Wyhash.hash(0, bytes));
}

// shell32 exports the wide-string form under this name; a bare `shellExecute`
// does not exist, so declaring it that way links fine until someone calls it.
extern "shell32" fn ShellExecuteW(
    hwnd: ?*anyopaque,
    verb: [*:0]const u16,
    file: [*:0]const u16,
    params: ?[*:0]const u16,
    dir: ?[*:0]const u16,
    show: c_int,
) callconv(.winapi) isize;

/// `SW_SHOWNORMAL`: the window opens at its own size and place.
const sw_shownormal: c_int = 1;

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// An entry name is one path component and a name Windows can hold: no
/// separators, no drive colon, no `..`, no trailing dot or space (Windows
/// drops them, so `a.` and `a` are one file), and no device name (`CON`,
/// `NUL`, `COM1`…). Anything else would either escape the folder or be
/// unwritable on one of the systems the app runs on.
pub fn isSafeEntry(name: []const u8) bool {
    if (name.len == 0 or name.len > Io.Dir.max_name_bytes) return false;
    if (name[0] == '/' or name[0] == '\\') return false;
    if (std.mem.indexOfAny(u8, name, "/\\:") != null) return false;
    if (std.mem.indexOf(u8, name, "..") != null) return false;
    for (name) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    if (name[name.len - 1] == '.' or name[name.len - 1] == ' ') return false;
    return !isReservedName(name);
}

/// `CON`, `NUL`, `COM1`…`COM9`, `LPT1`…`LPT9`, with or without an extension.
fn isReservedName(name: []const u8) bool {
    const stem = if (std.mem.indexOfScalar(u8, name, '.')) |i| name[0..i] else name;
    if (stem.len == 0 or stem.len > 7) return false;
    var up: [7]u8 = undefined;
    for (stem, 0..) |ch, i| up[i] = std.ascii.toUpper(ch);
    const s = up[0..stem.len];
    for ([_][]const u8{ "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$" }) |r| {
        if (std.mem.eql(u8, s, r)) return true;
    }
    if (s.len == 4 and (std.mem.startsWith(u8, s, "COM") or std.mem.startsWith(u8, s, "LPT")))
        return s[3] >= '1' and s[3] <= '9';
    return false;
}

/// The name to write `bytes` under: `base` when nothing is there, `base`
/// itself when the copy there holds the very same bytes (so a repeated unpack
/// changes nothing), and `stem (2).ext` when it holds anything else.
fn freeName(gpa: Allocator, d: Io.Dir, io: Io, base: []const u8, bytes: []const u8) ![]const u8 {
    if (d.statFile(io, base, .{})) |have| {
        // The same name and the same bytes is the same file: leave it. A
        // rewrite of the same length is a different file, so it gets a new
        // name rather than being overwritten under the user.
        if (have.size == bytes.len) {
            if (d.readFileAlloc(io, base, gpa, .limited(max_package_bytes))) |old| {
                defer gpa.free(old);
                if (std.mem.eql(u8, old, bytes)) return base;
            } else |_| {}
        }
        return uniqueName(gpa, d, io, base, &.{});
    } else |e| switch (e) {
        error.FileNotFound => return base,
        else => return e,
    }
}

/// `base`, or `stem (2).ext`, `stem (3).ext`, … whichever the folder and
/// `taken` leave free.
fn uniqueName(gpa: Allocator, d: Io.Dir, io: Io, base: []const u8, taken: []const []const u8) ![]u8 {
    if (try isFree(gpa, d, io, base, taken)) return gpa.dupe(u8, base);
    const dot = std.mem.lastIndexOfScalar(u8, base, '.');
    const stem = if (dot) |i| base[0..i] else base;
    const ext = if (dot) |i| base[i..] else "";
    var n: usize = 2;
    while (n < 1000) : (n += 1) {
        const candidate = try std.fmt.allocPrint(gpa, "{s} ({d}){s}", .{ stem, n, ext });
        if (try isFree(gpa, d, io, candidate, taken)) return candidate;
        gpa.free(candidate);
    }
    return error.PackageTooLarge;
}

fn isFree(gpa: Allocator, d: Io.Dir, io: Io, name: []const u8, taken: []const []const u8) !bool {
    _ = gpa;
    for (taken) |t| {
        if (std.mem.eql(u8, t, name)) return false;
    }
    if (d.statFile(io, name, .{})) |_| {
        return false;
    } else |e| switch (e) {
        error.FileNotFound => return true,
        else => return e,
    }
}

/// A short, stable folder name for a database file: the low 32 bits of its
/// path's hash, so two projects.db in different folders never share a
/// working copy.
pub fn dbTag(db_path: []const u8, buf: *[8]u8) []const u8 {
    const h: u32 = @truncate(std.hash.Wyhash.hash(0, db_path));
    const digits = "0123456789abcdef";
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        const shift: u5 = @intCast((7 - i) * 4);
        buf[i] = digits[(h >> shift) & 0xf];
    }
    return buf[0..8];
}

// The two roots, the database's path inside one, and the package's path are
// `src/app/paths.zig`'s business: an archive only knows a working copy.
