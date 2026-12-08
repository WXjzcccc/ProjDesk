//! The file preview: a file node's picture or text over the window.
//!
//! It is a panel, not a window: the desk stays behind it (dimmed), and the
//! only things it offers are reading the file and handing it to the system's
//! own program. A picture is decoded at the size it is shown and can be
//! zoomed (the wheel, or the bar in its header) and dragged; text is laid out
//! one line at a time in a scrolling column and zooms by the same bar.
//!
//! While the bytes are being read the panel shows the spinner: the read runs
//! on a worker (`preview_load`), and the panel asks for frames so the dots
//! turn.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const file_preview = @import("../files/preview.zig");
const State = app.State;

/// The header's height: the body starts under it, and the press that pans a
/// picture is tested against the rest of the panel.
const header_h: f32 = 46;

/// A picture's zoom range, as multiples of its fitted size. Free below 1 as
/// well: the picture is one decode, scaled on the GPU, so seeing it small
/// costs nothing.
const image_zoom_min: f32 = 0.1;
const image_zoom_max: f32 = 24;

/// The panel's box for a window of `size`: centred, with room for the desk
/// to show round it on every side.
pub fn rectFor(size: ui.Size) ui.Rect {
    const w = @min(@as(f32, 940), size.w - 96);
    const h = @min(@as(f32, 720), size.h - 120);
    return .{ .x = (size.w - w) / 2, .y = (size.h - h) / 2, .w = w, .h = h };
}

pub fn overlay(s: *State, c: *ui.Context) void {
    const p = if (s.preview) |*v| v else return;
    const at = rectFor(c.size);
    // A press outside the panel is a way out. Closing on the press itself,
    // not its release, keeps the first click from being spent on the desk
    // underneath — the same reason the calendar closes this way.
    if (c.input.pressed and !at.contains(c.input.mouse)) {
        app.files.closePreview(s);
        c.changed = true;
        return;
    }
    // The dimmed desk is one box that takes every press it holds: nothing
    // under the panel is reachable while it is up.
    const back = ui.div(c).fixed().sizeFull().occlude().bg(ui.Color.black.alpha(0.45));
    defer back.end();
    const panel = ui.div(c).absolute().offset(at.x, at.y).w(at.w).h(at.h).column().rounded(palette.r_popover)
        .bg(palette.panel).border(palette.border).shadowMd().occlude().clip();
    defer panel.end();
    if (header(s, c, p, at)) return;

    if (p.loading) return loading(c, p);
    if (p.data.len == 0) return note(c, p);
    switch (p.kind) {
        .image => image(c, p, at),
        .text => text(c, p),
        .other => note(c, p),
    }
}

/// The name, what it is, its size and how far it is zoomed, then the two ways
/// out. True when the panel was closed: the caller must not draw what is no
/// longer there.
fn header(s: *State, c: *ui.Context, p: *file_preview.Preview, at: ui.Rect) bool {
    const row_ = ui.div(c).row().wFull().h(header_h).px(14).gap(10).itemsCenter().borderW(1).border(palette.border_soft);
    defer row_.end();
    kit.textCell(c, .fill, p.name, .{ .size = 13, .weight = .medium, .color = palette.text });
    ui.text(c, file_preview.kindLabel(p.kind), .{ .size = 10, .color = palette.muted });
    var buf: [24]u8 = undefined;
    ui.text(c, model.formatSize(&buf, p.size), .{ .size = 11, .color = palette.muted, .tabular = true });
    if (!p.loading and p.data.len > 0 and p.kind != .other) zoomBar(c, p, at);
    if (!p.loading and p.data.len > 0 and p.kind == .image) transformButtons(c, p);
    if (kit.ghostButton(c, "在系统中打开", 26, true).clicked) app.files.open(s, p.file_id);
    if (!kit.iconButton(c, "xmark", "关闭预览", 26, true)) return false;
    app.files.closePreview(s);
    return true;
}

