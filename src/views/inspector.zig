//! The right column: everything about the selected node — its title, type,
//! priority, dates and notes — and the button that deletes it. A file node
//! shows the file it stands for instead. Every change is written as it is
//! made.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const view_cards = @import("cards.zig");
const State = app.State;

const prio_labels = [_][]const u8{ "低", "中", "高" };

pub fn pane(s: *State, c: *ui.Context) void {
    const pane_ = ui.div(c).column().w(s.inspector_w).p(16).gap(10).bg(palette.panel).scrollY().scrollBarFades();
    defer pane_.end();
    s.syncBuffers();
    const n = s.selected() orelse {
        // Nothing selected: a short note at the top of the panel, not a
        // centred empty state in a column of white space.
        const col = ui.div(c).column().wFull().gap(8).pt(2);
        {
            defer col.end();
            kit.section(c, "属性");
            ui.text(c, "未选中节点", .{ .size = 12, .color = palette.text_dim });
            ui.text(c, "点画布、大纲或文件表里的任意节点，这里显示它的属性。", .{
                .size = 11,
                .color = palette.muted,
                .wrap = true,
            });
            if (!s.readOnly() and kit.ghostButton(c, "管理节点类型…", 24, true).clicked) openKindManager(s);
        }
        return;
    };
    ui.keyInt(c, @intCast(n.id));

    // A file is a node. It has no type, priority, dates or notes: it has a
    // file behind it, and the panel offers that file.
    if (s.doc.fileOfNode(n.id)) |f| {
        filePanel(s, c, n, f);
        return;
    }

    // A group's document is several projects at once: editing it could name a
    // parent from a different project, so the panel explains and offers the
    // way into the project that owns this node.
    if (s.readOnly()) {
        readOnlyNote(s, c, n);
        return;
    }

    header(s, c);
    // The panel is a list of collapsible sections: a node with no notes and
    // no files should not reserve a page of white space for them.
    if (accordion(s, c, .kind, "类型与优先级", kindHint(s, c, n))) kindAndPriority(s, c, n);
    if (accordion(s, c, .dates, "日期", datesHint(c, n))) dates(s, c, n);
    if (accordion(s, c, .notes, "备注", notesHint(n))) notes(s, c, n);
    if (accordion(s, c, .files, "文件节点", filesHint(s, c, n))) fileNodes(s, c, n);

    ui.divider(c);
    // Red text: deleting is the one destructive action in the panel.
    if (kit.dangerButton(c, "删除节点", 30).clicked) s.confirm = .{ .delete_node = n.id };
}

/// One collapsible section header: the title, a chevron, and — when folded —
/// a one-line summary of what is inside, so a folded section still says
/// something. Returns whether the section is open.
fn accordion(s: *State, c: *ui.Context, which: app.Section, title: []const u8, hint: []const u8) bool {
    const open = s.sectionOpen(which);
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 26 },
        .padding = .xy(2, 0),
        .gap = 6,
        .radius = 6,
        .align_items = .center,
        .control = true,
    }, palette.raised);
    {
        defer c.end();
        ui.icon(c, if (open) "chevron.down" else "chevron.right", .{ .size = 9, .color = palette.muted });
        kit.text1(c, title, .{ .size = 11, .color = palette.muted, .tracking = 0.4 });
        ui.spacer(c);
        if (!open) kit.text1(c, hint, .{ .size = 10, .color = palette.text_dim });
    }
    if (it.clicked) s.toggleSection(which);
    return open;
}

fn kindHint(s: *State, c: *ui.Context, n: model.Node) []const u8 {
    return c.print("{s} · {s}", .{
        s.doc.kindName(n.kind_id),
        prio_labels[@as(usize, @backingInt(n.prio))],
    });
}

fn datesHint(c: *ui.Context, n: model.Node) []const u8 {
    if (n.start_at.len == 0 and n.due_at.len == 0) return "未排期";
    return c.print("{s} → {s}", .{ shortDate(n.start_at), shortDate(n.due_at) });
}

/// `MM-DD` from a stored date, or a dash when the end has none.
fn shortDate(text: []const u8) []const u8 {
    return if (text.len == 10) text[5..] else "—";
}

