//! The demo project written on first run: `Atlas 客户端 1.0`, its nineteen
//! nodes and the two file nodes in its package. Every string is the final copy
//! from `docs/seed.md`.
//!
//! Kept apart from `src/data/schema.zig` because it is data more than schema,
//! and because both files must stay under the project's 600-line ceiling.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("../data/model.zig");
const palette = @import("../ui/palette.zig");
const store_schema = @import("../data/schema.zig");
const archive = @import("../files/archive.zig");
const package_store = @import("../files/package_store.zig");
const Store = @import("../data/store.zig").Store;

pub const project_name = "Atlas 客户端 1.0";
pub const project_goal = "把网页版的项目管理能力搬到原生桌面端，12 月底交付内测版。";

/// The group the demo project belongs to, so the app opens with a group that
/// has a project in it.
pub const group_name = "客户端产品";

const SeedNode = struct {
    title: []const u8,
    /// "" for the root, otherwise the parent's title (parents come first).
    parent: []const u8 = "",
    kind: model.Kind,
    prio: model.Priority = .medium,
    /// Days from today, start and due. The dates are written relative to the
    /// day the library is created, so the demo is a project in flight on any
    /// day: work behind on the left, deadlines ahead.
    start_off: i32,
    due_off: i32,
    notes: []const u8 = "",
};

const nodes = [_]SeedNode{
    .{ .title = "Atlas 客户端 1.0", .kind = .milestone, .prio = .high, .start_off = -30, .due_off = 28, .notes = "目标：12 月 31 日前发布内测版；风险：画布拖拽与缩放的手感需要反复打磨。" },
    .{ .title = "需求与范围", .parent = "Atlas 客户端 1.0", .kind = .group, .start_off = -30, .due_off = -16 },
    .{ .title = "竞品拆解", .parent = "需求与范围", .kind = .task, .start_off = -30, .due_off = -25 },
    .{ .title = "范围裁剪", .parent = "需求与范围", .kind = .task, .start_off = -24, .due_off = -16 },
    .{ .title = "交互设计", .parent = "Atlas 客户端 1.0", .kind = .group, .start_off = -16, .due_off = -2 },
    .{ .title = "画布交互规范", .parent = "交互设计", .kind = .task, .start_off = -16, .due_off = -9 },
    .{ .title = "深色主题 tokens", .parent = "交互设计", .kind = .task, .start_off = -10, .due_off = -2 },
    .{ .title = "存储层", .parent = "Atlas 客户端 1.0", .kind = .group, .start_off = -14, .due_off = 8 },
    .{ .title = "SQLite 封装", .parent = "存储层", .kind = .task, .start_off = -14, .due_off = -4 },
    .{ .title = "附件打包", .parent = "存储层", .kind = .task, .start_off = -4, .due_off = 1 },
    .{ .title = "画布引擎", .parent = "Atlas 客户端 1.0", .kind = .group, .start_off = -2, .due_off = 16 },
    .{ .title = "布局与命中", .parent = "画布引擎", .kind = .task, .start_off = -2, .due_off = 4 },
    .{ .title = "拖拽与缩放", .parent = "画布引擎", .kind = .task, .prio = .high, .start_off = 2, .due_off = 12, .notes = "先做命中测试与阈值，再补惯性；不要为动画引入后台定时器。" },
    .{ .title = "内测验收", .parent = "Atlas 客户端 1.0", .kind = .group, .start_off = 11, .due_off = 22 },
    .{ .title = "10 位内测反馈", .parent = "内测验收", .kind = .task, .start_off = 11, .due_off = 15 },
    .{ .title = "崩溃与性能报告", .parent = "内测验收", .kind = .task, .start_off = 15, .due_off = 22 },
    .{ .title = "发布", .parent = "Atlas 客户端 1.0", .kind = .milestone, .start_off = 18, .due_off = 28 },
    .{ .title = "安装包与签名", .parent = "发布", .kind = .task, .start_off = 18, .due_off = 25 },
    .{ .title = "更新说明", .parent = "发布", .kind = .task, .start_off = 25, .due_off = 28 },
};

const SeedFile = struct { node: []const u8, name: []const u8, body: []const u8 };

const files = [_]SeedFile{
    .{
        .node = "画布交互规范",
        .name = "画布交互规范.md",
        .body =
        \\# 画布交互规范
        \\- 单击选中，双击改名
        \\- 拖动 4px 以上才算拖动，避免误触
        \\- 滚轮以指针为锚点缩放，范围 0.35–2.5
        \\- 从右侧圆点拖到目标节点，建立父子关系
        \\
        ,
    },
    .{
        .node = "画布交互规范",
        .name = "竞品要点.md",
        .body =
        \\# 竞品要点
        \\Figma FigJam：连线手势顺滑，节点分组清晰。
        \\Obsidian Canvas：文件即节点，双向链接直观。
        \\Heptabase：卡片与时间轴结合，适合研究型项目。
        \\
        ,
    },
};

