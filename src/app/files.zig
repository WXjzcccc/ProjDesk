//! Files: adding one as a node, opening it, and the one button that repacks
//! the project's ZIP when a file changed.
//!
//! Every call is synchronous (the package is a few hundred kilobytes): the
//! views call these from a button's click, and never mid-frame otherwise.
//!
//! Writes happen in the order the package needs them: bytes into the working
//! copy, package into the database, then the `files` row. A step that fails
//! undoes the ones before it, so a row never names an entry the package does
//! not hold.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const model = @import("../data/model.zig");
const schema = @import("../data/schema.zig");
const archive = @import("../files/archive.zig");
const archive_sync = @import("../files/archive_sync.zig");
const archive_zip = @import("../files/archive_zip.zig");
const package_store = @import("../files/package_store.zig");
const file_pack = @import("../files/pack.zig");
const clipboard_image = @import("../files/clipboard.zig");
const app_jobs = @import("jobs.zig");
const file_url = @import("../files/url.zig");
const file_preview = @import("../files/preview.zig");
const preview_load = @import("../files/preview_load.zig");
const layout = @import("../canvas/layout.zig");
const palette = @import("../ui/palette.zig");
const app = @import("state.zig");
const State = app.State;

// ------------------------------------------------------------------- files

pub fn cache(s: *State) ?archive.Cache {
    return archive.Cache.init(s.gpa, s.io, s.cache_root, s.db_path, s.project_id) catch null;
}

/// Copies one file in as a node under node_id.
pub fn attach(s: *State, node_id: i64, path: []const u8) void {
    _ = attachFiles(s, node_id, &.{path});
}

/// The parent a file dropped on node_id belongs under: a file dropped on a
/// file lands beside it, under the same parent.
pub fn parentFor(s: *State, node_id: i64) ?i64 {
    if (s.doc.findNode(node_id) == null) return null;
    if (s.doc.fileOfNode(node_id) != null) {
        return s.doc.findNode(node_id).?.parent_id orelse node_id;
    }
    return node_id;
}

/// Copies every path into the working copy, packs the package **once** with
/// the unchanged entries carried over, then adds one file node per file.
/// Returns how many landed.
pub fn attachFiles(s: *State, node_id: i64, paths: []const []const u8) usize {
    if (s.readOnly()) {
        s.groupIsReadOnly();
        return 0;
    }
    const parent_id = parentFor(s, node_id) orelse return 0;
    const parent = s.doc.findNode(parent_id) orelse return 0;
    const st = s.db() orelse {
        s.fail();
        return 0;
    };

    var taken = std.ArrayList([]const u8).empty;
    defer taken.deinit(s.gpa);
    for (s.doc.files.items) |f| taken.append(s.gpa, f.entry) catch {};
    var c = cache(s) orelse {
        s.fail();
        return 0;
    };
    defer c.deinit();

    // Copy first, pack once: a drop of five files was five full repacks.
    var addeds = std.ArrayList(archive.Added).empty;
    defer {
        for (addeds.items) |a| {
            s.gpa.free(a.name);
            s.gpa.free(a.entry);
        }
        addeds.deinit(s.gpa);
    }
    for (paths) |path| {
        const added = c.addFile(path, taken.items) catch continue;
        taken.append(s.gpa, added.entry) catch {
            s.gpa.free(added.name);
            s.gpa.free(added.entry);
            continue;
        };
        addeds.append(s.gpa, added) catch {
            s.gpa.free(added.name);
            s.gpa.free(added.entry);
            continue;
        };
    }
    if (addeds.items.len == 0) {
        s.setToast("这个文件打不开");
        return 0;
    }

    return commitAdds(s, st, parent, &c, addeds.items);
}