fn notesHint(n: model.Node) []const u8 {
    const line = std.mem.sliceTo(n.notes, '\n');
    return if (std.mem.trim(u8, line, " ").len == 0) "无" else line;
}

fn filesHint(s: *State, c: *ui.Context, n: model.Node) []const u8 {
    var count: usize = 0;
    for (s.doc.nodes.items) |child| {
        if (child.parent_id != n.id) continue;
        if (s.doc.fileOfNode(child.id) != null) count += 1;
    }
    return if (count == 0) "无" else c.print("{d} 个", .{count});
}

/// What the right column says while a whole group is on the canvas: the
/// structure is read-only, and one button goes to the project that owns the
/// selected node.
pub fn readOnlyNote(s: *State, c: *ui.Context, n: model.Node) void {
    const row_ = ui.div(c).row().wFull().gap(8).itemsCenter();
    {
        defer row_.end();
        kit.dot(c, kit.kindColor(&s.doc, n.kind_id), 8);
        kit.text1(c, n.title, .{ .size = 13, .weight = .semibold, .color = palette.text });
    }
    var project: []const u8 = "";
    for (s.doc.projects.items) |p| {
        if (p.id == n.project_id) project = p.name;
    }
    ui.text(c, c.print("所属项目：{s}", .{project}), .{ .size = 11, .color = palette.text_dim });
    ui.text(c, "整组视图只读：可以点选、拖动、缩放；改结构请进入具体项目。", .{
        .size = 11,
        .color = palette.muted,
        .wrap = true,
    });
    if (kit.primaryButton(c, "打开所属项目", 30).clicked) {
        const pid = n.project_id;
        s.group_id = null;
        s.switchProject(pid);
    }
}

fn label(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 11, .color = palette.muted });
}

fn header(s: *State, c: *ui.Context) void {
    const n = s.selected() orelse return;
    const row_ = ui.div(c).row().wFull().gap(8).itemsCenter();
    {
        defer row_.end();
        kit.dot(c, kit.kindColor(&s.doc, n.kind_id), 8);
        const box_ = ui.div(c).row().grow().h(30).rounded(7).itemsCenter().bg(palette.panel_alt).border(palette.border);
        defer box_.end();
        const res = kit.bareField(c, &s.title_buf, "节点标题", 13);
        // A bare field looks the same focused and not: a thin accent ring is
        // the only signal that the keyboard is going into it (and that the
        // canvas shortcuts are suspended).
        if (c.focus != 0 and c.focus == c.node(res.index).id) {
            c.node(box_.index).style.border = palette.accent;
        }
        if (res.res.changed or res.res.submitted) s.renameNode(n.id, s.title_buf.text());
    }
}

fn openKindManager(s: *State) void {
    s.manage_kinds = true;
    s.kind_armed = 0;
    const pid = s.activeProject();
    s.kind_edit = s.doc.defaultKindId(pid);
    for (s.doc.kinds.items) |k| {
        if (k.project_id != pid) continue;
        s.kind_edit = k.id;
        break;
    }
    if (s.doc.findKind(s.kind_edit)) |k| s.kind_edit_buf.set(k.name);
}

fn kindAndPriority(s: *State, c: *ui.Context, n: model.Node) void {
    const col = ui.div(c).column().wFull().gap(8);
    defer col.end();

    // 类型 is a picker, not a segmented strip: a project can add any number
    // of types, and fixed-width segments would squeeze, wrap or overlap once
    // there are more than three. The picker carries the type's own name, so
    // the section header is the only "类型" this needs.
    kindPicker(s, c, n);
    // Managing types is a secondary action, not a choice in the picker: it
    // sits under it, on its own line.
    {
        const row_ = ui.div(c).row().wFull().itemsCenter();
        defer row_.end();
        ui.spacer(c);
        if (kit.ghostButton(c, "管理类型…", 20, true).clicked) {
            s.kind_menu_open = false;
            openKindManager(s);
        }
    }

    label(c, "优先级");
    if (kit.segmented(c, &prio_labels, @as(usize, @backingInt(n.prio)), 28, .fill)) |pick| {
        s.setPriority(n.id, @fromBackingInt(@intCast(@as(u8, @intCast(pick)))));
    }
}

