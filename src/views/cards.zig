//! The canvas's node cards: the box and its title/due line, the collapse bubble
//! and the selected card's link grip. Split from `view_canvas` so the pointer
//! work and the painting stay separate, and so the motion that opens and folds
//! a subtree lives next to the box it moves.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const layout = @import("../canvas/layout.zig");
const file_icons = @import("../files/icons.zig");
const file_preview = @import("../files/preview.zig");
const file_thumbs = @import("../files/thumbs.zig");
const archive = @import("../files/archive.zig");
const State = app.State;

/// The collapse bubble's radius, in points at zoom 1.
pub const badge_r: f32 = 9;

/// A card folding in or out of a collapsed subtree: it fades and shrinks a
/// little toward its parent. `ui.motion.present` runs this both ways — a
/// newly shown card enters from `initial`, a hidden one leaves through
/// `exit` for as long as the spring takes.
pub const card_motion: ui.motion.Motion = .{
    .initial = .{ .opacity = 0, .scale = 0.94, .x = -8 },
    .exit = .{ .opacity = 0, .scale = 0.94, .x = -8 },
    .transition = .{ .spring = ui.motion.Spring.snappy },
};

/// One card. `motion` is the presence frame the pane measured for this node;
/// a `ghost` is a card whose subtree was just folded — it is still drawn
/// while it fades, but it takes no pointer, no drop and no grip.
pub fn draw(s: *State, c: *ui.Context, card_: layout.Card, view: layout.View, motion: ui.motion.Frame, ghost: bool) void {
    const n = s.doc.findNode(card_.id) orelse return;
    const zoom = view.zoom;
    // Glyphs sit on a stable ladder (see `layout.textZoom`): the card scales
    // with the wheel, the text inside it changes size a step at a time, which
    // is also what keeps a zoom from rasterizing a new font size every frame.
    const tz = layout.textZoom(zoom);
    const selected = !ghost and s.selection != null and s.selection.? == card_.id;
    const hovered = !ghost and s.hover != null and s.hover.? == card_.id;
    const dropping = !ghost and c.input.drag_over != null and card_.rect.contains(c.input.drag_over.?);
    const file = s.doc.fileOfNode(n.id);
    const late = s.doc.isOverdue(n, s.today);
    // The card carries its risk: an overdue node is red at the edge, not only
    // in an 11-point date label the eye has to hunt for.
    const edge = if (dropping or selected)
        palette.accent
    else if (late)
        palette.danger_text.alpha(0.72)
    else if (hovered)
        palette.card_border_hover
    else
        palette.card_border;

    // The id follows the node, not the card's place in the list: a fold
    // shifts every card below it up the list, and their motion state must
    // travel with them.
    ui.key(c, c.print("node:{d}", .{card_.id}));
    const index: u32 = @intCast(c.nodes.items.len);
    const frame = ui.div(c)
        .absolute()
        .offset(card_.rect.x - view.origin.x, card_.rect.y - view.origin.y)
        .w(card_.rect.w)
        .h(card_.rect.h)
        .rounded(palette.r_card * zoom)
        .bg(if (dropping)
            palette.accent_dim
        else if (file != null)
            palette.panel_alt
        else if (late)
            palette.raised.mix(palette.danger, 0.05)
        else if (hovered and !selected)
            palette.panel_alt
        else
            palette.raised)
        .border(edge)
        .borderW(if (dropping) 2 else if (selected or late) 1.5 else 1)
        .shadow(.{
            .color = if (late) palette.danger.alpha(0.10) else ui.Color.black.alpha(0.35),
            .blur = if (late) 22 else 18,
            .y = 6,
        })
        .motion(motion)
        .clip();
    defer frame.end();
    // A drag of files from another app is offered this card. The callback
    // is registered now; the drop itself is handled once, after every box
    // has been drawn.
    if (!ghost) c.acceptDrop(index);
    if (file) |f| {
        fileTile(s, c, n, f, zoom, ghost, onScreen(card_.rect, s.viewport));
        return;
    }

    const row_ = ui.div(c).row().sizeFull();
    defer row_.end();
    // The type colour reads at a glance; at 0.8 zoom a three-point stripe
    // became a hairline, so it gets a floor.
    kit.emptyBox(c, .{ .width = .{ .px = @max(3, 4 * zoom) }, .height = .fill, .background = kit.kindColor(&s.doc, n.kind_id) });
    const col = ui.div(c).column().grow().hFull().px(8 * zoom).py(5 * zoom).gap(3 * zoom).itemsStretch().clip();
    defer col.end();
    if (!ghost and s.renaming != null and s.renaming.? == card_.id) {
        const res = ui.textField(c, &s.rename_buf, .{
            .width = .fill,
            .size = @max(9, palette.size_node * tz),
            .bare = true,
            .placeholder = "节点名",
        });
        if (res.submitted) {
            const text = s.rename_buf.text();
            s.renaming = null;
            s.renameNode(card_.id, text);
            // The inspector's title field now holds an older name, and `n`
            // points into the document the write replaced.
            s.buf_for = null;
            return;
        } else if (!res.focused) {
            s.renaming = null;
        }
    } else {
        // Title on its own line: the old priority dot shared this row and
        // made a four-hundred-millimetre title start in the middle of it.
        const title = ui.div(c).row().wFull().clip().gap(4 * zoom).itemsCenter();
        {
            defer title.end();
            kit.text1(c, n.title, .{
                .size = @max(10, palette.size_node * tz),
                .weight = .medium,
                .color = palette.text,
            });
            // A note is invisible on the canvas otherwise: mark it here, and
            // let the tooltip read the first line on hover.
            if (n.notes.len > 0) {
                ui.spacer(c);
                // A drawn mark, not a glyph: the note icon used to be `✎`,
                // which none of the UI fonts here has — shaping it made the
                // text system load two whole CJK fonts (25 MB) for one dot.
                ui.icon(c, "doc.text", .{ .size = @max(8, 9 * tz), .color = palette.muted });
            }
        }
    }
    if (zoom > 0.55) {
        // The meta line answers "what is this?" and "when is it due?" without
        // a trip to the inspector: type colour + name on the left, the
        // date (or 未排期 / 逾期) on the right, and a 高 chip only when it is
        // worth the ink.
        const meta = ui.div(c).row().wFull().gap(4 * zoom).itemsCenter();
        defer meta.end();
        kit.dot(c, kit.kindColor(&s.doc, n.kind_id), @max(3, 4 * zoom));
        const type_box = ui.div(c).row().grow().clip();
        {
            defer type_box.end();
            kit.text1(c, s.doc.kindName(n.kind_id), .{
                .size = @max(9.5, palette.size_meta * tz),
                .color = palette.text_dim,
            });
        }
        if (n.prio == .high) kit.chip(c, "高", palette.warn, @max(8, 8 * tz));
        const due = if (n.due_at.len == 10)
            (if (late) c.print("逾期 {s}", .{n.due_at[5..]}) else c.print("截止 {s}", .{n.due_at[5..]}))
        else
            "未排期";
        const due_box = ui.div(c).row().w(@max(48, 60 * zoom)).hFull().itemsCenter().justifyEnd();
        {
            defer due_box.end();
            kit.text1(c, due, .{
                .size = @max(9.5, palette.size_meta * tz),
                .color = if (late) palette.danger_text else palette.muted,
            });
        }
    }
    if (n.notes.len > 0) {
        ui.tooltip(c, index, notePreview(c, n.notes), .{
            .delay = 0.5,
            .background = palette.raised,
            .border = palette.border,
            .text = .{ .size = 11, .color = palette.text_dim },
        });
    }
}

