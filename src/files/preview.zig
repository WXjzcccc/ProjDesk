//! What the preview panel shows for a file node: a picture (its encoded
//! bytes, decoded by nanoui when they are on screen) or a text file, read
//! from the project's working copy. Nothing here outlives the panel: the
//! bytes are freed when it closes, so previewing a file does not raise what
//! the window keeps.
//!
//! Anything over `max_bytes` is not read at all: the panel would hold a copy
//! only to show a fraction of it, and a file that big is better opened in the
//! program that owns it.
const std = @import("std");
const file_icons = @import("icons.zig");

pub const Kind = enum { image, text, other };

/// The most a preview reads, and the line past which `打开` takes over.
pub const max_bytes: usize = 5 << 20;

/// How many lines of a text file the panel lays out (one text box each). A
/// longer file says so under the last one.
pub const max_lines: usize = 400;

/// The widest a single line is drawn before it is cut: one 10 000 byte line
/// would be a paragraph, not a line.
pub const max_line_bytes: usize = 2000;

/// One open preview: what it shows and what to say when it cannot.
pub const Preview = struct {
    /// The node and file row this was opened for.
    node_id: i64 = 0,
    file_id: i64 = 0,
    /// The file's own name (owned).
    name: []u8 = &.{},
    /// Encoded picture, or the file itself for text (owned).
    data: []u8 = &.{},
    kind: Kind = .other,
    /// The size the row records, for the header.
    size: i64 = 0,
    /// Why there is nothing to show (owned).
    reason: []u8 = &.{},
    /// The bytes are still being read: the panel shows a spinner, not a file.
    loading: bool = false,
    /// The picture's zoom as a multiple of "fitted to the panel": 1 is the
    /// whole picture at its largest size that fits, 2 twice that.
    ///
    /// The picture itself is drawn once, at its fitted size, and this scales
    /// that drawing after layout (`Style.scale`): nanoui decodes a picture at
    /// the size of the image box before scaling and keeps it by that size, so
    /// the wheel changes what is on screen without asking for a new decode —
    /// the stutter at small sizes was one decode of the whole source a notch.
    zoom: f32 = 1,
    /// How far the picture has been dragged from the middle, in points.
    pan: [2]f32 = .{ 0, 0 },
    /// A turn in radians, and the two mirrors: what the picture's own
    /// transform adds to the zoom. They are drawn, not re-decoded.
    rotation: f32 = 0,
    mirror_h: bool = false,
    mirror_v: bool = false,
    dragging: bool = false,
    drag_last: [2]f32 = .{ 0, 0 },
    /// Text's size multiplier (the same bar zooms it).
    text_zoom: f32 = 1,
    /// The allocator `name`, `data` and `reason` came from: the window's for a
    /// preview made inline, the worker's page allocator for one read off the
    /// window's thread.
    gpa: std.mem.Allocator = std.heap.page_allocator,

    pub fn deinit(p: *Preview) void {
        if (p.name.len > 0) p.gpa.free(p.name);
        if (p.data.len > 0) p.gpa.free(p.data);
        if (p.reason.len > 0) p.gpa.free(p.reason);
        p.* = .{};
    }

    /// What to say instead of the file.
    pub fn why(p: *const Preview) []const u8 {
        if (p.reason.len > 0) return p.reason;
        return if (p.kind == .text) "空文件" else "这个文件不能预览";
    }
};
const picture_exts = [_][]const u8{
    "png", "jpg", "jpeg", "gif", "bmp", "webp", "ico", "tif", "tiff", "avif",
};

const text_exts = [_][]const u8{
    "md",    "markdown", "txt", "text",  "log",    "json",       "jsonc", "yaml", "yml",
    "toml",  "ini",      "cfg", "conf",  "csv",    "tsv",        "xml",   "html", "htm",
    "css",   "js",       "mjs", "cjs",   "ts",     "tsx",        "jsx",   "zig",  "zon",
    "c",     "h",        "cc",  "cpp",   "hpp",    "rs",         "go",    "py",   "rb",
    "sh",    "bash",     "zsh", "ps1",   "bat",    "cmd",        "sql",   "svg",  "diff",
    "patch", "make",     "mk",  "cmake", "gradle", "properties", "env",   "lock",
};

