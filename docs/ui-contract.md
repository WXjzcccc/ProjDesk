# 界面层约定（开发员 B 照此实现）

数据层由 `store.zig` / `store_schema.zig` / `archive.zig` 提供（见它们的公开 API 报告）。
界面层只做三件事：把 `ProjectDoc` 画成一帧、把输入变成命令、把命令即时写库。

## State（`src/app.zig`）

```zig
pub const View = enum { canvas, assets, files };

pub const Drag = union(enum) {
    none,
    node: struct { id: i64, grab: [2]f32, moved: bool },   // grab: 指针在节点内的偏移（世界坐标）
    pan: struct { last: [2]f32 },
    link: struct { from: i64, to: ?i64 },
};

pub const State = struct {
    gpa: std.mem.Allocator,
    store: store.Store,
    doc: model.ProjectDoc,
    projects: []model.Project,
    db_path: []u8,

    view: View = .canvas,
    selection: ?i64 = null,
    hover: ?i64 = null,
    collapsed_override: std.AutoHashMap(i64, void), // 折叠状态直接写库，此表可省

    pan: [2]f32 = .{ 40, 40 },   // 屏幕点，世界原点落在哪
    zoom: f32 = 1.0,             // 0.35 .. 2.5
    drag: Drag = .none,
    renaming: ?i64 = null,

    clock_zoom: enum { weeks, months } = .months,  // 时间轴刻度
    timeline_folded: bool = false,

    title_buf: ui.TextBuffer,   // inspector 标题
    notes_buf: ui.TextBuffer,   // inspector 备注
    start_buf: ui.TextBuffer,   // YYYY-MM-DD
    due_buf: ui.TextBuffer,
    draft_artifact: ui.TextBuffer,

    toast: ?struct { text: []const u8, until: f64 } = null,
    confirm: ?struct { kind: enum { delete_node, delete_file }, id: i64 } = null,

    pub fn init(gpa: std.mem.Allocator) State       // 打开默认库，空库写种子
    pub fn initAt(gpa: std.mem.Allocator, db_path: []const u8) State
    pub fn deinit(s: *State) void
    pub fn view(s: *State, c: *ui.Context) void
};
```

命令（都是 `State` 的方法，内部写库 + 更新 `doc`）：

```zig
fn select(s, id: ?i64) void
fn createChild(s, parent: ?i64) i64
fn createSibling(s, of: i64) i64
fn renameNode(s, id: i64, title: []const u8) void
fn deleteNode(s, id: i64) void
fn setKind(s, id: i64, kind: model.Kind) void
fn setDates(s, id: i64, start: ?[]const u8, due: ?[]const u8) void
fn setNotes(s, id: i64, notes: []const u8) void
fn moveNode(s, id: i64, x: f32, y: f32) void          // 拖动结束调用一次
fn reparent(s, id: i64, parent: ?i64) void            // 防环由 model 校验
fn toggleCollapsed(s, id: i64) void
fn autoLayout(s) void                                  // 计算 x/y 并写库
fn fitCanvas(s, view_w: f32, view_h: f32) void
fn setZoom(s, zoom: f32, anchor: [2]f32) void
fn addArtifact(s, node_id: i64, title: []const u8, kind: []const u8) void
fn toggleArtifact(s, id: i64) void
fn attachFile(s, node_id: i64, path: []const u8) void  // archive.addFile → files 行 → 重打包
fn syncFiles(s) void
fn openFile(s, file_id: i64) void
fn revealFile(s, file_id: i64) void
fn removeFile(s, file_id: i64) void
fn switchProject(s, project_id: i64) void
fn newProject(s, name: []const u8) void
fn openDb(s, path: []const u8) void
```

## 已验证的外壳结构（照抄，错了整块 UI 会错位）

