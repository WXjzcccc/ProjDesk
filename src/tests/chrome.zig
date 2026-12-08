//! The window's own title bar (`view_chrome`): what it draws, that it is a
//! caption, that its tool controls are not, and that its □ button is the
//! system's maximize button.
//!
//! These read the frame the harness painted rather than clicking where a bar
//! happens to be: the bar's geometry is the subject, and a coordinate would
//! only re-state it. `Context.framePartAt` is the function Windows'
//! `WM_NCHITTEST` itself asks, so asserting on it is asserting what the system
//! will do with a press.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const palette = @import("../ui/palette.zig");
const app = @import("../app/state.zig");
const Harness = @import("canvas.zig").Harness;

/// The rectangle of the widest box with `window_drag` — the caption's empty
/// stretch between the context and the commands — or null.
fn dragRect(h: *Harness) ?ui.Rect {
    var best: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| {
        if (!n.style.window_drag) continue;
        if (best == null or n.rect.w > best.?.w) best = n.rect;
    }
    return best;
}

test "chrome: the title bar draws the app name and its three buttons" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    // The app and the project it shows, inside the band. The database file
    // is not part of the interface.
    const name = h.t.findText("ProjDesk") orelse return error.MissingElement;
    try std.testing.expect(name.y >= 0 and name.y + name.h <= palette.title_bar_h);
    try std.testing.expect(!h.t.hasText("projdesk"));
    try std.testing.expect(h.t.hasText(h.s.doc.project.name));

    // The three window buttons, right of the drag box, inside the band.
    const glyphs = [_][]const u8{ "−", "□", "×" };
    for (glyphs) |g| {
        const r = h.t.findText(g) orelse return error.MissingElement;
        try std.testing.expect(r.y >= 0 and r.y + r.h <= palette.title_bar_h);
        try std.testing.expect(r.x > 1000);
    }

    // The tool bar's controls share the band instead of taking the row below
    // it; the canvas therefore starts at the band's bottom, not 52 points lower.
    // Every command is an icon now; the status chip is the only word.
    for ([_][]const u8{"已保存"}) |label| {
        const r = h.t.findText(label) orelse return error.MissingElement;
        try std.testing.expect(r.y >= 0 and r.y + r.h <= palette.title_bar_h);
    }
    for ([_][]const u8{ "plus", "square.grid.2x2", "arrow.triangle.branch", "arrow.up.left.and.arrow.down.right", "gearshape" }) |icon| {
        const r = h.findIcon(icon) orelse return error.MissingIcon;
        try std.testing.expect(r.y >= 0 and r.y + r.h <= palette.title_bar_h);
        try std.testing.expect(r.x > 700);
    }
    try std.testing.expectEqual(palette.title_bar_h, h.s.viewport.y);
    try std.testing.expectEqual(palette.title_bar_h, h.t.ctx.title_bar_height);
}

test "chrome: the settings dialog's theme page offers five themes" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    // The gear in the title bar opens the dialog on its appearance page.
    try h.clickIcon("gearshape");
    h.t.settle(0.3);
    try std.testing.expectEqual(app.Confirm.settings, h.s.confirm.?);
    try std.testing.expectEqual(app.SettingsTab.appearance, h.s.settings_tab);
    for (palette.themes) |t| try std.testing.expect(h.t.hasText(t.name));

    try h.t.clickText("暖沙");
    h.t.settle(0.4);
    try std.testing.expectEqual(palette.ThemeId.sand, h.s.theme);
    try std.testing.expect(std.meta.eql(palette.theme(.sand).bg, palette.bg));

    // The choice lives in the library, not only in this process.
    var again = try app.State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    try std.testing.expectEqual(palette.ThemeId.sand, again.theme);

    // Leave the process on the default: palette is global across tests.
    h.s.setTheme(.midnight);
    h.t.settle(0.2);
}

test "chrome: the two create commands sit together and look different" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    const node_btn = h.findIcon("plus") orelse return error.MissingIcon;
    const project_btn = h.findIcon("square.grid.2x2") orelse return error.MissingIcon;
    const layout_btn = h.findIcon("arrow.triangle.branch") orelse return error.MissingIcon;
    // Side by side, at identical heights: one group of create commands,
    // tighter than the tool row after it.
    try std.testing.expectApproxEqAbs(node_btn.y, project_btn.y, 0.5);
    try std.testing.expectApproxEqAbs(node_btn.w, project_btn.w, 0.5);
    try std.testing.expect(project_btn.x > node_btn.x);
    const pair_gap = project_btn.x - (node_btn.x + node_btn.w);
    const next_gap = layout_btn.x - (project_btn.x + project_btn.w);
    try std.testing.expect(pair_gap < next_gap);

    // And they are told apart: the node one is filled, so its glyph is drawn
    // in white over the accent; the project one is quiet.
    var node_color: ?ui.Color = null;
    var project_color: ?ui.Color = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .icon => |ic| {
            if (std.mem.eql(u8, ic.name, "plus")) node_color = ic.color;
            if (std.mem.eql(u8, ic.name, "square.grid.2x2")) project_color = ic.color;
        },
        else => {},
    };
    try std.testing.expect(node_color != null and project_color != null);
    try std.testing.expect(node_color.?.r > 0.9 and node_color.?.g > 0.9 and node_color.?.b > 0.9);
    try std.testing.expect(!(project_color.?.r > 0.9 and project_color.?.g > 0.9 and project_color.?.b > 0.9));
}

