//! The node-type manager: every type the current project has, its colour,
//! how many cards wear it, and the writes behind add / rename / recolor /
//! delete. Opened from the inspector's 管理 button.
const std = @import("std");
const ui = @import("nanoui").ui;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const kit = @import("../ui/kit.zig");
const app = @import("../app/state.zig");
const State = app.State;

const swatches = [_][]const u8{ "#F0A93E", "#7C6CF0", "#3E9BF0", "#3FBF7F", "#E5484D", "#8B93A7" };

pub fn modal(s: *State, c: *ui.Context) void {
    if (!s.manage_kinds) return;

    // A click outside closes; the panel sits above the backdrop.
    const back = ui.div(c).fixed().sizeFull().occlude().bg(ui.Color.black.alpha(0.55));
    const bit = back.interaction();
    back.end();
    if (bit.clicked) {
        close(s);
        return;
    }

    const motion = ui.motion.frame(c, .{
        .initial = .{ .opacity = 0, .scale = 0.97, .y = 8 },
        .transition = .{ .spring = ui.motion.Spring.snappy },
    });
    const panel = ui.div(c).fixed().offset((c.size.w - 420) / 2, 72).w(420).p(18).column().gap(8).rounded(14)
        .bg(palette.panel).border(palette.border).shadowMd().occlude().motion(motion);
    defer panel.end();

    const head = ui.div(c).row().wFull().itemsCenter();
    {
        defer head.end();
        ui.text(c, "管理节点类型", .{ .size = 15, .weight = .semibold, .color = palette.text });
        ui.spacer(c);
        if (kit.ghostButton(c, "关闭", 24, true).clicked) {
            close(s);
            return;
        }
    }
    ui.text(c, "类型由这个项目自己维护；节点换类型只改颜色和标签。", .{ .size = 11, .color = palette.muted });

    const pid = s.activeProject();
    kit.section(c, "项目类型");
    {
        const rows = ui.div(c).column().wFull().gap(1).maxH(240).scrollY().scrollBarFades();
        defer rows.end();
        list(s, c, pid);
    }
    editor(s, c, pid);
    addRow(s, c, pid);
}

pub fn close(s: *State) void {
    s.manage_kinds = false;
    s.kind_armed = 0;
}

fn list(s: *State, c: *ui.Context, pid: i64) void {
    for (s.doc.kinds.items) |k| {
        if (k.project_id != pid) continue;
        const on = k.id == s.kind_edit;
        const it = ui.pressable(c, .{
            .direction = .row,
            .width = .fill,
            .height = .{ .px = 30 },
            .padding = .xy(8, 0),
            .gap = 8,
            .radius = 7,
            .align_items = .center,
            .control = true,
            .background = if (on) palette.accent_dim else null,
        }, palette.raised);
        defer c.end();
        if (it.clicked) {
            s.kind_edit = k.id;
            s.kind_armed = 0;
            s.kind_edit_buf.set(k.name);
            s.kind_edit_buf.focus();
        }
        kit.dot(c, kit.parseHex(k.color), 8);
        kit.text1(c, k.name, .{ .size = 12, .color = palette.text });
        ui.spacer(c);
        ui.text(c, c.print("{d} 个节点", .{countUses(s, k.id)}), .{ .size = 10, .color = palette.muted, .tabular = true });
    }
}

fn countUses(s: *const State, kind_id: i64) usize {
    var n: usize = 0;
    for (s.doc.nodes.items) |node_| if (node_.kind_id == kind_id) {
        n += 1;
    };
    return n;
}

