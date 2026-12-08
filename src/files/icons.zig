//! The system's icon for a file, cached by extension. Windows asks the shell
//! (SHGetFileInfoW) and reads the HICON's pixels; elsewhere the cards draw a
//! generic document mark instead.
const std = @import("std");
const builtin = @import("builtin");

pub const Icon = struct {
    bgra: []u8,
    width: u32,
    height: u32,
};

pub const Cache = struct {
    map: std.StringHashMapUnmanaged(Icon) = .empty,

    pub fn deinit(self: *Cache, gpa: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            gpa.free(e.key_ptr.*);
            gpa.free(e.value_ptr.bgra);
        }
        self.map.deinit(gpa);
    }

    /// The icon for `name`'s extension, loaded once. Null when the platform
    /// has no shell icon (or a test: the generic mark is deterministic).
    pub fn get(self: *Cache, gpa: std.mem.Allocator, name: []const u8) ?*const Icon {
        if (comptime builtin.os.tag != .windows) return null;
        var buf: [24]u8 = undefined;
        const ext = extension(name, &buf);
        if (self.map.getPtr(ext)) |p| return p;
        const icon = load(gpa, ext) catch return null;
        const key = gpa.dupe(u8, ext) catch {
            gpa.free(icon.bgra);
            return null;
        };
        self.map.put(gpa, key, icon) catch {
            gpa.free(key);
            gpa.free(icon.bgra);
            return null;
        };
        return self.map.getPtr(key);
    }
};

/// `.md` for `notes/plan.MD`, lowercase, or "" when there is no suffix.
pub fn extension(name: []const u8, buf: *[24]u8) []const u8 {
    const slash = std.mem.lastIndexOfAny(u8, name, "/\\") orelse 0;
    const dot = std.mem.lastIndexOfScalar(u8, name[slash..], '.') orelse return "";
    const raw = name[slash + dot ..];
    if (raw.len < 2) return "";
    const n = @min(raw.len, buf.len);
    for (raw[0..n], 0..) |ch, i| buf[i] = std.ascii.toLower(ch);
    return buf[0..n];
}

fn load(gpa: std.mem.Allocator, ext: []const u8) !Icon {
    if (comptime builtin.os.tag == .windows) return loadWindows(gpa, ext);
    return error.Unsupported;
}

