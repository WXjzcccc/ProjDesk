//! Incremental package updates: take the old ZIP, carry every unchanged
//! entry's compressed stream as-is, drop the entries whose file changed, and
//! append those files from the working copy. A tar.gz or damaged package
//! falls back to a full repack.
const std = @import("std");
const archive = @import("archive.zig");
const zip = @import("archive_zip.zig");

/// One file as the working copy has it now, taken while the sync reads it so
/// the `files` rows can be brought up to date without a second pass over
/// every file.
pub const StampRow = struct {
    /// Borrows the `FileState.entry` the caller passed in.
    entry: []const u8,
    stamp: archive.Stamp,
};

/// The fresh package, or null when no entry changed. `stamps` (when given)
/// receives the state of every file that was read; the caller frees it.
pub fn syncAndPackFrom(
    c: *archive.Cache,
    old: []const u8,
    files: []const archive.FileState,
    stamps: ?*std.ArrayList(StampRow),
) !?[]u8 {
    // The ZIP path checks each entry once, keeping the stamp it takes: asking
    // `changed` first would hash every file twice.
    if (zip.isZip(old)) {
        return zipReplace(c, old, files, stamps) catch blk: {
            // A damaged package is rebuilt whole; nothing was stamped.
            if (stamps) |out| out.clearRetainingCapacity();
            break :blk try c.pack();
        };
    }
    var changed = false;
    for (files) |f| {
        const now = (try c.stamp(f.entry)) orelse {
            changed = true;
            continue;
        };
        if (stamps) |out| try out.append(c.gpa, .{ .entry = f.entry, .stamp = now });
        changed = changed or differs(f, now);
    }
    if (!changed) return null;
    return try c.pack();
}

fn differs(f: archive.FileState, now: archive.Stamp) bool {
    if (now.size != f.size) return true;
    // The bytes decide when a digest is known: Windows defers a file's stamp
    // while a handle is open, so an edit made a moment ago looks unchanged.
    if (f.digest != 0) return now.digest != f.digest;
    return now.mtime != f.mtime;
}

fn zipReplace(
    c: *archive.Cache,
    old: []const u8,
    files: []const archive.FileState,
    stamps: ?*std.ArrayList(StampRow),
) !?[]u8 {
    var r = try zip.Reader.init(old);
    var known: std.StringHashMap(void) = .init(c.gpa);
    defer known.deinit();
    var changed: std.StringHashMap(void) = .init(c.gpa);
    defer changed.deinit();
    var d = try c.dir();
    defer d.close(c.io);
    for (files) |f| {
        if (!archive.isSafeEntry(f.entry)) return error.CorruptPackage;
        try known.put(f.entry, {});
        const now = try c.stamp(f.entry);
        if (now) |stamp| {
            if (stamps) |out| try out.append(c.gpa, .{ .entry = f.entry, .stamp = stamp });
            if (differs(f, stamp)) try changed.put(f.entry, {});
        } else {
            // The working copy lost the file; the append below reports it.
            try changed.put(f.entry, {});
        }
    }

    if (changed.count() == 0) {
        // Nothing in the working copy moved. A complete old ZIP needs no
        // rewrite at all; a missing/orphan entry still gets repaired below.
        //
        // "Complete" also means the names are flagged as UTF-8: a package
        // written before schema 8 has Chinese names with the flag clear, and
        // Windows' own extractor reads those as CP437 — mojibake on the
        // desktop. Such a package is rewritten once, even though no file
        // changed, so the next extraction is right.
        var complete = true;
        var kept: usize = 0;
        while (try r.next()) |e| {
            if (!known.contains(e.name)) complete = false else kept += 1;
            if (zip.needsUtf8(e.name) and e.flags & 0x0800 == 0) complete = false;
        }
        if (complete and kept == known.count()) return null;
        r = try zip.Reader.init(old);
    }

    var zw = try zip.Writer.init(c.gpa);
    defer zw.deinit();
    var seen: std.StringHashMap(void) = .init(c.gpa);
    defer seen.deinit();
    var total: usize = 0;
    while (try r.next()) |e| {
        if (!archive.isSafeEntry(e.name)) return error.CorruptPackage;
        // Orphans (a row deleted from the project) and changed entries are
        // left out: a ZIP cannot have two live entries with one name.
        if (!known.contains(e.name) or changed.contains(e.name)) continue;
        total += e.uncompressed_size;
        if (total > c.limit) return error.PackageTooLarge;
        try zw.addCompressed(e.name, e.method, e.crc, r.compressed(e), e.uncompressed_size);
        try seen.put(e.name, {});
    }
    for (files) |f| {
        if (seen.contains(f.entry) and !changed.contains(f.entry)) continue;
        const data = try d.readFileAlloc(c.io, f.entry, c.gpa, .limited(c.limit));
        defer c.gpa.free(data);
        total += data.len;
        if (total > c.limit) return error.PackageTooLarge;
        try zw.add(f.entry, data);
    }
    return try zw.finish();
}