fn editor(s: *State, c: *ui.Context, pid: i64) void {
    const k = s.doc.findKind(s.kind_edit) orelse return;
    if (k.project_id != pid) return;
    // The kind's fields point into the document's arena; a write reloads the
    // document, so every action is collected here and applied after the last
    // read. Calling one mid-build would leave `k` (and its colour string)
    // dangling for the widgets below.
    const kind_id = k.id;
    var rename_to: ?[]const u8 = null;
    var recolor_to: ?[]const u8 = null;
    var delete = false;

    const uses = countUses(s, kind_id);
    const only = kindsOf(s, pid) <= 1;
    const fallback = firstOther(s, pid, kind_id);

    kit.section(c, "编辑所选类型");
    {
        ui.text(c, "名称", .{ .size = 10, .color = palette.muted });
        const field_box = ui.div(c).row().wFull().h(30).px(8).rounded(7).itemsCenter().bg(palette.panel_alt).border(palette.border);
        defer field_box.end();
        const res = kit.bareField(c, &s.kind_edit_buf, "类型名称", 12);
        if (res.res.changed or res.res.submitted) rename_to = s.kind_edit_buf.text();
    }

    {
        const colors = ui.div(c).row().wFull().gap(6).itemsCenter().pt(2);
        defer colors.end();
        ui.text(c, "颜色", .{ .size = 11, .color = palette.muted });
        for (swatches) |hex| {
            const on = std.mem.eql(u8, k.color, hex);
            const it = ui.pressable(c, .{
                .direction = .row,
                .width = .{ .px = 18 },
                .height = .{ .px = 18 },
                .radius = 1e4,
                .corner_circular = true,
                .control = true,
                .background = kit.parseHex(hex),
                .border = if (on) palette.text else null,
                .border_width = if (on) 2 else 0,
            }, palette.raised);
            c.end();
            if (it.clicked) recolor_to = hex;
        }
        ui.spacer(c);
        ui.text(c, c.print("{d} 个节点使用", .{uses}), .{ .size = 10, .color = palette.muted });
    }

    {
        if (s.kind_armed == kind_id) {
            ui.text(c, c.print("再点一次确认：这 {d} 个节点会移到「{s}」", .{ uses, s.doc.kindName(fallback) }), .{
                .size = 10,
                .color = palette.warn,
                .wrap = true,
            });
        }
        const actions = ui.div(c).row().wFull().gap(8).itemsCenter().pt(2);
        defer actions.end();
        ui.spacer(c);
        const label = if (s.kind_armed == kind_id) "确认删除" else "删除这个类型";
        if (kit.ghostButton(c, label, 26, !only).clicked) {
            if (only) {
                s.setToast("至少保留一个类型");
            } else if (s.kind_armed == kind_id) {
                delete = true;
            } else {
                s.kind_armed = kind_id;
            }
        }
    }

    if (rename_to) |name| s.renameKind(kind_id, name);
    if (recolor_to) |hex| s.recolorKind(kind_id, hex);
    if (delete) {
        s.deleteKind(kind_id, fallback);
        s.kind_armed = 0;
        s.kind_edit = fallback;
        if (s.doc.findKind(fallback)) |fb| s.kind_edit_buf.set(fb.name);
    }
}

fn kindsOf(s: *const State, pid: i64) usize {
    var n: usize = 0;
    for (s.doc.kinds.items) |k| {
        if (k.project_id == pid) n += 1;
    }
    return n;
}

fn firstOther(s: *const State, pid: i64, id: i64) i64 {
    for (s.doc.kinds.items) |k| {
        if (k.project_id == pid and k.id != id) return k.id;
    }
    return 0;
}

fn addRow(s: *State, c: *ui.Context, pid: i64) void {
    kit.section(c, "新建类型");
    const row = ui.div(c).row().wFull().gap(6).itemsCenter();
    defer row.end();
    const box = ui.div(c).row().grow().h(28).px(8).rounded(7).itemsCenter().bg(palette.panel_alt).border(palette.border);
    defer box.end();
    const res = kit.bareField(c, &s.kind_buf, "例如：评审、风险、里程碑", 12);
    const add = kit.primaryButton(c, "添加", 28);
    if (add.clicked or res.res.submitted) {
        const name = s.kind_buf.text();
        if (name.len == 0) {
            s.setToast("先给类型起个名字");
        } else {
            var count: usize = 0;
            for (s.doc.kinds.items) |k| {
                if (k.project_id == pid) count += 1;
            }
            s.addKind(name, kit.nextKindColor(count));
            s.kind_buf.clear();
        }
    }
}