/// A file's kind from its name. Anything else is guessed from the bytes when
/// it is read (a `LICENSE` or a `Makefile` has no extension).
pub fn kindOf(name: []const u8) Kind {
    var buf: [24]u8 = undefined;
    const ext = file_icons.extension(name, &buf);
    if (ext.len < 2) return .other;
    const bare = ext[1..];
    for (picture_exts) |e| if (std.mem.eql(u8, bare, e)) return .image;
    for (text_exts) |e| if (std.mem.eql(u8, bare, e)) return .text;
    return .other;
}

/// The panel's one word for a kind.
pub fn kindLabel(kind: Kind) []const u8 {
    return switch (kind) {
        .image => "图片",
        .text => "文本",
        .other => "文件",
    };
}

/// Reads `path` as a preview of `f`. Never fails: what cannot be shown comes
/// back as a `reason`, with `data` empty.
pub fn read(gpa: std.mem.Allocator, io: std.Io, node_id: i64, file_id: i64, name: []const u8, size: i64, path: []const u8) Preview {
    var p: Preview = .{
        .node_id = node_id,
        .file_id = file_id,
        .name = gpa.dupe(u8, name) catch &.{},
        .size = size,
        .gpa = gpa,
    };
    const named = kindOf(name);
    const cap: usize = max_bytes;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(cap)) catch |e| {
        p.reason = reasonFor(gpa, e);
        return p;
    };
    // An extension nobody listed: text if it reads as text, otherwise a file
    // the panel can only describe.
    p.kind = switch (named) {
        .other => if (looksLikeText(bytes)) .text else .other,
        else => named,
    };
    if (p.kind == .other) {
        gpa.free(bytes);
        p.reason = gpa.dupe(u8, "这个文件不是图片或文本，没有预览") catch &.{};
        return p;
    }
    p.data = bytes;
    return p;
}

fn reasonFor(gpa: std.mem.Allocator, e: anyerror) []u8 {
    // The panel refuses anything over `max_bytes` before it reads, so this is
    // the file growing between the check and the read, not a usual path.
    if (e != error.StreamTooLong) return gpa.dupe(u8, "这个文件读不出来") catch &.{};
    return gpa.dupe(u8, "文件变大了，没有预览") catch &.{};
}

/// Whether `bytes` read like a text file: no NUL, and valid UTF-8 (what the
/// text system can draw).
fn looksLikeText(bytes: []const u8) bool {
    if (std.mem.indexOfScalar(u8, bytes, 0) != null) return false;
    return std.unicode.utf8ValidateSlice(bytes);
}

test "file preview: a name says what can be shown" {
    try std.testing.expectEqual(Kind.image, kindOf("截图.PNG"));
    try std.testing.expectEqual(Kind.image, kindOf("a/b/photo.jpeg"));
    try std.testing.expectEqual(Kind.text, kindOf("画布交互规范.md"));
    try std.testing.expectEqual(Kind.text, kindOf("src/main.zig"));
    // No extension, and an extension nobody knows: the bytes decide.
    try std.testing.expectEqual(Kind.other, kindOf("LICENSE"));
    try std.testing.expectEqual(Kind.other, kindOf("archive.7z"));
    // A dot that is not an extension, and a name that is only a dot.
    try std.testing.expectEqual(Kind.other, kindOf(".hidden"));
}

test "file preview: bytes decide when the name does not" {
    try std.testing.expect(looksLikeText("first line\n第二行\n"));
    try std.testing.expect(!looksLikeText("\x00\x01binary"));
    // Invalid UTF-8 is not text: the panel draws glyphs, not bytes.
    try std.testing.expect(!looksLikeText(&.{ 0xff, 0xfe, 'a' }));
}