/// The panel's own zoom: −, a percentage that returns to 100%, +, and fit.
/// It sits in the header, so it never covers what it is zooming.
fn zoomBar(c: *ui.Context, p: *file_preview.Preview, at: ui.Rect) void {
    const scale = effectiveScale(c, p, at);
    const pct: i32 = @intFromFloat(@round(scale * 100));
    switch (kit.zoomBar(c, pct)) {
        .in => zoomBy(p, 1.25),
        .out => zoomBy(p, 1.0 / 1.25),
        .fit => {
            p.zoom = 1;
            p.pan = .{ 0, 0 };
            p.text_zoom = 1;
        },
        .actual => {
            // A pixel a point, whatever the fitted size was.
            const fit = if (p.kind == .image) fitOf(c, p, at) else 1;
            p.zoom = if (fit > 0) std.math.clamp(1 / fit, image_zoom_min, image_zoom_max) else 1;
            p.pan = .{ 0, 0 };
            p.text_zoom = 1;
        },
        .none => {},
    }
}
/// What the percentage stands for: a picture's shown size over its own
/// pixels (fit included), text's size over the body size.
fn effectiveScale(c: *ui.Context, p: *const file_preview.Preview, at: ui.Rect) f32 {
    switch (p.kind) {
        .text => return p.text_zoom,
        .other => return 1,
        .image => {},
    }
    return fitOf(c, p, at) * p.zoom;
}

fn naturalSize(c: *ui.Context, p: *const file_preview.Preview) ?ui.Size {
    const key = c.print("preview:{d}:{d}", .{ p.file_id, p.data.len });
    return ui.imageSize(c, key, p.data);
}

/// The picture's own map: the zoom, the mirrors and the turn, all about the
/// middle of its box. `Style.transform` applies it after layout, so turning a
/// picture never asks for another decode. `ox`/`oy` are where the box sits in
/// the window: a plane transform is written in the window's coordinates.
fn pictureAffine(p: *const file_preview.Preview, bw: f32, bh: f32, ox: f32, oy: f32) ui.Affine {
    const cx = ox + bw / 2;
    const cy = oy + bh / 2;
    const flip_x: f32 = if (p.mirror_h) -1 else 1;
    const flip_y: f32 = if (p.mirror_v) -1 else 1;
    const sx = flip_x * p.zoom;
    const sy = flip_y * p.zoom;
    const cos = @cos(p.rotation);
    const sin = @sin(p.rotation);
    // C R S C⁻¹: the scale and the mirror in the picture's own axes, then
    // the turn in the box's.
    const a = cos * sx;
    const b = sin * sx;
    const c = -sin * sy;
    const d = cos * sy;
    return .{ .a = a, .b = b, .c = c, .d = d, .e = cx - (a * cx + c * cy), .f = cy - (b * cx + d * cy) };
}

/// How much room a picture takes once turned: the box's own corners turned
/// land on this rectangle.
fn outline(nat: ui.Size, rotation: f32) ui.Size {
    const cos = @abs(@cos(rotation));
    const sin = @abs(@sin(rotation));
    return .{ .w = nat.w * cos + nat.h * sin, .h = nat.w * sin + nat.h * cos };
}

/// The scale at which the whole picture fits the panel's body, turned as it
/// is: a picture on its side is fitted by the room it takes that way.
fn fitScale(nat: ui.Size, rotation: f32, at: ui.Rect) f32 {
    const box = outline(nat, rotation);
    return @min(1, @min((at.w - 44) / @max(box.w, 1), (at.h - header_h - 40) / @max(box.h, 1)));
}

fn fitOf(c: *ui.Context, p: *const file_preview.Preview, at: ui.Rect) f32 {
    const nat = naturalSize(c, p) orelse return 1;
    return fitScale(nat, p.rotation, at);
}

fn zoomBy(p: *file_preview.Preview, factor: f32) void {
    switch (p.kind) {
        .text => p.text_zoom = std.math.clamp(p.text_zoom * factor, 0.6, 3),
        // The box is scaled about its middle, so a button keeps the middle:
        // the pan it already has stays the pan it has.
        .image => p.zoom = std.math.clamp(p.zoom * factor, image_zoom_min, image_zoom_max),
        .other => {},
    }
}

/// Keeps the picture point under `pointer` where it is while `factor` is
/// applied: the same promise the canvas's wheel makes.
fn zoomAtPointer(c: *ui.Context, p: *file_preview.Preview, at: ui.Rect, factor: f32, pointer: ui.Point) void {
    if (p.kind != .image) return;
    const nat = naturalSize(c, p) orelse return;
    const fit = fitScale(nat, p.rotation, at);
    const bw = nat.w * fit;
    const bh = nat.h * fit;
    const body_w = at.w;
    const body_h = at.h - header_h;
    const next = std.math.clamp(p.zoom * factor, image_zoom_min, image_zoom_max);
    if (next == p.zoom) return;
    const ox = at.x + body_w / 2 - bw / 2 + p.pan[0];
    const oy = at.y + header_h + body_h / 2 - bh / 2 + p.pan[1];
    // The picture point under the pointer, before the zoom changes.
    const inv = pictureAffine(p, bw, bh, ox, oy).inverse() orelse return;
    const point = inv.apply(pointer.x, pointer.y);
    p.zoom = next;
    // Where that point lands with the new size, if the pan stayed: the pan
    // then moves by the difference. A plane transform about the box's middle
    // is rigid under a shift of the box, so this puts it back exactly.
    const landed = pictureAffine(p, bw, bh, ox, oy).apply(point.x, point.y);
    p.pan[0] += pointer.x - landed.x;
    p.pan[1] += pointer.y - landed.y;
}