/// The first line of a note, short enough for a tooltip.
fn notePreview(c: *ui.Context, notes: []const u8) []const u8 {
    const line_end = std.mem.indexOfScalar(u8, notes, '\n') orelse notes.len;
    const end = @min(line_end, chunkEnd8(notes, 0, 28));
    return if (end < notes.len) c.print("{s}…", .{notes[0..end]}) else notes[0..end];
}

/// A file node's tile: the system's icon over a wrapped file name, with the
/// size at the bottom. It is deliberately not a row of metadata.
fn fileTile(s: *State, c: *ui.Context, n: model.Node, f: model.FileRef, zoom: f32, ghost: bool, on_screen: bool) void {
    const col = ui.div(c).column().sizeFull().p(6 * zoom).itemsCenter().justifyCenter().gap(4 * zoom);
    defer col.end();
    const tz = layout.textZoom(zoom);
    // A small picture shows itself: the card is nearly the size of the
    // thumbnail, and "png" says less than the screenshot does. Only cards on
    // screen read their bytes: a project of a hundred screenshots loads what
    // is being looked at, not all of it in one frame.
    if (!(on_screen and thumb(s, c, f, 120 * zoom, 62 * zoom))) fileIcon(s, c, f.name, 42 * zoom);
    // A file card renames in place, as every other card does. The new name is
    // the file's name, not just the label's: `renameNode` moves the working
    // copy and the package entry with it.
    if (!ghost and s.renaming != null and s.renaming.? == n.id) {
        const res = ui.textField(c, &s.rename_buf, .{
            .width = .fill,
            .size = @max(9, 11 * tz),
            .bare = true,
            .placeholder = "文件名",
        });
        if (res.submitted) {
            const text = s.rename_buf.text();
            s.renaming = null;
            s.renameNode(n.id, text);
            s.buf_for = null;
            return;
        } else if (!res.focused) s.renaming = null;
        return;
    }
    fileName(c, n.title, zoom);
    if (zoom > 0.55) {
        var buf: [24]u8 = undefined;
        ui.text(c, model.formatSize(&buf, f.size), .{
            .size = @max(8.5, 9 * tz),
            .color = palette.muted,
            .tabular = true,
        });
    }
}