/// Packs `addeds` into the package once, then adds one file node per entry
/// under `parent`. A step that fails takes the entries out of the working
/// copy again, so the folder never keeps a file no row names.
pub fn commitAdds(s: *State, st: *@import("../data/store.zig").Store, parent: model.Node, c: *archive.Cache, addeds: []const archive.Added) usize {
    var states = std.ArrayList(archive.FileState).empty;
    defer states.deinit(s.gpa);
    const blob = file_pack.pack(c, s.gpa, s.io, s.data_root, s.db_path, s.project_id, statesOf(s, &states), addeds) catch |e| {
        for (addeds) |a| c.remove(a.entry) catch {};
        s.setToast(packMessage(e));
        return 0;
    };
    defer s.gpa.free(blob);
    package_store.save(s.gpa, s.io, s.data_root, s.db_path, s.project_id, blob) catch {
        for (addeds) |a| c.remove(a.entry) catch {};
        repack(s, c) catch {};
        s.fail();
        return 0;
    };

    var inserted: usize = 0;
    var last: ?i64 = null;
    for (addeds) |a| {
        const file_node = insertFileNode(s, st, parent, a) orelse break;
        last = file_node;
        inserted += 1;
    }
    if (inserted == 0) {
        for (addeds) |a| c.remove(a.entry) catch {};
        repack(s, c) catch {};
        s.fail();
        return 0;
    }
    s.refresh();
    if (last) |id| s.select(id);
    if (inserted > 1) {
        var buf: [48]u8 = undefined;
        s.setToast(std.fmt.bufPrint(&buf, "已添加 {d} 个文件节点", .{inserted}) catch "已添加文件");
    } else s.setToast("已添加文件");
    return inserted;
}

/// The existing rows as the incremental pack wants them.
fn statesOf(s: *State, out: *std.ArrayList(archive.FileState)) []const archive.FileState {
    for (s.doc.files.items) |f| out.append(s.gpa, .{
        .entry = f.entry,
        .size = f.size,
        .mtime = f.mtime,
        .digest = f.digest,
    }) catch {};
    return out.items;
}

/// One file node and its row under parent. Null when the write failed (the
/// node is removed and the caller cleans the entry).
pub fn insertFileNode(s: *State, st: *@import("../data/store.zig").Store, parent: model.Node, added: archive.Added) ?i64 {
    // The node is born in the parent's next column, below its siblings.
    const x = parent.x + palette.node_gap_x;
    var y = parent.y;
    for (s.doc.nodes.items) |other| {
        if (other.parent_id == null or other.parent_id.? != parent.id) continue;
        y = @max(y, other.y + layout.nodeSize(&s.doc, other.id).h + palette.gap_md);
    }
    const spot = s.clearSpot(0, .{ .x = x, .y = y });
    const ord = s.doc.nextOrd(parent.id);
    const file_node = schema.insertNode(st, s.io, .{
        .project_id = parent.project_id,
        .parent_id = parent.id,
        .title = added.name,
        .kind_id = s.doc.defaultKindId(parent.project_id),
        .x = spot.x,
        .y = spot.y,
        .ord = ord,
    }) catch return null;
    _ = schema.insertFile(st, s.io, s.project_id, file_node, added) catch {
        // The row did not land, so neither the node nor the bytes stay.
        _ = schema.deleteNode(st, file_node) catch {};
        return null;
    };
    // The document is what the *next* card of this batch is placed against:
    // add this one here, or every file in a drop computes the same empty
    // spot below the parent and they all pile up. The final refresh reloads
    // the rows, so this copy only has to be enough for placement.
    appendFileNode(s, file_node, parent, added, spot, ord);
    return file_node;
}

/// Mirrors the row just written into the in-memory document.
fn appendFileNode(s: *State, id: i64, parent: model.Node, added: archive.Added, spot: layout.Vec2, ord: i32) void {
    const a = s.doc.allocator();
    const title = a.dupe(u8, added.name) catch return;
    s.doc.nodes.append(a, .{
        .id = id,
        .project_id = parent.project_id,
        .parent_id = parent.id,
        .title = title,
        .kind_id = s.doc.defaultKindId(parent.project_id),
        .x = spot.x,
        .y = spot.y,
        .ord = ord,
    }) catch return;
    // The file row matters as much as the node: layout.nodeSize asks whether
    // a node is a file to know it draws as a tall card. Without the row, the
    // next file in the batch is laid out as a short one and lands on top of
    // this one.
    const name = a.dupe(u8, added.name) catch return;
    const entry = a.dupe(u8, added.entry) catch return;
    const sha = a.dupe(u8, &added.sha256) catch return;
    s.doc.files.append(a, .{
        .id = 0,
        .project_id = parent.project_id,
        .node_id = id,
        .name = name,
        .entry = entry,
        .size = added.size,
        .mtime = added.mtime,
        .digest = added.digest,
        .sha256 = sha,
        .added_at = "",
    }) catch {};
}