/// The type dropdown. The button keeps the type's colour and name; the open
/// list scrolls, so twenty types are as usable as three.
fn kindPicker(s: *State, c: *ui.Context, n: model.Node) void {
    const before: u32 = @intCast(c.nodes.items.len);
    const it = ui.pressable(c, .{
        .direction = .row,
        .width = .fill,
        .height = .{ .px = 32 },
        .padding = .xy(10, 0),
        .gap = 8,
        .radius = 8,
        .align_items = .center,
        .control = true,
        .background = palette.panel_alt,
        .border = if (s.kind_menu_open) palette.accent else palette.border,
    }, palette.raised);
    {
        defer c.end();
        kit.dot(c, kit.kindColor(&s.doc, n.kind_id), 8);
        // The name shares the row with the chevron: a long user-made type
        // must clip here instead of pushing the arrow out of the button.
        kit.textCell(c, .fill, s.doc.kindName(n.kind_id), .{
            .size = 12,
            .weight = .medium,
            .color = palette.text,
        });
        ui.icon(c, "chevron.down", .{ .size = 10, .color = palette.muted, .frame = 10 });
    }
    if (it.clicked) s.kind_menu_open = !s.kind_menu_open;
    if (!s.kind_menu_open) return;
    const anchor = c.rects.get(c.node(before).id);
    var pop = nanoui.kit.popover(c, "inspector-kind", &s.kind_menu_open, anchor, .{
        .width = 260,
        .padding = 4,
        .gap = 2,
    }) orelse return;
    defer pop.end();
    // The popover's base surface follows the app's palette, not the kit's
    // default theme, so the dropdown reads as part of the inspector.
    _ = pop.div.bg(palette.panel).border(palette.card_border).rounded(10);

    const list = ui.div(c).column().wFull().maxH(240).scrollY().scrollBarFades().gap(2);
    defer list.end();
    for (s.doc.kinds.items) |k| {
        if (k.project_id != n.project_id) continue;
        const selected = k.id == n.kind_id;
        const row = ui.pressable(c, .{
            .direction = .row,
            .width = .fill,
            .height = .{ .px = 28 },
            .padding = .xy(8, 0),
            .gap = 8,
            .radius = 6,
            .align_items = .center,
            .control = true,
            .background = if (selected) palette.accent_dim else null,
        }, palette.raised);
        {
            defer c.end();
            kit.dot(c, kit.kindColor(&s.doc, k.id), 7);
            kit.textCell(c, .fill, k.name, .{
                .size = 12,
                .color = if (selected) palette.text else palette.text_dim,
                .weight = if (selected) .medium else .regular,
            });
            if (selected) ui.icon(c, "checkmark", .{ .size = 10, .color = palette.accent, .frame = 12 });
        }
        if (row.clicked) {
            // The write reloads the document: stop reading k now.
            s.kind_menu_open = false;
            s.setKindId(n.id, k.id);
            return;
        }
    }
}

fn dates(s: *State, c: *ui.Context, n: model.Node) void {
    const row_ = ui.div(c).row().wFull().gap(8);
    defer row_.end();
    dateColumn(s, c, n, .start, "开始", &s.start_buf);
    dateColumn(s, c, n, .due, "截止", &s.due_buf);
}

/// One date: the field for typing, plus a 日历 button for the calendar. Both
/// end in `setDates`, so a typed date and a picked one are the same write.
fn dateColumn(s: *State, c: *ui.Context, n: model.Node, which: app.DateWhich, title: []const u8, buf: *ui.TextBuffer) void {
    const col = ui.div(c).column().grow().gap(3);
    defer col.end();
    label(c, title);
    const before = isDate(buf.text());
    const res = kit.dateField(c, buf, "YYYY-MM-DD", before);
    if (res.calendar) openDate(s, c, n.id, which, res.box);
    // The field may have just taken what was typed: judge the text as it is
    // now, not as it was before the field ran.
    if ((res.res.changed or res.res.submitted) and isDate(buf.text())) {
        const fresh = s.doc.findNode(n.id) orelse return;
        if (which == .start) s.setDates(n.id, buf.text(), fresh.due_at) else s.setDates(n.id, fresh.start_at, buf.text());
    }
}

