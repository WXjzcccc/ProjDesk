//! The canvas shortcut legend and the setting that hides it.
const std = @import("std");
const Harness = @import("canvas.zig").Harness;

test "hints: the canvas draws the legend in its bottom-left corner" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);

    try std.testing.expect(h.s.show_hints);
    const title = h.t.findText("快捷键") orelse return error.MissingElement;
    // Inside the canvas box, at its left edge and below its middle.
    try std.testing.expect(title.x < 340);
    try std.testing.expect(title.y > h.s.viewport.y + h.s.viewport.h / 2);
    try std.testing.expect(title.y + title.h < h.s.viewport.y + h.s.viewport.h);
    for ([_][]const u8{ "Ctrl+Enter", "Enter", "Delete", "空格", "Ctrl+V", "Ctrl+K" }) |key| {
        try std.testing.expect(h.t.hasText(key));
    }
}

test "hints: the settings switch turns the legend off and remembers it" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.t.settle(0.3);
    try h.clickIcon("gearshape");
    h.t.settle(0.3);

    try h.t.clickText("显示快捷键提示");
    h.t.settle(0.3);
    try std.testing.expect(!h.s.show_hints);
    try h.t.clickText("完成");
    h.t.settle(0.3);
    try std.testing.expect(!h.t.hasText("快捷键"));

    // The choice lives in the library, not only in this process.
    var again = try @import("../app/state.zig").State.initAt(gpa, h.s.db_path, h.s.cache_root);
    defer again.deinit();
    try std.testing.expect(!again.show_hints);

    // Turn it back on so the rest of the suite sees the default.
    h.s.setShowHints(true);
}
