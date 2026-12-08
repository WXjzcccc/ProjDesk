//! Node types and project groups: the two "every project decides for itself"
//! tables. Split out of `src/data/schema.zig` (which re-exports them) so both stay
//! under the 600-line ceiling.
const std = @import("std");
const model = @import("model.zig");
const store_mod = @import("store.zig");
const Allocator = std.mem.Allocator;
const Store = store_mod.Store;

fn requireRow(s: *Store) !void {
    if (s.changes() == 0) {
        s.setErrText("没有找到要改动的记录");
        return error.NotFound;
    }
}

fn clampI32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

// ------------------------------------------------------------------ kinds

/// One node type of a project (`model.NodeKind`).
pub fn insertKind(s: *Store, k: model.NodeKind) !i64 {
    try s.run("INSERT INTO kinds(project_id, name, color, ord) VALUES(?1,?2,?3,?4);", .{ k.project_id, k.name, k.color, k.ord });
    return s.lastInsertId();
}

pub fn updateKind(s: *Store, k: model.NodeKind) !void {
    try s.run("UPDATE kinds SET name=?1, color=?2, ord=?3 WHERE id=?4;", .{ k.name, k.color, k.ord, k.id });
    try requireRow(s);
}

/// Removes a type, first moving its project's nodes to `fallback_id` so no
/// node is left pointing at a row that is gone.
pub fn deleteKind(s: *Store, id: i64, fallback_id: i64) !void {
    try s.begin();
    errdefer s.rollback();
    try s.run("UPDATE nodes SET kind_id=?1 WHERE kind_id=?2;", .{ fallback_id, id });
    try s.run("DELETE FROM kinds WHERE id=?1;", .{id});
    try s.commit();
}

pub fn listKinds(s: *Store, gpa: Allocator, project_id: i64) !std.ArrayList(model.NodeKind) {
    var out: std.ArrayList(model.NodeKind) = .empty;
    errdefer {
        for (out.items) |k| gpa.free(k.name);
        for (out.items) |k| gpa.free(k.color);
        out.deinit(gpa);
    }
    const Row = struct { id: i64, project_id: i64, name: []const u8, color: []const u8, ord: i64 };
    var rows = try s.rows(Row, gpa, "SELECT id, project_id, name, color, ord FROM kinds WHERE project_id=?1 ORDER BY ord, id;", .{project_id});
    defer rows.deinit();
    while (try rows.next()) |row| try out.append(gpa, .{
        .id = row.id,
        .project_id = row.project_id,
        .name = row.name,
        .color = row.color,
        .ord = clampI32(row.ord),
    });
    return out;
}

pub fn kindsDeinit(gpa: Allocator, list: *std.ArrayList(model.NodeKind)) void {
    for (list.items) |k| {
        gpa.free(k.name);
        gpa.free(k.color);
    }
    list.deinit(gpa);
}

// ----------------------------------------------------------------- groups

pub fn listGroups(s: *Store, gpa: Allocator) !std.ArrayList(model.Group) {
    var out: std.ArrayList(model.Group) = .empty;
    errdefer groupsDeinit(gpa, &out);
    const Row = struct { id: i64, name: []const u8, ord: i64 };
    var rows = try s.rows(Row, gpa, "SELECT id, name, ord FROM groups ORDER BY ord, id;", .{});
    defer rows.deinit();
    while (try rows.next()) |row| try out.append(gpa, .{
        .id = row.id,
        .name = row.name,
        .ord = clampI32(row.ord),
    });
    return out;
}

pub fn groupsDeinit(gpa: Allocator, list: *std.ArrayList(model.Group)) void {
    for (list.items) |g| gpa.free(g.name);
    list.deinit(gpa);
}

pub fn createGroup(s: *Store, io: std.Io, name: []const u8) !i64 {
    _ = io;
    try s.run("INSERT INTO groups(name, ord) VALUES(?1, (SELECT coalesce(max(ord), -1) + 1 FROM groups));", .{name});
    return s.lastInsertId();
}

pub fn renameGroup(s: *Store, id: i64, name: []const u8) !void {
    try s.run("UPDATE groups SET name=?1 WHERE id=?2;", .{ name, id });
    try requireRow(s);
}

/// Deletes a group; its projects stay, with `group_id` set to NULL by the
/// foreign key.
pub fn deleteGroup(s: *Store, id: i64) !void {
    try s.run("DELETE FROM groups WHERE id=?1;", .{id});
}

pub fn setProjectGroup(s: *Store, project_id: i64, group_id: ?i64) !void {
    try s.run("UPDATE projects SET group_id=?1 WHERE id=?2;", .{ group_id, project_id });
    try requireRow(s);
}
