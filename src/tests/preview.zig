//! The file preview: what a file node shows when it is read in the window —
//! a picture, text, or the reason neither can be drawn.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const app = @import("../app/state.zig");
const file_preview = @import("../files/preview.zig");
const clipboard_image = @import("../files/clipboard.zig");
const preview_load = @import("../files/preview_load.zig");
const view_preview = @import("../views/preview.zig");
const tests_canvas = @import("canvas.zig");
const Harness = tests_canvas.Harness;

test "canvas: space previews the selected file and closes it again" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file_id = h.s.doc.files.items[0].node_id;

    h.s.select(file_id);
    h.t.settle(0.2);
    h.t.typeText(" ");
    h.t.settle(0.3);
    try std.testing.expect(h.s.preview != null);
    // The text is on screen: a line of the seeded markdown.
    try std.testing.expect(h.t.containsText("单击选中"));

    // Space again: the panel is a toggle, not a one-way door.
    h.t.typeText(" ");
    h.t.settle(0.3);
    try std.testing.expect(h.s.preview == null);
}

test "canvas: a picture previews as a picture" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // The app's own icon is a real PNG, so the decoder has something to do.
    const png = @embedFile("../assets/appicon.png");
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "图标.png", .data = png });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/图标.png", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    try std.testing.expect(h.s.doc.fileOfNode(node) != null);

    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);
    const p = h.s.preview orelse return error.MissingPreview;
    try std.testing.expectEqual(file_preview.Kind.image, p.kind);
    try std.testing.expectEqual(png.len, p.data.len);

    // The panel draws a picture node, not a paragraph of bytes.
    var shown = false;
    for (h.t.ctx.nodes.items) |box| switch (box.content) {
        .image => shown = true,
        else => {},
    };
    try std.testing.expect(shown);
}

test "preview: a file with no text and no picture says so" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // A .bin of NULs: not a picture, not UTF-8, nothing the panel can draw.
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "包.bin", .data = "\x00\x01\x02\xff" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/包.bin", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);

    const p = h.s.preview orelse return error.MissingPreview;
    try std.testing.expectEqual(file_preview.Kind.other, p.kind);
    try std.testing.expectEqual(@as(usize, 0), p.data.len);
    try std.testing.expect(h.t.containsText("不是图片或文本"));
}

test "preview: a file whose name says nothing is read as text when it reads as text" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "LICENSE", .data = "MIT\n第二行\n" });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/LICENSE", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);

    try std.testing.expectEqual(file_preview.Kind.text, (h.s.preview orelse return error.MissingPreview).kind);
    try std.testing.expect(h.t.containsText("第二行"));
}

test "preview: closing frees what the panel read" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file_id = h.s.doc.files.items[0].node_id;
    h.s.select(file_id);
    app.files.previewNode(&h.s, file_id);
    try std.testing.expect(h.s.preview.?.data.len > 0);
    app.files.closePreview(&h.s);
    try std.testing.expect(h.s.preview == null);
}

test "preview: a click beside the panel closes it, one on it does not" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file_id = h.s.doc.files.items[0].node_id;
    h.s.select(file_id);
    app.files.previewNode(&h.s, file_id);
    h.t.settle(0.2);
    try std.testing.expect(h.s.preview != null);

    // The middle of the window is the panel: reading it leaves it up.
    h.t.click(720, 450);
    h.t.settle(0.2);
    try std.testing.expect(h.s.preview != null);

    // The dimmed desk beside it is a way out.
    h.t.click(20, 500);
    h.t.settle(0.3);
    try std.testing.expect(h.s.preview == null);
}

/// The preview's picture: the widest image box the frame drew. The card
/// behind the panel may draw a thumbnail, which is smaller.
const Picture = struct { w: f32, part: [4]f32 };

fn previewPicture(t: *ui.Tester) ?Picture {
    var best: ?Picture = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .image => |im| if (best == null or n.rect.w > best.?.w) {
            best = .{ .w = n.rect.w, .part = im.part };
        },
        else => {},
    };
    return best;
}