```zig
pub fn view(s: *State, c: *ui.Context) void {
    const root = ui.div(c).column().sizeFull().bg(palette.bg);
    defer root.end();
    s.topBar(c);                                   // 每个面板一个函数
    const body = ui.div(c).row().grow().wFull().itemsStretch();
    {
        defer body.end();
        s.sidebar(c);
        s.canvasPane(c);
        s.inspector(c);
    }
    s.timeline(c);
}

fn sidebar(s: *State, c: *ui.Context) void {       // 面板自己开、自己 defer 关
    const d = ui.div(c).column().w(248).p(12).gap(4).bg(palette.panel);
    defer d.end();
    ...
}
```

三条硬规则（踩过，会导致整块 UI 错位到别处）：

1. **兄弟必须在前一个关闭后才创建。** `defer div.end()` 只在**函数/块**结束时执行；在同一个函数里连开两个兄弟 div，第二个会变成第一个的孩子 —— 症状是右栏跑到中间、画布消失。所以每个面板一个函数（或把兄弟包在 `{ }` 里）。
2. **row 的子项默认不高**（`.h(auto)`），要让左/中/右三栏等高，在 row 上加 `.itemsStretch()`（或子项 `.hFull()`）。
3. **主轴上 `.fill` 等于 `grow`**：三栏里中间那栏写 `.grow()`（或 `.wFull()`），左右写 `.w(248)` / `.w(320)`。

四种写法实测（1440×900，检索员量过）：

```
grow + itemsStretch:    side 248x900 · middle 872x900 · insp 320x900   ← 推荐
wFull + itemsStretch:   side 248x900 · middle 872x900 · insp 320x900   ← 等价
hFull 逐个写：           side 248x900 · middle 872x0   · insp 320x900   ← 少写一个就塌
grow，无 stretch：       side 248x0   · middle 872x0   · insp 320x0     ← 全塌
```

**顶栏不要用 `.p(16)`**：`.h(52).p(16)` 只剩 20 内高，放 33 高的按钮会让 `itemsCenter` 算出 `(20-33)/2 = -6.5`，按钮顶到 `y=9.5`（比 padding 还高）。写 `.h(52).px(16)`，上下靠 `itemsCenter`。

实拍结构参考（1440×900）：顶栏 52、三栏 248 / 自适应 / 320、底部时间轴 168。

## 画布坐标（不要用 `div.scale`）

**原因**：`div.scale()` 只变换已生成的绘制实例，**命中矩形完全不动**（`ui/paint.zig:269`），所以卡片被画大了、点它却是按原尺寸命中；`transform` 虽然两者都变，但文字是位图放大、`c.rects` 仍是布局矩形。所以缩放全部自己算：

- 世界坐标 → 屏幕：`p = pan + world * zoom`。
- 节点卡片：`ui.div(c).absolute().offset(pan.x + n.x*zoom, pan.y + n.y*zoom).w(node_w*zoom).h(node_h*zoom)`，字号 `13*zoom`，圆角 `10*zoom`。
- 连线：一个覆盖整个视图区的 `ui.canvas(c, .{ .width = .fill, .height = .fill })`，先于卡片绘制（canvas 是普通叶子，先声明就在下面），**点用画布框内坐标**（`view.toBox(world)`，即相对视口左上角，不要再减一次视口原点）；父→子用三次贝塞尔采样 17 点后 `polyline`。
- 命中测试：`canvas_layout.hit(cards, pointer)`，取最上层（按绘制倒序）。
- 滚轮：容器同时 `.wheel()` **和** `if (hovered) c.wants_wheel = true;` —— 两者缺一，Windows 真机收不到滚轮（只有 `wants_wheel` 时 Windows 才把 delta 交给视图，`windows/surface.zig:500-506`）。
- 命中区裁剪：容器 `.clip()`，容器外不响应；指针在容器外时清掉 hover。
- `fitCanvas`：所有可见节点包围盒 → `canvas_layout.fit(bounds, viewport, 24, 1.2)`。
- 缩放：`canvas_layout.View.zoomAt(anchor, factor)`（锚点下的世界点不动，自动 clamp 0.35–2.5）。