/// A picture drawn once at its fitted size, then mapped by its own transform
/// (zoom, mirrors, turn). nanoui decodes a picture at the size of the image
/// node's own rect — before `Style.transform` — so none of that asks for a
/// new decode: the same copy is drawn turned or mirrored.
fn image(c: *ui.Context, p: *file_preview.Preview, at: ui.Rect) void {
    const key = c.print("preview:{d}:{d}", .{ p.file_id, p.data.len });
    const nat = ui.imageSize(c, key, p.data) orelse {
        ui.text(c, "这个图片打不开", .{ .size = 12, .color = palette.muted });
        return;
    };
    const fit = fitScale(nat, p.rotation, at);
    const bw = nat.w * fit;
    const bh = nat.h * fit;
    const body_w = at.w;
    const body_h = at.h - header_h;
    // What a drag can move: nothing while the turned, scaled picture still
    // fits, and half the overflow once it does not.
    const outline_ = outline(nat, p.rotation);
    const room_x = @max(0, (outline_.w * fit * p.zoom - body_w) / 2);
    const room_y = @max(0, (outline_.h * fit * p.zoom - body_h) / 2);
    p.pan[0] = std.math.clamp(p.pan[0], -room_x, room_x);
    p.pan[1] = std.math.clamp(p.pan[1], -room_y, room_y);
    const body = ui.div(c).grow().wFull().clip();
    defer body.end();
    const fx = body_w / 2 - bw / 2 + p.pan[0];
    const fy = body_h / 2 - bh / 2 + p.pan[1];
    const frame = ui.div(c).absolute().offset(fx, fy).w(bw).h(bh);
    c.node(frame.index).style.transform = pictureAffine(p, bw, bh, at.x + fx, at.y + header_h + fy);
    defer frame.end();
    _ = ui.image(c, .{
        .key = key,
        .bytes = p.data,
        .box = .{ .w = bw, .h = bh },
        .scale = 1,
        .radius = 4,
    });
}

/// Rotate and mirror controls, for a picture that has pixels to turn. The
/// turn is in quarter steps; the mirror toggles, and Shift-press mirrors the
/// other way.
fn transformButtons(c: *ui.Context, p: *file_preview.Preview) void {
    const quarter: f32 = 1.5707963267948966;
    if (ctrl(c, null, "arrow.clockwise", std.math.pi, "向左旋转 90°")) {
        p.rotation = @mod(p.rotation - quarter + 4 * std.math.pi, 2 * std.math.pi);
        p.pan = .{ 0, 0 };
    }
    if (ctrl(c, null, "arrow.clockwise", 0, "向右旋转 90°")) {
        p.rotation = @mod(p.rotation + quarter, 2 * std.math.pi);
        p.pan = .{ 0, 0 };
    }
    if (ctrl(c, "↔", null, 0, "镜像（Shift 为上下翻转）")) {
        if (c.input.shift) p.mirror_v = !p.mirror_v else p.mirror_h = !p.mirror_h;
    }
}

/// One small square button of the header's controls: an icon (turned by
/// `rotation`) or a glyph, with the tooltip that names it.
fn ctrl(c: *ui.Context, glyph: ?[]const u8, icon: ?[]const u8, rotation: f32, hint: []const u8) bool {
    const index: u32 = @intCast(c.nodes.items.len);
    const it = ui.pressable(c, .{
        .width = .{ .px = 26 },
        .height = .{ .px = 26 },
        .radius = 6,
        .align_items = .center,
        .justify = .center,
        .control = true,
    }, palette.raised);
    defer c.end();
    if (icon) |name| {
        ui.icon(c, name, .{ .size = 12, .color = palette.text_dim, .rotation = rotation });
    } else if (glyph) |g| {
        ui.text(c, g, .{ .size = 13, .color = palette.text_dim });
    }
    ui.tooltip(c, index, hint, .{
        .delay = 0.4,
        .background = palette.raised,
        .border = palette.border,
        .text = .{ .size = 11, .color = palette.text },
    });
    return it.clicked;
}