fn clickLast(t: *ui.Tester, label: []const u8) !void {
    var found: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, label)) {
            found = n.rect;
        },
        else => {},
    };
    const r = found orelse return error.TextNotFound;
    t.click(r.x + r.w / 2, r.y + r.h / 2);
}

test "preview: the panel spins while the bytes are read" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file_id = h.s.doc.files.items[0].node_id;
    h.s.select(file_id);

    // One test takes the worker's path: a test may not race itself, so the
    // read is inline every other time.
    preview_load.force_thread = true;
    defer preview_load.force_thread = false;
    app.files.previewNode(&h.s, file_id);
    try std.testing.expect(h.s.preview.?.loading);

    h.t.frame();
    try std.testing.expect(h.t.containsText("正在读取文件"));

    var waited: usize = 0;
    while (preview_load.busy() and waited < 200) : (waited += 1) h.t.pump(0.01);
    h.t.frame();
    const p = h.s.preview orelse return error.MissingPreview;
    try std.testing.expect(!p.loading);
    try std.testing.expect(p.data.len > 0);
}

test "preview: a file over five megabytes is opened, not read" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const big = try gpa.alloc(u8, (5 << 20) + 1);
    defer gpa.free(big);
    @memset(big, 'x');
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "大文件.txt", .data = big });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/大文件.txt", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.2);

    // No panel: the file went to the system's program (the test only says so).
    try std.testing.expect(h.s.preview == null);
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "超过 5 MB") != null);
}

test "preview: a picture zooms with its bar and the wheel" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const png = @embedFile("../assets/appicon.png");
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "图.png", .data = png });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/图.png", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);
    try std.testing.expectEqual(file_preview.Kind.image, h.s.preview.?.kind);

    // Fit is the whole picture; the image box is its fitted size, and the
    // zoom is applied to that drawing after layout.
    try std.testing.expectEqual(@as(f32, 1), h.s.preview.?.zoom);
    const fitted = previewPicture(&h.t) orelse return error.NoPicture;
    try std.testing.expectApproxEqAbs(@as(f32, 1), fitted.part[2] - fitted.part[0], 0.001);

    // + zooms: the picture keeps its one decode and its box, and is drawn
    // larger by a paint-time scale — so the wheel never decodes it again.
    try clickLast(&h.t, "＋");
    h.t.settle(0.2);
    const after_bar = h.s.preview.?.zoom;
    try std.testing.expect(after_bar > 1);
    const zoomed = previewPicture(&h.t) orelse return error.NoPicture;
    try std.testing.expectApproxEqAbs(fitted.w, zoomed.w, 0.5);
    try std.testing.expectApproxEqAbs(@as(f32, 1), zoomed.part[2] - zoomed.part[0], 0.001);

    // The wheel over the picture is a zoom, not a page scroll, and it goes
    // below the fitted size as well: the picture is complete at every step.
    const at = view_preview.rectFor(.{ .w = 1440, .h = 900 });
    h.t.scroll(at.x + at.w / 2, at.y + at.h / 2, 120);
    h.t.settle(0.2);
    try std.testing.expect(h.s.preview.?.zoom > after_bar);
    h.t.scroll(at.x + at.w / 2, at.y + at.h / 2, -2000);
    h.t.settle(0.2);
    try std.testing.expect(h.s.preview.?.zoom < 1);

    // 适应 returns to the whole picture, its window full.
    try clickLast(&h.t, "适应");
    h.t.settle(0.2);
    try std.testing.expectEqual(@as(f32, 1), h.s.preview.?.zoom);
    const again = previewPicture(&h.t) orelse return error.NoPicture;
    try std.testing.expectApproxEqAbs(@as(f32, 1), again.part[2] - again.part[0], 0.001);
}

