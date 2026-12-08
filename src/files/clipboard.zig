//! The image on the system's clipboard, as a PNG file.
//!
//! Windows puts a bitmap there in a few shapes: a PNG one app wrote (kept as
//! it is), or a DIB — a header and the pixels, usually 32 bits a pixel with
//! the alpha byte either meaningful (a Snipping Tool capture) or zero (a
//! Print Screen capture). A DIB becomes a PNG here, with the alpha the header
//! claims and none when it claims none, so the pasted file is an ordinary
//! image every view of the app can draw.
//!
//! The PNG is written with *stored* deflate blocks: a screenshot is already
//! packed, compressing it again would spend the click's time to save a few
//! percent, and a stored stream needs no compressor at all.
const std = @import("std");
const builtin = @import("builtin");

/// A pasted picture larger than this is refused rather than copied into the
/// project: the package ceiling is 256 MB and a screenshot is a few.
pub const max_bytes: usize = 64 << 20;

/// A bitmap with more pixels than this is refused: a version 5 header can
/// claim any size, and turning one into a PNG costs four bytes a pixel twice.
pub const max_pixels: u64 = 32 << 20;

const cf_dib = 8;
const cf_dibv5 = 17;

pub fn readPng(gpa: std.mem.Allocator) ?[]u8 {
    if (comptime builtin.os.tag != .windows) return null;
    // A test must not read the machine's clipboard: it is a person's.
    if (comptime builtin.is_test) return null;
    if (win.OpenClipboard(null) == 0) return null;
    defer _ = win.CloseClipboard();
    // A PNG someone else wrote: it already carries its alpha and colour.
    const png_format = win.RegisterClipboardFormatW(std.unicode.utf8ToUtf16LeStringLiteral("PNG"));
    if (png_format != 0) {
        if (copyAll(gpa, png_format)) |png| {
            if (isPng(png)) return png;
            gpa.free(png);
        }
    }
    // A plain bitmap, or the version 5 header (which names its alpha mask).
    const mem = win.GetClipboardData(cf_dib) orelse win.GetClipboardData(cf_dibv5) orelse return null;
    const bytes = lockBytes(mem) orelse return null;
    return encodeDib(gpa, bytes);
}

fn copyAll(gpa: std.mem.Allocator, format: u32) ?[]u8 {
    const mem = win.GetClipboardData(format) orelse return null;
    const bytes = lockBytes(mem) orelse return null;
    return gpa.dupe(u8, bytes) catch null;
}

fn lockBytes(mem: *anyopaque) ?[]const u8 {
    const size = win.GlobalSize(mem);
    if (size == 0 or size > max_bytes) return null;
    const p = win.GlobalLock(mem) orelse return null;
    defer _ = win.GlobalUnlock(mem);
    return @as([*]const u8, @ptrCast(p))[0..size];
}

fn isPng(bytes: []const u8) bool {
    return bytes.len > 8 and std.mem.eql(u8, bytes[0..8], png_signature);
}

pub const png_signature = "\x89PNG\r\n\x1a\n";