/// `old` without the entries named in `drop`; null when it named none.
/// Every surviving entry keeps its compressed stream, so dropping a file
/// node costs a copy of the package, not a recompression of every file.
pub fn withoutEntries(
    gpa: std.mem.Allocator,
    old: []const u8,
    drop: []const []const u8,
    limit: usize,
) !?[]u8 {
    if (!zip.isZip(old)) return null;
    var skip: std.StringHashMap(void) = .init(gpa);
    defer skip.deinit();
    for (drop) |name| try skip.put(name, {});

    var probe = try zip.Reader.init(old);
    var found = false;
    while (try probe.next()) |e| {
        if (skip.contains(e.name)) found = true;
    }
    if (!found) return null;

    var r = try zip.Reader.init(old);
    var zw = try zip.Writer.init(gpa);
    defer zw.deinit();
    var total: usize = 0;
    while (try r.next()) |e| {
        if (skip.contains(e.name)) continue;
        total += e.uncompressed_size;
        if (total > limit) return error.PackageTooLarge;
        try zw.addCompressed(e.name, e.method, e.crc, r.compressed(e), e.uncompressed_size);
    }
    return try zw.finish();
}

/// The old archive with `addeds` appended: every existing entry keeps its
/// compressed stream and is **not** re-read or re-hashed, so adding one file
/// to a project with a large attachment costs the new file, not the whole
/// project. Entries the project no longer has are left out, and an entry the
/// old ZIP lost is rebuilt from the working copy. A missing or damaged
/// package, or one from before ZIP, is rebuilt whole by `c.pack`.
///
/// `重新同步` remains the button that finds edits made to existing files in
/// the working copy; adding a file does not scan for them.
pub fn appendFrom(
    c: *archive.Cache,
    old: []const u8,
    existing: []const archive.FileState,
    addeds: []const archive.Added,
) ![]u8 {
    if (!zip.isZip(old)) return c.pack();
    return appendZip(c, old, existing, addeds) catch try c.pack();
}

fn appendZip(
    c: *archive.Cache,
    old: []const u8,
    existing: []const archive.FileState,
    addeds: []const archive.Added,
) ![]u8 {
    var keep: std.StringHashMap(void) = .init(c.gpa);
    defer keep.deinit();
    for (existing) |f| try keep.put(f.entry, {});
    var fresh: std.StringHashMap(void) = .init(c.gpa);
    defer fresh.deinit();
    for (addeds) |a| try fresh.put(a.entry, {});

    var r = try zip.Reader.init(old);
    var d = try c.dir();
    defer d.close(c.io);
    // The new package holds the old bytes plus the appended files (normally
    // about half their size once deflated). Size the output once instead of
    // reallocating it entry by entry.
    var want: usize = old.len;
    for (addeds) |a| {
        if (a.size <= 0) continue;
        want +|= @as(usize, @intCast(a.size)) / 2;
    }
    var zw = try zip.Writer.initCapacity(c.gpa, @min(want, c.limit));
    defer zw.deinit();
    var seen: std.StringHashMap(void) = .init(c.gpa);
    defer seen.deinit();
    var total: usize = 0;
    while (try r.next()) |e| {
        if (!archive.isSafeEntry(e.name)) return error.CorruptPackage;
        // An orphan (row deleted but stream left behind) or an entry being
        // replaced by one of the new files is not carried over.
        if (!keep.contains(e.name) or fresh.contains(e.name)) continue;
        total += e.uncompressed_size;
        if (total > c.limit) return error.PackageTooLarge;
        try zw.addCompressed(e.name, e.method, e.crc, r.compressed(e), e.uncompressed_size);
        try seen.put(e.name, {});
    }
    // A row whose stream the old package lost is rebuilt from the copy on
    // disk, so adding does not quietly drop it.
    for (existing) |f| {
        if (seen.contains(f.entry) or fresh.contains(f.entry)) continue;
        const data = d.readFileAlloc(c.io, f.entry, c.gpa, .limited(c.limit)) catch continue;
        defer c.gpa.free(data);
        total += data.len;
        if (total > c.limit) return error.PackageTooLarge;
        try zw.add(f.entry, data);
    }
    for (addeds) |a| {
        const data = try d.readFileAlloc(c.io, a.entry, c.gpa, .limited(c.limit));
        defer c.gpa.free(data);
        total += data.len;
        if (total > c.limit) return error.PackageTooLarge;
        try zw.add(a.entry, data);
    }
    return try zw.finish();
}