/// Files dropped from another app onto `node_id`: every local file among
/// `urls` becomes a child file node, as one queued job (the copies can take
/// a moment, so the spinner goes up first). A link dragged out of a browser
/// is not a file, so it is refused with one toast. Returns how many files
/// were queued.
pub fn attachDropped(s: *State, node_id: i64, urls: []const []const u8) usize {
    if (s.readOnly()) {
        s.groupIsReadOnly();
        return 0;
    }
    if (s.doc.findNode(node_id) == null) return 0;
    var paths: std.ArrayList([]u8) = .empty;
    errdefer {
        for (paths.items) |p| s.gpa.free(p);
        paths.deinit(s.gpa);
    }
    var saw_file = false;
    for (urls) |url| {
        const path = file_url.path(s.gpa, url) catch null orelse continue;
        // A local item reached us, even if it is a folder: that is not the
        // "drag a link, not a file" case.
        saw_file = true;
        // Folders are ignored whole: a project gets files, not a second copy
        // of the tree behind them.
        if (isDirectory(s.io, path)) {
            s.gpa.free(path);
            continue;
        }
        paths.append(s.gpa, path) catch s.gpa.free(path);
    }
    if (paths.items.len == 0) {
        paths.deinit(s.gpa);
        if (!saw_file) s.setToast("只能把本地文件拖到节点上");
        return 0;
    }
    app_jobs.push(s, .{ .drop = .{ .node_id = node_id, .paths = paths.toOwnedSlice(s.gpa) catch {
        for (paths.items) |p| s.gpa.free(p);
        paths.deinit(s.gpa);
        return 0;
    } } });
    return urls.len;
}

/// The drop job's body: every path becomes a child file node of `node_id`.
/// Runs with the spinner up, so the toasts are replaced by one count.
pub fn attachPaths(s: *State, node_id: i64, paths: []const []const u8) usize {
    return attachFiles(s, node_id, paths);
}

/// `重新同步`: repacks when a file's size or modification time moved, then
/// records the times it just packed — otherwise the next press would find the
/// same difference and repack all over again.
pub fn sync(s: *State) void {
    var c = cache(s) orelse return s.fail();
    defer c.deinit();
    var states = std.ArrayList(archive.FileState).empty;
    defer states.deinit(s.gpa);
    appendStates(s, &states);
    // The stamps come back from the same read that decided what changed, so
    // the rows below cost no second pass over the files.
    var stamps = std.ArrayList(archive_sync.StampRow).empty;
    defer stamps.deinit(s.gpa);
    const wrote = file_pack.sync(s.gpa, s.io, s.data_root, s.db_path, s.project_id, &c, states.items, &stamps) catch |e| {
        s.setToast(packMessage(e));
        return;
    };
    applySync(s, stamps.items, wrote);
}

/// The current rows in the shape the packer reads.
pub fn appendStates(s: *State, out: *std.ArrayList(archive.FileState)) void {
    for (s.doc.files.items) |f| out.append(s.gpa, .{
        .entry = f.entry,
        .size = f.size,
        .mtime = f.mtime,
        .digest = f.digest,
    }) catch {};
}

/// Brings the `files` rows up to date after a sync: a file that changed gets
/// the stamp it was packed with, and a row from before schema 8 gets the
/// SHA-256 its panel shows. Called once the package is on disk, on the
/// window's thread, because the rows are the database's.
pub fn applySync(s: *State, rows: []const archive_sync.StampRow, wrote: bool) void {
    const st = s.db() orelse return s.fail();
    var backfilled = false;
    for (s.doc.files.items) |f| {
        const now = stampFor(rows, f.entry) orelse continue;
        const stale = now.size != f.size or now.mtime != f.mtime or now.digest != f.digest;
        if (!stale and f.sha256.len == 64) continue;
        schema.updateFileStamp(st, f.id, now) catch return s.fail();
        if (!stale) backfilled = true;
    }
    // 重新同步 may have repacked what a card thumbnail was read from.
    s.thumbs.clear(s.gpa);
    s.refresh();
    s.setToast(if (wrote)
        "文件已重新打包"
    else if (backfilled)
        "文件没有改动，已补全 SHA-256"
    else
        "文件没有改动");
}

fn stampFor(rows: []const archive_sync.StampRow, entry: []const u8) ?archive.Stamp {
    for (rows) |row| {
        if (std.mem.eql(u8, row.entry, entry)) return row.stamp;
    }
    return null;
}

