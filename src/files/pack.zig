//! The package side of the file jobs: after files are added, after entries
//! are dropped, and after `重新同步`. Both paths are incremental — unchanged
//! entries keep their compressed streams — and both run on the file worker.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const archive = @import("archive.zig");
const archive_sync = @import("archive_sync.zig");
const package_store = @import("package_store.zig");

/// The package after adding files: the old entries carried over untouched,
/// the new ones compressed from the working copy. This is the fast path: no
/// existing file is read or hashed, so adding to a project with a large
/// attachment does not re-check every attachment.
pub fn pack(
    c: *archive.Cache,
    gpa: Allocator,
    io: Io,
    data_root: []const u8,
    db_path: []const u8,
    project_id: i64,
    existing: []const archive.FileState,
    addeds: []const archive.Added,
) ![]u8 {
    var states: std.ArrayList(archive.FileState) = .empty;
    defer states.deinit(gpa);
    try states.appendSlice(gpa, existing);
    for (addeds) |a| try states.append(gpa, .{ .entry = a.entry, .size = a.size, .mtime = 0, .digest = 0 });

    const old = package_store.load(gpa, io, data_root, db_path, project_id) catch null;
    defer if (old) |b| gpa.free(b);
    // Appending needs no stamp for the existing files: their streams are
    // carried as they are, and 重新同步 is what looks for edits.
    return try archive_sync.appendFrom(c, old orelse &.{}, existing, addeds);
}

/// `重新同步`: a new package when a file changed, and the state of each file
/// as it was read. True when the package was written. `stamps` is the
/// caller's list, filled with entries borrowing `states`.
pub fn sync(
    gpa: Allocator,
    io: Io,
    data_root: []const u8,
    db_path: []const u8,
    project_id: i64,
    c: *archive.Cache,
    states: []const archive.FileState,
    stamps: *std.ArrayList(archive_sync.StampRow),
) !bool {
    const old = package_store.load(gpa, io, data_root, db_path, project_id) catch null;
    defer if (old) |b| gpa.free(b);
    const blob = try archive_sync.syncAndPackFrom(c, old orelse &.{}, states, stamps);
    const fresh = blob orelse return false;
    defer gpa.free(fresh);
    try package_store.save(gpa, io, data_root, db_path, project_id, fresh);
    return true;
}
