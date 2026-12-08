//! The quick switcher: `Ctrl+K` (⌘K on the Mac) opens a field and a short
//! list of node titles; picking one selects it and brings its card to the
//! middle of the canvas.
//!
//! It is the answer to the one thing the outline cannot do at scale: a
//! project of fifty nodes is a lot of scrolling, and the reader usually knows
//! the name of what they want.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

/// How many rows the list shows: enough to mean something, few enough that
/// the field stays where it is.
const max_rows = 8;

pub fn open(s: *State) void {
    s.search_open = true;
    s.search_buf.clear();
    s.search_buf.focus();
}

pub fn close(s: *State) void {
    s.search_open = false;
    s.search_buf.clear();
}

/// A case-insensitive substring match: what a reader types is rarely the
/// exact case of the title.
fn matches(title: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (title.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= title.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(title[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// The nodes the field would offer, in tree order.
fn hits(s: *const State, out: []i64) []i64 {
    const needle = s.search_buf.text();
    var n: usize = 0;
    var order = s.doc.treeOrder(s.gpa, true) catch return out[0..0];
    defer order.deinit(s.gpa);
    for (order.items) |id| {
        if (n == out.len) break;
        const node_ = s.doc.findNode(id) orelse continue;
        if (!matches(node_.title, needle)) continue;
        out[n] = id;
        n += 1;
    }
    return out[0..n];
}

/// Takes the first match: Enter, or a clicked row.
pub fn choose(s: *State, id: i64) void {
    s.select(id);
    if (s.mode != .canvas) s.mode = .canvas;
    s.centerOn(id);
    close(s);
}

pub fn overlay(s: *State, c: *ui.Context) void {
    if (!s.search_open) return;
    const backdrop = ui.div(c).fixed().sizeFull().bg(ui.Color.black.alpha(0.35)).occlude().itemsCenter().justifyCenter();
    defer backdrop.end();
    const panel = ui.div(c).column().w(460).p(12).gap(8).rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).occlude();
    defer panel.end();

    const field_box = ui.div(c).row().wFull().h(34).px(10).rounded(8).itemsCenter().gap(8)
        .bg(palette.panel_alt).border(palette.accent);
    {
        defer field_box.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = palette.muted, .frame = 14 });
        const res = ui.textField(c, &s.search_buf, .{
            .width = .fill,
            .size = 13,
            .bare = true,
            .placeholder = "找节点、跳过去",
        });
        if (res.submitted) {
            var buf: [max_rows]i64 = undefined;
            const list = hits(s, &buf);
            if (list.len > 0) choose(s, list[0]);
            return;
        }
    }

    var buf: [max_rows]i64 = undefined;
    const list = hits(s, &buf);
    if (list.len == 0) {
        ui.text(c, "没有匹配的节点", .{ .size = 11, .color = palette.muted });
        return;
    }
    for (list, 0..) |id, i| {
        ui.key(c, c.print("search-{d}", .{i}));
        const node_ = s.doc.findNode(id) orelse continue;
        const row_ = ui.pressable(c, .{
            .direction = .row,
            .width = .fill,
            .height = .{ .px = 28 },
            .padding = .xy(8, 0),
            .gap = 8,
            .radius = 6,
            .align_items = .center,
            .control = true,
            // The first row is what Enter takes, so it reads as chosen.
            .background = if (i == 0) palette.accent_dim else null,
        }, palette.raised);
        defer c.end();
        if (row_.clicked) {
            const picked = id;
            choose(s, picked);
            return;
        }
        kit.dot(c, kit.kindColor(&s.doc, node_.kind_id), 5);
        kit.text1(c, node_.title, .{ .size = 12, .color = palette.text });
        ui.spacer(c);
        kit.text1(c, s.doc.kindName(node_.kind_id), .{ .size = 10, .color = palette.muted });
    }
}