/// Whether path is a folder. A path that cannot be statted is not treated
/// as one: attach will report its own failure, rather than this check
/// silently swallowing it.
fn isDirectory(io: std.Io, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .directory;
}

fn packMessage(e: anyerror) []const u8 {
    return switch (e) {
        error.PackageTooLarge => "文件包超过 256 MB，没有打包",
        else => "打包失败，文件没有保存",
    };
}

/// Rebuilds the package from the working copy. The caller has just changed
/// that folder (a file added, removed or renamed).
fn repack(s: *State, c: *archive.Cache) !void {
    const blob = try c.pack();
    defer s.gpa.free(blob);
    try package_store.save(s.gpa, s.io, s.data_root, s.db_path, s.project_id, blob);
}

/// Drops entries whose `files` rows are gone (a node's subtree was deleted)
/// from the working copy and from the package, so it no longer carries files
/// of a node the project does not have. The surviving entries keep their
/// compressed streams: a delete copies the ZIP, it does not recompress it.
/// False when the package could not be updated.
pub fn prune(s: *State, entries: []const []const u8) bool {
    if (entries.len == 0) return true;
    var held = cache(s) orelse return false;
    defer held.deinit();
    for (entries) |e| held.remove(e) catch {};
    const old = package_store.load(s.gpa, s.io, s.data_root, s.db_path, s.project_id) catch null;
    defer if (old) |bytes| s.gpa.free(bytes);
    if (old) |bytes| {
        if (archive_zip.isZip(bytes)) {
            if (archive_sync.withoutEntries(s.gpa, bytes, entries, held.limit)) |blob| {
                if (blob) |fresh| {
                    defer s.gpa.free(fresh);
                    package_store.save(s.gpa, s.io, s.data_root, s.db_path, s.project_id, fresh) catch {
                        s.fail();
                        return false;
                    };
                }
                return true;
            } else |_| {
                // A damaged ZIP: rebuild it from the working copy below.
            }
        }
        // A package from before ZIP: rebuild it too.
    }
    repack(s, &held) catch {
        s.fail();
        return false;
    };
    return true;
}

/// The file's own path in the working copy, unpacking it from the package
/// when the copy is missing. Null (with a toast) when it cannot be brought
/// back. Owned by the caller.
pub fn entryOnDisk(s: *State, f: model.FileRef) ?[]u8 {
    var c = archive.Cache.init(s.gpa, s.io, s.cache_root, s.db_path, f.project_id) catch {
        s.fail();
        return null;
    };
    defer c.deinit();
    const path = c.entryPath(f.entry) catch {
        s.setToast("文件名不合法，没有打开");
        return null;
    };
    var dir0 = c.dir() catch {
        s.gpa.free(path);
        s.fail();
        return null;
    };
    const present = blk: {
        defer dir0.close(s.io);
        _ = dir0.statFile(s.io, f.entry, .{}) catch break :blk false;
        break :blk true;
    };
    if (!present) {
        const blob = (package_store.load(s.gpa, s.io, s.data_root, s.db_path, f.project_id) catch null) orelse {
            s.gpa.free(path);
            s.setToast("文件存储是空的");
            return null;
        };
        defer s.gpa.free(blob);
        // Only what is missing is written: a file the user edited in the
        // working copy stays as it is.
        c.restoreMissing(blob) catch {};
    }
    return path;
}

/// `打开`: unpacks what is missing from the package, then hands the file to
/// the system's own program. Synchronous on purpose — the usual open is a
/// hit in the working copy, and a spinner that appears for one frame is a
/// flicker, not feedback.
pub fn open(s: *State, file_id: i64) void {
    // Opening a real file would launch an editor from a test run; the toast
    // is the test's signal that the double-click chose "open".
    if (comptime builtin.is_test) {
        s.setToast("测试里不打开文件");
        return;
    }
    const f = byId(s, file_id) orelse return;
    const path = entryOnDisk(s, f) orelse return;
    defer s.gpa.free(path);
    // `nanoui.shell.openPath` is the system's own handler; the archive's
    // `openWithSystem` stays for a build without nanoui (and its link test).
    if (!nanoui.shell.openPath(path)) s.setToast("没有能打开它的程序");
}

/// `预览`: a file node's file in the window itself — a picture, or text.
/// A double click on the card and Space on the selection both come here.
pub fn previewNode(s: *State, node_id: i64) void {
    const f = s.doc.fileOfNode(node_id) orelse return;
    previewFile(s, f);
}