## 时间轴（自己画，不用 kit.timeline）

- 数据：所有 `start_at`/`due_at` 至少有一个的节点，按 `start_at` 排序，行高 26。
- 范围：从最早 start 到最晚 due，前后各留 7 天；月视图按周画刻度（`11/03`），周视图按天。
- 条带：`x(date) = pad + (date - range_start).days * px_per_day`；无 start 用 due，无 due 用 start，长度至少 1 天。
- 今天竖线；逾期未完成条带描边 `danger`；点击条带选中节点；纵向滚动 `.scrollY()`。

## 中断与状态一致性

- 输入框：单行 **`ui.textField(c, &buf, .{})`**、多行 **`ui.textArea`**（没有小写别名）。`Result` 字段是 `changed / submitted / focused / accepted / caret / …`，**没有** `committed`。`.changed` 时立刻写库；`.submitted` 时结束重命名；用 `.focused` 由 true 变 false 判断失焦提交。
- 双击节点进入 `renaming`，卡片换成 textField，回车（`.submitted`）提交，Esc 取消（恢复旧标题：读 `c.input.key == .escape`，`ui.key` 只是稳定 id，不是键盘）。
- 删除：先 `confirm` 弹层（`kit.dialog`），确认后才删。
- 拖拽阈值自己判（`>= 4px` 才算拖动；nanoui 没有通用阈值 API；`ui.dragSource` 自带 4pt、`ui.dock` 默认 6）。用「按下时的锚点 + 当前 `c.input.mouse`」相减，不要用帧间增量。
- 卡片和画布的互斥**是免费的**：只有最上层盒子拿到 `pressed`，画布（父）的 `interaction().pressed` 为 false。
- 拖到另一节点上松手 → `reparent`；拖到自己子孙上 → 不生效并 toast `不能挂到自己的子节点下`。
- 所有写库失败 → toast 错误文本（`s.errText()`），不崩溃。

## 文件与产物的空态与摘要

- 文件视图顶部：`{n} 个文件 · {size} · 打包于 {date}`，来自 `packages` 行。
- 附件列表行按钮：`打开`（`archive.openWithSystem`）、`显示`（`archive.revealInExplorer`）、`移除`。
- 添加文件：`nanoui.dialog.open(gpa, .{ .title = "选择要加入附件包的文件", .multiple = false })` → `?[][]u8`（取消为 null），取 `ps[0]` 传 `attachFile`，用完 `nanoui.dialog.freePaths(gpa, ps)`。**不要用 `nanoui.file_picker`**（它只返回字节、没有路径）。对话框是主线程模态：测试里直接调 `attachFile(node_id, 临时路径)`，不要触发对话框。

## 窗口

- `src/main.zig`：`WindowOptions{ .title = "ProjDesk · 项目台", .width = 1440, .height = 900, .theme = ui.Theme.dark_theme, .min_width = 1100, .min_height = 700 }`（字段名以 nanoui 实际为准）。
- `nui snapshot` 使用的尺寸必须来自窗口选项；快照要在这 1440×900 下好看。

## 测试要求

- `tests_canvas.zig`：种子库 → 点节点选中；拖 60px 后 `x/y` 变；滚轮缩放 `zoom` 变且锚点不漂；`+3` 折叠后子节点不可命中；拖到子节点上改父；拖到自己的孙子上被拒绝。
- `tests_views.zig`：切换视图；时间轴条带点选；泳道点卡片；详情改标题后画布标题同步；Esc 取消重命名（`t.key(.escape)`）。
- `tests_app.zig`：改标题 → `deinit` → `initAt` 同一库 → 标题还在；附件添加后重开库仍在。
- 每个交互测试结束 `t.settle(0.5)`，断言 `!t.ctx.animating`。
