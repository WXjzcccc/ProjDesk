//! The project's own node types and its groups: adding, renaming,
//! recolouring and removing a type (with a fallback so no node is orphaned),
//! and grouping projects so a whole group can be shown on one canvas.
//!
//! Kept out of `src/app/state.zig` because that file is the state machine and these are
//! a family of writes of their own, like `src/app/files.zig`'s attachments.
const std = @import("std");
const nanoui = @import("nanoui");
const model = @import("../data/model.zig");
const schema = @import("../data/schema.zig");
const app = @import("state.zig");
const State = app.State;

pub fn addKind(s: *State, name: []const u8, color: []const u8) void {
    const st = s.db() orelse return s.failure();
    if (name.len == 0) return;
    var ord: i32 = 0;
    for (s.doc.kinds.items) |k| {
        if (k.project_id == s.project_id) ord = @max(ord, k.ord + 1);
    }
    _ = schema.insertKind(st, .{
        .project_id = s.project_id,
        .name = name,
        .color = color,
        .ord = ord,
    }) catch return s.failure();
    s.afterWrite();
    s.setToast("已添加类型");
}

pub fn renameKind(s: *State, id: i64, name: []const u8) void {
    const st = s.db() orelse return s.failure();
    if (name.len == 0) return;
    var copy = s.doc.findKind(id) orelse return;
    if (std.mem.eql(u8, copy.name, name)) return;
    copy.name = name;
    schema.updateKind(st, copy) catch return s.failure();
    s.afterWrite();
}

pub fn recolorKind(s: *State, id: i64, color: []const u8) void {
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findKind(id) orelse return;
    copy.color = color;
    schema.updateKind(st, copy) catch return s.failure();
    s.afterWrite();
}

/// Removes a type; the nodes that had it move to `fallback_id` so none is
/// left pointing at a row that is gone.
pub fn deleteKind(s: *State, id: i64, fallback_id: i64) void {
    const st = s.db() orelse return s.failure();
    schema.deleteKind(st, id, fallback_id) catch return s.failure();
    s.afterWrite();
}

/// Creates a group and returns its id: the dropdown that asked for it goes on
/// to select it, so a project can be put into a group that did not exist a
/// moment ago.
pub fn newGroup(s: *State, name: []const u8) ?i64 {
    const st = s.db() orelse return null;
    if (name.len == 0) return null;
    const id = schema.createGroup(st, s.io, name) catch {
        s.failure();
        return null;
    };
    s.afterWrite();
    s.setToast("已新建分组");
    return id;
}

pub fn renameGroup(s: *State, id: i64, name: []const u8) void {
    const st = s.db() orelse return s.failure();
    if (name.len == 0) return;
    schema.renameGroup(st, id, name) catch return s.failure();
    s.afterWrite();
}

pub fn deleteGroup(s: *State, id: i64) void {
    const st = s.db() orelse return s.failure();
    schema.deleteGroup(st, id) catch return s.failure();
    s.afterWrite();
    s.setToast("已删除分组，组内项目仍在");
}

/// Puts a project in a group (or takes it out of every group).
pub fn moveProjectToGroup(s: *State, project_id: i64, group_id: ?i64) void {
    const st = s.db() orelse return s.failure();
    schema.setProjectGroup(st, project_id, group_id) catch return s.failure();
    s.afterWrite();
    s.setToast(if (group_id != null) "已移动到分组" else "已移出分组");
}

/// Shows a whole group: every project's tree on one canvas, several roots
/// side by side. The structure is read-only here — editing stays inside a
/// single project.
pub fn openGroup(s: *State, group_id: i64) void {
    const st = s.db() orelse return s.failure();
    const doc = schema.loadGroup(st, s.gpa, group_id) catch return s.failure();
    app.State.adoptDoc(s, doc);
    s.group_id = group_id;
    s.selection = null;
    s.buf_for = null;
    s.renaming = null;
    s.menu.open = false;
    s.status = .saved;
    s.selectFirst();
    s.fitted = false;
}

/// Back from a group's view to a single project.
pub fn closeGroup(s: *State) void {
    s.group_id = null;
    if (s.project_id == 0 and s.projects.items.len > 0) s.project_id = s.projects.items[0].id;
    s.loadCurrent() catch return s.failure();
    s.selection = null;
    s.buf_for = null;
    s.selectFirst();
    s.fitted = false;
}

/// The title, on the clipboard (the menu's 复制标题).
pub fn copyTitle(s: *State, id: i64) void {
    const n = s.doc.findNode(id) orelse return;
    // The document's strings belong to its arena; the clipboard needs its own
    // copy that outlives this frame's reload.
    const own = s.gpa.dupe(u8, n.title) catch return s.failure();
    defer s.gpa.free(own);
    nanoui.clipboard.writeText(own);
    s.setToast("已复制标题");
}
