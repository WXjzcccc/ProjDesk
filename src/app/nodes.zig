//! The node's own writes: renaming, deleting, and every field the inspector
//! edits (type, priority, dates, notes, position, folding), plus re-parenting
//! and the collision pass a drop goes through.
//!
//! Split from `src/app/state.zig` by responsibility, like `src/app/files.zig` (attachments),
//! `src/app/groups.zig` (types and groups) and `src/app/library.zig` (opening a
//! library): that file holds the state machine, these hold families of writes.
const std = @import("std");
const model = @import("../data/model.zig");
const schema = @import("../data/schema.zig");
const palette = @import("../ui/palette.zig");
const layout = @import("../canvas/layout.zig");
const app = @import("state.zig");
const app_filework = @import("file_work.zig");
const State = app.State;

pub fn beginRename(s: *State, id: i64) void {
    const n = s.doc.findNode(id) orelse return;
    s.selection = id;
    s.renaming = id;
    s.rename_buf.set(n.title);
    s.rename_buf.focus();
    s.syncBuffers();
}

/// `Tab`: a child of the selection (a root when nothing is chosen).
pub fn createChild(s: *State) void {
    s.insertNodeAt(s.selection, s.doc.nextOrd(s.selection));
}

/// `Enter`: a new sibling, appended under the same parent. Appending (not
/// wedging it between two cards) is what keeps the card's place and its
/// `ord` agreeing without a reflow of every later sibling.
pub fn createSibling(s: *State) void {
    const n = s.selected() orelse return s.createChild();
    s.insertNodeAt(n.parent_id, s.doc.nextOrd(n.parent_id));
}

/// Adds a node under `parent` (or as a root).
///
/// Every field that names another row is taken from the parent, never from
/// `State`: a group's document holds several projects at once, so
/// `s.project_id` can belong to a different project than the parent does —
/// that is exactly the row no view can draw.
pub fn insertNodeAt(s: *State, parent: ?i64, ord: i32) void {
    s.insertNodeAtSpot(parent, ord, null);
}

/// `insertNodeAt`, plus a world point for a node born under the pointer
/// rather than in the next free column.
pub fn insertNodeAtSpot(s: *State, parent: ?i64, ord: i32, at: ?layout.Vec2) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    const parent_node = if (parent) |p| s.doc.findNode(p) else null;
    // A file is a leaf: its children would be files of a file, which is
    // not a thing the product has.
    if (parent_node) |pn| {
        if (s.doc.fileOfNode(pn.id) != null) {
            s.setToast("文件节点不能有子节点");
            return;
        }
    }
    const pid = if (parent_node) |pn| pn.project_id else s.project_id;
    // A fresh library has no project at all: there is nothing to put a node
    // in, and the empty state is where the way out is offered.
    if (pid == 0) {
        s.setToast("先新建一个项目");
        return;
    }

    // Appended where its siblings are: the parent's next column, one row
    // below the lowest card already there, not a fixed offset that would
    // drift past the subtree it belongs to.
    var x: f32 = palette.node_pad_x;
    var y: f32 = 40;
    if (parent_node) |pn| {
        x = pn.x + palette.node_gap_x;
        y = pn.y;
        for (s.doc.nodes.items) |other| {
            if (other.parent_id == null or other.parent_id.? != pn.id) continue;
            y = @max(y, other.y + layout.nodeSize(&s.doc, other.id).h + palette.gap_md);
        }
    } else if (s.doc.nodes.items.len > 0) {
        for (s.doc.nodes.items) |other| {
            if (other.parent_id != null) continue;
            y = @max(y, other.y + layout.nodeSize(&s.doc, other.id).h + palette.gap_md);
        }
    }
    // Born clear of its neighbours, exactly as a dropped card is.
    const spot = s.clearSpot(0, at orelse .{ .x = x, .y = y });
    const id = schema.insertNode(st, s.io, .{
        .project_id = pid,
        .parent_id = parent,
        .title = "新节点",
        .kind_id = s.doc.defaultKindId(pid),
        .x = spot.x,
        .y = spot.y,
        .ord = ord,
    }) catch return s.failure();

    // A new child of a folded group would be invisible; open it.
    if (parent_node) |pn| {
        if (pn.collapsed) s.toggleCollapsed(pn.id);
    }
    s.afterWrite();
    s.select(id);
    // The rename field only exists on the canvas: setting it from another
    // view would leave a field nobody draws holding the keyboard.
    if (s.mode == .canvas) {
        s.renaming = id;
        s.rename_buf.set("新节点");
        s.rename_buf.focus();
    }
    // A node placed at the pointer is already where the eye is; centering
    // it would undo the point the user just picked.
    if (at == null) s.centerOn(id);
}

/// The empty canvas menu: a new root at the world point it was opened on.
pub fn createNodeAt(s: *State, world: layout.Vec2) void {
    s.insertNodeAtSpot(null, s.doc.nextOrd(null), world);
}

pub fn renameNode(s: *State, id: i64, title: []const u8) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    // A file node's title is its file's name: renaming one renames the file
    // in the working copy and in the package too, so the two never disagree.
    if (s.doc.fileOfNode(id)) |f| return app.fileedit.renameFile(s, f, title);
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findNode(id) orelse return;
    if (title.len == 0 or std.mem.eql(u8, copy.title, title)) return;
    copy.title = title;
    schema.updateNode(st, s.io, copy) catch return s.failure();
    s.afterWrite();
}

