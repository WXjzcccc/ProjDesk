//! A project's package is a ZIP on disk, not a BLOB in the database: the
//! database holds projects, nodes and rows, the packages live beside it.
//!
//! `<root>/packages/<db tag>/<project id>.zip`, so a copied `projects.db`
//! stays small and a backup is "copy the folder".
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const archive = @import("archive.zig");
const data_paths = @import("../app/paths.zig");

/// The package file's path for a project.
pub fn path(gpa: Allocator, root: []const u8, db_path: []const u8, project_id: i64) ![]u8 {
    return data_paths.packagePath(gpa, root, db_path, project_id);
}

/// The package's bytes, or null when the project has none.
pub fn load(gpa: Allocator, io: Io, root: []const u8, db_path: []const u8, project_id: i64) !?[]u8 {
    const p = try path(gpa, root, db_path, project_id);
    defer gpa.free(p);
    return data_paths.readPackage(gpa, io, p);
}

/// Writes the package (atomic: a temp file renamed over the old one).
pub fn save(gpa: Allocator, io: Io, root: []const u8, db_path: []const u8, project_id: i64, blob: []const u8) !void {
    const p = try path(gpa, root, db_path, project_id);
    defer gpa.free(p);
    try data_paths.writePackage(io, p, blob);
}

/// Size and stamp of a package file. The stamp lives in the struct, not in an
/// allocation: the summary line asks for it on every frame.
pub const Info = struct {
    stamp_buf: [16]u8 = @splat(0),
    stamp_len: u8 = 0,
    bytes: i64 = 0,

    /// `YYYY-MM-DD HH:MM`, the file's modification time. Takes a pointer
    /// on purpose: a slice into a by-value copy of the struct would point at
    /// a temporary that is gone by the time the caller formats it.
    pub fn builtAt(self: *const Info) []const u8 {
        return self.stamp_buf[0..self.stamp_len];
    }
};

/// Size and stamp of the file, for the summary line.
pub fn info(gpa: Allocator, io: Io, root: []const u8, db_path: []const u8, project_id: i64) !?Info {
    const p = try path(gpa, root, db_path, project_id);
    defer gpa.free(p);
    const st = Io.Dir.cwd().statFile(io, p, .{}) catch |e| switch (e) {
        error.FileNotFound => return null,
        else => return e,
    };
    if (st.kind != .file) return null;
    var out: Info = .{ .bytes = @intCast(st.size) };
    const text = stamp(&out.stamp_buf, st);
    out.stamp_len = @intCast(text.len);
    return out;
}

fn stamp(buf: *[16]u8, st: Io.File.Stat) []const u8 {
    // The file's own mtime, in the same YYYY-MM-DD HH:MM shape the database
    // used before packages moved out of it.
    const secs: i64 = @intCast(@divFloor(st.mtime.toNanoseconds(), std.time.ns_per_s));
    const epoch = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(secs, 0)) };
    const day = epoch.getEpochDay();
    const year_day = day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_secs = epoch.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
    }) catch buf[0..0];
}

/// Deletes a project's package (a project that is gone has no file to keep).
pub fn remove(gpa: Allocator, io: Io, root: []const u8, db_path: []const u8, project_id: i64) void {
    const p = path(gpa, root, db_path, project_id) catch return;
    defer gpa.free(p);
    Io.Dir.cwd().deleteFile(io, p) catch {};
}
