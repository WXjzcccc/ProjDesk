//! A small ZIP reader/writer for the project package.
//!
//! The package is one BLOB in SQLite, not a file on disk: std.zip's iterator
//! wants a seekable file, so this module reads the central directory straight
//! from memory. The writer deflates each entry separately at the fastest
//! level, which keeps a file update from re-reading the whole archive.
//!
//! Only the two methods the app writes are accepted: store and deflate.
const std = @import("std");
const Io = std.Io;
const flate = std.compress.flate;

pub const Error = error{
    CorruptPackage,
    PackageTooLarge,
    OutOfMemory,
};

const flate_window = flate.max_window_len;

const EntryMeta = struct {
    name: []u8,
    method: u16,
    crc: u32,
    compressed_size: u32,
    uncompressed_size: u32,
    offset: u32,
};

pub const Writer = struct {
    gpa: std.mem.Allocator,
    out: Io.Writer.Allocating,
    entries: std.ArrayList(EntryMeta) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Writer {
        return initCapacity(gpa, 8192);
    }

    /// `init` with the output buffer sized up front. Appending to a large
    /// package knows it is about to hold the old bytes plus the new entry;
    /// reserving once keeps the writer from growing (and copying itself)
    /// over and over.
    pub fn initCapacity(gpa: std.mem.Allocator, capacity: usize) !Writer {
        return .{ .gpa = gpa, .out = try .initCapacity(gpa, capacity) };
    }

    pub fn deinit(w: *Writer) void {
        for (w.entries.items) |e| w.gpa.free(e.name);
        w.entries.deinit(w.gpa);
        w.out.deinit();
    }

    /// Adds one file. The same name is never written twice: callers get a
    /// fresh archive, so a changed file is simply not carried over from the
    /// old one (the delete-then-add half of an update).
    pub fn add(w: *Writer, name: []const u8, data: []const u8) !void {
        if (name.len > std.math.maxInt(u16)) return error.CorruptPackage;
        if (data.len > std.math.maxInt(u32)) return error.PackageTooLarge;
        const crc = std.hash.Crc32.hash(data);

        var compressed: Io.Writer.Allocating = try .initCapacity(w.gpa, @max(64, data.len / 2));
        defer compressed.deinit();
        var buf: [flate_window]u8 = undefined;
        var comp = try flate.Compress.init(&compressed.writer, &buf, .raw, .fastest);
        try comp.writer.writeAll(data);
        try comp.finish();
        const payload = compressed.written();
        if (payload.len > std.math.maxInt(u32)) return error.PackageTooLarge;

        // Bytes that already compressed — an APK, a JPEG, a ZIP — do not get
        // smaller, and deflate only adds a wrapper. Store them as they are;
        // the extraction path reads both methods the same way.
        if (payload.len >= data.len) {
            try w.addCompressed(name, 0, crc, data, data.len);
            return;
        }
        try w.addCompressed(name, 8, crc, payload, data.len);
    }

    /// Adds an entry whose compressed bytes already exist: the incremental
    /// update keeps every unchanged file's stream instead of recompressing
    /// it. The caller has checked the method and the sizes.
    pub fn addCompressed(w: *Writer, name: []const u8, method: u16, crc: u32, payload: []const u8, uncompressed_size: usize) !void {
        if (name.len > std.math.maxInt(u16)) return error.CorruptPackage;
        if (payload.len > std.math.maxInt(u32) or uncompressed_size > std.math.maxInt(u32))
            return error.PackageTooLarge;
        if (method != 0 and method != 8) return error.CorruptPackage;
        const offset: u32 = @intCast(w.out.written().len);
        try putLocal(&w.out.writer, name, method, payload.len, uncompressed_size, crc);
        try w.out.writer.writeAll(name);
        try w.out.writer.writeAll(payload);
        try w.entries.append(w.gpa, .{
            .name = try w.gpa.dupe(u8, name),
            .method = method,
            .crc = crc,
            .compressed_size = @intCast(payload.len),
            .uncompressed_size = @intCast(uncompressed_size),
            .offset = offset,
        });
    }

    /// Writes the central directory and the end record, then hands back the
    /// finished blob. The writer is empty afterwards; deinit is still safe.
    pub fn finish(w: *Writer) ![]u8 {
        if (w.entries.items.len > std.math.maxInt(u16)) return error.PackageTooLarge;
        const cd_offset: u32 = @intCast(w.out.written().len);
        for (w.entries.items) |e| try putCentral(&w.out.writer, e);
        const cd_size: u32 = @intCast(w.out.written().len - cd_offset);
        try putEnd(&w.out.writer, w.entries.items.len, cd_size, cd_offset);
        const blob = try w.out.toOwnedSlice();
        for (w.entries.items) |e| w.gpa.free(e.name);
        w.entries.clearRetainingCapacity();
        return blob;
    }
};