/// A DIB (a BITMAPINFOHEADER and its pixels, bottom-up unless the height is
/// negative) as a PNG, or null for a shape this does not read.
pub fn encodeDib(gpa: std.mem.Allocator, dib: []const u8) ?[]u8 {
    if (dib.len < 40) return null;
    // The header's own size: a version 5 header is 124 bytes and its pixels
    // start after it, not after the 40 every version shares.
    const header = le32(dib, 0);
    if (header < 40 or header > 256) return null;
    const w = le32(dib, 4);
    const raw_h = le32(dib, 8);
    const bpp = le16(dib, 14);
    const method = le32(dib, 16);
    if (w == 0 or w > 16384 or raw_h == 0) return null;
    const width: i64 = @intCast(w);
    const height: i64 = @intCast(raw_h);
    const top_down = height < 0;
    const rows: i64 = if (top_down) -height else height;
    if (rows > 16384) return null;
    if (bpp != 24 and bpp != 32) return null;
    // 0: plain RGB; 3: the masks after the header, which screenshots use.
    if (method != 0 and method != 3) return null;
    if (method == 3) {
        if (bpp != 32 or dib.len < 52) return null;
        if (le32(dib, 40) != 0x00FF0000 or le32(dib, 44) != 0x0000FF00 or le32(dib, 48) != 0x000000FF) return null;
    }
    const stride: usize = @intCast(@divTrunc(width * bpp + 31, 32) * 4);
    const need: usize = stride * @as(usize, @intCast(rows));
    // A 40-byte header's colour masks sit between it and the pixels.
    const pixel_at: usize = if (method == 3 and header == 40) 52 else header;
    if (dib.len < pixel_at + need) return null;

    const wu: u32 = @intCast(width);
    const hu: u32 = @intCast(rows);
    if (@as(u64, wu) * @as(u64, hu) > max_pixels) return null;
    const pixels = dib[pixel_at..][0..need];
    const rgba = gpa.alloc(u8, @as(usize, wu) * hu * 4) catch return null;
    defer gpa.free(rgba);

    // A 32-bit DIB's fourth byte is alpha only when something wrote one: a
    // Print Screen capture leaves it zero, which would paste a blank picture.
    var any_alpha = false;
    if (bpp == 32) {
        var i: usize = 3;
        while (i < pixels.len) : (i += 4) {
            if (pixels[i] != 0) {
                any_alpha = true;
                break;
            }
        }
    }
    const step: usize = bpp / 8;
    for (0..hu) |y| {
        const src_y = if (top_down) y else hu - 1 - y;
        const row = pixels[src_y * stride ..];
        for (0..wu) |x| {
            const s = row[x * step ..][0..step];
            const d = (y * @as(usize, wu) + x) * 4;
            rgba[d + 0] = s[2];
            rgba[d + 1] = s[1];
            rgba[d + 2] = s[0];
            rgba[d + 3] = if (bpp == 32 and any_alpha) s[3] else 255;
        }
    }
    return encodePng(gpa, wu, hu, rgba);
}

/// A PNG of `width` × `height` RGBA pixels, top row first.
pub fn encodePng(gpa: std.mem.Allocator, width: u32, height: u32, rgba: []const u8) ?[]u8 {
    if (width == 0 or height == 0 or rgba.len < @as(usize, width) * height * 4) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    out.appendSlice(gpa, png_signature) catch return null;
    // IHDR: 8 bits a channel, colour type 6 (RGBA), no interlace.
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8;
    ihdr[9] = 6;
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    chunk(&out, gpa, "IHDR", &ihdr) catch return null;

    // The pixels, one filter byte a row: filter 0 (none), so the stream is
    // what a reader can check without decoding anything.
    const row = @as(usize, width) * 4;
    const raw = gpa.alloc(u8, @as(usize, height) * (row + 1)) catch return null;
    defer gpa.free(raw);
    for (0..height) |y| {
        raw[y * (row + 1)] = 0;
        @memcpy(raw[y * (row + 1) + 1 ..][0..row], rgba[y * row ..][0..row]);
    }
    // The compressed stream is a chunk's payload, not the file's: an IDAT
    // header and its length carry it.
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    zlibStored(&idat, gpa, raw) catch return null;
    chunk(&out, gpa, "IDAT", idat.items) catch return null;
    chunk(&out, gpa, "IEND", "") catch return null;
    return out.toOwnedSlice(gpa) catch null;
}

fn chunk(out: *std.ArrayList(u8), gpa: std.mem.Allocator, kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(data.len), .big);
    try out.appendSlice(gpa, &len);
    const at = out.items.len;
    try out.appendSlice(gpa, kind);
    try out.appendSlice(gpa, data);
    var crc: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc, std.hash.Crc32.hash(out.items[at..]), .big);
    try out.appendSlice(gpa, &crc);
}

