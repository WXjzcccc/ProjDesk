//! ProjDesk's state and the commands every panel calls.
//!
//! The database is the single source of truth: a command writes, then reloads
//! the project into `doc`, and every view draws whatever `doc` holds.
//!
//! Attachment commands live in `src/app/files.zig`, the window's frame in
//! `src/views/shell.zig`.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const store_mod = @import("../data/store.zig");
const schema = @import("../data/schema.zig");
const archive = @import("../files/archive.zig");
const data_paths = @import("paths.zig");
const package_store = @import("../files/package_store.zig");
const data_move = @import("move.zig");
const startup = @import("startup.zig");
const app_prefs = @import("prefs.zig");
const app_jobs = @import("jobs.zig");
const seed = @import("seed.zig");
const palette = @import("../ui/palette.zig");
const layout = @import("../canvas/layout.zig");
const app_canvas = @import("canvas.zig");
const file_icons = @import("../files/icons.zig");
const file_thumbs = @import("../files/thumbs.zig");
const file_preview = @import("../files/preview.zig");

pub const files = @import("files.zig");
/// Edits to the files themselves: a pasted picture, a rename.
pub const fileedit = @import("file_edit.zig");
pub const groups = @import("groups.zig");
pub const nodes = @import("nodes.zig");
pub const library = @import("library.zig");

/// The three views. There is no lifecycle board: a tree's own levels are
/// the stages, and the canvas is the board.
pub const View = enum { canvas, files };

/// Which divider the pointer is dragging, if any.
pub const Resize = enum { none, sidebar, inspector, timeline };

/// The open date picker: whose date, which of the two, the month, the anchor.
pub const DateWhich = enum { start, due };
pub const DatePick = struct {
    node_id: i64,
    which: DateWhich,
    year: i32,
    month: u8,
    anchor: [4]f32 = .{ 0, 0, 0, 0 },
};

pub const Scale = enum { weeks, months };

pub const Drag = union(enum) {
    none,
    /// `grab`: where inside the card the pointer took hold, in world points.
    node: struct { id: i64, grab: [2]f32, moved: bool },
    pan: struct { last: [2]f32 },
    link: struct { from: i64, to: ?i64 },
    /// The camera is dragged on the minimap: grab is the world point under
    /// the press; last/moved tell a click from a drag.
    minimap: struct { grab: layout.Vec2, last: layout.Vec2, moved: bool },
};

/// Long enough for a spinner: queued by a button, painted, run next frame.
pub const Job = union(enum) {
    sync_files,
    move_data: data_paths.Location,
    /// One file added as a node under `node_id`; `path` is the caller's copy.
    attach: struct { node_id: i64, path: []u8 },
    /// A drop of several files (a path per local file).
    drop: struct { node_id: i64, paths: [][]u8 },

    pub fn deinit(job: *Job, gpa: std.mem.Allocator) void {
        switch (job.*) {
            .attach => |a| gpa.free(a.path),
            .drop => |d| {
                for (d.paths) |p| gpa.free(p);
                gpa.free(d.paths);
            },
            else => {},
        }
        job.* = .sync_files;
    }
};

pub const Confirm = union(enum) {
    delete_node: i64,
    /// The 设置 dialog: the data location and the paths in use.
    settings,
    new_project,
    /// Creating a group, or editing one (rename and delete share it).
    new_group,
    group: i64,
    /// A project's own dialog: rename, goal, delete.
    project: i64,
    /// The confirmation before that delete.
    delete_project: i64,
};

/// The canvas's context menu: which node, where it opened, whether it is up.
pub const Menu = struct {
    node_id: i64 = 0,
    at: [2]f32 = .{ 0, 0 },
    /// The world point under an empty-canvas menu: "new node here".
    world: layout.Vec2 = .{},
    /// True when the menu belongs to the background, not to a card.
    canvas: bool = false,
    open: bool = false,
};

pub const Status = enum { saved, failed };