test "preview: text zooms with the same bar" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file_id = h.s.doc.files.items[0].node_id;
    h.s.select(file_id);
    app.files.previewNode(&h.s, file_id);
    h.t.settle(0.3);
    try std.testing.expectEqual(file_preview.Kind.text, h.s.preview.?.kind);
    try std.testing.expectEqual(@as(f32, 1), h.s.preview.?.text_zoom);
    try clickLast(&h.t, "＋");
    h.t.settle(0.2);
    try std.testing.expect(h.s.preview.?.text_zoom > 1);
}

test "files: a pasted picture becomes a file node of the selection" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const png = @embedFile("../assets/appicon.png");
    const parent = h.byTitle("需求与范围").?;
    h.s.select(parent.id);
    const before = h.s.doc.files.items.len;

    const added = app.fileedit.attachBytes(&h.s, parent.id, "截图 2026-12-07 12-34-56.png", png);
    try std.testing.expectEqual(@as(usize, 1), added);
    try std.testing.expectEqual(before + 1, h.s.doc.files.items.len);

    const node = h.s.selection orelse return error.NoFileNode;
    const f = h.s.doc.fileOfNode(node) orelse return error.NoFileRow;
    try std.testing.expectEqualStrings("截图 2026-12-07 12-34-56.png", f.name);
    try std.testing.expectEqualStrings(f.name, h.s.doc.findNode(node).?.title);
    // It is a picture the panel can draw.
    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);
    try std.testing.expectEqual(file_preview.Kind.image, h.s.preview.?.kind);
    try std.testing.expectEqual(png.len, h.s.preview.?.data.len);
}

test "files: pasting with nothing on the clipboard says so" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    h.s.select(h.byTitle("需求与范围").?.id);

    // The test build never reads the machine's clipboard.
    try std.testing.expect(!app.fileedit.pasteImage(&h.s));
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "剪贴板里没有图片") != null);

    // Ctrl+V on the window asks for the same thing.
    h.s.setToast("");
    h.t.ctx.input.shortcut = .{ .key = 'v', .ctrl = true };
    h.t.frame();
    try std.testing.expect(std.mem.indexOf(u8, h.s.toastText(), "剪贴板里没有图片") != null);
}

test "files: renaming moves the copy, the package and the title" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();
    const file = h.s.doc.files.items[0];
    const node = file.node_id;
    const old_entry = try gpa.dupe(u8, file.entry);
    defer gpa.free(old_entry);

    h.s.renameNode(node, "规范 新名.md");
    try std.testing.expectEqualStrings("规范 新名.md", h.s.doc.fileOfNode(node).?.name);
    try std.testing.expectEqualStrings("规范 新名.md", h.s.doc.findNode(node).?.title);

    // The working copy moved with it, and the package's entry is the new one.
    const c = app.files.cache(&h.s) orelse return error.NoCache;
    var cache = c;
    defer cache.deinit();
    var d = try cache.dir();
    defer d.close(h.s.io);
    _ = try d.statFile(h.s.io, "规范 新名.md", .{});
    try std.testing.expectError(error.FileNotFound, d.statFile(h.s.io, old_entry, .{}));

    app.files.previewNode(&h.s, node);
    h.t.settle(0.3);
    try std.testing.expect((h.s.preview orelse return error.MissingPreview).data.len > 0);

    // A name already taken gets a number beside it, as adding a file does.
    h.s.renameNode(node, "竞品要点.md");
    try std.testing.expectEqualStrings("竞品要点 (2).md", h.s.doc.fileOfNode(node).?.name);

    // A name with a separator is refused: entries are one plain file name.
    h.s.renameNode(node, "a/b.md");
    try std.testing.expectEqualStrings("竞品要点 (2).md", h.s.doc.fileOfNode(node).?.name);
}

test "canvas: a small picture file wears its own picture" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    const png = @embedFile("../assets/appicon.png");
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "缩略图.png", .data = png });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/缩略图.png", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection.?;
    h.frame(node, null, 1.0);
    h.t.settle(0.3);

    // The card draws a picture wider than the 42-point shell icon would be:
    // that is the thumbnail, not the icon for "png".
    var wide = false;
    for (h.t.ctx.nodes.items) |box| switch (box.content) {
        .image => if (box.rect.w > 60) {
            wide = true;
        },
        else => {},
    };
    try std.testing.expect(wide);
}