/// A zlib stream of stored deflate blocks: no compression, only framing, so
/// a pasted screenshot costs its own size and nothing more.
fn zlibStored(out: *std.ArrayList(u8), gpa: std.mem.Allocator, raw: []const u8) !void {
    try out.appendSlice(gpa, &.{ 0x78, 0x01 });
    var at: usize = 0;
    while (true) {
        const n = @min(raw.len - at, 0xFFFF);
        const last = at + n == raw.len;
        try out.append(gpa, if (last) 1 else 0);
        var len: [2]u8 = undefined;
        std.mem.writeInt(u16, &len, @intCast(n), .little);
        try out.appendSlice(gpa, &len);
        var nlen: [2]u8 = undefined;
        std.mem.writeInt(u16, &nlen, @intCast(~@as(u16, @intCast(n))), .little);
        try out.appendSlice(gpa, &nlen);
        try out.appendSlice(gpa, raw[at..][0..n]);
        at += n;
        if (last) break;
    }
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Adler32.permute(1, raw), .big);
    try out.appendSlice(gpa, &sum);
}

fn le32(d: []const u8, at: usize) u32 {
    return std.mem.readInt(u32, d[at..][0..4], .little);
}

fn le16(d: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, d[at..][0..2], .little);
}

const win = struct {
    extern "user32" fn OpenClipboard(owner: ?*anyopaque) callconv(.winapi) i32;
    extern "user32" fn CloseClipboard() callconv(.winapi) i32;
    extern "user32" fn GetClipboardData(format: u32) callconv(.winapi) ?*anyopaque;
    extern "user32" fn RegisterClipboardFormatW(name: [*:0]const u16) callconv(.winapi) u32;
    extern "kernel32" fn GlobalLock(mem: *anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalUnlock(mem: *anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn GlobalSize(mem: *anyopaque) callconv(.winapi) usize;
};

test "clipboard image: a 32-bit DIB becomes a PNG the decoders can read" {
    // Two pixels a side: bottom row blue and green, top row red and white.
    var dib: [40 + 2 * 8]u8 = @splat(0);
    std.mem.writeInt(u32, dib[0..4], 40, .little);
    std.mem.writeInt(i32, dib[4..8], 2, .little);
    std.mem.writeInt(i32, dib[8..12], 2, .little);
    std.mem.writeInt(u16, dib[12..14], 1, .little);
    std.mem.writeInt(u16, dib[14..16], 32, .little);
    // Bottom-up: the first row in the file is the picture's last.
    const rows = [_][8]u8{
        .{ 255, 0, 0, 255, 0, 255, 0, 255 }, // blue, green
        .{ 0, 0, 255, 255, 255, 255, 255, 255 }, // red, white
    };
    for (rows, 0..) |r, i| @memcpy(dib[40 + i * 8 ..][0..8], &r);

    const png = encodeDib(std.testing.allocator, &dib) orelse return error.NoPng;
    defer std.testing.allocator.free(png);
    try std.testing.expect(std.mem.startsWith(u8, png, png_signature));
    // The width and height in IHDR, big-endian, right after the signature.
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, png[16..20], .big));
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, png[20..24], .big));
    // Every chunk carries its name and a CRC over name and data: IHDR, one
    // IDAT, IEND, and nothing else.
    var at: usize = png_signature.len;
    var kinds: [3][]const u8 = .{ "", "", "" };
    var count: usize = 0;
    while (at + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[at..][0..4], .big);
        const body = at + 8;
        const crc = std.mem.readInt(u32, png[body + len ..][0..4], .big);
        try std.testing.expectEqual(std.hash.Crc32.hash(png[at + 4 .. body + len]), crc);
        if (count < kinds.len) kinds[count] = png[at + 4 ..][0..4];
        count += 1;
        at = body + len + 4;
    }
    try std.testing.expectEqual(png.len, at);
    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expectEqualStrings("IHDR", kinds[0]);
    try std.testing.expectEqualStrings("IDAT", kinds[1]);
    try std.testing.expectEqualStrings("IEND", kinds[2]);
}