/// The settings dialog's pages: how the app looks, and where its data is.
pub const SettingsTab = enum { appearance, data };

/// The inspector's sections, in the order it draws them.
pub const Section = enum(u2) { kind, dates, notes, files };

pub const State = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// The window the view draws its title bar for; null in tests (the
    /// buttons then do nothing instead of reaching for a window).
    win: ?*nanoui.Window = null,
    db_path: []u8,
    /// The folder the library lives in: `projects.db`, `packages/` and
    /// `files/` all sit under it. Chosen by `data_paths.Location`.
    data_root: []u8,
    data_location: data_paths.Location = .appdata,
    cache_root: []u8,
    store: ?store_mod.Store = null,
    doc: model.ProjectDoc,
    /// The document a reload replaced, kept until the next reload: a write
    /// reloads mid-frame, and a view may still read the old node's strings.
    retired: ?model.ProjectDoc = null,
    projects: std.ArrayList(schema.ProjectSummary) = .empty,
    /// The library's project groups, reloaded with the projects.
    groups: std.ArrayList(model.Group) = .empty,
    project_id: i64 = 0,
    /// The group the canvas shows, or null for a single project.
    group_id: ?i64 = null,

    /// Which view fills the middle column (`view` is the builder).
    mode: View = .canvas,

    /// Dragged panel sizes, kept in the state so every frame of a drag lays
    /// out from the same numbers.
    sidebar_w: f32 = palette.sidebar_w,
    inspector_w: f32 = palette.inspector_w,
    timeline_h: f32 = palette.timeline_h,
    resize: Resize = .none,
    /// Where the pointer took the divider; what the panel measured then.
    resize_from: f32 = 0,
    resize_start: f32 = 0,
    date_pick: ?DatePick = null,
    /// Shell icons by extension, and the pictures small image files show on
    /// their cards: loaded once per view.
    file_icons: file_icons.Cache = .{},
    thumbs: file_thumbs.Cache = .{},
    /// The node-type manager: up, which type, the shared name field; deleting
    /// takes a second press (`kind_armed`).
    manage_kinds: bool = false,
    kind_edit: i64 = 0,
    kind_armed: i64 = 0,
    kind_edit_buf: ui.TextBuffer = .{},
    selection: ?i64 = null,
    hover: ?i64 = null,
    /// Screen points: where the world's origin lands inside the canvas box.
    pan: [2]f32 = .{ 48, 40 },
    zoom: f32 = 1,
    drag: Drag = .none,
    menu: Menu = .{},
    renaming: ?i64 = null,
    scale: Scale = .months,
    timeline_folded: bool = false,
    /// Whether the canvas has been fitted since it knew its own size.
    fitted: bool = false,
    /// A zoom moved the canvas, and when the glyph page was last trimmed.
    zoom_touched: bool = false,
    atlas_reset_at: f64 = 0,
    /// The file preview; it owns the bytes it shows (`app.files` frees them).
    preview: ?file_preview.Preview = null,
    /// The canvas box at the last frame (`fitCanvas` reads it).
    viewport: ui.Rect = .{},

    title_buf: ui.TextBuffer = .{},
    notes_buf: ui.TextBuffer = .{},
    start_buf: ui.TextBuffer = .{},
    due_buf: ui.TextBuffer = .{},
    rename_buf: ui.TextBuffer = .{},
    new_buf: ui.TextBuffer = .{},
    /// Which group the 新建项目 dialog would put the new project in: 0 is
    /// "no group". Reset every time the dialog opens.
    new_group: i64 = 0,
    /// The project dialog's group choice, and whether its list is open. -1
    /// reads the project's current group (a dialog opened without the sidebar).
    edit_group: i64 = -1,
    /// The group dropdown: whether it is open, and whether its "new group"
    /// half (the name field) is showing. One dialog is open at a time, so the
    /// two share the flags.
    group_menu: bool = false,
    group_creating: bool = false,
    /// A project row being dragged in the sidebar. `moved` separates a click
    /// (open the project) from a drag (put it in another group).
    project_drag: ?i64 = null,
    project_drag_from: [2]f32 = .{ 0, 0 },
    project_drag_moved: bool = false,
    project_drop_group: ?i64 = null,
    project_drop_valid: bool = false,
    /// The quick switcher (`Ctrl+K`).
    search_open: bool = false,
    search_buf: ui.TextBuffer = .{},
    /// The group dialog's own name field — never the project dialog's: the bug
    /// this replaced was a group named after the text left in `new_buf`.
    group_buf: ui.TextBuffer = .{},
    /// The project dialog's name and goal fields.
    project_buf: ui.TextBuffer = .{},
    goal_buf: ui.TextBuffer = .{},
    /// The top bar's project/group menu: a real field, so the popover's fade
    /// is driven by a flag that stays true instead of restarting each frame.
    switcher_open: bool = false,
    /// The inspector's 类型 dropdown. Like the switcher, the flag has to live
    /// in the state or the popover would restart its leaving animation every
    /// frame.
    kind_menu_open: bool = false,
    kind_buf: ui.TextBuffer = .{},
    /// The selected colour theme, and whether its menu is up. The theme is
    /// stored in the library's meta table; the colours themselves live in
    /// `palette`.
    theme: palette.ThemeId = .midnight,
    /// The settings dialog's sections: 外观 and 数据. The theme lives in the
    /// dialog now, not in its own title-bar menu.
    settings_tab: SettingsTab = .appearance,
    /// Whether the canvas draws the shortcut legend in its bottom-left
    /// corner. Stored in the library's meta table, like the theme.
    show_hints: bool = true,
    /// Whose fields the four inspector buffers hold.
    buf_for: ?i64 = null,
    /// Which of the inspector's sections are folded (one bit each): the
    /// panel is a property list, not a page, and folding what nobody is
    /// reading is what keeps it from being mostly whitespace.
    folded: u8 = 0,

    toast_buf: [200]u8 = undefined,
    toast_len: usize = 0,
    toast_until: f64 = 0,
    toast_pending: bool = false,
    confirm: ?Confirm = null,
    status: Status = .saved,
    /// The 设置 dialog's pending choice (null until it opens).
    settings_location: ?data_paths.Location = null,
    /// The long jobs queued by a button, and whether their spinner has been
    /// painted: a job runs one frame later, spinner already on screen.
    jobs: std.ArrayList(Job) = .empty,
    job_painted: bool = false,
    /// The local day the views judge deadlines against (a test may set it).
    today: model.Date = .{ .year = 2026, .month = 12, .day = 3 },

    // ---------------------------------------------------------------- setup

    /// The app's IO: a test's own, the process's threaded one otherwise.
    pub fn defaultIo() std.Io {
        if (comptime builtin.is_test) return std.testing.io;
        return std.Io.Threaded.global_single_threaded.io();
    }

    pub fn deinit(s: *State) void {
        if (s.preview) |*p| p.deinit();
        if (s.retired) |*old| old.deinit();
        s.doc.deinit();
        schema.summaryDeinit(s.gpa, &s.projects);
        schema.groupsDeinit(s.gpa, &s.groups);
        s.title_buf.deinit();
        s.notes_buf.deinit();
        s.start_buf.deinit();
        s.due_buf.deinit();
        s.rename_buf.deinit();
        s.new_buf.deinit();
        s.group_buf.deinit();
        s.project_buf.deinit();
        s.goal_buf.deinit();
        s.search_buf.deinit();
        s.kind_buf.deinit();
        s.kind_edit_buf.deinit();
        s.file_icons.deinit(s.gpa);
        s.thumbs.deinit(s.gpa);
        // A job still queued owns its own copies of the paths, and an attach
        // may still be running on its thread: join it and free both.
        app_jobs.clear(s);
        s.jobs.deinit(s.gpa);
        if (s.store) |*st| st.close();
        if (s.db_path.len > 0) s.gpa.free(s.db_path);
        if (s.data_root.len > 0) s.gpa.free(s.data_root);
        if (s.cache_root.len > 0) s.gpa.free(s.cache_root);
    }

    /// The startup helpers live in `src/app/startup.zig`; these names keep the call
    /// sites reading `State.initAt(…)`.
    pub const init = startup.open;
    /// Swaps in a freshly loaded document (see `startup.adoptDoc`).
    pub const adoptDoc = startup.adoptDoc;
    pub const initAt = startup.initAt;
    pub const initAtRoot = startup.initAtRoot;

    pub fn db(s: *State) ?*store_mod.Store {
        return if (s.store) |*st| st else null;
    }

    pub fn selected(s: *const State) ?model.Node {
        const id = s.selection orelse return null;
        return s.doc.findNode(id);
    }

    // -------------------------------------------------------------- loading

    pub fn reloadProjects(s: *State) !void {
        const st = s.db() orelse return;
        const list = try schema.listProjects(st, s.gpa);
        schema.summaryDeinit(s.gpa, &s.projects);
        s.projects = list;
        const group_list = try schema.listGroups(st, s.gpa);
        schema.groupsDeinit(s.gpa, &s.groups);
        s.groups = group_list;
    }

    pub fn loadCurrent(s: *State) !void {
        const st = s.db() orelse return;
        // A group's view holds every project's tree; reloading it must not
        // fall back to the one project the sidebar last selected.
        if (s.group_id) |gid| {
            const doc = try schema.loadGroup(st, s.gpa, gid);
            startup.adoptDoc(s, doc);
            if (s.selection) |id| {
                if (s.doc.findNode(id) == null) s.selection = null;
            }
            return;
        }
        if (s.project_id == 0) return;
        const doc = try schema.loadProject(st, s.gpa, s.project_id);
        startup.adoptDoc(s, doc);
        // The inspector's buffers keep what was typed: a write reloads this
        // document on every keystroke, and resetting the field would move the
        // caret to the end each time.
        if (s.selection) |id| {
            if (s.doc.findNode(id) == null) s.selection = null;
        }
    }

    /// After a write: bump the project's stamp and reload what the views draw.
    /// 已保存 is claimed only when both went through: a failed write must not
    /// look like a saved one.
    pub fn afterWrite(s: *State) void {
        if (s.db()) |st| schema.touch(st, s.io, s.project_id) catch return s.failure();
        s.refresh();
    }

    /// Reloads the project into `doc` and says whether the views can trust it.
    pub fn refresh(s: *State) void {
        s.reload() catch {
            s.failure();
            return;
        };
        s.status = .saved;
    }

    fn reload(s: *State) !void {
        try s.loadCurrent();
        try s.reloadProjects();
    }

    pub fn failure(s: *State) void {
        s.status = .failed;
        if (s.db()) |st| s.setToast(st.errText()) else s.setToast("数据库不可用");
    }

    /// The public name for a command that could not write.
    pub fn fail(s: *State) void {
        s.failure();
    }

    /// Reads the library's display preferences (theme, shortcut legend).
    pub const applyStoredTheme = app_prefs.applyStored;

    /// Moves the library to the other root: close the store, copy the
    /// database, packages and working copies, then reopen from the copy.
    /// Synchronous; the settings dialog starts the same copy on a worker.
    /// The root is spelled out so a test can move the library into its own
    /// temp folder instead of beside the executable.
    pub const moveTo = data_move.relocate;

    pub const setTheme = app_prefs.setTheme;
    pub const setShowHints = app_prefs.setShowHints;
    pub const sectionOpen = app_prefs.sectionOpen;
    pub const toggleSection = app_prefs.toggleSection;

    pub fn setToast(s: *State, text: []const u8) void {
        const n = @min(text.len, s.toast_buf.len);
        @memcpy(s.toast_buf[0..n], text[0..n]);
        s.toast_len = n;
        s.toast_pending = true;
    }

    pub fn toastText(s: *const State) []const u8 {
        return s.toast_buf[0..s.toast_len];
    }

    /// Rewrites the inspector's fields from the selection (once per switch).
    pub fn syncBuffers(s: *State) void {
        if (s.buf_for == s.selection) return;
        const n = s.selected();
        s.title_buf.set(if (n) |v| v.title else "");
        s.notes_buf.set(if (n) |v| v.notes else "");
        s.start_buf.set(if (n) |v| v.start_at else "");
        s.due_buf.set(if (n) |v| v.due_at else "");
        s.buf_for = s.selection;
    }

    // -------------------------------------------------------------- project

    pub fn switchProject(s: *State, id: i64) void {
        s.project_id = id;
        s.selection = null;
        s.buf_for = null;
        s.kind_menu_open = false;
        s.loadCurrent() catch return s.failure();
        s.selectFirst();
        s.fitted = false;
    }

    // The library's own commands live in `src/app/library.zig`; these names keep
    // the call sites reading `s.openDb(…)`.
    pub const openDb = library.openDb;
    pub const newProject = library.newProject;
    pub const newProjectIn = library.newProjectIn;
    pub const renameProjectTo = library.renameProjectTo;
    pub const setProjectGoal = library.setProjectGoal;
    pub const deleteProject = library.deleteProject;

    // ---------------------------------------------------------------- nodes

    pub fn select(s: *State, id: ?i64) void {
        if (id) |v| {
            if (s.doc.findNode(v) == null) return;
        }
        s.selection = id;
        s.renaming = null;
        s.menu.open = false;
        s.kind_menu_open = false;
        s.syncBuffers();
    }

    /// The canvas's context menu, opened on a card.
    pub fn openMenu(s: *State, id: i64, at: [2]f32) void {
        s.select(id);
        s.menu = .{ .node_id = id, .at = at, .open = true };
    }

    /// The canvas's own menu, opened on the grid rather than a card.
    pub fn openCanvasMenu(s: *State, at: [2]f32, world: layout.Vec2) void {
        s.menu = .{ .at = at, .world = world, .canvas = true, .open = true };
    }

    pub fn closeMenu(s: *State) void {
        s.menu.open = false;
    }

    /// Something modal or popover-shaped owns the pointer. The canvas reads
    /// `c.input` directly, so widget occlusion alone does not stop it: it has
    /// to ask this before dragging or zooming.
    pub fn overlayOpen(s: *const State) bool {
        return s.jobs.items.len > 0 or s.confirm != null or s.manage_kinds or s.date_pick != null or
            s.search_open or s.preview != null or s.menu.open or s.switcher_open or
            s.kind_menu_open or s.group_menu;
    }

    /// The node the menu acts on, read fresh (the menu may outlive a reload).
    pub fn menuNode(s: *const State) ?model.Node {
        if (!s.menu.open) return null;
        return s.doc.findNode(s.menu.node_id);
    }

    /// The title, on the clipboard (the menu's 复制标题).
    pub const copyTitle = groups.copyTitle;

    pub fn selectFirst(s: *State) void {
        var order = s.doc.treeOrder(s.gpa, true) catch return;
        defer order.deinit(s.gpa);
        s.select(if (order.items.len > 0) order.items[0] else null);
    }

    /// The project the panels are talking about: in a group's view, the one
    /// the selection belongs to.
    pub fn activeProject(s: *const State) i64 {
        if (s.selected()) |n| return n.project_id;
        return s.project_id;
    }

    /// A group's document shows several projects at once, so its cards must
    /// not be restructured: a write there could name a parent from another
    /// project. Every structural command asks this first.
    pub fn readOnly(s: *const State) bool {
        return s.group_id != null;
    }

    /// The toast every refused write shows: one explanation, not a silent
    /// no-op, so the rule is discoverable from the canvas itself.
    pub fn groupIsReadOnly(s: *State) void {
        s.setToast("整组视图只读：改结构请进入具体项目");
    }

    /// Brings a node's card to the middle of the canvas. The outline, the
    /// tables and the timeline all go through this: clicking a row is asking
    /// "take me there", and a selection that stays off screen is a dead end.
    pub fn centerOn(s: *State, id: i64) void {
        const n = s.doc.findNode(id) orelse return;
        const vp = s.viewport;
        if (vp.w <= 80) return; // before the canvas knows its own box
        const size = layout.nodeSize(&s.doc, id);
        s.pan = .{
            vp.w / 2 - (n.x + size.w / 2) * s.zoom,
            vp.h / 2 - (n.y + size.h / 2) * s.zoom,
        };
        // A framing the user (or a new node) asked for, not the opening one.
        s.fitted = true;
    }

    /// The menu's 新建子节点: a child of the node it was opened on.
    pub fn createChildOf(s: *State, parent: i64) void {
        s.insertNodeAt(parent, s.doc.nextOrd(parent));
    }

    /// The menu's 新建兄弟节点: a sibling right after the node.
    pub fn createSiblingOf(s: *State, of: i64) void {
        const n = s.doc.findNode(of) orelse return s.createChildOf(of);
        s.insertNodeAt(n.parent_id, n.ord + 1);
    }

    /// The menu's 重命名: the card's title field opens in place.
    // The node's own writes live in `src/app/nodes.zig`; these names keep the call
    // sites reading `s.renameNode(…)`.
    pub const beginRename = nodes.beginRename;
    pub const insertNodeAt = nodes.insertNodeAt;
    pub const insertNodeAtSpot = nodes.insertNodeAtSpot;
    pub const createNodeAt = nodes.createNodeAt;
    pub const createChild = nodes.createChild;
    pub const createSibling = nodes.createSibling;
    pub const renameNode = nodes.renameNode;
    pub const deleteNode = nodes.deleteNode;
    pub const setKindId = nodes.setKindId;
    pub const setPriority = nodes.setPriority;
    pub const setDates = nodes.setDates;
    pub const setNotes = nodes.setNotes;
    pub const moveNodeTo = nodes.moveNodeTo;
    pub const clearSpot = nodes.clearSpot;
    pub const toggleCollapsed = nodes.toggleCollapsed;
    pub const reparent = nodes.reparent;
    pub const edit = nodes.edit;

    // Node types and project groups live in `src/app/groups.zig`; these names keep
    // the call sites reading `s.addKind(…)`.
    pub const addKind = groups.addKind;
    pub const renameKind = groups.renameKind;
    pub const recolorKind = groups.recolorKind;
    pub const deleteKind = groups.deleteKind;
    pub const newGroup = groups.newGroup;
    pub const renameGroup = groups.renameGroup;
    pub const deleteGroup = groups.deleteGroup;
    pub const moveProjectToGroup = groups.moveProjectToGroup;
    pub const openGroup = groups.openGroup;
    pub const closeGroup = groups.closeGroup;

    pub fn autoLayout(s: *State) void {
        if (s.readOnly()) return s.groupIsReadOnly();
        const st = s.db() orelse return s.failure();
        layout.autoLayout(&s.doc, s.gpa) catch return s.failure();
        st.begin() catch return s.failure();
        for (s.doc.nodes.items) |n| {
            schema.updateNode(st, s.io, n) catch {
                st.rollback();
                return s.failure();
            };
        }
        st.commit() catch {
            st.rollback();
            return s.failure();
        };
        s.afterWrite();
        s.fitted = false;
    }

    /// The canvas's geometry lives in `src/app/canvas.zig`; these names keep the
    /// call sites reading `s.fitCanvas()`.
    pub const fitCanvas = app_canvas.fitCanvas;
    pub const fitReadable = app_canvas.fitReadable;
    pub const setZoomAt = app_canvas.setZoomAt;
    pub const canvasView = app_canvas.canvasView;
};
