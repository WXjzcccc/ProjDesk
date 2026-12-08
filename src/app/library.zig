//! The library itself: opening another `.db`, creating a project, and
//! switching between them. Separate from `src/app/state.zig` so that file stays the
//! state machine rather than every command the top bar can run.
const std = @import("std");
const model = @import("../data/model.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const app = @import("state.zig");
const State = app.State;

pub fn openDb(s: *State, path: []const u8) void {
    var st = store_mod.Store.open(s.gpa, path) catch return s.failure();
    // Another program's database (a `.db` from anywhere) must not get this
    // app's tables written into it. `versionOf` tells three cases apart:
    // no `meta` table at all (null), a `meta` table of another tool's with
    // no `schema_version` row (0), and a real library (a number). Only the
    // last one is migrated.
    const version = schema.versionOf(&st) catch {
        st.close();
        return s.failure();
    };
    if (version == null or version.? == 0) {
        st.close();
        s.setToast("这不是 ProjDesk 项目库");
        return;
    }
    schema.migrate(&st) catch {
        st.close();
        return s.failure();
    };
    // The new path is taken before the old one is freed: a failed copy
    // leaves both pointers valid.
    const copy = s.gpa.dupe(u8, path) catch {
        st.close();
        return s.failure();
    };
    if (s.store) |*old| old.close();
    s.store = st;
    if (s.db_path.len > 0) s.gpa.free(s.db_path);
    s.db_path = copy;
    s.project_id = 0;
    s.selection = null;
    s.buf_for = null;
    s.reloadProjects() catch {};
    if (s.projects.items.len > 0) s.project_id = s.projects.items[0].id;
    s.refresh();
    s.selectFirst();
    s.fitted = false;
    s.setToast("已打开项目库");
}

pub fn newProject(s: *State, name: []const u8) void {
    newProjectIn(s, name, null);
}

/// A new project, put straight into `group` when one was chosen in the dialog.
pub fn newProjectIn(s: *State, name: []const u8, group: ?i64) void {
    const st = s.db() orelse return s.failure();
    const title = if (name.len == 0) "未命名项目" else name;
    const id = schema.createProject(st, s.io, title, "") catch return s.failure();
    if (group) |g| schema.setProjectGroup(st, id, g) catch return s.failure();
    s.reloadProjects() catch {};
    s.project_id = id;
    s.group_id = null;
    s.selection = null;
    s.buf_for = null;
    s.refresh();
    s.selectFirst();
    s.fitted = false;
    s.setToast(if (group != null) "已新建项目并加入分组" else "已新建项目");
}

/// Renames a project, rewrites its goal, or deletes it.
pub fn renameProjectTo(s: *State, id: i64, name: []const u8) void {
    const st = s.db() orelse return s.failure();
    if (std.mem.trim(u8, name, " ").len == 0) return;
    schema.renameProject(st, s.io, id, name) catch return s.failure();
    // The stamp belongs to the project that changed, not to whichever one is
    // on screen (the sidebar can rename any of them).
    schema.touch(st, s.io, id) catch return s.failure();
    s.reloadProjects() catch {};
    s.refresh();
    s.setToast("项目已改名");
}

pub fn setProjectGoal(s: *State, id: i64, goal: []const u8) void {
    const st = s.db() orelse return s.failure();
    schema.setGoal(st, s.io, id, goal) catch return s.failure();
    schema.touch(st, s.io, id) catch return s.failure();
    s.reloadProjects() catch {};
    s.refresh();
    s.setToast("目标已保存");
}

/// Deletes a project and everything hanging off it. Deleting the one on screen
/// moves the window to whatever is left (or to an empty desk).
pub fn deleteProject(s: *State, id: i64) void {
    const st = s.db() orelse return s.failure();
    schema.deleteProject(st, id) catch return s.failure();
    s.group_id = null;
    s.project_id = 0;
    s.selection = null;
    s.buf_for = null;
    s.reloadProjects() catch {};
    if (s.projects.items.len > 0) {
        s.project_id = s.projects.items[0].id;
        s.loadCurrent() catch return s.failure();
        s.selectFirst();
    } else {
        app.State.adoptDoc(s, model.ProjectDoc.init(s.gpa));
    }
    s.fitted = false;
    s.status = .saved;
    s.setToast("已删除项目");
}