test "preview: zooming a big picture decodes it once" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // A 1200×900 picture: its fitted size lands past nanoui's stepped decode
    // sizes, the regime a photo lives in. Zooming used to ask for a new decode
    // on every low-zoom notch; now the box (and so the decode) never moves.
    const w: u32 = 1200;
    const ht: u32 = 900;
    const rgba = try gpa.alloc(u8, w * ht * 4);
    defer gpa.free(rgba);
    @memset(rgba, 128);
    const png = clipboard_image.encodePng(gpa, w, ht, rgba) orelse return error.NoPng;
    defer gpa.free(png);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "大图.png", .data = png });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/大图.png", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.5);
    try std.testing.expectEqual(file_preview.Kind.image, h.s.preview.?.kind);
    const decodes = h.t.ctx.text.images.decoded.count();

    // Wheel up and back down to the floor: one picture, one decode.
    const at = view_preview.rectFor(.{ .w = 1440, .h = 900 });
    const mid = .{ .x = at.x + at.w / 2, .y = at.y + at.h / 2 };
    var i: usize = 0;
    while (i < 40) : (i += 1) h.t.scroll(mid.x, mid.y, 30);
    h.t.settle(0.2);
    i = 0;
    while (i < 60) : (i += 1) h.t.scroll(mid.x, mid.y, -30);
    h.t.settle(0.3);

    try std.testing.expect(h.s.preview.?.zoom >= 0.09);
    try std.testing.expectEqual(decodes, h.t.ctx.text.images.decoded.count());
}

test "preview: a picture turns and mirrors without another decode" {
    const gpa = std.testing.allocator;
    var h = try Harness.init(gpa);
    defer h.deinit();

    // 600×300: a turn shows in the picture's outline, unlike a square.
    const w: u32 = 600;
    const ht: u32 = 300;
    const rgba = try gpa.alloc(u8, w * ht * 4);
    defer gpa.free(rgba);
    @memset(rgba, 90);
    const png = clipboard_image.encodePng(gpa, w, ht, rgba) orelse return error.NoPng;
    defer gpa.free(png);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "横幅.png", .data = png });
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try h.tmp.dir.realPath(std.testing.io, &buf);
    const source = try std.fmt.allocPrint(gpa, "{s}/横幅.png", .{buf[0..n]});
    defer gpa.free(source);

    const parent = h.byTitle("需求与范围").?;
    app.files.attach(&h.s, parent.id, source);
    const node = h.s.selection orelse return error.NoFileNode;
    app.files.previewNode(&h.s, node);
    h.t.settle(0.4);
    const decodes = h.t.ctx.text.images.decoded.count();

    // The right-turn button (the second of the two clockwise arrows).
    try h.clickIcon("arrow.clockwise");
    h.t.settle(0.3);
    try std.testing.expectApproxEqAbs(@as(f32, 1.5708), h.s.preview.?.rotation, 0.01);
    // The picture's box carries the turn as a plane transform.
    var turned = false;
    for (h.t.ctx.nodes.items) |box| if (box.style.transform) |m| {
        if (@abs(m.b) > 0.5 and @abs(m.c) > 0.5) turned = true;
    };
    try std.testing.expect(turned);

    // The mirror glyph, drawn as text so it needs no symbol font.
    try clickLast(&h.t, "↔");
    h.t.settle(0.3);
    try std.testing.expect(h.s.preview.?.mirror_h);
    // Mirrored and turned: the transform now flips the plane.
    var flipped = false;
    for (h.t.ctx.nodes.items) |box| if (box.style.transform) |m| {
        if (m.a * m.d - m.b * m.c < 0) flipped = true;
    };
    try std.testing.expect(flipped);

    // Drawing, not decoding: the picture is the same copy all along.
    try std.testing.expectEqual(decodes, h.t.ctx.text.images.decoded.count());
}