/// The name in up to three short lines, centred by the column. A name that
/// still does not fit ends in an ellipsis.
fn fileName(c: *ui.Context, name: []const u8, zoom: f32) void {
    const size = @max(8.5, 12 * layout.textZoom(zoom));
    const max_lines: usize = if (zoom < 0.55) 2 else 3;
    var start: usize = 0;
    var line: usize = 0;
    while (start < name.len and line < max_lines) : (line += 1) {
        const end = chunkEnd8(name, start, 7);
        const clipped = line + 1 == max_lines and end < name.len;
        ui.text(c, if (clipped) c.print("{s}…", .{name[start..end]}) else name[start..end], .{
            .size = size,
            .weight = .medium,
            .color = palette.text,
        });
        start = end;
    }
}

/// Byte offset after at most `max` UTF-8 codepoints from `start`.
fn chunkEnd8(name: []const u8, start: usize, max: usize) usize {
    var view = std.unicode.Utf8View.init(name[start..]) catch return name.len;
    var it = view.iterator();
    var count: usize = 0;
    var at = start;
    while (count < max) : (count += 1) {
        const cp = it.nextCodepointSlice() orelse break;
        at += cp.len;
    }
    return at;
}

/// The system's icon for a file node; a generic document mark where the
/// platform (or a test) has none. Icons are cached by extension in the state.
pub fn fileIcon(s: *State, c: *ui.Context, name: []const u8, size: f32) void {
    var ext_buf: [24]u8 = undefined;
    const ext = file_icons.extension(name, &ext_buf);
    if (s.file_icons.get(s.gpa, name)) |icon| {
        _ = ui.image(c, .{
            .key = c.print("file-icon:{s}", .{ext}),
            .source = .{ .pixels = .{ .bgra = icon.bgra, .width = icon.width, .height = icon.height } },
            .box = .{ .w = size, .h = size },
        });
        return;
    }
    // A drawn page, not a glyph: `▤` is missing from every UI font here,
    // and the fallback for it loaded a 16 MB CJK font for one card.
    ui.icon(c, "doc", .{ .size = @max(7, size * 0.85), .color = palette.muted, .frame = size * 0.85 });
}

