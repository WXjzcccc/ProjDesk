//! The data model: what a project is made of, and the date arithmetic the
//! views need. Nothing here touches the disk or the database.
//!
//! Strings in `Node`, `NodeKind`, … are owned by the `ProjectDoc` that
//! holds them (its arena), so a loaded project frees in one call.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model_date = @import("date.zig");

/// A node's type, as a project defines it: its name and its colour. Each
/// project owns its own rows, so 里程碑 / 分组 / 任务 are only the defaults a
/// new project starts with — a project can add 评审, 风险 or anything else.
pub const NodeKind = struct {
    id: i64 = 0,
    project_id: i64 = 0,
    name: []const u8 = "",
    /// `#RRGGBB`.
    color: []const u8 = "#3E9BF0",
    ord: i32 = 0,
};

/// The three kinds every project starts with, in this order. `createProject`
/// and the demo both write them, so a node's `kind_id` always points at a row.
pub const KindSeed = struct { name: []const u8, color: []const u8 };

pub const default_kinds = [_]KindSeed{
    .{ .name = "里程碑", .color = "#F0A93E" },
    .{ .name = "分组", .color = "#7C6CF0" },
    .{ .name = "任务", .color = "#3E9BF0" },
};

/// Deprecated: the three kinds every project starts with, as an enum, for the
/// views that have not moved to `Node.kind_id` yet.
///
/// A node's `kind` mirrors its `kind_id`'s name while the two agree; when the
/// old views change it (and `kind_id` still holds the old row), the write maps
/// the name back to that project's row. Delete this and `Node.kind` once
/// `src/app/state.zig` and `src/views/*.zig` read `ProjectDoc.kindName` / `kindColor`.
pub const Kind = enum {
    milestone,
    group,
    task,

    pub fn label(k: Kind) []const u8 {
        return switch (k) {
            .milestone => "里程碑",
            .group => "分组",
            .task => "任务",
        };
    }

    /// The name back to the enum; an unknown name is a task.
    pub fn parse(s: []const u8) Kind {
        inline for (@typeInfo(Kind).@"enum".field_values) |value| {
            const k: Kind = @fromBackingInt(@intCast(value));
            if (std.mem.eql(u8, s, k.label())) return k;
        }
        return .task;
    }
};

/// Priority: 0 low, 1 medium, 2 high (the inspector's three steps).
pub const Priority = enum(u8) { low = 0, medium = 1, high = 2 };

pub const Node = struct {
    id: i64 = 0,
    project_id: i64 = 0,
    parent_id: ?i64 = null,
    title: []const u8 = "",
    /// A row of `ProjectDoc.kinds` (the project's own types).
    kind_id: i64 = 0,
    /// Deprecated mirror of `kind_id`'s name, for the views still reading it.
    /// See `Kind`.
    kind: Kind = .task,
    prio: Priority = .medium,
    /// `YYYY-MM-DD`, or "" when the node has no date.
    start_at: []const u8 = "",
    due_at: []const u8 = "",
    notes: []const u8 = "",
    x: f32 = 0,
    y: f32 = 0,
    collapsed: bool = false,
    ord: i32 = 0,
};

/// A dependency across branches, drawn dashed on the canvas.
pub const Edge = struct {
    id: i64 = 0,
    project_id: i64 = 0,
    from_node: i64 = 0,
    to_node: i64 = 0,
    label: []const u8 = "",
};

/// One file of the project's ZIP: `entry` is its name inside the package.
pub const FileRef = struct {
    id: i64 = 0,
    project_id: i64 = 0,
    node_id: i64 = 0,
    /// Original file name (`画布交互规范.md`).
    name: []const u8 = "",
    /// Package entry, unique inside the package (`画布交互规范 (2).md`).
    entry: []const u8 = "",
    size: i64 = 0,
    /// Modification time in nanoseconds since the epoch, at the last sync.
    mtime: i64 = 0,
    /// A Wyhash of the bytes that were packed. This, not the timestamp, is
    /// what `重新同步` trusts: Windows defers a file's stamp while a handle is
    /// open, so an edit made a moment ago can look unchanged. 0 means "written
    /// before digests existed" — the next sync packs and fills it in.
    digest: i64 = 0,
    /// The same bytes' SHA-256 in lowercase hex, for the file panel. "" on a
    /// row from before schema 8; `重新同步` fills it in.
    sha256: []const u8 = "",
    added_at: []const u8 = "",
};

pub const Project = struct {
    id: i64 = 0,
    name: []const u8 = "",
    goal: []const u8 = "",
    created_at: []const u8 = "",
    updated_at: []const u8 = "",
    /// The group it belongs to, if any.
    group_id: ?i64 = null,
};

/// A folder of projects that share a board: loading a group puts every
/// project's tree on one canvas, one root per project.
pub const Group = struct {
    id: i64 = 0,
    name: []const u8 = "",
    ord: i32 = 0,
};