fn openDate(s: *State, c: *ui.Context, node_id: i64, which: app.DateWhich, field: u32) void {
    const r = c.rects.get(c.node(field).id) orelse ui.Rect{
        .x = c.input.mouse.x - 60,
        .y = c.input.mouse.y,
        .w = 120,
        .h = 24,
    };
    const text = if (which == .start) s.start_buf.text() else s.due_buf.text();
    const day = model.Date.parse(text) orelse s.today;
    s.date_pick = .{
        .node_id = node_id,
        .which = which,
        .year = day.year,
        .month = day.month,
        .anchor = .{ r.x, r.y, r.w, r.h },
    };
    c.changed = true;
}

/// Empty means "no date"; anything else has to parse.
fn isDate(text: []const u8) bool {
    return text.len == 0 or model.Date.parse(text) != null;
}

fn notes(s: *State, c: *ui.Context, n: model.Node) void {
    const box_ = ui.div(c).column().wFull().p(8).rounded(8).bg(palette.panel_alt).border(palette.border);
    defer box_.end();
    const res = ui.textArea(c, &s.notes_buf, .{
        .width = .fill,
        .size = 12,
        .min_lines = 3,
        .max_lines = 6,
        .submit_on_return = false,
        .placeholder = "这个节点要注意什么",
    });
    // Same ring as the title: the field has no frame of its own.
    const field_index: u32 = @intCast(c.nodes.items.len - 1);
    if (c.focus != 0 and c.focus == c.node(field_index).id) {
        c.node(box_.index).style.border = palette.accent;
    }
    if (res.changed) s.setNotes(n.id, s.notes_buf.text());
}

/// The children of a node that are files. They are ordinary nodes: a click
/// selects one (and the canvas follows); adding one creates another child.
fn fileNodes(s: *State, c: *ui.Context, n: model.Node) void {
    var any = false;
    for (s.doc.nodes.items) |child| {
        if (child.parent_id != n.id) continue;
        const f = s.doc.fileOfNode(child.id) orelse continue;
        any = true;
        const it = ui.pressable(c, .{
            .direction = .row,
            .width = .fill,
            .height = .{ .px = 28 },
            .padding = .xy(4, 0),
            .gap = 6,
            .radius = 6,
            .align_items = .center,
            .control = true,
        }, palette.raised);
        {
            defer c.end();
            if (it.clicked) {
                s.select(child.id);
                s.centerOn(child.id);
            }
            view_cards.fileIcon(s, c, f.name, 16);
            kit.text1(c, f.name, .{ .size = 11, .color = palette.text_dim });
            ui.spacer(c);
            var buf: [24]u8 = undefined;
            ui.text(c, model.formatSize(&buf, f.size), .{ .size = 9, .color = palette.muted, .tabular = true });
        }
    }
    if (!any) ui.text(c, "文件会作为子节点出现在画布上", .{ .size = 11, .color = palette.muted });
    if (kit.ghostButton(c, "＋ 添加文件节点", 26, true).clicked) app.files.pick(s, n.id);
}

