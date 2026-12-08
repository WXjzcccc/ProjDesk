//! Edits to the files a project holds: a picture from the clipboard pasted
//! in as a new file node, and a file renamed where it lives.
//!
//! Split from `src/app/files.zig` (attachments, syncing, opening): both modules
//! write the same working copy and package, and this is the half that starts
//! from something the user has rather than from a path on disk.
const std = @import("std");
const model = @import("../data/model.zig");
const schema = @import("../data/schema.zig");
const archive = @import("../files/archive.zig");
const archive_sync = @import("../files/archive_sync.zig");
const package_store = @import("../files/package_store.zig");
const clipboard_image = @import("../files/clipboard.zig");
const app_files = @import("files.zig");
const app = @import("state.zig");
const State = app.State;

/// Bytes rather than a path: a picture from the clipboard becomes a file
/// node without ever touching the user's disk.
pub fn attachBytes(s: *State, node_id: i64, name: []const u8, bytes: []const u8) usize {
    if (s.readOnly()) {
        s.groupIsReadOnly();
        return 0;
    }
    const parent_id = app_files.parentFor(s, node_id) orelse return 0;
    const parent = s.doc.findNode(parent_id) orelse return 0;
    const st = s.db() orelse {
        s.fail();
        return 0;
    };
    var taken = std.ArrayList([]const u8).empty;
    defer taken.deinit(s.gpa);
    for (s.doc.files.items) |f| taken.append(s.gpa, f.entry) catch {};
    var c = app_files.cache(s) orelse {
        s.fail();
        return 0;
    };
    defer c.deinit();
    const added = c.addBytes(name, bytes, taken.items) catch |e| {
        s.setToast(switch (e) {
            error.PackageTooLarge => "图片太大，没有粘贴",
            else => "粘贴失败",
        });
        return 0;
    };
    defer {
        s.gpa.free(added.name);
        s.gpa.free(added.entry);
    }
    return app_files.commitAdds(s, st, parent, &c, &.{added});
}

/// `Ctrl+V`: a picture on the clipboard becomes a file node under the
/// selection, named for the moment it was pasted.
pub fn pasteImage(s: *State) bool {
    if (s.readOnly()) {
        s.groupIsReadOnly();
        return false;
    }
    const node_id = s.selection orelse {
        s.setToast("先选中一个节点");
        return false;
    };
    if (s.doc.findNode(node_id) == null) return false;
    const png = clipboard_image.readPng(s.gpa) orelse {
        s.setToast("剪贴板里没有图片");
        return false;
    };
    defer s.gpa.free(png);
    var clock_buf: [24]u8 = undefined;
    const clock = model.stampForName(&clock_buf, s.io);
    var name_buf: [96]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "截图 {s}.png", .{clock}) catch "截图.png";
    return attachBytes(s, node_id, name, png) > 0;
}

/// `重命名`: a file node's title is its file's name, so the working copy, the
/// package and the row all move together. A name that collides becomes
/// ` (2)` beside the old one, exactly as adding a file does.
pub fn renameFile(s: *State, f: model.FileRef, title: []const u8) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const name = cleanName(s, title) orelse {
        s.setToast("文件名只能用普通字符，且不能为空");
        return;
    };
    defer s.gpa.free(name);
    if (std.mem.eql(u8, name, f.name)) return;
    const st = s.db() orelse return s.failure();
    // The same name in another case is the same file on Windows: rename it
    // rather than asking for a free entry, which would answer " (2)".
    const recase = std.ascii.eqlIgnoreCase(name, f.name);
    var taken = std.ArrayList([]const u8).empty;
    defer taken.deinit(s.gpa);
    for (s.doc.files.items) |other| {
        if (other.id == f.id) continue;
        taken.append(s.gpa, other.entry) catch {};
    }
    // A cleared working copy would have nothing to rename: unpack what the
    // package holds first, as 打开 and 预览 do.
    const present = app_files.entryOnDisk(s, f) orelse return;
    s.gpa.free(present);
    var c = app_files.cache(s) orelse return s.fail();
    defer c.deinit();
    const entry = (if (recase) s.gpa.dupe(u8, name) else c.entryFor(name, taken.items)) catch {
        s.setToast("文件名不合法");
        return;
    };
    defer s.gpa.free(entry);
    // The name the file actually got: a taken one comes back with " (2)",
    // and the row and the card must say what the package is called.
    const final_name = std.fs.path.basename(entry);
    c.renameInCopy(f.entry, entry) catch {
        s.setToast("改不了文件名：工作副本里没有这个文件");
        return;
    };
    if (!writeRenamedPackage(s, &c, f, name, entry)) {
        // Put the copy back: the package and the row still name the old file.
        c.renameInCopy(entry, f.entry) catch {};
        return;
    }
    schema.updateFileEntry(st, f.id, final_name, entry) catch return s.failure();
    // The card's title is the file's name; leaving it behind would draw a
    // name the package does not have.
    if (s.doc.findNode(f.node_id)) |n| {
        var copy = n;
        copy.title = final_name;
        _ = schema.updateNode(st, s.io, copy) catch return s.failure();
    }
    s.afterWrite();
    s.setToast("已重命名");
}

/// The package with the one entry renamed: every other entry keeps its
/// compressed stream, so a rename costs a copy of the package, not a
/// recompression of every file in it.
fn writeRenamedPackage(s: *State, c: *archive.Cache, f: model.FileRef, name: []const u8, entry: []const u8) bool {
    const now = (c.stamp(entry) catch null) orelse {
        s.setToast("改不了文件名：读不到新文件");
        return false;
    };
    var states = std.ArrayList(archive.FileState).empty;
    defer states.deinit(s.gpa);
    for (s.doc.files.items) |other| {
        if (other.id == f.id) continue;
        states.append(s.gpa, .{ .entry = other.entry, .size = other.size, .mtime = other.mtime, .digest = other.digest }) catch {};
    }
    const addeds = [_]archive.Added{.{
        .name = name,
        .entry = entry,
        .size = now.size,
        .mtime = now.mtime,
        .digest = now.digest,
        .sha256 = now.sha256,
    }};
    const old = package_store.load(s.gpa, s.io, s.data_root, s.db_path, s.project_id) catch null;
    defer if (old) |bytes| s.gpa.free(bytes);
    const blob = archive_sync.appendFrom(c, old orelse "", states.items, &addeds) catch {
        s.setToast("改不了文件名：文件包没有写进去");
        return false;
    };
    defer s.gpa.free(blob);
    package_store.save(s.gpa, s.io, s.data_root, s.db_path, s.project_id, blob) catch {
        s.setToast("改不了文件名：文件包没有写进去");
        return false;
    };
    return true;
}

/// What a file name may be: no separators, no Windows-reserved characters, no
/// control bytes, and never empty or a bare `.`/`..`.
fn cleanName(s: *State, title: []const u8) ?[]u8 {
    const trimmed = std.mem.trim(u8, title, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > 120) return null;
    if (std.mem.eql(u8, trimmed, ".") or std.mem.eql(u8, trimmed, "..")) return null;
    for (trimmed) |ch| {
        if (ch < 0x20) return null;
        if (std.mem.indexOfScalar(u8, "<>:\"/\\|?*", ch) != null) return null;
    }
    return s.gpa.dupe(u8, trimmed) catch null;
}