/// The whole project as the views see it: one arena holds every string.
///
/// A document may hold more than one project: `loadGroup` reads a whole group
/// in, so `projects` has every member and `nodes` every tree. Node ids are
/// globally unique in the database, so nothing collides.
pub const ProjectDoc = struct {
    arena: std.heap.ArenaAllocator,
    /// The project being edited; for a group, a stand-in carrying the group's
    /// name (`id` 0) so the top bar has something to show.
    project: Project = .{},
    /// The group this document was loaded for, when it was loaded for one.
    group: ?Group = null,
    /// Every project in the document: one, or the whole group.
    projects: std.ArrayList(Project) = .empty,
    /// The projects' node types, together: `kind_id` is unique across them.
    kinds: std.ArrayList(NodeKind) = .empty,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    files: std.ArrayList(FileRef) = .empty,

    pub fn init(gpa: Allocator) ProjectDoc {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(doc: *ProjectDoc) void {
        doc.projects.deinit(doc.allocator());
        doc.kinds.deinit(doc.allocator());
        doc.nodes.deinit(doc.allocator());
        doc.edges.deinit(doc.allocator());
        doc.files.deinit(doc.allocator());
        doc.arena.deinit();
        doc.* = undefined;
    }

    pub fn allocator(doc: *ProjectDoc) Allocator {
        return doc.arena.allocator();
    }

    pub fn dupe(doc: *ProjectDoc, s: []const u8) ![]const u8 {
        return doc.arena.allocator().dupe(u8, s);
    }

    pub fn indexOfNode(doc: *const ProjectDoc, id: i64) ?usize {
        for (doc.nodes.items, 0..) |n, i| if (n.id == id) return i;
        return null;
    }

    pub fn node(doc: *ProjectDoc, id: i64) ?*Node {
        const i = doc.indexOfNode(id) orelse return null;
        return &doc.nodes.items[i];
    }

    /// A copy for read-only callers (a `*const ProjectDoc` cannot hand out a
    /// mutable pointer into its list).
    pub fn findNode(doc: *const ProjectDoc, id: i64) ?Node {
        const i = doc.indexOfNode(id) orelse return null;
        return doc.nodes.items[i];
    }

    /// One of the document's node types (`Node.kind_id`).
    pub fn kind(doc: *ProjectDoc, id: i64) ?*NodeKind {
        for (doc.kinds.items) |*k| if (k.id == id) return k;
        return null;
    }

    pub fn findKind(doc: *const ProjectDoc, id: i64) ?NodeKind {
        for (doc.kinds.items) |k| if (k.id == id) return k;
        return null;
    }

    /// The type's name, or "" for an id this document does not have.
    pub fn kindName(doc: *const ProjectDoc, id: i64) []const u8 {
        for (doc.kinds.items) |k| if (k.id == id) return k.name;
        return "";
    }

    /// The type's `#RRGGBB`, or the neutral grey when the id is unknown (a row
    /// deleted from under a node, an older file).
    pub fn kindColor(doc: *const ProjectDoc, id: i64) []const u8 {
        for (doc.kinds.items) |k| if (k.id == id) return k.color;
        return "#7A8296";
    }

    /// The type a new node gets: the project's first one, by `ord`.
    /// `project_id` picks which project's types to look at; null takes the
    /// first type the document has at all.
    pub fn defaultKindId(doc: *const ProjectDoc, project_id: ?i64) i64 {
        var best: ?NodeKind = null;
        for (doc.kinds.items) |k| {
            if (project_id) |pid| {
                if (k.project_id != pid) continue;
            }
            if (best == null or k.ord < best.?.ord or (k.ord == best.?.ord and k.id < best.?.id)) best = k;
        }
        return if (best) |k| k.id else 0;
    }

    pub fn hasDates(n: Node) bool {
        return n.start_at.len > 0 or n.due_at.len > 0;
    }

    /// The node's children, in `ord` order (already how the database sorts).
    pub fn children(doc: *const ProjectDoc, gpa: Allocator, parent_id: ?i64) !std.ArrayList(Node) {
        var out: std.ArrayList(Node) = .empty;
        errdefer out.deinit(gpa);
        for (doc.nodes.items) |n| {
            if (n.parent_id == parent_id) try out.append(gpa, n);
        }
        return out;
    }

    pub fn childCount(doc: *const ProjectDoc, parent_id: i64) usize {
        var n: usize = 0;
        for (doc.nodes.items) |node_| if (node_.parent_id) |p| {
            if (p == parent_id) n += 1;
        };
        return n;
    }

    /// Depth-first order, skipping the children of collapsed nodes when
    /// `skip_collapsed` (the outline and the canvas both want this).
    pub fn treeOrder(doc: *const ProjectDoc, gpa: Allocator, skip_collapsed: bool) !std.ArrayList(i64) {
        var out: std.ArrayList(i64) = .empty;
        errdefer out.deinit(gpa);
        try doc.appendSubtree(gpa, &out, null, skip_collapsed, 0);
        return out;
    }

    fn appendSubtree(
        doc: *const ProjectDoc,
        gpa: Allocator,
        out: *std.ArrayList(i64),
        parent_id: ?i64,
        skip_collapsed: bool,
        depth: u8,
    ) !void {
        if (depth > 64) return; // a malformed tree must not hang the UI
        for (doc.nodes.items) |n| {
            if (n.parent_id != parent_id) continue;
            try out.append(gpa, n.id);
            if (skip_collapsed and n.collapsed) continue;
            try doc.appendSubtree(gpa, out, n.id, skip_collapsed, depth + 1);
        }
    }

    /// The chain of parents from `id` up to the root, `id` excluded.
    pub fn ancestors(doc: *const ProjectDoc, gpa: Allocator, id: i64) !std.ArrayList(i64) {
        var out: std.ArrayList(i64) = .empty;
        errdefer out.deinit(gpa);
        var cur = doc.findNode(id) orelse return out;
        var guard: u8 = 0;
        while (cur.parent_id) |p| {
            try out.append(gpa, p);
            cur = doc.findNode(p) orelse break;
            guard += 1;
            if (guard > 64) break;
        }
        return out;
    }

    /// Whether `id` sits anywhere under `maybe_ancestor`. A node is not its
    /// own descendant, which is what keeps a reparent from making a cycle.
    pub fn isDescendant(doc: *const ProjectDoc, id: i64, maybe_ancestor: i64) bool {
        if (id == maybe_ancestor) return false;
        var cur = doc.findNode(id) orelse return false;
        var guard: u8 = 0;
        while (cur.parent_id) |p| {
            if (p == maybe_ancestor) return true;
            cur = doc.findNode(p) orelse return false;
            guard += 1;
            if (guard > 64) return false;
        }
        return false;
    }

    /// The parent a node may be moved under: not itself, not its own subtree.
    pub fn canReparent(doc: *const ProjectDoc, id: i64, new_parent: ?i64) bool {
        const p = new_parent orelse return true;
        if (p == id) return false;
        if (doc.findNode(p) == null) return false;
        return !doc.isDescendant(p, id);
    }

    /// The `ord` a new last child of `parent_id` gets.
    pub fn nextOrd(doc: *const ProjectDoc, parent_id: ?i64) i32 {
        var last: i32 = -1;
        for (doc.nodes.items) |n| {
            if (n.parent_id == parent_id) last = @max(last, n.ord);
        }
        return last + 1;
    }

    /// The file a node stands for, if it is a file node. The `files` row is
    /// the package entry's metadata; its `node_id` now names the file node
    /// itself (an attachment row names its owner).
    pub fn fileOfNode(doc: *const ProjectDoc, node_id: i64) ?FileRef {
        for (doc.files.items) |f| {
            if (f.node_id == node_id) return f;
        }
        return null;
    }

    pub fn isFileNode(doc: *const ProjectDoc, node_id: i64) bool {
        return doc.fileOfNode(node_id) != null;
    }

    pub fn filesOf(doc: *const ProjectDoc, gpa: Allocator, node_id: i64) !std.ArrayList(FileRef) {
        var out: std.ArrayList(FileRef) = .empty;
        errdefer out.deinit(gpa);
        for (doc.files.items) |f| if (f.node_id == node_id) try out.append(gpa, f);
        return out;
    }

    pub fn dueDate(doc: *const ProjectDoc, n: Node) ?Date {
        _ = doc;
        return Date.parse(n.due_at);
    }

    /// Due before today.
    pub fn isOverdue(doc: *const ProjectDoc, n: Node, now_day: Date) bool {
        _ = doc;
        const due = Date.parse(n.due_at) orelse return false;
        return Date.compare(due, now_day) == .lt;
    }

    /// `start_at`/`due_at` both set and in order (a bar the timeline can draw).
    pub fn rangeIsValid(n: Node) bool {
        const s = Date.parse(n.start_at) orelse return false;
        const d = Date.parse(n.due_at) orelse return false;
        return Date.compare(s, d) != .gt;
    }
};

// The calendar lives in `src/data/date.zig`; re-exported so `model.Date` keeps
// working for every caller.
pub const Date = model_date.Date;
pub const formatStampLocal = model_date.formatStampLocal;
pub const nowStamp = model_date.nowStamp;
pub const stampForName = model_date.stampForName;
pub const daysInMonth = model_date.daysInMonth;
pub const isLeapYear = model_date.isLeapYear;
pub const today = model_date.today;

pub const formatSize = model_date.formatSize;