/// A file node's own panel: its icon, the facts about the file behind it
/// (size, when it was added, when its bytes last changed, its SHA-256), and
/// the one system action. Deleting it removes the node and its package entry.
fn filePanel(s: *State, c: *ui.Context, n: model.Node, f: model.FileRef) void {
    kit.section(c, "文件");
    const head_ = ui.div(c).row().wFull().gap(10).itemsCenter();
    {
        defer head_.end();
        view_cards.fileIcon(s, c, f.name, 30);
        const col = ui.div(c).column().grow().gap(2);
        {
            defer col.end();
            kit.text1(c, n.title, .{ .size = 14, .weight = .medium, .color = palette.text });
            var buf: [24]u8 = undefined;
            ui.text(c, model.formatSize(&buf, f.size), .{ .size = 11, .color = palette.muted, .tabular = true });
        }
    }
    var parent_name: []const u8 = "项目根";
    if (n.parent_id) |pid| {
        if (s.doc.findNode(pid)) |p| parent_name = p.title;
    }

    var mtime_buf: [24]u8 = undefined;
    const facts = ui.div(c).column().wFull().gap(6).pt(2);
    {
        defer facts.end();
        fact(c, "所属节点", parent_name);
        // The row's own stamp, not the working copy's: this is what the
        // package holds, and what the file list counts as its added time.
        fact(c, "加入时间", f.added_at);
        fact(c, "修改时间", modifiedText(s, f.mtime, &mtime_buf));
        // The hash goes last and on its own lines: it is 64 characters, and
        // every row above it is one line.
        shaBlock(s, c, f);
    }

    // The two actions on the file sit together, in the footer's order: the
    // quiet one first, the destructive one on the left of a confirm pair.
    ui.divider(c);
    const actions = ui.div(c).row().wFull().gap(8);
    {
        defer actions.end();
        if (kit.ghostButton(c, "预览", 30, true).clicked) app.files.previewFile(s, f);
        if (kit.ghostButton(c, "打开", 30, true).clicked) app.files.open(s, f.id);
        if (s.readOnly()) return;
        // Renaming happens on the card (it holds the keyboard and the field):
        // the card comes into view first, so the field is where the eye is.
        if (kit.ghostButton(c, "重命名", 30, true).clicked) {
            s.centerOn(n.id);
            s.beginRename(n.id);
        }
        if (kit.dangerButton(c, "删除文件节点", 30).clicked) s.confirm = .{ .delete_node = n.id };
    }
}

/// `2026-12-05 11:34` in local time, from the row's nanosecond stamp, or an
/// em dash when the row has none.
fn modifiedText(s: *State, mtime_ns: i64, buf: []u8) []const u8 {
    if (mtime_ns <= 0) return "—";
    const secs: i64 = @divFloor(mtime_ns, std.time.ns_per_s);
    return model.formatStampLocal(buf, secs, s.io);
}

/// A label and its value on one line, the value taking what is left.
fn fact(c: *ui.Context, name: []const u8, value: []const u8) void {
    const row_ = ui.div(c).row().wFull().gap(8).itemsCenter();
    {
        defer row_.end();
        kit.fieldLabel(c, name, 62);
        kit.text1(c, value, .{ .size = 11, .color = palette.text_dim });
    }
}

/// The SHA-256: its label in the same left column as every other fact, the
/// 64 hex characters beside it (two 32-character lines — one run has no break
/// opportunity and would be clipped), and the copy button at the right.
fn shaBlock(s: *State, c: *ui.Context, f: model.FileRef) void {
    const known = f.sha256.len == 64;
    // One row: the label, the value in the same column every other fact uses,
    // and the copy button at the right. All three start at the same height —
    // the value is not pushed under its own label.
    const row_ = ui.div(c).row().wFull().gap(8).itemsStart();
    {
        defer row_.end();
        const label_box = ui.div(c).row().w(62).h(14).itemsCenter();
        {
            defer label_box.end();
            ui.text(c, "SHA-256", .{ .size = 11, .color = palette.muted });
        }
        const col = ui.div(c).column().grow().gap(2);
        {
            defer col.end();
            if (!known) {
                kit.text1(c, "重新同步后生成", .{ .size = 10, .color = palette.muted });
            } else {
                ui.text(c, f.sha256[0..32], .{ .size = 10, .color = palette.text_dim, .tabular = true });
                ui.text(c, f.sha256[32..64], .{ .size = 10, .color = palette.text_dim, .tabular = true });
            }
        }
        // The button is taller than a line; the box keeps its top on the
        // label's line instead of hanging below it.
        const copy_box = ui.div(c).row().h(14).itemsCenter();
        {
            defer copy_box.end();
            if (known and kit.ghostButton(c, "复制", 22, true).clicked) app.files.copySha(s, f);
        }
    }
}