/// Whether any part of `r` is inside the canvas box: a card off screen draws
/// no thumbnail, and reads nothing.
fn onScreen(r: ui.Rect, viewport: ui.Rect) bool {
    if (viewport.w <= 0 or viewport.h <= 0) return true;
    return r.x < viewport.x + viewport.w and r.x + r.w > viewport.x and
        r.y < viewport.y + viewport.h and r.y + r.h > viewport.y;
}

/// The file's own picture, when it has a small one. Read once and kept in the
/// state; a picture too big for a card keeps the shell icon, and the preview
/// (or the system's program) shows it.
fn thumb(s: *State, c: *ui.Context, f: model.FileRef, w: f32, h: f32) bool {
    if (f.size <= 0 or f.size >= file_thumbs.max_file_bytes) return false;
    if (file_preview.kindOf(f.name) != .image) return false;
    const bytes = thumbBytes(s, f) orelse return false;
    return ui.image(c, .{
        .key = c.print("thumb:{d}:{d}", .{ f.id, f.size }),
        .bytes = bytes,
        .max_width = w,
        .max_height = h,
        .scale = 1,
        .radius = 4,
    });
}

/// The bytes of `f` in the working copy, read once and remembered. A file the
/// copy does not have (or a package that has not unpacked it) draws no
/// thumbnail rather than a wrong one.
fn thumbBytes(s: *State, f: model.FileRef) ?[]const u8 {
    if (s.thumbs.get(f.id)) |bytes| return bytes;
    var c = archive.Cache.init(s.gpa, s.io, s.cache_root, s.db_path, f.project_id) catch return null;
    defer c.deinit();
    const path = c.entryPath(f.entry) catch return null;
    defer s.gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(file_thumbs.max_file_bytes)) catch return null;
    return s.thumbs.put(s.gpa, f.id, bytes);
}

pub fn badgeAt(card_: layout.Card, zoom: f32) layout.Vec2 {
    const r: f32 = badge_r * @max(zoom, 0.8);
    // On the card's right edge: the left edge is the link grip's.
    return .{ .x = card_.rect.x + card_.rect.w + r - 1, .y = card_.rect.y + card_.rect.h / 2 };
}

/// The collapse bubble (a child count) and, on the selected card, the grip a
/// link drag starts from. Both sit outside the card's own clipped box.
pub fn chrome(s: *State, c: *ui.Context, card_: layout.Card, view: layout.View) void {
    const n = s.doc.findNode(card_.id) orelse return;
    const zoom = view.zoom;
    const kids = s.doc.childCount(card_.id);
    if (kids > 0) {
        const at = badgeAt(card_, zoom);
        const d: f32 = @max(17, 2 * badge_r * @max(zoom, 0.8));
        const bubble = ui.div(c)
            .absolute()
            .offset(at.x - view.origin.x - d / 2, at.y - view.origin.y - d / 2)
            .w(d)
            .h(d)
            .roundedFull()
            .circular()
            .bg(if (n.collapsed) palette.accent_dim else palette.panel_alt)
            .border(if (n.collapsed) palette.accent else palette.border)
            .itemsCenter()
            .justifyCenter();
        defer bubble.end();
        // Collapsed: "+3", so the count is visible where the subtree would
        // be. Expanded: just "−" — the count would only repeat what the
        // visible children already say.
        ui.text(c, if (n.collapsed) c.print("+{d}", .{kids}) else "−", .{
            .size = if (n.collapsed) @max(9, 8 * zoom) else @max(11, 10 * zoom),
            .color = if (n.collapsed) palette.text else palette.text_dim,
            .weight = .medium,
            .tabular = true,
        });
    }
    if (s.selection != null and s.selection.? == card_.id) {
        const h = layout.linkHandle(card_, zoom);
        kit.emptyBox(c, .{
            .absolute = true,
            .offset = .{ .x = h.at.x - view.origin.x - 5, .y = h.at.y - view.origin.y - 5 },
            .width = .{ .px = 10 },
            .height = .{ .px = 10 },
            .radius = 1e4,
            .corner_circular = true,
            .background = palette.accent,
            .border = palette.canvas,
        });
    }
}
