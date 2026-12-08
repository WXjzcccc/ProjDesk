//! The canvas's context menus. A card's menu is about that node; the empty
//! canvas's menu is about the place the press landed. Split from
//! `view_canvas` so the pointer work and the menu rows stay separate files.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const app = @import("../app/state.zig");
const State = app.State;

// ---------------------------------------------------------- context menu

/// Draws whichever menu is open: the card's or the empty canvas's.
pub fn draw(s: *State, c: *ui.Context) void {
    if (!s.menu.open) return;
    if (s.menu.canvas) {
        canvasContextMenu(s, c);
        return;
    }
    const n = s.menuNode() orelse {
        s.closeMenu();
        return;
    };
    const kids = s.doc.childCount(n.id);
    // A submenu of the project's own types: 改类型.
    const kind_items = c.alloc().alloc(nanoui.kit.MenuItem, s.doc.kinds.items.len + 1) catch return;
    var kind_count: usize = 0;
    for (s.doc.kinds.items) |k| {
        if (k.project_id != n.project_id) continue;
        kind_items[kind_count] = .{
            .label = k.name,
            .id = c.print("kind:{d}", .{k.id}),
            .checked = k.id == n.kind_id,
        };
        kind_count += 1;
    }

    const is_file = s.doc.fileOfNode(n.id) != null;
    var list: std.ArrayList(nanoui.kit.MenuItem) = .empty;
    if (is_file) {
        list.append(c.alloc(), .{ .label = "打开文件", .id = "open", .shortcut = "双击" }) catch return;
        list.append(c.alloc(), .{ .separator = true }) catch return;
    }
    const rows = [_]nanoui.kit.MenuItem{
        .{ .label = "新建子节点", .id = "child", .shortcut = "Ctrl+Enter", .disabled = s.readOnly() or is_file },
        .{ .label = "新建兄弟节点", .id = "sibling", .shortcut = "Enter", .disabled = s.readOnly() },
        .{ .separator = true },
        .{ .label = "重命名", .id = "rename", .disabled = s.readOnly() },
        .{ .label = "复制标题", .id = "copy" },
        .{ .separator = true },
        .{ .label = "改类型", .submenu = kind_items[0..kind_count], .disabled = s.readOnly() or is_file },
        .{ .separator = true },
        .{ .label = if (n.collapsed) "展开子树" else "折叠子树", .id = "fold", .disabled = kids == 0 or is_file },
        .{ .separator = true },
        .{ .label = "删除节点", .id = "delete", .danger = true, .disabled = s.readOnly() },
    };
    for (rows) |row| list.append(c.alloc(), row) catch return;
    var chosen: []const u8 = "";
    // The popover's open flag is the state's own, not a fresh local: a local
    // reset each frame would rebuild the menu every frame and a click could
    // land on a row from the previous build.
    var open = s.menu.open;
    const anchor = ui.Rect{ .x = s.menu.at[0], .y = s.menu.at[1], .w = 1, .h = 1 };
    _ = nanoui.kit.menu(c, "canvas-node-menu", &open, anchor, list.items, .{
        .width = 200,
        .chosen_id = &chosen,
    });
    s.menu.open = open;
    if (chosen.len == 0) {
        if (!open) s.closeMenu();
        return;
    }
    s.closeMenu();

    // The write may reload the document, so every branch ends here: nothing
    // below may touch `n`.
    if (std.mem.eql(u8, chosen, "open")) {
        if (s.doc.fileOfNode(n.id)) |f| app.files.open(s, f.id);
        return;
    }
    if (std.mem.startsWith(u8, chosen, "kind:")) {
        const id = std.fmt.parseInt(i64, chosen["kind:".len..], 10) catch return;
        s.setKindId(n.id, id);
        return;
    }
    if (std.mem.eql(u8, chosen, "child")) return s.createChildOf(n.id);
    if (std.mem.eql(u8, chosen, "sibling")) return s.createSiblingOf(n.id);
    if (std.mem.eql(u8, chosen, "rename")) return s.beginRename(n.id);
    if (std.mem.eql(u8, chosen, "copy")) return s.copyTitle(n.id);
    if (std.mem.eql(u8, chosen, "fold")) return s.toggleCollapsed(n.id);
    if (std.mem.eql(u8, chosen, "delete")) {
        s.confirm = .{ .delete_node = n.id };
        return;
    }
}

/// The background's menu: the canvas itself is the thing the user is
/// pointing at, so "new node", "layout" and the overdue filter live here.
fn canvasContextMenu(s: *State, c: *ui.Context) void {
    var list = std.ArrayList(nanoui.kit.MenuItem).empty;
    list.append(c.alloc(), .{ .label = "在此新建节点", .id = "new_here", .shortcut = "N" }) catch return;
    list.append(c.alloc(), .{ .separator = true }) catch return;
    list.append(c.alloc(), .{ .label = "自动布局", .id = "layout", .disabled = s.readOnly() }) catch return;
    list.append(c.alloc(), .{ .label = "适应画布", .id = "fit" }) catch return;
    list.append(c.alloc(), .{ .separator = true }) catch return;
    list.append(c.alloc(), .{ .label = "设置…", .id = "settings" }) catch return;

    var chosen: []const u8 = "";
    var open = s.menu.open;
    const anchor = ui.Rect{ .x = s.menu.at[0], .y = s.menu.at[1], .w = 1, .h = 1 };
    _ = nanoui.kit.menu(c, "canvas-menu", &open, anchor, list.items, .{
        .width = 180,
        .chosen_id = &chosen,
    });
    s.menu.open = open;
    if (chosen.len == 0) {
        if (!open) s.closeMenu();
        return;
    }
    // The write reloads the document; every branch ends the menu first.
    const world = s.menu.world;
    s.closeMenu();
    if (std.mem.eql(u8, chosen, "new_here")) return s.createNodeAt(world);
    if (std.mem.eql(u8, chosen, "layout")) return s.autoLayout();
    if (std.mem.eql(u8, chosen, "fit")) return s.fitCanvas();
    if (std.mem.eql(u8, chosen, "settings")) {
        s.settings_location = s.data_location;
        s.confirm = .settings;
    }
}