pub const Reader = struct {
    blob: []const u8,
    cd_offset: usize,
    cd_cursor: usize,
    count: usize,
    index: usize = 0,

    pub const Entry = struct {
        name: []const u8,
        /// The central directory's general-purpose flags. Bit 11 says the name
        /// is UTF-8; packages written before schema 8 leave it clear.
        flags: u16,
        method: u16,
        crc: u32,
        data_offset: usize,
        compressed_size: usize,
        uncompressed_size: usize,
    };

    pub fn init(blob: []const u8) !Reader {
        // std.zip's findBuffer has a mismatched error set in this Zig
        // release; the end record is fixed-size at the tail, so read it
        // directly (the app never writes a ZIP comment).
        const pos = std.mem.findLast(u8, blob, &std.zip.end_record_sig) orelse return error.CorruptPackage;
        if (pos + 22 > blob.len) return error.CorruptPackage;
        if (read16(blob, pos + 4) != 0 or read16(blob, pos + 6) != 0) return error.CorruptPackage;
        const count = read16(blob, pos + 10);
        const cd_size = read32(blob, pos + 12);
        const cd_offset = read32(blob, pos + 16);
        const comment_len = read16(blob, pos + 20);
        if (pos + 22 + comment_len != blob.len) return error.CorruptPackage;
        if (count == std.math.maxInt(u16) or cd_size == std.math.maxInt(u32) or cd_offset == std.math.maxInt(u32))
            return error.CorruptPackage;
        if (cd_offset > blob.len or cd_size > blob.len - cd_offset) return error.CorruptPackage;
        return .{
            .blob = blob,
            .cd_offset = cd_offset,
            .cd_cursor = cd_offset,
            .count = count,
        };
    }

    pub fn next(r: *Reader) !?Entry {
        if (r.index >= r.count) return null;
        const off = r.cd_cursor;
        if (off + 46 > r.blob.len) return error.CorruptPackage;
        if (!std.mem.eql(u8, r.blob[off..][0..4], &std.zip.central_file_header_sig)) return error.CorruptPackage;
        const flags = read16(r.blob, off + 8);
        const method = read16(r.blob, off + 10);
        const crc = read32(r.blob, off + 16);
        const compressed_size = read32(r.blob, off + 20);
        const uncompressed_size = read32(r.blob, off + 24);
        const name_len = read16(r.blob, off + 28);
        const extra_len = read16(r.blob, off + 30);
        const comment_len = read16(r.blob, off + 32);
        const local_off = read32(r.blob, off + 42);
        if (flags & 0x0001 != 0) return error.CorruptPackage; // encrypted
        if (compressed_size == std.math.maxInt(u32) or uncompressed_size == std.math.maxInt(u32) or local_off == std.math.maxInt(u32))
            return error.CorruptPackage; // zip64: not written by this app
        const next_cursor = off + 46 + name_len + extra_len + comment_len;
        if (next_cursor > r.blob.len) return error.CorruptPackage;
        const name = r.blob[off + 46 .. off + 46 + name_len];

        if (local_off + 30 > r.blob.len) return error.CorruptPackage;
        if (!std.mem.eql(u8, r.blob[local_off..][0..4], &std.zip.local_file_header_sig)) return error.CorruptPackage;
        const local_name_len = read16(r.blob, local_off + 26);
        const local_extra_len = read16(r.blob, local_off + 28);
        const data_offset = local_off + 30 + local_name_len + local_extra_len;
        if (data_offset > r.blob.len or compressed_size > r.blob.len - data_offset) return error.CorruptPackage;

        r.cd_cursor = next_cursor;
        r.index += 1;
        return .{
            .name = name,
            .flags = flags,
            .method = method,
            .crc = crc,
            .data_offset = data_offset,
            .compressed_size = compressed_size,
            .uncompressed_size = uncompressed_size,
        };
    }

    /// The entry's bytes as they are stored in the archive (deflate stream or
    /// stored data). Used to carry unchanged entries into a new package
    /// without decompressing and recompressing them.
    pub fn compressed(r: *const Reader, e: Entry) []const u8 {
        return r.blob[e.data_offset .. e.data_offset + e.compressed_size];
    }

    /// Decompresses one entry into a fresh buffer. The caller frees it.
    pub fn readData(r: *Reader, e: Entry, gpa: std.mem.Allocator, limit: usize) ![]u8 {
        if (e.uncompressed_size > limit) return error.PackageTooLarge;
        const payload = r.blob[e.data_offset .. e.data_offset + e.compressed_size];
        if (e.method == 0) {
            if (payload.len != e.uncompressed_size) return error.CorruptPackage;
            const out = try gpa.dupe(u8, payload);
            if (std.hash.Crc32.hash(out) != e.crc) {
                gpa.free(out);
                return error.CorruptPackage;
            }
            return out;
        }
        if (e.method != 8) return error.CorruptPackage;
        var in: Io.Reader = .fixed(payload);
        var dec_buf: [flate_window]u8 = undefined;
        var dec = flate.Decompress.init(&in, .raw, &dec_buf);
        var out: Io.Writer.Allocating = try .initCapacity(gpa, @max(64, e.uncompressed_size));
        errdefer out.deinit();
        _ = dec.reader.streamRemaining(&out.writer) catch return error.CorruptPackage;
        if (out.written().len != e.uncompressed_size) return error.CorruptPackage;
        if (std.hash.Crc32.hash(out.written()) != e.crc) return error.CorruptPackage;
        return out.toOwnedSlice();
    }
};