pub fn previewFile(s: *State, f: model.FileRef) void {
    closePreview(s);
    const path = entryOnDisk(s, f) orelse return;
    defer s.gpa.free(path);
    // How big it really is: the row's size can be stale, and this is what
    // decides whether the panel opens at all.
    const stat = std.Io.Dir.cwd().statFile(s.io, path, .{}) catch null;
    const size: i64 = if (stat) |st| @intCast(st.size) else f.size;
    if (size > file_preview.max_bytes) {
        // Too big to read into the window: the program that owns it opens it,
        // and the panel never appears.
        open(s, f.id);
        s.setToast("文件超过 5 MB，已交给系统打开");
        return;
    }
    // The panel is up (spinning) before the bytes are read: nothing else owns
    // the pointer or the menu.
    s.drag = .none;
    s.menu.open = false;
    s.switcher_open = false;
    s.kind_menu_open = false;
    s.select(f.node_id);
    preview_load.begin(s, f, path);
}

pub fn closePreview(s: *State) void {
    // A read in flight is for this panel: stop it before the panel's bytes go.
    preview_load.cancel(s);
    if (s.preview) |*p| p.deinit();
    s.preview = null;
}

/// `复制` next to the SHA-256: the hash on the clipboard, as lowercase hex.
pub fn copySha(s: *State, f: model.FileRef) void {
    if (f.sha256.len != 64) {
        s.setToast("还没有这个文件的 SHA-256");
        return;
    }
    // The document's strings belong to its arena; the clipboard needs its own
    // copy that outlives this frame's reload.
    const own = s.gpa.dupe(u8, f.sha256) catch return s.failure();
    defer s.gpa.free(own);
    @import("nanoui").clipboard.writeText(own);
    s.setToast("已复制 SHA-256");
}

pub fn byId(s: *const State, id: i64) ?model.FileRef {
    for (s.doc.files.items) |f| {
        if (f.id == id) return f;
    }
    return null;
}

/// The one line above the file list: `2 个文件 · 1.2 KB · 打包于 12/03 10:42`.
/// The size and the stamp come from the ZIP beside the library.
pub fn summary(s: *const State, buf: []u8, size_buf: []u8) []const u8 {
    if (s.doc.files.items.len == 0) return "还没有文件节点";
    // `var` and `|*i|`: the stamp is a slice into the Info itself, so the
    // struct has to outlive the formatting below.
    var info = package_store.info(s.gpa, s.io, s.data_root, s.db_path, s.project_id) catch null;
    var stamp_text: []const u8 = "";
    if (info) |*i| stamp_text = i.builtAt();
    const size = model.formatSize(size_buf, if (info) |i| i.bytes else 0);
    return std.fmt.bufPrint(buf, "{d} 个文件 · {s} · 打包于 {s}", .{
        s.doc.files.items.len,
        size,
        stamp(stamp_text),
    }) catch buf[0..0];
}

fn stamp(text: []const u8) []const u8 {
    // `2026-12-03 10:42` → `12-03 10:42`
    if (text.len != 16) return "—";
    return text[5..16];
}

/// What the picker hands back: a path. Kept apart so a test can attach a
/// file without a dialog. The copy and the repack are queued: a big file
/// takes long enough to be worth the spinner.
pub fn pick(s: *State, node_id: i64) void {
    const path = dialog(s) orelse return;
    app_jobs.push(s, .{ .attach = .{ .node_id = node_id, .path = path } });
}

fn dialog(s: *State) ?[]u8 {
    if (comptime @import("builtin").is_test) {
        s.setToast("测试里不弹文件对话框");
        return null;
    }
    const paths = @import("nanoui").dialog.open(s.gpa, .{
        .title = "选择要加入项目的文件",
        .button = "添加",
        .files = true,
    }) catch {
        s.setToast("打不开文件对话框");
        return null;
    };
    const list = paths orelse return null;
    if (list.len == 0) {
        @import("nanoui").dialog.freePaths(s.gpa, list);
        return null;
    }
    // The first path is copied out; the dialog's own list is freed here. A
    // failed copy is a failed pick, not an empty path to attach.
    const copy = s.gpa.dupe(u8, list[0]) catch {
        @import("nanoui").dialog.freePaths(s.gpa, list);
        s.setToast("内存不足，没有添加文件");
        return null;
    };
    @import("nanoui").dialog.freePaths(s.gpa, list);
    return copy;
}
