//! The shortcut legend in the canvas's bottom-left corner: the keys that are
//! not discoverable by pointing at something. It is a quiet plate over the
//! grid, and the settings dialog can turn it off.
const std = @import("std");
const ui = @import("nanoui").ui;
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");

/// The canvas's own keys, in the order a new user needs them.
const rows = [_]struct { key: []const u8, what: []const u8 }{
    .{ .key = "Ctrl+Enter", .what = "子节点" },
    .{ .key = "Enter", .what = "兄弟节点" },
    .{ .key = "Delete", .what = "删除" },
    .{ .key = "空格", .what = "预览文件" },
    .{ .key = "Ctrl+V", .what = "粘贴图片" },
    .{ .key = "Ctrl+K", .what = "跳转" },
    .{ .key = "滚轮", .what = "缩放" },
    .{ .key = "拖动空白", .what = "平移" },
};

const width: f32 = 176;
const margin: f32 = 12;
/// The key column: wide enough for `Ctrl+Enter`, so the words line up.
const key_col: f32 = 72;

/// Bottom-left of the canvas box, clear of the minimap on the other side.
pub fn draw(c: *ui.Context) void {
    // Padding (10 top + 10 bottom) + the title (14) + its gap (4) + one 15
    // point row per key with a 4 point gap between them.
    const height: f32 = 20 + 14 + 4 + @as(f32, @floatFromInt(rows.len)) * 19;
    // The plate is placed by the layout in a full-size layer, not by an
    // offset from a cached canvas size: the first frames have no size to
    // read, and a stale one made the plate jump into place when it settled.
    const layer = ui.div(c).absolute().offset(0, 0).wFull().hFull()
        .column().justifyEnd().itemsStart().p(margin);
    defer layer.end();
    const plate = ui.div(c)
        .w(width)
        .h(height)
        .p(10)
        .rounded(10)
        .bg(palette.panel.alpha(0.86))
        .border(palette.border_soft)
        .occlude();
    defer plate.end();
    const col = ui.div(c).column().wFull().gap(4);
    {
        defer col.end();
        kit.text1(c, "快捷键", .{ .size = 10, .color = palette.muted, .tracking = 0.4 });
        for (rows) |r| {
            const line = ui.div(c).row().wFull().h(15).gap(6).itemsCenter();
            {
                defer line.end();
                // The key gets a fixed column so the words line up: a legend
                // read as a list, not as two ragged columns.
                const box = ui.div(c).row().w(key_col).itemsCenter();
                {
                    defer box.end();
                    keyCap(c, r.key);
                }
                kit.text1(c, r.what, .{ .size = 10, .color = palette.text_dim });
            }
        }
    }
}

/// One key, drawn as a small cap: the same shape a keyboard has, so the
/// legend reads as keys rather than as code.
fn keyCap(c: *ui.Context, label: []const u8) void {
    const cap = ui.div(c).row().h(15).px(6).rounded(4)
        .bg(palette.raised).border(palette.border).itemsCenter().justifyCenter();
    defer cap.end();
    ui.text(c, label, .{ .size = 9, .color = palette.text_dim, .tabular = true });
}
