//! Where the app keeps its data, and the one setting that moves it.
//!
//! Everything a library owns lives under one root: the SQLite file, the ZIP
//! packages, and the unpacked working copies. Two roots are offered:
//! `%LOCALAPPDATA%\ProjDesk` and `<folder of the exe>\ProjDeskData`; the
//! choice is a two-word file in the appdata folder, because that is the only
//! place that can be found before the root itself is known.
//!
//! Layout under a root:
//!   projects.db
//!   packages\<db tag>\<project id>.zip
//!   files\<db tag>\<project id>\...
const std = @import("std");
const Io = std.Io;
const archive = @import("../files/archive.zig");

pub const Location = enum { appdata, appdir };

pub fn parse(text: []const u8) Location {
    return std.meta.stringToEnum(Location, std.mem.trim(u8, text, " \r\n\t")) orelse .appdata;
}

/// `%LOCALAPPDATA%\ProjDesk\location`: the pointer to the root, kept in the
/// default place so a moved library is still found next time.
pub fn configFile(gpa: std.mem.Allocator) ![]u8 {
    var map = try std.process.Environ.createMap(.{ .block = .global }, gpa);
    defer map.deinit();
    const local = map.get("LOCALAPPDATA") orelse return error.AppDataDirUnavailable;
    return Io.Dir.path.join(gpa, &.{ local, "ProjDesk", "location" });
}

pub fn loadLocation(gpa: std.mem.Allocator, io: Io) Location {
    const path = configFile(gpa) catch return .appdata;
    defer gpa.free(path);
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64)) catch return .appdata;
    defer gpa.free(bytes);
    return parse(bytes);
}

pub fn storeLocation(gpa: std.mem.Allocator, io: Io, loc: Location) !void {
    // A test run must leave the real appdata alone: the pointer is the one
    // file that lives outside the library, so it is the one a test cannot
    // redirect with a temp folder.
    if (comptime @import("builtin").is_test) return;
    const path = try configFile(gpa);
    defer gpa.free(path);
    if (Io.Dir.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
    try Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = @tagName(loc),
    });
}

/// The folder that holds everything for `loc`.
pub fn rootFor(gpa: std.mem.Allocator, io: Io, loc: Location) ![]u8 {
    switch (loc) {
        .appdir => {
            const exe_dir = try std.process.executableDirPathAlloc(io, gpa);
            defer gpa.free(exe_dir);
            return Io.Dir.path.join(gpa, &.{ exe_dir, "ProjDeskData" });
        },
        .appdata => {
            var map = try std.process.Environ.createMap(.{ .block = .global }, gpa);
            defer map.deinit();
            const local = map.get("LOCALAPPDATA") orelse return error.AppDataDirUnavailable;
            return Io.Dir.path.join(gpa, &.{ local, "ProjDesk" });
        },
    }
}

pub fn dbPathIn(root: []const u8, gpa: std.mem.Allocator) ![]u8 {
    return Io.Dir.path.join(gpa, &.{ root, "projects.db" });
}

pub fn filesRootIn(root: []const u8, gpa: std.mem.Allocator) ![]u8 {
    return Io.Dir.path.join(gpa, &.{ root, "files" });
}

/// `<root>/packages/<db tag>/<project id>.zip`.
pub fn packagePath(gpa: std.mem.Allocator, root: []const u8, db_path: []const u8, project_id: i64) ![]u8 {
    var tag_buf: [8]u8 = undefined;
    const tag = archive.dbTag(db_path, &tag_buf);
    const name = try std.fmt.allocPrint(gpa, "{d}.zip", .{project_id});
    defer gpa.free(name);
    return Io.Dir.path.join(gpa, &.{ root, "packages", tag, name });
}

/// The ZIP's bytes, or null when the project has no package file yet.
pub fn readPackage(gpa: std.mem.Allocator, io: Io, path: []const u8) !?[]u8 {
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch |e| switch (e) {
        error.FileNotFound => return null,
        else => return e,
    };
    if (st.kind != .file) return null;
    if (st.size > archive.max_package_bytes) return error.PackageTooLarge;
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(archive.max_package_bytes)) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return e,
    };
}

/// Writes the package beside the old one and renames it into place, so a
/// crash halfway through leaves the previous ZIP intact.
pub fn writePackage(io: Io, path: []const u8, blob: []const u8) !void {
    if (Io.Dir.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
    const tmp = try std.fmt.allocPrint(std.heap.page_allocator, "{s}.tmp", .{path});
    defer std.heap.page_allocator.free(tmp);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = blob });
    Io.Dir.renameAbsolute(tmp, path, io) catch |e| switch (e) {
        // Windows refuses a rename over an existing file: drop it and retry.
        error.AccessDenied, error.PermissionDenied, error.FileBusy, error.IsDir => {
            Io.Dir.cwd().deleteFile(io, path) catch {};
            try Io.Dir.renameAbsolute(tmp, path, io);
        },
        else => return e,
    };
}
