//! Pictures of the files themselves, for the canvas's file cards.
//!
//! A file card used to wear the system's icon for its extension; a photograph
//! or a screenshot is more use as itself. Only small pictures are read (a
//! megabyte is already a large card's worth) and what is read stays here, so
//! a card that is redrawn every frame costs one read for the whole session.
//!
//! The cache is held by the state, not by the frame: the bytes are the app's
//! as long as the file is on the canvas.
const std = @import("std");

/// The largest file whose own picture a card shows. Larger pictures are not
/// thumbnails anyone reads at card size, and reading them would be the one
/// slow thing in a frame.
pub const max_file_bytes: usize = 1 << 20;

/// What all the thumbnails together may hold. Cards are small, but a project
/// of many screenshots would otherwise keep every one of them.
const max_total: usize = 16 << 20;

pub const Cache = struct {
    map: std.AutoHashMapUnmanaged(i64, []u8) = .empty,
    bytes: usize = 0,

    /// The picture read for file `id`, or null when it is not here yet.
    pub fn get(self: *Cache, id: i64) ?[]const u8 {
        return self.map.get(id);
    }

    /// Keeps `bytes` (its own now) for file `id`. Null when it cannot be
    /// kept: too big on its own, or there was no room to remember it.
    pub fn put(self: *Cache, gpa: std.mem.Allocator, id: i64, bytes: []u8) ?[]const u8 {
        if (bytes.len > max_total) {
            gpa.free(bytes);
            return null;
        }
        // A full cache starts over rather than forgetting one picture at a
        // time: the next card reads its own file and nothing else does.
        if (self.bytes + bytes.len > max_total) self.clear(gpa);
        const gop = self.map.getOrPut(gpa, id) catch {
            gpa.free(bytes);
            return null;
        };
        if (gop.found_existing) {
            gpa.free(gop.value_ptr.*);
            gop.value_ptr.* = bytes;
        } else {
            gop.value_ptr.* = bytes;
            self.bytes += bytes.len;
        }
        return bytes;
    }

    pub fn clear(self: *Cache, gpa: std.mem.Allocator) void {
        var it = self.map.valueIterator();
        while (it.next()) |v| gpa.free(v.*);
        self.map.clearRetainingCapacity();
        self.bytes = 0;
    }

    pub fn deinit(self: *Cache, gpa: std.mem.Allocator) void {
        self.clear(gpa);
        self.map.deinit(gpa);
    }
};

test "thumbs: the same file is read once, and a full cache starts over" {
    const gpa = std.testing.allocator;
    var cache: Cache = .{};
    defer cache.deinit(gpa);

    try std.testing.expect(cache.get(7) == null);
    const first = try gpa.dupe(u8, "a picture");
    const kept = cache.put(gpa, 7, first) orelse return error.NotKept;
    try std.testing.expectEqualStrings("a picture", kept);
    try std.testing.expect(cache.get(7) != null);
    try std.testing.expectEqual(@as(usize, 9), cache.bytes);

    // Nearly a whole cache: the old picture is dropped to make room, and the
    // one that did not fit is refused without taking the cache with it.
    const big = try gpa.alloc(u8, max_total - 4);
    @memset(big, 0);
    _ = cache.put(gpa, 8, big) orelse return error.NotKept;
    try std.testing.expect(cache.get(7) == null);
    try std.testing.expect(cache.get(8) != null);
    try std.testing.expectEqual(max_total - 4, cache.bytes);
    const huge = try gpa.alloc(u8, max_total + 1);
    @memset(huge, 0);
    try std.testing.expect(cache.put(gpa, 9, huge) == null);
    try std.testing.expect(cache.get(8) != null);
}