test "chrome: the title bar is a window drag box" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    // Two caption boxes: the name at the left edge, and the empty stretch
    // between the context and the commands. Every control (the tools and the
    // three 40-point window buttons) is outside them on purpose — a button
    // inside the caption would move the window instead of being pressed.
    const d = dragRect(h) orelse return error.MissingElement;
    try std.testing.expectEqual(@as(f32, 0), d.y);
    try std.testing.expect(d.h >= 30 and d.h <= 44);
    try std.testing.expect(d.x > 200);
    try std.testing.expect(d.w > 300);

    // The name, the empty middle and the system's caption fall back to the
    // same answer; a removed `window_drag` would turn the middle into `.client`.
    try std.testing.expect(h.t.ctx.framePartAt(.{ .x = 20, .y = d.h / 2 }, true) == .caption);
    try std.testing.expect(h.t.ctx.framePartAt(.{ .x = d.x + d.w / 2, .y = d.h / 2 }, true) == .caption);
    // Below the band the view's own, so the canvas is untouched.
    try std.testing.expect(h.t.ctx.framePartAt(.{ .x = 400, .y = d.h + 60 }, true) == .client);

    // The tools moved into the band, so each must take the pointer: as part of
    // the caption, a press on 新建项目 would have moved the window.
    const add = h.findIcon("plus") orelse return error.MissingIcon;
    const at: ui.Point = .{ .x = add.x + add.w / 2, .y = add.y + add.h / 2 };
    try std.testing.expect(h.t.ctx.framePartAt(at, true) == .client);
    for ([_][]const u8{ "arrow.triangle.branch", "gearshape" }) |icon| {
        const r = h.findIcon(icon) orelse return error.MissingIcon;
        const p: ui.Point = .{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 };
        try std.testing.expect(h.t.ctx.framePartAt(p, true) == .client);
    }
    // The gaps between them are the app's too (`occlude`): a press there must
    // not start a window drag.
    const layout = h.findIcon("arrow.triangle.branch") orelse return error.MissingIcon;
    const fit = h.findIcon("arrow.up.left.and.arrow.down.right") orelse return error.MissingIcon;
    const gap_at: ui.Point = .{ .x = (layout.x + layout.w + fit.x) / 2, .y = layout.y + layout.h / 2 };
    try std.testing.expect(h.t.ctx.framePartAt(gap_at, true) == .client);
}

test "chrome: the maximize button is the system's maximize button" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    var found = false;
    for (h.t.ctx.nodes.items) |n| {
        if (!n.style.window_maximize) continue;
        found = true;
        // The maximize button is the button, never part of the caption.
        try std.testing.expect(!n.style.window_drag);
        const at: ui.Point = .{ .x = n.rect.x + n.rect.w / 2, .y = n.rect.y + n.rect.h / 2 };
        try std.testing.expect(h.t.ctx.framePartAt(at, true) == .maximize);
    }
    try std.testing.expect(found);

    // And it sits right of the caption, where the close button follows.
    const d = dragRect(h) orelse return error.MissingElement;
    const max_at = h.t.findText("□") orelse return error.MissingElement;
    try std.testing.expect(max_at.x > d.x + d.w - 50);
}

test "chrome: a click on 关闭 with no window does not crash" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    try std.testing.expect(h.s.win == null);
    h.t.settle(0.3);
    const before = h.s.status;
    const title = h.s.doc.project.name;

    // The harness has no window (a view built off screen): the button must
    // shrug, not unwrap. `win.?.close()` here would panic.
    try h.t.clickText("×");
    h.t.settle(0.4);
    try std.testing.expectEqual(before, h.s.status);
    try std.testing.expectEqualStrings(title, h.s.doc.project.name);
    // The app is still there and still drawing.
    try std.testing.expect(h.t.hasText("ProjDesk"));
    try std.testing.expect(!h.t.ctx.animating);
}