/// Writes the demo project and returns its id. `cache_root` is where the
/// file working copy goes (`<root>/files` in the app, a temp folder in the
/// tests); `root` is where its package is written.
pub fn seedDemo(s: *Store, gpa: Allocator, io: std.Io, cache_root: []const u8, db_path: []const u8, root: []const u8) !i64 {
    try s.begin();
    errdefer s.rollback();

    var stamp_buf: [16]u8 = undefined;
    const now = model.nowStamp(&stamp_buf, io);
    // The group the demo lives in, created with the demo so the first run has
    // one to open.
    const group_id = try store_schema.createGroup(s, io, group_name);
    try s.run("INSERT INTO projects(name, goal, created_at, updated_at, group_id) VALUES(?1,?2,?3,?3,?4);", .{ project_name, project_goal, now, group_id });
    const project_id = s.lastInsertId();

    // The demo's own node types: the same three a new project starts with.
    var kind_ids: [model.default_kinds.len]i64 = undefined;
    for (model.default_kinds, 0..) |seed_kind, i| {
        kind_ids[i] = try store_schema.insertKind(s, .{
            .project_id = project_id,
            .name = seed_kind.name,
            .color = seed_kind.color,
            .ord = @intCast(i),
        });
    }

    var ids: std.StringHashMap(i64) = .init(gpa);
    defer ids.deinit();
    var depths: std.StringHashMap(u8) = .init(gpa);
    defer depths.deinit();

    // Every date is written relative to the day this demo is created.
    const today = model.today(io);
    for (nodes, 0..) |n, i| {
        const parent_id = if (n.parent.len == 0) null else ids.get(n.parent);
        const depth: u8 = if (n.parent.len == 0) 0 else (depths.get(n.parent) orelse 0) + 1;
        // Siblings take their place in the input order; the layout pass in
        // the canvas replaces these initial coordinates.
        var ord: i32 = 0;
        for (nodes[0..i]) |prev| {
            if (std.mem.eql(u8, prev.parent, n.parent)) ord += 1;
        }
        var start_buf: [10]u8 = undefined;
        var due_buf: [10]u8 = undefined;
        const id = try store_schema.insertNode(s, io, .{
            .project_id = project_id,
            .parent_id = parent_id,
            .title = n.title,
            .kind_id = kind_ids[@backingInt(n.kind)],
            .kind = n.kind,
            .prio = n.prio,
            .start_at = model.Date.format(today.addDays(n.start_off), &start_buf),
            .due_at = model.Date.format(today.addDays(n.due_off), &due_buf),
            .notes = n.notes,
            // Loose initials; the canvas lays the tree out as soon as it
            // knows its own size.
            .x = palette.node_pad_x + @as(f32, @floatFromInt(depth)) * palette.node_gap_x,
            .y = @as(f32, @floatFromInt(i)) * 96,
            .ord = ord,
        });
        try ids.put(n.title, id);
        try depths.put(n.title, depth);
    }

    // The two files are generated, not copied: write them into the working
    // copy, record their rows, and pack — all inside the transaction. A failed
    // pack rolls the demo back and deletes what it wrote, rather than leaving
    // a project whose files are not in their package.
    var cache = try archive.Cache.init(gpa, io, cache_root, db_path, project_id);
    defer cache.deinit();
    try cache.ensureDir();
    var dir = try cache.dir();
    defer dir.close(io);
    var written = std.ArrayList([]const u8).empty;
    defer written.deinit(gpa);
    errdefer for (written.items) |name| dir.deleteFile(io, name) catch {};
    for (files) |f| {
        try dir.writeFile(io, .{ .sub_path = f.name, .data = f.body });
        try written.append(gpa, f.name);
        const stat = try dir.statFile(io, f.name, .{});
        const owner = ids.get(f.node) orelse return error.SeedIncomplete;
        // The file is a node of its own, under the node it used to be an
        // attachment of. Its row in `files` names that node now.
        const Origin = struct { x: f64, y: f64 };
        const origin: Origin = (try s.one(Origin, s.gpa, "SELECT x, y FROM nodes WHERE id=?1;", .{owner})) orelse .{ .x = 0, .y = 0 };
        const ord = (try s.one(i64, s.gpa, "SELECT COALESCE(MAX(ord),-1)+1 FROM nodes WHERE parent_id=?1;", .{owner})) orelse 0;
        const file_node = try store_schema.insertNode(s, io, .{
            .project_id = project_id,
            .parent_id = owner,
            .title = f.name,
            .kind_id = 0,
            .x = @floatCast(origin.x + 288),
            .y = @floatCast(origin.y + @as(f64, @floatFromInt(ord)) * 76),
            .ord = @intCast(ord),
        });
        _ = try store_schema.insertFile(s, io, project_id, file_node, .{
            .name = f.name,
            .entry = f.name,
            .size = @intCast(stat.size),
            .mtime = @intCast(stat.mtime.toNanoseconds()),
            .digest = archive.digestOf(f.body),
            .sha256 = archive.sha256Of(f.body),
        });
    }
    const blob = try cache.pack();
    defer gpa.free(blob);
    try package_store.save(gpa, io, root, db_path, project_id, blob);
    try s.commit();
    return project_id;
}