pub fn deleteNode(s: *State, id: i64) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    // The `files` rows of the subtree go with it (a cascade). The package
    // has to drop those entries too, or it would keep carrying files of a
    // node the project no longer has. The names are copied first: the
    // reload below frees the document they point into.
    var entries = std.ArrayList([]const u8).empty;
    defer {
        for (entries.items) |e| s.gpa.free(e);
        entries.deinit(s.gpa);
    }
    for (s.doc.files.items) |f| {
        if (f.node_id != id and !s.doc.isDescendant(f.node_id, id)) continue;
        const copy = s.gpa.dupe(u8, f.entry) catch continue;
        entries.append(s.gpa, copy) catch s.gpa.free(copy);
    }
    schema.deleteNode(st, id) catch return s.failure();
    if (s.selection == id) s.selection = null;
    s.renaming = null;
    s.afterWrite();
    s.selectFirst();
    // The rows are gone; the package follows on the worker, so the spinner
    // keeps turning while the ZIP is copied without the dropped entries.
    if (!app_filework.beginRepack(s, entries.items)) s.fail();
}

pub fn setKindId(s: *State, id: i64, kind_id: i64) void {
    s.edit(id, .{ .kind_id = kind_id });
}

pub fn setPriority(s: *State, id: i64, prio: model.Priority) void {
    s.edit(id, .{ .prio = prio });
}

pub fn edit(s: *State, id: i64, change: struct {
    title: ?[]const u8 = null,
    kind_id: ?i64 = null,
    prio: ?model.Priority = null,
}) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findNode(id) orelse return;
    if (change.title) |v| copy.title = v;
    if (change.kind_id) |v| copy.kind_id = v;
    if (change.prio) |v| copy.prio = v;
    schema.updateNode(st, s.io, copy) catch return s.failure();
    s.afterWrite();
}

pub fn setDates(s: *State, id: i64, start: []const u8, due: []const u8) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findNode(id) orelse return;
    copy.start_at = start;
    copy.due_at = due;
    schema.updateNode(st, s.io, copy) catch return s.failure();
    s.afterWrite();
}

pub fn setNotes(s: *State, id: i64, notes: []const u8) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findNode(id) orelse return;
    if (std.mem.eql(u8, copy.notes, notes)) return;
    copy.notes = notes;
    schema.updateNode(st, s.io, copy) catch return s.failure();
    s.afterWrite();
}

/// `want`, moved off any other card it would sit on. The card's own subtree
/// is not "another card": dragging a group must not be pushed by its children.
pub fn clearSpot(s: *const State, id: i64, want: layout.Vec2) layout.Vec2 {
    var others = std.ArrayList(layout.Footprint).empty;
    defer others.deinit(s.gpa);
    for (s.doc.nodes.items) |n| {
        if (n.id == id or (id != 0 and s.doc.isDescendant(n.id, id))) continue;
        const size = layout.nodeSize(&s.doc, n.id);
        others.append(s.gpa, .{ .x = n.x, .y = n.y, .w = size.w, .h = size.h }) catch break;
    }
    return layout.freeSpot(others.items, want, layout.nodeSize(&s.doc, id));
}

/// Puts one node at exactly `(x, y)` — the end of a drag, or where a
/// re-parented card lands under its new parent.
///
/// Only that node moves: its children keep their places and their connectors
/// stretch, and nothing is pushed off other cards. A card put somewhere stays
/// where the person put it.
pub fn moveNodeTo(s: *State, id: i64, x: f32, y: f32) void {
    if (s.readOnly()) return s.groupIsReadOnly();
    const st = s.db() orelse return s.failure();
    const n = s.doc.node(id) orelse return;
    n.x = x;
    n.y = y;
    schema.updateNode(st, s.io, n.*) catch return s.failure();
    s.afterWrite();
}

pub fn toggleCollapsed(s: *State, id: i64) void {
    const st = s.db() orelse return s.failure();
    var copy = s.doc.findNode(id) orelse return;
    copy.collapsed = !copy.collapsed;
    schema.updateNode(st, s.io, copy) catch return s.failure();
    s.afterWrite();
}

/// `new_parent` becomes this node's parent; refused when that would close
/// a cycle. The node is placed under its new parent so the tree reads well.
pub fn reparent(s: *State, id: i64, new_parent: ?i64) bool {
    if (s.readOnly()) {
        s.groupIsReadOnly();
        return false;
    }
    const st = s.db() orelse return false;
    if (new_parent) |p| {
        if (s.doc.fileOfNode(p) != null) {
            s.setToast("文件节点不能有子节点");
            return false;
        }
    }
    if (!s.doc.canReparent(id, new_parent)) {
        s.setToast("不能挂到自己的子节点下");
        return false;
    }
    const ord = s.doc.nextOrd(new_parent);
    schema.moveNode(st, s.io, s.project_id, id, new_parent, ord) catch {
        s.failure();
        return false;
    };
    s.afterWrite();
    if (s.doc.findNode(id)) |n| {
        var x = n.x;
        var y = n.y;
        if (new_parent) |p| {
            if (s.doc.findNode(p)) |pn| {
                // As the new parent's last child: same column as its
                // children, one row below the lowest card already there.
                var bottom = pn.y;
                var has_kids = false;
                for (s.doc.nodes.items) |other| {
                    if (other.parent_id == null or other.parent_id.? != p) continue;
                    if (other.id == id) continue;
                    has_kids = true;
                    bottom = @max(bottom, other.y + layout.nodeSize(&s.doc, other.id).h);
                }
                x = pn.x + palette.node_gap_x;
                y = if (has_kids) bottom + palette.gap_md else pn.y;
            }
        }
        s.moveNodeTo(id, x, y);
    }
    return true;
}
