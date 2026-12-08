//! Reading a project (or a whole group) into a `model.ProjectDoc`: every table
//! of one project, concatenated for each member of a group.
//!
//! Split out of `src/data/schema.zig` (the writes) so both stay under the 600-line
//! ceiling; re-exported from there, so callers keep saying `schema.loadProject`.
//!
//! Rows are read into structs and their strings land in the document's arena,
//! so a project frees in one call and no field is copied twice.
const std = @import("std");
const model = @import("model.zig");
const store_mod = @import("store.zig");
const Allocator = std.mem.Allocator;
const Store = store_mod.Store;

fn clampU8(v: i64, lo: u8, hi: u8) u8 {
    return @intCast(std.math.clamp(v, @as(i64, lo), @as(i64, hi)));
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

// --------------------------------------------------------- loading a project

/// Reads one project whole. Strings are copied into the document's arena.
pub fn loadProject(s: *Store, gpa: Allocator, project_id: i64) !model.ProjectDoc {
    var doc = model.ProjectDoc.init(gpa);
    errdefer doc.deinit();
    {
        const row = (try projectRow(s, &doc, project_id)) orelse return error.NotFound;
        doc.project = row;
        try doc.projects.append(doc.allocator(), row);
    }
    try appendProject(s, &doc, project_id);
    return doc;
}

/// Every project of a group, in one document: each project's roots are the
/// document's roots, so the canvas shows one tree per project side by side.
///
/// `doc.project` carries the group's name (id 0, since a group is not a
/// project) and `doc.projects` lists the members; a group that does not exist,
/// or has no projects, gives an empty document with just its name.
pub fn loadGroup(s: *Store, gpa: Allocator, group_id: i64) !model.ProjectDoc {
    var doc = model.ProjectDoc.init(gpa);
    errdefer doc.deinit();
    const a = doc.allocator();

    var group_name: []const u8 = "";
    {
        const Row = struct { id: i64, name: []u8, ord: i64 };
        var rows = try s.rows(Row, a, "SELECT id, name, ord FROM groups WHERE id=?1;", .{group_id});
        defer rows.deinit();
        if (try rows.next()) |row| {
            group_name = row.name;
            doc.group = .{ .id = row.id, .name = row.name, .ord = clampI32(row.ord) };
        }
    }
    doc.project = .{ .name = group_name };

    var ids: std.ArrayList(i64) = .empty;
    defer ids.deinit(a);
    {
        const Row = struct { id: i64 };
        var rows = try s.rows(Row, a, "SELECT id FROM projects WHERE group_id=?1 ORDER BY id;", .{group_id});
        defer rows.deinit();
        while (try rows.next()) |row| try ids.append(a, row.id);
    }
    for (ids.items) |pid| {
        const row = (try projectRow(s, &doc, pid)) orelse continue;
        try doc.projects.append(a, row);
        try appendProject(s, &doc, pid);
    }
    return doc;
}

/// One project's row, read into the document's arena.
fn projectRow(s: *Store, doc: *model.ProjectDoc, project_id: i64) !?model.Project {
    const Row = struct {
        id: i64,
        name: []u8,
        goal: []u8,
        created_at: []u8,
        updated_at: []u8,
        group_id: ?i64,
    };
    var rows = try s.rows(Row, doc.allocator(), "SELECT id, name, goal, created_at, updated_at, group_id FROM projects WHERE id=?1;", .{project_id});
    defer rows.deinit();
    const row = (try rows.next()) orelse return null;
    return .{
        .id = row.id,
        .name = row.name,
        .goal = row.goal,
        .created_at = row.created_at,
        .updated_at = row.updated_at,
        .group_id = row.group_id,
    };
}

/// One project's node types, nodes, edges and files,
/// appended to `doc`. Called once per project, so a group document is the
/// concatenation of its members (ids are globally unique, nothing collides).
fn appendProject(s: *Store, doc: *model.ProjectDoc, project_id: i64) !void {
    const a = doc.allocator();
    {
        const Row = struct {
            id: i64,
            project_id: i64,
            name: []u8,
            color: []u8,
            ord: i64,
        };
        var rows = try s.rows(Row, a, "SELECT id, project_id, name, color, ord FROM kinds WHERE project_id=?1 ORDER BY ord, id;", .{project_id});
        defer rows.deinit();
        while (try rows.next()) |row| try doc.kinds.append(a, .{
            .id = row.id,
            .project_id = row.project_id,
            .name = row.name,
            .color = row.color,
            .ord = clampI32(row.ord),
        });
    }
    {
        const Row = struct {
            id: i64,
            parent_id: ?i64,
            title: []u8,
            kind_id: i64,
            prio: i64,
            start_at: []u8,
            due_at: []u8,
            notes: []u8,
            x: f32,
            y: f32,
            collapsed: bool,
            ord: i64,
        };
        var rows = try s.rows(Row, a, "SELECT id, parent_id, title, kind_id, prio, start_at, due_at, notes, x, y, collapsed, ord FROM nodes WHERE project_id=?1 ORDER BY ord, id;", .{project_id});
        defer rows.deinit();
        while (try rows.next()) |row| {
            var name: []const u8 = "";
            for (doc.kinds.items) |k| {
                if (k.id == row.kind_id) name = k.name;
            }
            try doc.nodes.append(a, .{
                .id = row.id,
                .project_id = project_id,
                .parent_id = row.parent_id,
                .title = row.title,
                .kind_id = row.kind_id,
                .kind = model.Kind.parse(name),
                .prio = @fromBackingInt(@intCast(clampU8(row.prio, 0, 2))),
                .start_at = row.start_at,
                .due_at = row.due_at,
                .notes = row.notes,
                .x = row.x,
                .y = row.y,
                .collapsed = row.collapsed,
                .ord = clampI32(row.ord),
            });
        }
    }
    {
        const Row = struct { id: i64, from_node: i64, to_node: i64, label: []u8 };
        var rows = try s.rows(Row, a, "SELECT id, from_node, to_node, label FROM edges WHERE project_id=?1 ORDER BY id;", .{project_id});
        defer rows.deinit();
        while (try rows.next()) |row| try doc.edges.append(a, .{
            .id = row.id,
            .project_id = project_id,
            .from_node = row.from_node,
            .to_node = row.to_node,
            .label = row.label,
        });
    }
    {
        const Row = struct {
            id: i64,
            node_id: ?i64,
            name: []u8,
            entry: []u8,
            size: i64,
            mtime: i64,
            added_at: []u8,
            digest: i64,
            sha256: []u8,
        };
        var rows = try s.rows(Row, a, "SELECT id, node_id, name, entry, size, mtime, added_at, digest, sha256 FROM files WHERE project_id=?1 ORDER BY id;", .{project_id});
        defer rows.deinit();
        while (try rows.next()) |row| try doc.files.append(a, .{
            .id = row.id,
            .project_id = project_id,
            .node_id = row.node_id orelse 0,
            .name = row.name,
            .entry = row.entry,
            .size = row.size,
            .mtime = row.mtime,
            .added_at = row.added_at,
            .digest = row.digest,
            .sha256 = row.sha256,
        });
    }
}