/// Text, a line at a time. The first few hundred lines are laid out (one text
/// box each) and the rest is named, not drawn: a preview is for reading the
/// top of a file, not for measuring it.
fn text(c: *ui.Context, p: *const file_preview.Preview) void {
    const body = ui.div(c).column().grow().wFull().scrollY().scrollBarFades().px(14).py(10).gap(2);
    defer body.end();
    const size = 12 * p.text_zoom;
    var lines = std.mem.splitScalar(u8, p.data, '\n');
    var drawn: usize = 0;
    var cut = false;
    while (lines.next()) |raw| {
        if (drawn >= file_preview.max_lines) {
            cut = true;
            break;
        }
        drawn += 1;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0) {
            kit.emptyBox(c, .{ .width = .fill, .height = .{ .px = 16 * p.text_zoom } });
            continue;
        }
        ui.text(c, clip(c, line), .{
            .size = size,
            .mono = true,
            .wrap = true,
            .line_height = 17 * p.text_zoom,
            .color = palette.text_dim,
        });
    }
    if (!cut) return;
    ui.text(c, c.print("… 还有更多，只显示前 {d} 行", .{file_preview.max_lines}), .{
        .size = 10,
        .color = palette.muted,
    });
}

/// One line, cut at a character boundary when it is longer than a line should
/// be: the end is what a reader is not looking at here.
fn clip(c: *ui.Context, line: []const u8) []const u8 {
    if (line.len <= file_preview.max_line_bytes) return line;
    var end = file_preview.max_line_bytes;
    while (end > 0 and line[end] & 0xC0 == 0x80) end -= 1;
    return c.print("{s}…", .{line[0..end]});
}

/// Nothing to draw, and the reason: a binary file, an empty text file, a
/// picture too large to read.
fn note(c: *ui.Context, p: *const file_preview.Preview) void {
    const box = ui.div(c).column().grow().wFull().itemsCenter().justifyCenter().gap(6);
    defer box.end();
    ui.text(c, p.why(), .{ .size = 12, .color = palette.muted });
    // An empty file needs no way out; anything the panel could not read does.
    if (p.kind != .text or p.reason.len > 0)
        ui.text(c, "可以用“在系统中打开”看它的全部", .{ .size = 11, .color = palette.text_dim });
}

/// The bytes are on their way: the dots turn, the panel asks for frames.
fn loading(c: *ui.Context, p: *const file_preview.Preview) void {
    _ = p;
    c.frameIn(0.033);
    const box = ui.div(c).column().grow().wFull().itemsCenter().justifyCenter().gap(12);
    defer box.end();
    kit.spinner(c);
    ui.text(c, "正在读取文件…", .{ .size = 11, .color = palette.muted });
}

/// Zooming and panning, before the body of the panel is drawn: the pointer
/// over a picture turns the wheel into a zoom (the panel is not a page), and
/// a press inside it drags the picture once it is larger than the panel.
pub fn handlePointer(s: *State, c: *ui.Context) void {
    const p = if (s.preview) |*v| v else return;
    if (p.loading or p.kind != .image) return;
    const at = rectFor(c.size);
    const body = ui.Rect{ .x = at.x, .y = at.y + header_h, .w = at.w, .h = at.h - header_h };
    const pointer = c.input.mouse;
    if (!body.contains(pointer)) {
        p.dragging = false;
        return;
    }
    c.wants_wheel = true;
    if (c.input.scroll.y != 0) {
        // The wheel keeps the point under the pointer still, as the canvas's
        // does; the picture is cropped, never re-decoded.
        const factor = std.math.pow(f32, 1.0018, c.input.scroll.y);
        zoomAtPointer(c, p, at, factor, pointer);
        c.changed = true;
    }
    if (c.input.pressed and c.input.button == .left) {
        p.dragging = true;
        p.drag_last = .{ pointer.x, pointer.y };
    }
    if (p.dragging) {
        if (!c.input.down) {
            p.dragging = false;
        } else if (pointer.x != p.drag_last[0] or pointer.y != p.drag_last[1]) {
            // A point of pointer is a point of picture: the box is the
            // picture's own size, and the drawing clamps the pan to what the
            // scaled picture has to give.
            p.pan[0] += pointer.x - p.drag_last[0];
            p.pan[1] += pointer.y - p.drag_last[1];
            p.drag_last = .{ pointer.x, pointer.y };
            c.changed = true;
        }
        c.cursor = .closed_hand;
    } else {
        c.cursor = .open_hand;
    }
}