pub fn isZip(blob: []const u8) bool {
    if (blob.len < 4) return false;
    return std.mem.eql(u8, blob[0..4], &std.zip.local_file_header_sig) or
        std.mem.eql(u8, blob[0..4], &std.zip.end_record_sig);
}

fn read16(b: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, b[at..][0..2], .little);
}

fn read32(b: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, b[at..][0..4], .little);
}

fn put16(w: *Io.Writer, v: u16) !void {
    var b: [2]u8 = undefined;
    std.mem.writeInt(u16, &b, v, .little);
    try w.writeAll(&b);
}

fn put32(w: *Io.Writer, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try w.writeAll(&b);
}

/// General purpose bit 11: the entry's name is UTF-8, not CP437. Windows'
/// own extractor and 7-Zip read a name without it as the DOS code page, which
/// is how a Chinese file name comes out as mojibake. Only names that need it
/// get the flag, so an ASCII package stays byte-identical.
const utf8_flag: u16 = 0x0800;

pub fn needsUtf8(name: []const u8) bool {
    for (name) |ch| if (ch >= 0x80) return true;
    return false;
}

fn nameFlags(name: []const u8) u16 {
    return if (needsUtf8(name)) utf8_flag else 0;
}

fn putLocal(w: *Io.Writer, name: []const u8, method: u16, compressed: usize, uncompressed: usize, crc: u32) !void {
    try w.writeAll(&std.zip.local_file_header_sig);
    try put16(w, 20); // version needed: 2.0
    try put16(w, nameFlags(name)); // flags: UTF-8 names, no descriptor
    try put16(w, method);
    try put16(w, 0); // DOS time
    try put16(w, 0); // DOS date
    try put32(w, crc);
    try put32(w, @intCast(compressed));
    try put32(w, @intCast(uncompressed));
    try put16(w, @intCast(name.len));
    try put16(w, 0); // extra
}

fn putCentral(w: *Io.Writer, e: EntryMeta) !void {
    try w.writeAll(&std.zip.central_file_header_sig);
    try put16(w, 20); // version made by
    try put16(w, 20); // version needed
    try put16(w, nameFlags(e.name)); // flags: UTF-8 names
    try put16(w, e.method);
    try put16(w, 0);
    try put16(w, 0);
    try put32(w, e.crc);
    try put32(w, e.compressed_size);
    try put32(w, e.uncompressed_size);
    try put16(w, @intCast(e.name.len));
    try put16(w, 0); // extra
    try put16(w, 0); // comment
    try put16(w, 0); // disk
    try put16(w, 0); // internal attributes
    try put32(w, 0); // external attributes
    try put32(w, e.offset);
    try w.writeAll(e.name);
}

/// The same archive with every entry's UTF-8 flag cleared: what the app wrote
/// before schema 8, for the test that repairs such a package.
pub fn clearUtf8Flags(gpa: std.mem.Allocator, blob: []const u8) ![]u8 {
    var out = try gpa.dupe(u8, blob);
    errdefer gpa.free(out);
    // The central directory is the only place the flag bytes live; walk it
    // and clear the bit in both the central and the local header.
    const pos = std.mem.findLast(u8, out, &std.zip.end_record_sig) orelse return error.CorruptPackage;
    const count = read16(out, pos + 10);
    var off = read32(out, pos + 16);
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (!std.mem.eql(u8, out[off..][0..4], &std.zip.central_file_header_sig)) return error.CorruptPackage;
        const flags = read16(out, off + 8);
        const name_len = read16(out, off + 28);
        const extra_len = read16(out, off + 30);
        const comment_len = read16(out, off + 32);
        std.mem.writeInt(u16, out[off + 8 ..][0..2], flags & ~@as(u16, 0x0800), .little);
        const local_off = read32(out, off + 42);
        const local_flags = read16(out, local_off + 6);
        std.mem.writeInt(u16, out[local_off + 6 ..][0..2], local_flags & ~@as(u16, 0x0800), .little);
        off += 46 + name_len + extra_len + comment_len;
    }
    return out;
}

fn putEnd(w: *Io.Writer, count: usize, cd_size: u32, cd_offset: u32) !void {
    try w.writeAll(&std.zip.end_record_sig);
    try put16(w, 0);
    try put16(w, 0);
    try put16(w, @intCast(count));
    try put16(w, @intCast(count));
    try put32(w, cd_size);
    try put32(w, cd_offset);
    try put16(w, 0);
}