fn loadWindows(gpa: std.mem.Allocator, ext: []const u8) !Icon {
    const win = struct {
        const SHFILEINFOW = extern struct {
            hIcon: ?*anyopaque = null,
            iIcon: i32 = 0,
            dwAttributes: u32 = 0,
            szDisplayName: [260]u16 = @splat(0),
            szTypeName: [80]u16 = @splat(0),
        };
        const ICONINFO = extern struct {
            fIcon: i32,
            xHotspot: u32,
            yHotspot: u32,
            hbmMask: ?*anyopaque,
            hbmColor: ?*anyopaque,
        };
        const BITMAP = extern struct {
            bmType: i32,
            bmWidth: i32,
            bmHeight: i32,
            bmWidthBytes: i32,
            bmPlanes: u16,
            bmBitsPixel: u16,
            bmBits: ?*anyopaque,
        };
        const BITMAPINFOHEADER = extern struct {
            biSize: u32 = @sizeOf(BITMAPINFOHEADER),
            biWidth: i32,
            biHeight: i32,
            biPlanes: u16 = 1,
            biBitCount: u16,
            biCompression: u32 = 0,
            biSizeImage: u32 = 0,
            biXPelsPerMeter: i32 = 0,
            biYPelsPerMeter: i32 = 0,
            biClrUsed: u32 = 0,
            biClrImportant: u32 = 0,
        };
        const RGBQUAD = extern struct { blue: u8, green: u8, red: u8, reserved: u8 };
        const BITMAPINFO = extern struct {
            header: BITMAPINFOHEADER,
            colors: [2]RGBQUAD = .{ .{ .blue = 0, .green = 0, .red = 0, .reserved = 0 }, .{ .blue = 255, .green = 255, .red = 255, .reserved = 0 } },
        };
        extern "shell32" fn SHGetFileInfoW(path: [*:0]const u16, attributes: u32, info: *SHFILEINFOW, size: u32, flags: u32) callconv(.winapi) usize;
        extern "user32" fn DestroyIcon(icon: *anyopaque) callconv(.winapi) i32;
        extern "user32" fn GetIconInfo(icon: *anyopaque, info: *ICONINFO) callconv(.winapi) i32;
        extern "user32" fn GetDC(hwnd: ?*anyopaque) callconv(.winapi) ?*anyopaque;
        extern "user32" fn ReleaseDC(hwnd: ?*anyopaque, dc: *anyopaque) callconv(.winapi) i32;
        extern "gdi32" fn GetObjectW(obj: *anyopaque, size: i32, out: *anyopaque) callconv(.winapi) i32;
        extern "gdi32" fn GetDIBits(dc: ?*anyopaque, bmp: *anyopaque, start: u32, lines: u32, bits: ?*anyopaque, info: *const BITMAPINFO, usage: u32) callconv(.winapi) i32;
        extern "gdi32" fn DeleteObject(obj: *anyopaque) callconv(.winapi) i32;
        const SHGFI_ICON = 0x000000100;
        const SHGFI_USEFILEATTRIBUTES = 0x000000010;
        const FILE_ATTRIBUTE_NORMAL = 0x00000080;
    };

    var path_buf: [64]u16 = undefined;
    const ext_utf8 = if (ext.len == 0) ".txt" else ext;
    const ext_wide = std.unicode.utf8ToUtf16LeAlloc(gpa, ext_utf8) catch return error.Unsupported;
    defer gpa.free(ext_wide);
    if (ext_wide.len + 2 > path_buf.len) return error.Unsupported;
    path_buf[0] = 'x';
    @memcpy(path_buf[1..][0..ext_wide.len], ext_wide);
    path_buf[1 + ext_wide.len] = 0;
    var info: win.SHFILEINFOW = .{};
    const ok = win.SHGetFileInfoW(@ptrCast(&path_buf), win.FILE_ATTRIBUTE_NORMAL, &info, @sizeOf(win.SHFILEINFOW), win.SHGFI_ICON | win.SHGFI_USEFILEATTRIBUTES);
    if (ok == 0 or info.hIcon == null) return error.Unsupported;
    const icon = info.hIcon.?;
    defer _ = win.DestroyIcon(icon);

    var ii: win.ICONINFO = undefined;
    if (win.GetIconInfo(icon, &ii) == 0) return error.Unsupported;
    defer {
        if (ii.hbmMask) |m| _ = win.DeleteObject(m);
        if (ii.hbmColor) |c| _ = win.DeleteObject(c);
    }
    const hbm = ii.hbmColor orelse return error.Unsupported;
    var bm: win.BITMAP = undefined;
    if (win.GetObjectW(hbm, @sizeOf(win.BITMAP), &bm) == 0) return error.Unsupported;
    const w: u32 = @intCast(@max(bm.bmWidth, 1));
    const h: u32 = @intCast(@max(bm.bmHeight, 1));
    if (w > 512 or h > 512) return error.Unsupported;
    const dc = win.GetDC(null) orelse return error.Unsupported;
    defer _ = win.ReleaseDC(null, dc);

    const n = @as(usize, w) * h;
    const color = try gpa.alloc(u8, n * 4);
    defer gpa.free(color);
    var bi = win.BITMAPINFO{ .header = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biBitCount = 32,
    } };
    if (win.GetDIBits(dc, hbm, 0, h, color.ptr, &bi, 0) == 0) return error.Unsupported;

    const mask_stride = ((@as(usize, w) + 31) / 32) * 4;
    const mask = try gpa.alloc(u8, mask_stride * h);
    defer gpa.free(mask);
    @memset(mask, 0);
    var mask_bi = win.BITMAPINFO{ .header = .{
        .biWidth = @intCast(w),
        .biHeight = -@as(i32, @intCast(h)),
        .biBitCount = 1,
    } };
    var have_mask = false;
    if (ii.hbmMask) |m| {
        if (win.GetDIBits(dc, m, 0, h, mask.ptr, &mask_bi, 0) != 0) have_mask = true;
    }

    // BGRA out, premultiplied as the image cache expects.
    const out = try gpa.alloc(u8, n * 4);
    errdefer gpa.free(out);
    var any_alpha = false;
    for (0..n) |i| if (color[i * 4 + 3] != 0) {
        any_alpha = true;
        break;
    };
    for (0..n) |i| {
        const p = color[i * 4 ..][0..4];
        var a = p[3];
        if (have_mask) {
            const x = i % w;
            const y = i / w;
            const bit = (mask[y * mask_stride + x / 8] >> @intCast(7 - (x % 8))) & 1;
            if (bit == 1) a = 0 else if (!any_alpha) a = 255;
        } else if (!any_alpha) a = 255;
        const o = out[i * 4 ..][0..4];
        o[0] = @intCast(@as(u32, p[0]) * a / 255);
        o[1] = @intCast(@as(u32, p[1]) * a / 255);
        o[2] = @intCast(@as(u32, p[2]) * a / 255);
        o[3] = a;
    }
    return .{ .bgra = out, .width = w, .height = h };
}
