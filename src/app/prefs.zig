//! The library's two display preferences: the colour theme and whether the
//! canvas shows its shortcut legend. Both live in the library's `meta` table
//! (so they travel with the project), and both are read once at startup.
//!
//! Kept out of `src/app/state.zig` because that file is the state machine; these are a
//! pair of small reads and writes of their own.
const std = @import("std");
const schema = @import("../data/schema.zig");
const palette = @import("../ui/palette.zig");
const app = @import("state.zig");
const State = app.State;

/// Reads the library's theme choice and installs it. A missing or unknown
/// key falls back to 午夜; a fresh library has no key yet. The legend is on
/// unless the library says it was turned off.
pub fn applyStored(s: *State) void {
    s.theme = .midnight;
    palette.applyTheme(.midnight);
    const st = s.db() orelse return;
    const name = schema.readMeta(st, s.gpa, "theme") catch return;
    if (name) |text| {
        defer s.gpa.free(text);
        if (std.meta.stringToEnum(palette.ThemeId, text)) |id| {
            s.theme = id;
            palette.applyTheme(id);
        }
    }
    const hints = schema.readMeta(st, s.gpa, "hints") catch null;
    if (hints) |text| {
        defer s.gpa.free(text);
        s.show_hints = !std.mem.eql(u8, text, "off");
    }
}

/// Switches the whole app to one of the five themes and remembers it.
pub fn setTheme(s: *State, id: palette.ThemeId) void {
    s.theme = id;
    palette.applyTheme(id);
    if (s.db()) |st| schema.writeMeta(st, "theme", @tagName(id)) catch {};
}

/// Turns the canvas's shortcut legend on or off, and remembers it.
pub fn setShowHints(s: *State, on: bool) void {
    s.show_hints = on;
    if (s.db()) |st| schema.writeMeta(st, "hints", if (on) "on" else "off") catch {};
}

/// Whether an inspector section is open. Everything starts open; a fold is a
/// per-run choice, not something written to the library.
pub fn sectionOpen(s: *const State, which: app.Section) bool {
    const bit: u3 = @intCast(@backingInt(which));
    return s.folded & (@as(u8, 1) << bit) == 0;
}

pub fn toggleSection(s: *State, which: app.Section) void {
    const bit: u3 = @intCast(@backingInt(which));
    s.folded ^= @as(u8, 1) << bit;
}
