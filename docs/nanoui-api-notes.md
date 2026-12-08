# nanoui 0.14.13 API 事实笔记

> 目标：为「可缩放平移的思维导图式项目画布 + 多面板编辑器 + JSON 持久化」建立可依赖的 API 事实。
>
> 环境：Zig 0.17.1（winget），nui 0.14.13，Windows 10/11 x64，nanoui 依赖已固定在 `build.zig.zon`
> （`nanoui-0.14.13-we0KMYBiZwDUWsln0omuafR20TJoXw46X5GZmFoxamJk`）。
>
> **源码位置写法说明**：本文所有 `xx.zig:N` 均相对于
> `.agentcache/nanoui/nanoui-0.14.13-we0KMYBiZwDUWsln0omuafR20TJoXw46X5GZmFoxamJk/src/`，
> 例如 `ui/div.zig:232` 指 `src/ui/div.zig` 第 232 行。
>
> **证据等级**：每条结论后标 `[源码]`（读代码得出）或 `[实测]`（本机跑过，见 §12 的探针）。
> 只读源码、不改依赖、不开窗口 —— 所有验证都走了 `ui.Tester` 与 `nui snapshot`。

---

## 0. 一页速查：结论先行

| 问题 | 结论 |
|---|---|
| 画布缩放该用什么 | **自己算坐标**（`screen = origin + pan + world * zoom`），每个卡片 `absolute().offset()` + 尺寸乘 zoom。**不要**用 `scale()`（命中区不跟着动）[实测] |
| `transform` 能用吗 | 像素和命中区会一起变换，但**文字是位图放大（4× 明显发虚）**，且 `c.rects` 仍是布局矩形 [实测] |
| 绝对定位原点 | 父容器 padding 后的内容框左上角（`inner.x, inner.y`），再加 `offset` [源码] |
| `scale()` 枢轴 | `scale_anchor`，默认 `(0.5, 0.5)` 即盒子中心；`Div.pivot()` 改的是 **rotation_anchor，不是 scale_anchor** [源码] |
| `clip()` 裁剪命中区吗 | **裁剪**。`visible = rect ∩ clip` 才是命中矩形 [实测] |
| `layer()` 与裁剪 | `layer > 0` 不画在父级裁剪里，画在整个页面之后（overlay）[实测] |
| canvas 与卡片谁在上 | 按树的绘制顺序：先画的在下。`ui.canvas` 是普通叶子，先声明它就在连线在下、卡片在上 [实测] |
| 三段式面板怎么摆 | **每个面板一个函数**（或把兄弟包进 `{ }`）。同一函数里连开两个盒子，第二个会成第一个的孩子 —— 侧栏就会跑到顶栏右端 [实测] |
| row 子项如何等高 | `row().itemsStretch()`（或每个子项 `.hFull()`）；主轴上的 `.fill` 等于 `grow(1)` [源码] |
| 顶栏 52 高怎么写内边距 | `.h(52).px(16)`；`p(16)` 只剩 20 内高，33 高的按钮会溢出 padding（y=9.5）[实测] |
| 父子同时命中谁吃掉 press | **子**。父的 `interaction().pressed` 为 false，`c.active` 是子的 id [实测] |
| 有 drag delta API 吗 | **没有**。用 `press_at` 与当前 `c.input.mouse` 相减，或自己存上一帧鼠标 [源码] |
| 有 drag threshold 吗 | **没有通用的**。`ui.dragSource` 自带 4pt 阈值；自己的拖拽要手写 [源码] |
| 滚轮单位 | Windows：每格 48 点（`notches * 48`），正值 = 向上滚（内容下移，露出上方）[源码] |
| Ctrl+滚轮 | `c.input.ctrl` 可读，**但没有"缩放"语义**，要自己判 `ctrl` [源码] |
| 修饰键 | `c.input.shift/cmd/ctrl/alt`（Windows 上 `cmd` 恒 false）；组合键用 `c.shortcut(...)` [源码] |
| 文本域 | `ui.textField(c, &buf, .{})`，buf 是 `ui.TextBuffer`（C 堆，须 `deinit`）；**没有只读/禁用选项** [源码] |
| 中文 | **默认可用**，自动回退到 Microsoft YaHei UI，不用注册字体 [实测] |
| 列表虚拟化 | `ui.list` 只建可视行：1000 行 → 16 个文字节点 [实测] |
| 稳定 id | `ui.key(c, "x")` 紧接在被标记的盒子上；列表增删后 id 不变 [实测] |
| kit 有什么 | tabs/menu/dialog/toast/popover/picker/button…；**没有 command palette 组件**（只有 picker 行为层）[源码] |
| dock | `ui.dock.view(c, &tree, &state, style, ctx, Hooks)`，Hooks 需 `tab`+`content` [源码] |
| 文件对话框 | `nanoui.dialog.open/save`（原生、模态、返回路径）；`nanoui.file_picker.open` 只读字节、不返回路径 [源码] |
| std.json | 0.17.1 有 `parseFromSlice`/`parseFromSliceLeaky` 与 `std.json.Stringify`（writer 式）；**没有** `std.json.stringify` [源码+std] |
| 设置落盘 | `nanoui.kv.standard()` → Windows 上 `%APPDATA%\<name>\kv.json`，由 `App.create` 自动挂载 [源码] |
| 应用数据目录 | `nanoui.path(gpa, .data, "name")` → `%APPDATA%\name`（会创建）[实测] |
| 打开外部文件 | `nanoui.shell.openPath(path)` / `openUrl` / `showInFolder`（Windows 用 `ShellExecuteW`）[源码] |
| 测试能驱动拖拽/缩放吗 | **能**：`t.drag`、`t.down/move/up`、`t.scroll`、`t.pinch`、`t.setMods` 全可用 [实测] |
| 600 行 | `nui check --lines` 强制；超了就拆文件 [实测] |
| 快照尺寸 | PNG = 窗口点数 × `scale`（DPI 缩放）[实测] |

---

## 1. 界面骨架与画布坐标系

**实拍快照**：`.agentcache/spike-layout.png`（1440×900，顶栏 52 + 左栏 248 + 画布 872 + 右栏 320，
三张卡片、两条连线、右栏详情、画布右上角浮动缩放条）。交互版：`spike-drag.png`（拖卡片）、
`spike-zoom.png`（156%）。探针：`probes/12_layout_shell.zig` 把「写对」和「写穿」两种同构树并排量了一遍。

### 1.1 三段式：每个面板一个函数，各自关闭

```zig
pub fn view(s: *State, c: *ui.Context) void {
    const root = ui.div(c).column().sizeFull().bg(bg);
    defer root.end();
    topBar(s, c);                                        // 每个面板一个函数

    const body = ui.div(c).row().grow().wFull().itemsStretch();
    {
        defer body.end();                                // 或把三个兄弟包进 { }
        sidebar(s, c);
        canvasPane(s, c);
        inspector(s, c);
    }
}

fn sidebar(s: *State, c: *ui.Context) void {             // 自己开、自己 defer 关
    const d = ui.div(c).column().w(248).p(12).gap(4).bg(panel);
    defer d.end();
    ...
}
```

实测（1440×900，`probes/12_layout_shell.zig` 与 `src/tests.zig`）：

```
layout fixed: bar 1440x52 at (0,0)
layout fixed: body 1440x848 at (0,52)
layout fixed: side 248x848 at x=0 · canvas 872x848 at x=248 · insp 320x848 at x=1120
layout fixed: card0 196x56 at (288,82) — inside the canvas true
```

三栏的父级都是 `body`，`body` 的父级是 `root`，`bar` 不是它们的祖先 —— 测试直接查 `nodes[i].parent` 断言这一点。

### 1.2 错误写法清单（每条都实测过）

| 写法 | 后果（实测） |
|---|---|
| 一个函数里连开 `bar`、`body`，中间不 `c.end()` | `defer` 只在**函数/块**结束才跑，于是 `body` 成了 `bar` 的孩子，`side` 成了 `body` 的孩子…… 四层嵌套全塞进那条 52 高的顶栏。实测：`'画布'` 视图项落在 **x=895, y=-66.5**，`'节点 A'` 掉到 937,120，`'详情'` 899,92.5 —— 正是「侧栏跑到 x≈300、y 负值」那一类症状（x 的大小取决于顶栏前面已经画了多少东西） |
| 用 `defer x.end()` 但把几个兄弟放在**同一个函数体**里 | 同上。要么一个面板一个函数，要么把兄弟包进 `{ }` |
| row 里靠子项的 `hFull()` 拉高 | 能工作（`clength == .fill` 就是 stretch），但**每个子项都要写**；row 上写一次 `.itemsStretch()` 更短，漏写一个就不会等高 |
| 中间栏写 `.wFull()` 以为「填满剩余宽度」 | 在 row 里 `width` 是**主轴**，`.fill` 等价于 `grow(1)`（`ui/layout.zig:313-315`），结果对但语义是「按 grow 分」；写 `.grow()` 才是原意 |
| 在 column 的子项上写 `.grow()` 想「填满宽度」 | 方向错了：column 的主轴是竖直，`grow` 只分高度。宽度用 `.wFull()` |
| 顶栏 `h(52).p(16)` | 内高只剩 20 点，33 高的按钮居中后落在 **y=9.5**（溢出 padding 6.5 点，但还在栏内）。顶栏要写 `.px(16)`（只左右留白），或把栏加高 |
| 给 panel 写 `.hFull()` 又给 row 写 `.itemsStretch()` | 不冲突，但 `.hFull()` 是 `.fill` → 也会被 `growOf` 当成主轴 grow；在多栏 row 里可能抢走宽度。两者选一个 |

一条 30 秒自检：`nui snapshot` 后看侧栏第一项的 x。若它 ≈0 而画布 x≈248，就对了；若它跑到几百，就是嵌套。

### 1.3 `grow` / `hFull` / `wFull` 在主轴与次轴上的含义

`ui/layout.zig` 里两个函数定了全部（`:12-26`、`:313-315`）：

```zig
fn mainLen(dir, st)  // row → width,   column → height
fn crossLen(dir, st) // row → height,  column → width
fn growOf(dir, st) f32 {
    if (st.grow > 0) return st.grow;
    return if (mainLen(dir, st) == .fill) 1 else 0;   // ← 主轴上的 .fill 就是 grow 1
}
```

`arrange` 里（`:245-247`）：

```zig
const stretch = clen == .fill or (st.align_items == .stretch and clen == .auto);
var x = if (stretch) inner_cross else cross(dir, ch.measured);   // ← 次轴 .fill = 拉伸
```

所以：

| 写法 | 在 row 里 | 在 column 里 |
|---|---|---|
| `.wFull()` | 主轴 fill ⇒ **grow 1**（分剩余宽度） | 次轴 fill ⇒ 拉满宽 |
| `.hFull()` | 次轴 fill ⇒ 拉满高 | 主轴 fill ⇒ **grow 1**（分剩余高度） |
| `.grow()` | 按权重分剩余**宽度** | 按权重分剩余**高度** |
| 不写 | 宽 = 内容宽，高 = 内容高 | 高 = 内容高，宽 = 内容宽（除非父级 stretch） |

`itemsStretch()` 只影响**次轴**：`row` 上让所有子项等高，`column` 上让它们等宽。

四种写法在 1440×900 下实测（`probes/13_pane_variants.zig`，同样的 248 / 自适应 / 320）：

```
variants grow+itemsStretch:  side 248x900 · middle 872x900 at x=248 · insp 320x900   ← 推荐
variants wFull+itemsStretch: side 248x900 · middle 872x900 at x=248 · insp 320x900   ← 等价
variants hFull on each child: side 248x900 · middle 872x0   at x=248 · insp 320x900   ← 中间栏高度 0
variants grow, no stretch:    side 248x0   · middle 872x0   at x=248 · insp 320x0     ← 全塌
```

两条结论：

1. **row 的子项默认是内容高**。不写 `itemsStretch()` 也没有 `hFull()` 时，三个空 panel 的高度全是 **0** —— 侧栏里的文字会溢出到框外，视觉上就是「内容跑位」。
2. **`hFull()` 必须每个子项都写**。第三种写法只给了左右两栏，中间那栏（`.grow()`、没写 `hFull`）高度就是 **0** —— 这正是「画布区域什么都没画出来」的另一种成因：它有宽度、没有高度。要省心就在 row 上写一次 `.itemsStretch()`。

[实测]

### 1.4 顶栏内高、`ui.progress(..., .fill)`、`ui.badge` 的高度

三个都实测了（`probes/12_layout_shell.zig`、`src/tests.zig`）：

- **`ui.progress(c, 0.4, .fill)` 不会撑开固定宽容器。** 它内部是 `width = .fill` 的 row（`ui/widgets.zig:457-465`），在 248 的侧栏里是次轴的 `.fill` ⇒ 拉满 236（减去 p(12)），侧栏仍是 248。断言 `side.w == 248` 通过。[实测]
- **`ui.badge` 在 52 高顶栏里是 58×19**，`itemsCenter` 把它放在栏内正中，不破坏对齐；断言「badge 完全落在 bar 的 y 范围内、且不高于 bar」通过。[实测]
- **真正的坑是 `p(16)`**：52 − 32 = 20 的内高放不下 33 高的按钮。`itemsCenter` 按 `(inner_cross − h)/2` 算（`ui/layout.zig:261-265`），得 −6.5，再加 `inner.y = 16` ⇒ **y = 9.5**，比 padding 的 16 还高 6.5 点。实测输出：

  ```
  layout: bar p(16) 52 high, a kit button 33 high at y=9.5 (bar y 0..52)
  ```

  所以顶栏写 `.h(52).px(16)`（左右留白、上下靠 `itemsCenter`），或 `.h(56).p(16)` 再加高。spike 的 `main.zig`/`app.zig` 用的是前者。

### 1.5 绝对定位的原点与 `offset`

绝对定位子盒放在父容器 **padding 后的内容框左上角**（`ui/layout.zig:223-234`）：

```zig
if (ch.style.absolute) {
    if (ch.style.fixed) {                                  // 从窗口左上角，不随滚动
        arrange(c, child, .{ .x = 0, .y = 0, .w = w, .h = h });
        continue;
    }
    const w = if (ch.style.width == .fill) inner.w else ch.measured.w;
    const h = if (ch.style.height == .fill) inner.h else ch.measured.h;
    arrange(c, child, .{ .x = inner.x - scroll_x, .y = inner.y - scroll_y, .w = w, .h = h });
    continue;
}
```

`offset` 在 `arrange` 开头就加（`:155-160`），所以顺序是
**父内容框原点 → `offset` →（绘制时才 `scale` / `transform`）**。

画布里的卡片因此写：

```zig
const r = s.cam.cardRect(item.world);                       // 屏幕坐标（含 origin+pan+zoom）
const card = ui.div(c).absolute()
    .offset(r.x - s.cam.origin.x, r.y - s.cam.origin.y)     // 相对画布内容框
    .w(r.w).h(r.h);
```

### 1.6 `scale()` 与 `transform()` 为什么都不该拿来缩放画布

- **`Style.scale`** 只变换**已生成的绘制实例**，枢轴是 `scale_anchor`（默认 `{0.5, 0.5}`，`ui/types.zig:391`；`Div.pivot()` 改的是 `rotation_anchor`，别混）。**命中矩形不动** —— 探针 `02_scale_vs_transform.zig`：盒子布局在 `20,20 100×50`，`scale(2)` 画成 `200×100`，点在画出来的区域（150,60）回调 **0** 次。[实测]
- **`Style.transform`** 像素与命中区一起变（`ui/paint_xform.zig:20-41`），但代价是两个：
  - 文字是**布局尺寸下的字形位图被放大**。`06_text_4x.zig` 并排渲染「44pt 原生」与「11pt × 4」，后者笔画发虚、带色边。[实测]
  - `c.rects` **仍是布局矩形**，不是变换后的。`11_rects_under_transform.zig`：卡片布局 `20,20 100×50`、放大 2 倍画在 `40,40 200×100`；`c.rects` 和 `t.findText` 都报布局矩形，点画出来的位置有效、点布局位置无效。[实测]
  - 裁剪会按逆变换折算（`ui/paint.zig:112` → `xform.clipBefore`），这块是对的。

**结论：画布缩放自己算坐标**（下节），`scale`/`transform` 只留给过渡动画与翻转。

### 1.7 推荐：把 zoom 折进坐标与字号

```zig
screen.x = origin.x + pan.x + world.x * zoom
字宽高   = base * zoom
字号     = base_size * zoom
```

`src/canvas.zig` 的 `View{origin, pan, zoom}` + `toScreen/toBox/toWorld/zoomAt` 全部是纯函数，`canvas.zig` 里 3 条单元测试、`tests.zig` 里 9 条界面测试覆盖。实测在 156% 下文字依然锐利、拖拽精确（`spike-zoom.png`），画布在面板边界处被 `.clip()` 干净地裁掉。

### 1.8 画布容器、`clip`、`layer`、`ui.canvas` 连线

```zig
const area = ui.div(c).grow().clip().wheel();          // 中间栏：裁剪 + 接滚轮
defer area.end();
const vp = c.rects.get(area.id()) orelse blk: {        // 上一帧的矩形
    c.frameIn(0);                                     // 第一帧没有布局：再要一帧
    break :blk ui.Rect{ .x = 0, .y = 0, .w = c.size.w, .h = c.size.h };
};
const it = area.interaction();
if (it.hovered) c.wants_wheel = true;                   // Windows 真机必需（§3.2）

connectors(s, c);                                      // ui.canvas 先画 → 在卡片下面
cards(s, c);                                           // absolute 卡片后画 → 在上面
tools(s, c, vp);                                       // .layer(1) 浮条，不受 clip
```

- **`ui.canvas` 的 `.fill` 宽高在第一帧拿不到尺寸**：`Canvas.size` 来自 `c.rects`（`ui/draw.zig:117-123`），没有就把 `c.changed = true` 让 nanoui 重建一帧，`size` 保持 0。**别用 `cv.size` 决定卡片/连线**，用 `c.rects.get(area.id())` 并准备好 `frameIn(0)` 的兜底 —— 否则第一帧所有坐标都按 0 算。spike 的 `canvasPane` 就是这么写的。[实测]
- **`clip()` 连命中区一起裁**：`ui/paint.zig:229` 用 `visible = rect ∩ clip` 做命中矩形。探针 `01_clip_eat_layer_cjk.zig`：卡片伸出 100×100 裁剪框，框内点击有效、框外无效。[实测]
- **`layer(u8)` 不受父级 clip**：`layer > 0` 的盒子推迟到整页之后绘制（`ui/paint.zig:103-106`），命中同样优先（`ui/context_hits.zig:33-43`）。画布右上角的缩放浮条就靠它。
- **canvas 与卡片的上下关系 = 树的顺序**，没有隐式优先级。`ui.canvas` 是普通叶子（`ui/draw.zig:113-126`）。
- **连线坐标是盒子内的点**：绘制时平移到盒子左上角（`ui/paint.zig:59` `i.rect[0] += r.x`）。所以用 `View.toBox(world)` 而不是 `toScreen`，别自己再减一遍 origin。

```zig
pub fn canvas(c: *Context, style: types.Style) *Canvas              // ui/draw.zig:113
pub fn line(cv: *Canvas, a: Point, b: Point, s: Stroke) void        // :38
pub fn polyline(cv: *Canvas, points: []const Point, s: Stroke) void // :56
pub fn circle(cv: *Canvas, center: Point, r: f32, color: Color) void// :92
pub const Stroke = struct { width: f32 = 1, color: Color, dash: ?[2]f32 = null }; // :18
```

---
---

## 2. 互斥指针交互：节点拖动 vs 画布平移

### 2.1 谁吃掉 press —— 命中的传播规则

`ui/context_hooks.zig:268-312` 的 `interactImpl` 是全部答案：

```zig
const top = c.hot == id;                                  // 指针下最上层的可交互盒
const hovered = top or std.mem.indexOfScalar(u64, c.hot_path.items, id) != null;
const left_press = top and c.input.pressed and c.input.button == .left ...;
if (top and c.input.pressed) c.active = id;               // 按下时唯一的 active
const released = c.input.released and c.active == id and top and !c.selection.moved;
...
.pressed = c.active == id and c.input.down and c.input.button == .left ...,
.clicked = clicked,
```

规则：

1. `c.hot` 是**指针下最上层的**可交互盒（从 `c.hits` 末尾往前扫，`ui/context_hits.zig:33-43`）。只有它 `top == true`。
2. 只有 `top` 会拿到 `c.input.pressed` 并把 `c.active = id`。
3. `hovered` 会沿着 `hot_path`（可交互祖先）冒泡，父级能看到 `hovered == true`，但 **`pressed == false`**。
4. `clicked` 需要 `released && c.active == id && top`：**按下和抬起都在同一个盒子**才算 click；拖出去再松手不产生 click。
5. `c.finish()` 里 `if (!c.input.down) c.active = 0;`（`ui/context.zig:433`），松手后 active 清空。

**实测**（`01_clip_eat_layer_cjk.zig`）：卡片（子）`pressed=true`，父容器 `pressed=false`。[实测]

**所以互斥是免费的**：卡片是 `control()`/`interaction()` 的可交互盒，指针在卡片上时它自己就是 `top`，父容器（视口）根本收不到 press。你**不需要**写"先判断有没有点在节点上"。

### 2.2 两种拖拽的实现

**没有 drag delta API**。`c.input.mouse` 只有当前点（`ui/input.zig:228`）。两种做法：

**(a) 锚点法（推荐，无累积误差、缩放安全）**

```zig
pub const Drag = struct { item: usize, grab: Vec2, press_at: ui.Point, moved: bool = false };

// 按下：记录"指针在世界坐标里距卡片原点多少"
if (it.pressed and c.input.pressed and s.drag == null) {
    const w = s.toWorld(c.input.mouse);
    s.drag = .{ .item = i, .grab = .{ .x = w.x - item.world.x, .y = w.y - item.world.y }, .press_at = c.input.mouse };
}
// 拖动：世界坐标 = 指针世界坐标 - grab（每帧独立算，不累加）
if (c.input.down) {
    const w = s.toWorld(c.input.mouse);
    s.items[d].item.world = .{ .x = w.x - d.grab.x, .y = w.y - d.grab.y };
} else s.drag = null;
```

**(b) 首末差值法**：记按下点，每帧 `world += (mouse - last_mouse) / zoom`。要自己存 `last_mouse`，跨 rebuid 容易 повторно примен（nanoui 一帧可能 build 2-3 次，见 `ui/frame.zig:70` 的 pass 循环）——所以 (a) 更稳。

### 2.3 drag threshold

**没有通用 API**。可用的替代：

- `ui.dragSource(c, index, payload)`：自带 4pt 阈值（`ui/drag_payload.zig:23 pub const threshold: f32 = 4;`），但它是"跨盒拖放 payload"语义，用在"把节点拖到另一个节点做子节点"上正合适，不适合自由拖动。
- 自己写（spike 用的）：

```zig
pub const drag_threshold: f32 = 3;
if (!d.moved and dx*dx + dy*dy < drag_threshold*drag_threshold) return;   // 还没越过阈值
```

### 2.4 画布平移

同一个 `interaction()` 上读 `pressed`：因为卡片是 `top`，在卡片上按下时视口的 `pressed` 是 false，天然互斥。

```zig
fn beginPan(s: *State, c: *ui.Context, it: ui.Interaction) void {
    if (it.pressed and c.input.pressed and s.drag == null) s.panning = .{ .from = c.input.mouse, .pan = s.pan };
    if (s.panning) |p| {
        if (!c.input.down) s.panning = null
        else s.pan = .{ .x = p.pan.x + (c.input.mouse.x - p.from.x), .y = p.pan.y + (c.input.mouse.y - p.from.y) };
    }
}
```

**实测**：从卡片上按下、拖到很远再松手，画布不移动（`tests.zig` 的 `"a drag under one card is not a pan"`）。[实测]

### 2.5 想拖拽期间指针离开盒子还继续？

`c.active` 在松手前一直是按下时的 id，所以 `pressed` 一直为 true —— 这就是"捕获"。要让某个盒子成为捕获目标但视觉上不动，用 `control()` 让它可交互即可。

---

## 3. 滚轮与缩放

### 3.1 `c.input.scroll` 的单位与符号

Windows 的 `WM_MOUSEWHEEL`（`windows/surface.zig:491-507`）：

```zig
const notches: f32 = @as(f32, @floatFromInt(@as(i16, @truncate(@as(isize, @bitCast(wp)) >> 16)))) / 120;
const delta = notches * 48;
if (self.ctx.applyScroll(delta)) { ... } else if (self.ctx.wants_wheel) { self.ctx.input.scroll.y += delta; ... }
```

- **一格 = 48 点**（不是像素、不是行）。
- 符号：**向上滚（向离开你的方向）= `delta > 0`**。`applyScroll` 里 `next = @max(0, previous - dy)`（`ui/scroll.zig:92`），所以 `scroll.y > 0` 让滚动偏移变小 —— 内容向下移、露出上方的内容，和文档编辑器向上滚一样。
- 平移画布时 `pan.y += scroll.y` 就是“内容跟着手走”（向上滚 → 画布内容下移），spike 用的就是这个方向。
- 横向：`WM_MOUSEHWHEEL` → `input.scroll.x`（`windows/surface.zig:510-518`），正=向右。
- `input.precise`（`ui/input.zig:255`）：Windows 上**没有触控板精细滚动**，恒为 false；`scroll_phase` 也恒为 `none`（没有惯性/rubber-band）。所以 Windows 上不要做"松手后回弹"。

### 3.2 让滚轮到达你的视图：`wheel()` 还是 `wants_wheel`？

两条路，**Windows 上都必须额外设 `wants_wheel`**：

| 做法 | 效果 |
|---|---|
| `ui.div(c).wheel()` → `Style.wheel = true`（`ui/types.zig:327`） | 在命中表里登记一个 `scroll+wheel` 条目，**挡住后面的滚动盒**（`ui/scroll.zig:51-58`） |
| 视图中 `if (it.hovered) c.wants_wheel = true;`（`ui/context.zig:266`） | 告诉宿主"滚轮给我"，没有滚动盒接时才落到 `input.scroll` |

Windows 的处理（`windows/surface.zig:500-506`）：

```zig
if (self.ctx.applyScroll(delta)) { ... } else if (self.ctx.wants_wheel) { self.ctx.input.scroll.y += delta; ... }
```

**注意**：这里**没有** `wheelAt()` 检查（macOS 的 `ui/surface.zig:361` 则有 `c.wants_wheel or c.wheelAt()`）。也就是说在 Windows 上，只加 `wheel()` 而**不设 `wants_wheel`**，滚轮会被"吃掉但不给你"。探针 `09_wheel_routing.zig` 在 Tester 里两种都能拿到（因为 Tester 走 `wants_wheel or wheelAt()`，`ui/tester.zig:342`），**但真机 Windows 只能靠 `wants_wheel`** —— 这是测试与真机的差异，务必两个都设。[源码+实测]

```zig
const vp = ui.div(c).grow().wFull().clip().wheel();   // 挡住背后的滚动盒
const it = vp.interaction();
if (it.hovered) c.wants_wheel = true;                  // Windows 真机必需
if (it.hovered and c.input.scroll.y != 0) { ... }
```

### 3.3 Ctrl+滚轮缩放 / 键盘修饰键

没有"滚轮+修饰键"的专门语义，自己判：

```zig
if (c.input.ctrl) s.zoomAt(c.input.mouse, std.math.pow(f32, 1.1, sc.y / 48))
else { s.pan.x += sc.x; s.pan.y += sc.y; }
```

修饰键字段（`ui/input.zig:301-305`）：

```zig
shift: bool, cmd: bool, ctrl: bool, alt: bool
```

Windows 的 `readMods`（`windows/surface_win_keys.zig:16-22`）：

```zig
in.shift = w.GetKeyState(0x10) < 0;
in.cmd = false;                       // Windows 没有 ⌘
in.ctrl = w.GetKeyState(0x11) < 0;
in.alt = w.GetKeyState(0x12) < 0;
```

**`cmd` 在 Windows 恒为 false**。写快捷键请用 `c.shortcut(.{ .key = 'p', .cmd = true })` —— `Shortcut.native()`（`ui/input.zig:83-89`）会在非 macOS 上把 `cmd` 折成 `ctrl`：

```zig
pub fn native(s: Shortcut) Shortcut {
    if (@import("keys.zig").mac or !s.cmd) return s;
    var n = s;
    n.cmd = false;
    n.ctrl = true;
    return n;
}
```

`c.shortcut(want)`（`ui/context_hooks.zig:333-341`）返回 true 表示被吃掉（并已 `c.changed = true` 重建帧）。`ui.keys.label("⌘P")` 在 Windows 上渲染成 `"Ctrl+P"`（`ui/keys.zig:12-36`）。

### 3.4 以指针为枢轴缩放

```zig
pub fn zoomAt(s: *State, at: ui.Point, factor: f32) void {
    const before = s.zoom;
    const after = std.math.clamp(before * factor, 0.3, 3);
    if (after == before) return;
    const anchor = s.toWorld(at);            // 缩放前指针下的世界点
    s.zoom = after;
    s.pan = .{ .x = at.x - s.viewport.x - anchor.x * after,
               .y = at.y - s.viewport.y - anchor.y * after };  // 让它留在原处
}
```

**实测**（`tests.zig`）：`ctrl+scroll` 后 `toWorld(400,300)` 与缩放前相差 < 0.51 点。[实测]

---

## 4. 文本与输入

### 4.1 单行 `ui.textField`

```zig
pub const TextBuffer = struct { ... }                                  // ui/textfield.zig:21
pub fn deinit(b: *TextBuffer) void                                     // :34  必须调用
pub fn focus(b: *TextBuffer) void                                      // :41  下一帧拿到键盘
pub fn text(b: *const TextBuffer) []const u8                           // :45
pub fn set(b: *TextBuffer, s: []const u8) void                         // :50
pub const Options = struct { ... }                                     // :98
pub fn textField(c: *Context, buffer: *TextBuffer, opts: Options) Result  // :313
pub const Result = struct { changed, submitted, focused, accepted, caret, ... } // :155
```

要点：

- **`TextBuffer` 自己管理内存**：`const gpa = std.heap.c_allocator;`（`ui/textfield.zig:32`），`deinit` 释放。**不需要传 allocator**。
- **生命周期**：`TextBuffer` 是 app state 的字段，跨帧存活；nanoui 用 `buffer.last_id` 把焦点/光标/undo 绑到盒子上（`ui/textedit.zig:143-149 rehome`），所以父容器增删不会丢焦点。
- **没有 `read_only` / `disabled`**。`Options` 只有：`placeholder, width, size, weight, mono, password, suggestion, bare, keys, selection_color, caret_color, caret, color, select_all_on_focus, multiline, max_lines, line_height, placeholder_color, filter`（`ui/textfield.zig:98-138`）。**只读请用 `ui.text` + `selectable`，或干脆 `ui.text`。**
- **没有 `commit`/`blur` 回调**。可用信号：
  - `Result.changed`（文本变了）、`Result.submitted`（回车）
  - `Result.focused` 与上一帧比较 → 失焦
  - `c.focus != field_id` → 已经不在焦点
  - `Escape` 会 `c.focus = 0`（`ui/textfield.zig:429` `if (op == .command and op.command == .cancel) c.focus = 0;`）
- **中文输入法**：Windows 上完整实现（`windows/ime.zig`，走 IMM32）：组合串以 `TextOp.set_marked` 进来，nanoui 自己在字段里画下划线拼音，候选窗口跟随光标。`WM_IME_SETCONTEXT` 会清掉系统自绘组合窗以免重复（`windows/ime.zig:8-12` 注释）。**可用**。[源码]

### 4.2 多行 `ui.textArea`

```zig
pub const AreaOptions = struct {                                    // ui/textarea.zig:13
    placeholder, width = .fill, size = 13, min_lines = 1, max_lines = 8,
    submit_on_return = true, bare = true, selection_color, caret_color, color,
};
pub fn textArea(c: *Context, buffer: *tf.TextBuffer, opts: AreaOptions) tf.Result  // ui/textarea.zig:90
```

与 textField 共用 `TextBuffer`。`Return` 提交、`Shift/Alt+Return` 换行。`bare = true` 默认无边框（适合放进卡片）。

多行 field 也可以直接用 `textField(..., .{ .multiline = true, .max_lines = 8 })`（`ui/textfield.zig:126-127`），行为类似。

### 4.3 绝对定位卡片里放输入框

**可行**（实测）。探针 `04_field_and_many_cards.zig`：卡片 `absolute().offset(120,80)` 里放 `textField`，点击 placeholder、输入 "hello"，`buffer.text()` 得到 `"hello"`，焦点也正确。[实测]

注意：

- 输入框自己 `interact`，所以它是 `top` → 卡片收不到 press。**点输入框不会拖动卡片**，符合预期。
- 卡片要拖动的话，用卡片的**标题区域**（另一个子盒）做拖拽把手，或按住卡片空白处。别让整张卡片 `control()` 又期望里面能输入 —— 输入框会赢，这是对的。
- 输入框在外层缩放（`transform`）下，光标定位是准的（命中区一起变换），但文字会发虚 —— 又一个"别用 transform 做缩放"的理由。

### 4.4 文本样式

```zig
pub const TextStyle = struct { size = 14, weight, color, wrap, mono, italic, system_font,
    leading, line_height, mono_scale, span_box, truncate, fade_width, fade, max_lines,
    tabular, tracking, rounded, serif, family, css_weight, stretch, ligatures };  // ui/types.zig:493
pub fn text(c: *Context, str: []const u8, style: TextStyle) void   // ui/widgets.zig:83
pub fn textf(c: *Context, style: TextStyle, comptime fmt: []const u8, args: anytype) void  // :97
```

**`ui.text` 会把字符串拷进本帧 arena**（`ui/widgets.zig:84` `c.alloc().dupe`），所以传栈上 buffer 是安全的。

---

## 5. 列表与滚动

### 5.1 虚拟化列表 `ui.list`

```zig
pub const Options = struct { count: usize, row_height: f32, width = .fill, height = .fill,
    gap: f32 = 0, padding: Edges = .{}, overscan: usize = 4, scroll_to: ?f32 = null };  // ui/list.zig:17
pub const Rows = struct {
    pub fn next(r: *Rows) ?usize   // :37 只返回在视口内（+overscan）的行
    pub fn end(r: *Rows) void      // :47 补上剩余高度
};
pub fn list(c: *Context, opts: Options) Rows   // :55
```

用法：

```zig
var rows = ui.list(c, .{ .count = items.len, .row_height = 28 });
while (rows.next()) |i| {
    ui.keyInt(c, i);          // 行身份跟着数据走，滚动时不丢 hover/动画
    ...
}
rows.end();
```

**行高必须统一**（`uniform_list` 语义）。**实测**：1000 行只建 16 个文字节点、73 个实例、0.19ms。[实测]

对画布上的 1000 个节点，`ui.list` 不适用（它是单轴列表）。画布要自己做视口裁剪：

```zig
for (0..count) |i| {
    const x = ...; const y = ...;
    if (x > vp.x + vp.w or y > vp.y + vp.h) continue;   // 不建这个盒子
    ...
}
```

**实测**：1000 个节点、1440×900@2x 视口，裁到 **212 个盒子**，每帧 build+layout+paint 平均 **1–2 ms**（debug 构建，随机器负载浮动；跑三次是 1.08 / 2.02 / 2.05 ms）。关键是成本只跟视口内的节点数走。[实测]

### 5.2 普通滚动

```zig
pub fn scroll(c: *Context, style: Style) void            // ui/widgets.zig:64  (Style.scroll = true)
ui.div(c).scrollY()                                      // ui/div.zig:201
ui.div(c).clip()                                         // 只裁剪，不滚动
pub fn scrollBox(c, style, key) u64                      // ui/scroll_x.zig:83  可读写的滚动盒
pub fn scrollOffset(c: *const Context, id, axis) f32     // :92
pub fn setScrollOffset(c: *Context, id, axis, value) void // :100
pub fn scrollMax(c, id) f32; pub fn scrollToEnd(c, id) void
```

`c.setScroll(id, .y, 120)` 是同一件事（`ui/context.zig:592`）。

### 5.3 `ui.key` 稳定 id

```zig
pub fn key(c: *Context, k: []const u8) void      // ui/widgets.zig:14
pub fn keyInt(c: *Context, n: u64) void          // :19
```

规则：**紧接在被标记的盒子之前调用**（它只是设 `c.next_key`，被下一个 `open`/`leaf` 消费，`ui/context.zig:442-455`）。id = `Wyhash(parent.id, key)`。

**实测**（`08_ui_key_identity.zig`）：列表 `[a,b,c]` 变成 `[b,c]` 后，`b` 和 `c` 的 id 完全不变。[实测] 这就是增删后焦点/滚动/动画不串行的原因。

---

## 6. kit 与面板

### 6.1 kit 导出面（`kit/kit.zig`）

| 组件 | 签名 | 位置 |
|---|---|---|
| 按钮 | `button(c, label, Options) Interaction` | `kit/button.zig:61` |
| 图标按钮 | `iconButton(c, icon, Options) Interaction` | `:140` |
| Tabs | `tabs(c, items: []const []const u8, selected: *usize, .{ .variant, .size }) bool` | `kit/nav.zig:14` |
| 面包屑 | `breadcrumb(c, items) ?usize` | `:74` |
| 分页 | `pagination(c, page: *usize, pages: usize) bool` | `:98` |
| 折叠 | `collapsible(c, id, title, open: *bool) ?Section` | `:159` |
| 手风琴 | `accordion(c, id, title, index, open: *?usize) ?Section` | `:205` |
| 菜单 | `menu(c, id, open: *bool, anchor: ?Rect, items: []const MenuItem, Options) ?usize` | `kit/menu.zig:66` |
| 对话框 | `dialog(c, id, open: *bool, Options) ?Dialog` | `kit/dialog.zig:74` |
| 侧滑面板 | `sheet(c, id, open: *bool, .{ .side, .size, .title }) ?ui.Div` | `:103` |
| Toast | `kit.Toaster`（`.push(Toast)`, `.view(c)`） | `kit/toast.zig:33` |
| Popover | `popover(c, id, open: *bool, anchor, PopoverOptions) ?Popover` | `kit/overlay.zig:102` |
| Tooltip | `tooltip(c, trigger: Interaction, text, .{ .placement, .delay })` | `:64` |
| Picker 行为 | `kit.picker.step/reconcile/keys/rowKey` | `kit/picker.zig` |

**没有 command palette 组件**。`kit.picker` 只是行为层（高亮、键意图、IME 守卫），UI 要自己画：`popover` + `textField` + `ui.list` + `kit.picker.*`。

**Tabs 用法**：

```zig
if (kit.tabs(c, &.{ "画布", "日程", "产物" }, &s.tab, .{ .variant = .underline })) { /* 变了 */ }
```

**Dialog 用法**（`Dialog.end()` 返回 `.ok/.cancel/.none`）：

```zig
if (kit.dialog(c, "new-node", &s.dialog_open, .{ .title = "新建节点", .ok = "创建" })) |d| {
    ui.textField(c, &s.dialog_title, .{ .placeholder = "标题", .width = .fill });
    if (d.end() == .ok) create(s);
}
```

**Toast**：必须在帧的最后 `toaster.view(c)`（它用 `layer(40)`）。

### 6.2 可拖拽分栏：`ui.dock`

```zig
pub const Tree = ...   // ui/dock.zig:89
pub fn init(catalog: []const PanelInfo) Tree                    // :98
pub fn insert(t: *Tree, panel: PanelId, preferred: ?u8) bool     // :164
pub fn split(t: *Tree, panel, beside, zone: DropZone) bool       // :188
pub fn tabBehind(t: *Tree, panel, beside) bool                   // :194
pub fn move(t: *Tree, panel, target: DropTarget) bool            // :203
pub fn remove(t: *Tree, panel) bool                              // :224
pub fn setActive(t: *Tree, group: u8, tab: u8) void              // :233
pub fn setWeights(t: *Tree, panel, weights: []const f32, levels: u8) bool  // :248

pub fn view(c: *Context, t: *dock.Tree, st: *State, style: Style, ctx: anytype, comptime Hooks: type) void  // ui/dock_view.zig:127
```

`Hooks` 是**带 `tab` 与 `content` 两个函数的 struct 类型**（可选 `header`/`ghost`/`divider`/`dropOutside`）：

```zig
const Hooks = struct {
    pub fn tab(s: *Scene, c: *ui.Context, p: ui.dock.PanelId, t: ui.dock.TabState) void
    pub fn content(s: *Scene, c: *ui.Context, p: ui.dock.PanelId, r: ui.Rect) void
};
ui.dock.view(c, &s.tree, &s.dock_state, .{ .background = ..., .header = ... }, &s, Hooks);
```

限制：`PanelId = u8`，`max_nodes = 32`，`max_children = 8`，`max_tabs = 8`（`ui/dock.zig:19-22`）。`catalog: []const PanelInfo{ title, min_w, min_h, max_w, max_h, header_height }`（`:26`）。拖拽阈值 `Style.drag_threshold`（`ui/dock_view.zig:62`）。

**实测**：nanoui 自己的 `ui/tests_dock.zig:34-70` 用 `t.drag` 拖分隔条、拖 tab 到另一组，全部通过 —— 说明 dock 在 Tester 里可测。

### 6.3 `ui.panes`

折叠屏双栏（`ui/panes.zig:67`）。桌面无折叠时按 `without_fold` 决定：`.first` 单栏、`.wide` 窗口 ≥600pt 才分、`.always` 总分。**桌面工具不需要它**，用普通 row/column + 自己存分隔条位置更可控。

---

## 7. 持久化与文件

### 7.1 打开/保存对话框

**`nanoui.dialog`（推荐，返回路径）**

```zig
pub const OpenOptions = struct { title, button, message, directory, files = true,
    directories = false, multiple = false, extensions: []const []const u8,
    filters: []const Filter, show_hidden = false, copy_limit };      // dialog_types.zig:12
pub const SaveOptions = struct { title, button, message, directory, name,
    extensions, filters, show_hidden, create_directories = true };   // dialog_types.zig:34
pub fn open(gpa, opts: OpenOptions) !?[][]u8   // 路径数组，取消为 null
pub fn save(gpa, opts: SaveOptions) !?[]u8     // 单个路径，取消为 null
pub fn freePaths(gpa, paths: []const []u8) void
```

Windows 实现：`open` 走 Common Item Dialog（`IFileOpenDialog`，`windows/dialog.zig:169`），`save` 走 `GetSaveFileNameW`（`:189`），都是**模态、主线程**。过滤器传 `extensions = &.{ "json" }` 或具名的 `filters`。

**`nanoui.file_picker.open`（只读字节，不返回路径）**

```zig
pub const Options = struct { extensions: []const []const u8 = &.{}, max_bytes: usize = 16<<20 };  // file_picker.zig:13
pub const Owned = struct { file: File; pub fn deinit(...) void };   // :24
pub fn open(allocator, io, options) !?Owned                          // :50
pub const native = ...                                               // :7  Windows=true
```

它返回 `{ name, bytes }` —— **没有路径**。适合"导入一个文件的内容"，不适合"记住这个项目在哪"。

**注意**：`file_picker.open` 的文档要求"UI 线程、视图构建之外"调用。在视图里点了按钮想开对话框，安全做法是设个标志、在 `View.after_frame` 里开（见 §8.2）。

### 7.2 std.json 在 Zig 0.17.1

**API 变了**：0.17.1 的 `lib/std/json.zig` 导出

```zig
pub const parseFromSlice          // 返回 Parsed(T)，需 .deinit()
pub const parseFromSliceLeaky     // 不 deinit，适合 arena
pub const Value                   // 动态类型
pub const Stringify               // writer 式：.beginObject/.objectField/.write/.endObject
pub fn fmt(value, options) Formatter   // "{f}" 格式化
```

**没有** `std.json.stringify`。写 JSON 的两种方式：

```zig
// A. 一次性写整棵树（最省事）
var out: std.Io.Writer.Allocating = .init(gpa);
defer out.deinit();
var s: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .whitespace = .indent_2 } };
try s.write(doc);                 // doc 是任意 struct
const json = out.written();

// B. 逐字段（模型不适合直接序列化时）
try s.beginObject();
try s.objectField("version"); try s.write(1);
try s.endObject();
```

读：

```zig
const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 << 20));
const doc = try std.json.parseFromSliceLeaky(Doc, gpa, bytes, .{ .ignore_unknown_fields = true });
```

**实测**（`07_json_dialog_kv_list.zig`）：`Doc{ version, name, zoom, nodes:[{id,title,x,y,parent}] }` 写出 280 字节，读回后中文字段、`?u32` 的 null、f32 全部正确。[实测]

坑：`parseFromSlice` 的 `Parsed(T)` 必须 `deinit()`；`[]const u8` 字段会被拷进 allocator；`ignore_unknown_fields = true` 让旧文件在新版里仍能读。

### 7.3 文件读写（`std.Io`）

```zig
const io = std.Io.Threaded.global_single_threaded.io();
std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });       // 整体写
const b = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max)); // 整体读
std.Io.Dir.cwd().createDirPath(io, dir);
cwd.rename(tmp, cwd, final, io);                                            // 原子替换
```

**原子写**：nanoui 自己的 `kv_file.zig:56-74` 就是"写 tmp → rename 覆盖"，崩了不会留半个文件。项目文件建议照抄。

### 7.4 nanoui 自带的设置落盘

```zig
pub fn standard() Store                    // basics/kv.zig:57
pub fn get(s: Store, gpa, key) !?[]u8      // :21
pub fn set(s: Store, key, value) !void     // :30
pub fn remove / has
```

- Windows/Linux：JSON 文件 `<app data>/kv.json`，由 `windows/app.zig:146-148` 在 `App.create` 时自动 `attach`（**仅当 `gui && !hidden`**）。
- 键值都是字符串 —— 数字/JSON 自己编码成字符串。
- 适合：窗口位置、上次打开的项目路径、主题选择。**不适合**项目内容（那是你自己的文件）。

### 7.5 应用数据目录

```zig
pub const Directory = enum { data, cache, home, documents, downloads, desktop, temp };  // windows/desktop.zig:81
pub fn path(gpa, dir, app_name) ![]u8                                                  // :90
```

Windows 上：
- `.data` → `%APPDATA%\<name>`（Roaming），**会自动创建目录**
- `.cache` → `%LOCALAPPDATA%\<name>`
- `.temp` → `%TEMP%`

**实测**：`nanoui.path(gpa, .data, "myproj")` → `C:\Users\admin\AppData\Roaming\myproj`，绝对路径。[实测]

`nanoui.path` 是 `plat.desktop.path` 的别名（`nanoui.zig:155`），跨平台同一个名字。

### 7.6 「保存到用户选择路径 + 启动读回」最小可行路径

```zig
// 1. 启动：先用 kv 记住的上次路径，没有就用数据目录里的默认文件
const kv = nanoui.kv.standard();
const remembered: []u8 = (try kv.get(gpa, "project_path")) orelse default: {
    const dir = try nanoui.path(gpa, .data, "myproj");
    defer gpa.free(dir);
    break :default try std.fs.path.join(gpa, &.{ dir, "project.json" });
};
defer gpa.free(remembered);
loadProject(io, gpa, remembered) catch {};        // 不存在就当空文档

// 2. 「另存为」：视图里只设一个标志
if (ui.button(c, "另存为…", .{}).clicked) s.pending_save = true;

// 3. 在 after_frame 里做（不在视图构建中弹模态）
fn afterFrame(s: *State, c: *ui.Context) void {
    if (!s.pending_save) return;
    s.pending_save = false;
    const path = nanoui.dialog.save(s.gpa, .{ .name = "project.json", .extensions = &.{"json"} }) catch return;
    if (path) |p| {
        defer s.gpa.free(p);
        writeProject(s, p) catch {};
        nanoui.kv.standard().set("project_path", p) catch {};   // set 返回 !void
    }
    c.animationFrame();     // 让文件名标签刷新
}
```

`View.after_frame` 的签名在 `ui/ui.zig:306`：`after_frame: ?*const fn (ptr: *anyopaque, c: *Context) void`，保证"一帧完成后调用、不得改动 UI 树"—— 正好是弹对话框的位置。

---

## 8. 系统集成

### 8.1 打开外部文件/文件夹

**nanoui 有**（`nanoui.zig:153` `pub const shell = plat.desktop.shell;`）：

```zig
pub fn openUrl(url: []const u8) bool        // windows/desktop.zig:61
pub fn openPath(file: []const u8) bool      // :65
pub fn showInFolder(file: []const u8) void  // :69  Windows 上是打开父目录（不选中）
pub fn trash(file: []const u8) bool         // :73  Windows 返回 false（未实现）
pub fn beep() void                          // :78  Windows 空实现
```

Windows 实现就是 `ShellExecuteW(null, "open", path, ...)`（`windows/desktop.zig:54-58`），不需要自己写 `std.process.Child`。

```zig
if (it.double_clicked) _ = nanoui.shell.openPath(node.file_path);
```

`trash` 在 Windows 上是**假实现**（返回 false）—— 需要真回收站就得自己调 `SHFileOperationW`/`IFileOperation`，或者干脆做成"删除并提示"。

### 8.2 异步/延迟回调

```zig
pub fn onMain(ctx: ?*anyopaque, func: *const fn (?*anyopaque) callconv(.c) void) bool  // windows/app.zig:381
pub fn after(ms: u64, ctx, func) void                                                  // :385
```

macOS 是 `App.soon`；Windows 上是 `onMain`（`PostMessageW`）与 `after`（`SetTimer`，最多 4 个待触发槽位）。

### 8.3 其他

- `nanoui.clipboard.readText/writeText`（`windows/desktop.zig:9-37`）
- `nanoui.isDark()`（读注册表 `AppsUseLightTheme`）、`nanoui.accentColor()`

---

## 9. 测试与快照

### 9.1 `ui.Tester` 全部动词（`ui/tester.zig`）

| 动词 | 位置 | 说明 |
|---|---|---|
| `init(gpa, view, Options)` | :100 | `Options{ width=480, height=360, scale=2, dark, theme, shared }` |
| `deinit` | :162 | |
| `frame` | :183 | 画一帧 |
| `settle(max_seconds)` | :205 | 跑到动画静默 |
| `advance(seconds)` | :218 | 逐帧推进 |
| `resize(w,h)` | :223 | |
| `moveTo(x,y)` | :228 | 指针移动 |
| `click(x,y)` | :246 | |
| `doubleClick(x,y)` | :235 | |
| `secondaryClick(x,y)` / `rightClick` / `middleClick` | :256 / :350 / :354 | |
| **`drag(x1,y1,x2,y2)`** | :262 | 按下 → 8 段移动 → 抬起 |
| **`down(x,y)` / `move(x,y)` / `up()`** | :277 / :285 / :291 | 精确控制拖拽的每一步 |
| `typeText(s)` | :297 | 相当于输入法已提交 |
| `textOps(ops)` | :303 | `TextOp.insert/set_marked/command` |
| `shortcut(Shortcut) bool` | :311 | 组合键；返回是否被吃 |
| `key(Key)` | :319 | `enter/tab/escape/left/...` |
| `keyUp(Shortcut)` / `releaseKeys()` | :326 / :333 | |
| **`scroll(x,y,dy)`** | :338 | 先试 `applyScroll`，再落到 `input.scroll` |
| `hscroll(x,y,dx)` | :375 | |
| **`pinch(x,y,factor,dx,dy)`** | :384 | `input.zoom` / `input.pan` |
| `setMods(.{cmd,ctrl,alt,shift})` | :365 | |
| `drop(x,y,urls,text)` | :393 | |
| `findText(s) ?Rect` | :401 | 返回**布局矩形** |
| `hasText(s) bool` | :409 | 精确匹配 |
| `containsText(s) bool` | :414 | 子串 |
| `hoverText(s)` | :423 | |
| `clickText(s)` | :439 | 点文字矩形中心 |
| `tooltipText()` / `tooltipRect()` | :429 / :433 | |
| `pump(seconds)` | :447 | 真事件循环（定时器/回复） |
| **`screenshot(path)`** | :454 | 离屏渲染写 PNG |
| `render(gpa) !gpu.Pixels` | :463 | 拿像素自己断言 |
| `renderLinear(gpa)` | :482 | HDR（仅 Metal） |
| `runScript(steps)` | :498 | `click:TEXT; at:X,Y; down:X,Y; move:X,Y; up; mods:ctrl; type:T; key:enter; chord:cmd+n; scroll:DY; wait:S; live:S; snap:PNG; resize:WxH; drop:X,Y,PATH` |

**access tree**：`ui.access.tree(&ctx, arena, &out)`（`ui/access.zig:223`），`Element{ id, role, label, value, rect, selected, enabled, ... }`（`:182`）。用来断言可访问性标签。

### 9.2 拖拽与缩放能否在 Tester 里驱动

**能，而且是真的**：

- 拖拽：`t.down` → `t.move` → `t.up`（每步都画一帧），或一步到位的 `t.drag`。spike 的 `tests.zig` 用它验证卡片位移。
- 滚轮：`t.scroll(x,y,48)`；Ctrl+滚轮要 `t.ctx.input.ctrl = true` 或 `t.setMods(.{ .ctrl = true })`。
- 捏合：`t.pinch(x, y, factor, dx, dy)` → `input.zoom` / `input.pan`（`ui/tester.zig:386-387`）。

**注意差异**：Tester 的滚轮路径是 `wants_wheel or wheelAt()`（`:342`），比真机 Windows 宽松（见 §3.2）。所以"测试绿 = 真机能用"**不成立于滚轮**，务必在视图里同时 `wheel()` + `wants_wheel`。[实测]

**不可测的**：原生对话框、`shell.openPath` 的实际效果、DPI 变化、IME 组合窗位置。这些用 Tester 只能测"逻辑到哪一步"，不能测系统行为。

### 9.3 `nui check` / `nui test` / `nui snapshot` 的实际行为

在 `.agentcache/spike-app/` 里实跑（输出见 §12）。三者的真实语义：

- `nui check --lines`：`zig fmt --check` → 600 行上限（`build.zig`、`AGENTS.md`、`src/`）→ 构建 → 跑测试。任一步失败即非零退出。
- `nui test`：只跑 `src/tests.zig` 里的 `test`，**离屏**，不开窗口。`--portable` 换 CPU 渲染 + 自带 TrueType 排版（本机也通过）。
- `nui snapshot --out PNG [--script STEPS]`：构建 `zig-out/bin/<name>.exe`，用 `--nanoui-snapshot` 跑一次：把第一个原生窗口的视图交给一个 `Tester`，`settle(2)` → 执行脚本 → 写 PNG → 退出。**不开窗口**（`dev.zig:60-96`）。脚本里的 `down/move/up` 可用，所以能截"拖拽后"的图。

`--json` 给程序读：`nui test --json` → `{"ok":true,...}`。

---

## 10. 主题与字体

### 10.1 `Theme` 字段（`ui/theme.zig:6-62`）

```zig
pub const Theme = struct {
    dark: bool,
    background, surface, surface_hover, text, muted, border,
    accent, accent_hover, accent_text, track, knob, danger, success, shadow: Color,
    font: ?[]const u8 = null,        // 文本字体族（null = 系统默认）
    mono_font: ?[]const u8 = null,   // 等宽字体族
};
pub const light: Theme = ...;         // :27
pub const dark_theme: Theme = ...;    // :45
```

`c.theme` 是当帧主题（`ui/context.zig:102`）。视图自己选主题用 `c.theme_chosen = someTheme`（`ui/context.zig:103`），宿主会记住它（`ui/surface.zig:369-370`）。`Tester` 用 `Options.theme` 或 `.dark`。

`kit.tokens(c)` 把 Theme 映射成 kit 的语义色（`kit/kit.zig:138`），kit 组件都从它取色。

**深色界面必须同时把主题设成深色**。只给 `bg(0x1c1c1e)` 而不设主题，`c.theme.text` 还是浅色主题的近黑字（`0x1d1d1f`），
结果是“深底黑字”——快照上一片发糊。spike 在 `main.zig` 的窗口选项里加了 `theme = ui.Theme.dark_theme` 才正常：

```zig
_ = app.newWindow(.{ .title = "Myproj", .width = 1440, .height = 900, .theme = ui.Theme.dark_theme, ... });
```

`nui snapshot` 用这个窗口主题（`dev.zig:67` 的 `.theme = s.theme`），所以快照和真机一致；想在运行时切主题，写 `c.theme_chosen = ...`（`ui/context.zig:103`）。

### 10.2 中文字体：默认可用（结论）

**结论：Windows 上中文开箱即用，不用注册任何字体，也不用设 `Theme.font`。**
`ui/tt/fontdb.zig:53` 的 CJK 回退链：

```zig
const cjk = [_][]const u8{ "Microsoft YaHei UI", "Microsoft YaHei", "PingFang SC",
    "Hiragino Sans GB", "Noto Sans CJK SC", "Noto Sans SC", "Source Han Sans SC",
    "SimSun", "MS Gothic", "Noto Serif CJK SC", "Noto Serif CJK JP" };
```

字体库扫描 `C:\Windows\Fonts`（`ui/tt/fontdb.zig:263-264`）与用户的 `%LOCALAPPDATA%\Microsoft\Windows\Fonts`。实测两处：

- 探针 `probes/01_clip_eat_layer_cjk.zig`：`"项目管理工具"` / `"生命周期 / 日程 / 产物 / 关联文件"` 正常渲染，粗体是真粗体（`probe-cjk.png`）。
- 产品骨架 `spike-layout.png`：顶栏、侧栏、卡片、右栏里的中文（`本地库 · projects.db`、`生命周期`、`Atlas 客户端 1.0`、`详情`）全部正确，无豆腐块。

[实测]

**不需要注册字体**。要换字体才需要：

```zig
ui.registerFont(bytes) bool                    // ui/ui.zig:205 → font_registry.zig:23
ui.registerFontFace(gpa, .{ .family, .bytes, .weight, .italic, .ranges, .order })
ui.fillFontFace(family, order, bytes, local)
ui.unregisterFontFamilies(prefix)
```

然后 `ui.text(c, "...", .{ .family = "My Font" })` 或 `Theme.font = "My Font"`。

**Windows 上文字走两条路**：非 `-Dportable` 时用 DirectWrite 栅格化（`ui/dwrite.zig:9` `enabled = windows and !portable`），`-Dportable` 时用 nanoui 自己的 TrueType 光栅化。两者行高/断行略有差异，所以测试建议跑 `--portable`（CI 稳定）+ 原生（本机真实）。

### 10.3 图标名

`ui.icons.all`（`ui/icons.zig:53`）是 Lucide 风格的 24 单元线框图标，**Windows/Linux/Android 上 SF Symbol 的替代**（macOS 用系统 SF Symbols）。名字沿用 SF Symbols 命名。可用名字（全部 84 个，实测从源码提取）：

```
app.badge  app.dashed  arrow.clockwise  arrow.left  arrow.right  arrow.right.square
arrow.triangle.branch  arrow.up  arrow.up.left.and.arrow.down.right  backward.fill
bookmark  brain  capped  chart.bar.xaxis  checklist  checkmark  checkmark.circle.fill
chevron.down  chevron.left  chevron.left.forwardslash.chevron.right  chevron.right
chevron.up  chevron.up.chevron.down  circle  circle.dotted  circle.lefthalf.filled
clear  code  command  cpu  cube  desktopcomputer  doc  doc.on.doc  doc.richtext  doc.text
ellipsis.circle  equal.square  exclamationmark.triangle  exclamationmark.triangle.fill
eye.slash  flame  folder  forward.fill  gauge.with.dots.needle.33percent  gearshape  globe
hand.raised  info.circle  internaldrive  list.bullet  lock  lock.fill  lock.open
magnifyingglass  memorychip  minus  moon  music.note  network  once  paperclip  pause.fill
pencil  person.fill  photo  play.fill  plus  plus.forwardslash.minus  plus.square
questionmark.circle  rectangle.on.rectangle  rectangle.split.1x2  rectangle.split.2x1
repeat  shuffle  sidebar.left  slider.horizontal.3  sparkle  sparkles  speaker.wave.2.fill
square.and.arrow.up  square.and.pencil  square.grid.2x2  square.grid.3x3  star  star.fill
stop.circle  sun.max  terminal  terminal.fill  text.cursor  textformat  trash  twice
wand.and.stars  waveform.path.ecg  wrench.and.screwdriver  xmark  xmark.octagon  xmark.square
```

思维导图最可能用到的：`plus`、`minus`、`trash`、`pencil`、`doc`、`doc.text`、`paperclip`、`folder`、`magnifyingglass`、`sidebar.left`、`rectangle.split.2x1`、`arrow.triangle.branch`、`chevron.down/up/right/left`、`xmark`、`checkmark`、`gearshape`、`star`、`ellipsis.circle`、`square.and.arrow.up`、`arrow.clockwise`、`circle.dotted`。

用法：`ui.icon(c, "plus", .{ .size = 14, .color = c.theme.muted })`（`ui/widgets.zig:121`），`IconOptions{ size, frame, weight, color, rotation }`（`:108`）。

---

## 11. 600 行约束与工程结构

### 11.1 约束

`nui check --lines` 对 `build.zig`、`AGENTS.md`、`src/` 下每个文件强制 ≤600 行（`AGENTS.md:28-29`）。超了 `nui check` 直接失败。

nanoui 自己的分法就是答案：`ui/` 下 260+ 个文件、每个平均 200-300 行，**按职责切**（`context.zig` 状态、`layout.zig` 布局、`paint.zig` 绘制、`textfield.zig` 输入、`dock.zig` 数据 / `dock_view.zig` 视图）。

### 11.2 当前 `src/` 的结构（写笔记时工作区已如此）

本笔记写成时，`D:\dev\myproj\src\` 已经是这个形状（数据层已完成，视图层待接）：

```
src/main.zig            窗口与 App
src/app.zig             State + view（写笔记时还是模板计数器，待接）
src/model.zig           数据模型（Node/Artifact/Project…）
src/canvas_layout.zig   画布几何：View{origin,pan,zoom}、toScreen/toWorld/zoomAt、hit、connector、fit、autoLayout
src/palette.zig         颜色与节点尺寸常量（node_w/node_h/gap）
src/seed.zig            首次运行写入的种子数据
src/store.zig           库的开关与读写
src/store_schema.zig    表结构与迁移
src/archive.zig         产物的打包/解包（附件）
src/tests*.zig          测试（按职责分文件）
```

这个切法与 §11.1 的原则一致（几何/模型/存储/归档/视图分开），不需要重排。
视图层接上后如果 `app.zig` 超过 600 行，**按面板拆函数到文件**（`panel_canvas.zig`、`panel_timeline.zig`、`panel_inspector.zig`），每文件只导出 `fn (s: *State, c: *ui.Context) void`。

规则：**每个文件 <=600 行**；跨文件只通过 `State` 字段与纯函数通信；视图函数签名统一 `fn (s: *State, c: *ui.Context) void`（`ui.View.init` 要求）。

### 11.3 快照尺寸与 DPI

- `nui snapshot` 用**窗口的点数** × DPI scale。本机 480×360 窗口、96 DPI → PNG 480×360（`nanoui: wrote ... (480x360 points at 1x)`）。
- `Tester` 的 `Options.scale` 默认 **2**，所以 `screenshot` 出来是点数的 2 倍像素（测试里 `t.screenshot` 得到 840×280 对应 420×140 点）。
- 断言像素时用 `t.render(gpa)` 拿 `Pixels{ bytes, width, height }`（BGRA 预乘），坐标要乘 `scale`：

```zig
const px = try t.render(gpa); defer px.deinit(gpa);
const i = (@as(usize, @intFromFloat(y * t.scale)) * px.width + @as(usize, @intFromFloat(x * t.scale))) * 4;
const bgra = px.bytes[i..][0..4].*;   // [0]=B [1]=G [2]=R [3]=A
```

---

## 12. spike 工程与实跑输出

### 12.1 位置

```
.agentcache/spike-app/
  build.zig  build.zig.zon          ← 从模板复制（未改）
  src/main.zig                      ← 只改了窗口：1440x900 + 深色主题
  src/app.zig                       ← 三段式外壳 + 画布（顶栏/左栏/画布/右栏各一个函数）
  src/canvas.zig                    ← 画布几何：View{origin,pan,zoom}、toScreen/toBox/toWorld/zoomAt、hit、connector、fit
  src/tests.zig                     ← 8 条外壳与画布测试（+ 几何单元测试在 canvas.zig 里）
  src/probes.zig                    ← 探针入口
  src/probes/report.zig              ← 把答案追加到 .agentcache/probe-answers.txt
  src/probes/0*.zig 1*.zig           ← 13 个探针，验证本文的每条断言
```

探针不往 stderr 打（那会让 `nui check` 末尾多一行“failed command”，吓人）。它们把答案**追加**到
`.agentcache/spike-app/.agentcache/probe-answers.txt`，一行一条；设置 `NANOUI_PROBE_TRACE=1`
才会同时打到 stderr。这样 `nui check` 输出干净，答案又能读回、能 diff。

| 文件 | 验证什么 |
|---|---|
| `01_clip_eat_layer_cjk.zig` | `clip` 裁命中区；子吃 press、父收不到；`layer(1)` 逃逸裁剪；中文能画 |
| `02_scale_vs_transform.zig` | `scale()` **不**动命中区；`transform` **动** |
| `03_text_under_transform.zig` | 文字在 transform 下是位图放大 |
| `04_field_and_many_cards.zig` | 绝对卡片里的 `textField` 能输入；1000 卡片裁剪后的帧耗时 |
| `05_canvas_under_transform.zig` | canvas 图形跟着 transform 走 |
| `06_text_4x.zig` | 44pt 原生 vs 11pt×4 的并排对比 |
| `07_json_dialog_kv_list.zig` | std.json 往返、数据目录、dialog 形状、kv、1000 行虚拟化 |
| `08_ui_key_identity.zig` | `ui.key` 在列表增删后保持 id |
| `09_wheel_routing.zig` | `wheel()` 与 `wants_wheel` 两条滚轮路径 |
| `11_rects_under_transform.zig` | `c.rects` / `findText` 在 transform 下仍是布局矩形 |
| `12_layout_shell.zig` | 三段式写对 vs 写穿：1440×900 下三栏的真实矩形；顶栏 `p(16)` 的内高 |
| `13_pane_variants.zig` | `grow` / `wFull` / `hFull` / 无 stretch 四种写法的三栏实测尺寸 |

### 12.2 实跑输出（本机，逐字）

```
$ cd .agentcache/spike-app && nui check --lines
  checking zig fmt…
  checking 600-line ceiling…
  building myproj…
  running tests…

EXIT=0
```

```
$ nui test
（无输出）
EXIT=0
```
`nui test` 成功时**什么都不打印**。要看测试数就用 `zig build test --summary all`：

```
$ zig build test --summary all
Build Summary: 4/4 steps succeeded; 37/37 tests passed
test success
+- run test 37 pass (37 total) 2s MaxRSS:61M
   +- compile test debug native success 6s MaxRSS:473M
```

`nui test --portable` 同样静默成功（CPU 渲染 + 自带 TrueType 排版），37/37 通过。

```
$ nui snapshot --out D:\dev\myproj\.agentcache\spike-layout.png
  building myproj…
  rendered D:\dev\myproj\.agentcache\spike-layout.png
EXIT=0
```

PNG 是 **1440×900**（窗口点数 = 像素，本机 96 DPI）。**DPI 要看窗口报告**，直接跑 exe 能看到：

```
$ ./zig-out/bin/myproj.exe --nanoui-snapshot=...\spike-direct.png
nanoui: wrote ...\spike-direct.png (1440x900 points at 1x)
```

即本机 96 DPI 时 scale = 1；`nui snapshot` 与直接跑 exe 拿到的是同一尺寸。

```
$ nui snapshot --out ...\spike-zoom.png --script "click:Zoom in;click:Zoom in"
  rendered ...\spike-zoom.png                     → 浮条显示 156%，卡片与文字按 1.56 倍重排（仍锐利），
                                                     越出画布面板的部分被 clip 干净裁掉
```

```
$ nui snapshot --out ...\spike-drag.png --script "down:696,182;move:820,320;move:900,380;up"
  rendered ...\spike-drag.png                     → 「需求与范围」移到 (504, 256) 并被选中，
                                                     右栏同步显示它，pan 仍报 48,40（拖卡片不平移）
```

```
$ nui test --portable        # CPU 渲染 + 自带 TrueType 排版
（无输出）EXIT=0；37/37 tests passed（zig build test -Dportable=true --summary all）
```

探针的答案（`probe-answers.txt`，逐字，原生构建；末尾带括号的两行同时给了 `-Dportable=true` 构建的数字）：

```
probe clip: clicks 1
probe eat: child pressed true, parent pressed false
probe layer: pixel at 100,100 = { 0, 0, 255, 255 }
probe cjk: instances 23
probe scale: layout rect .{ .x = 20, .y = 20, .w = 100, .h = 50 }
probe scale: clicks after clicking the drawn box 0
probe transform: clicks inside the moved box 1
probe transform: clicks outside it 1
probe field: buffer "hello" focused true
probe perf: 1000 cards culled, 212 nodes built, 1710 instances, mean 2.10 ms worst 3.19 ms
probe json: 280 bytes, first line {
probe data dir: C:\Users\admin\AppData\Roaming\myproj
probe dialog: extensions json / project.json
probe shell: openUrl/openPath/showInFolder/trash/beep
probe kv: D:\dev\proj.json
probe list: 16 text nodes for 1000 rows, 73 instances, 0.25 ms
probe key: b a5fdcb8c65288d34 -> a5fdcb8c65288d34 (same true), c 160069ff694d5860 -> 160069ff694d5860 (same true)
probe wheel: wheel() box hovered true, wants_wheel false, scroll .{ .x = 0, .y = 40 }
probe wheel: plain box hovered true, wants_wheel true, scroll .{ .x = 0, .y = 40 }
probe rects: c.rects[card] .{ .x = 20, .y = 20, .w = 100, .h = 50 }, findText(Label) .{ .x = 20, .y = 20, .w = 32, .h = 19 }
probe rects: clicks at drawn 1, at layout 1
layout fixed: bar 1440x52 at (0,0)
layout fixed: body 1440x848 at (0,52)
layout fixed: side 248x848 at x=0 · canvas 872x848 at x=248 · insp 320x848 at x=1120
layout fixed: card0 196x56 at (288,82) — inside the canvas true
layout broken: '画布' item at .{ .x = 895, .y = -66.5, .w = 26, .h = 18 }
layout broken: '节点 A' title at .{ .x = 937, .y = 120.5, .w = 38, .h = 18 }
layout broken: '详情' title at .{ .x = 899, .y = 92.5, .w = 26, .h = 18 }
layout broken: bar .{ .x = 0, .y = 0, .w = 1440, .h = 52 }
layout: bar p(16) 52 high, a kit button 33 high at y=9.5 (bar y 0..52)
variants grow+itemsStretch: side 248x900 · middle 872x900 at x=248 · insp 320x900
variants wFull+itemsStretch: side 248x900 · middle 872x900 at x=248 · insp 320x900
variants hFull on each child: side 248x900 · middle 872x0 at x=248 · insp 320x900
variants grow, no stretch: side 248x0 · middle 872x0 at x=248 · insp 320x0
```

---

## 13. 最小可用代码骨架

**可直接抄的完整版在 `.agentcache/spike-app/src/`**（都在 600 行内，`nui check --lines` 通过）：

| 文件 | 行 | 内容 |
|---|---|---|
| `src/app.zig` | 237 | `State`（节点/相机/拖拽）、三段式外壳（`topBar`/`sidebar`/`canvasPane`/`inspector`）、卡片与连线、平移与缩放 |
| `src/canvas.zig` | 145 | 纯几何：`View{origin,pan,zoom}`、`toScreen/toBox/toWorld/zoomAt/cardRect`、`hit`、`connector`、`fit` + 3 条单元测试 |
| `src/tests.zig` | 206 | 9 条外壳与画布测试（三栏矩形、无嵌套、卡片拖动、拖卡片不平移、滚轮/缩放、Reset、绘制、选中、fit） |
| `src/main.zig` | 36 | 窗口 `1440x900` + `theme = ui.Theme.dark_theme` |

下面是骨架的**形状**（省掉了样式细节，完整版看上面两个文件）：

```zig
pub const bar_h: f32 = 52;
pub const side_w: f32 = 248;
pub const insp_w: f32 = 320;

pub const State = struct {
    items: [3]Item,                       // 节点（世界坐标 + 父）
    cam: canvas.View = .{},               // origin / pan / zoom
    selection: ?usize = null,
    drag: ?Drag = null,
    panning: ?Pan = null,
    ids: Ids = .{},                       // 各面板的 id，测试与视图都读得到

    pub fn view(s: *State, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().bg(bg);
        defer root.end();
        topBar(s, c);

        const body = ui.div(c).row().grow().wFull().itemsStretch();
        {
            defer body.end();
            s.ids.body = body.id();
            sidebar(s, c);                // 左栏 248
            canvasPane(s, c);             // 中间：grow
            inspector(s, c);              // 右栏 320
        }
    }

    fn canvasPane(s: *State, c: *ui.Context) void {
        const area = ui.div(c).grow().clip().wheel();
        defer area.end();
        s.ids.canvas = area.id();

        // 上一帧的矩形；第一帧没有就再要一帧，别用 0 当尺寸
        const vp = c.rects.get(s.ids.canvas) orelse blk: {
            c.frameIn(0);
            break :blk ui.Rect{ .x = 0, .y = 0, .w = c.size.w, .h = c.size.h };
        };
        s.cam.origin = .{ .x = vp.x, .y = vp.y };

        const it = area.interaction();
        if (it.hovered) c.wants_wheel = true;          // Windows 真机必需
        if (it.hovered) {
            const sc = c.input.scroll;
            if (c.input.ctrl) s.cam = s.cam.zoomAt(.{ .x = c.input.mouse.x, .y = c.input.mouse.y }, std.math.pow(f32, 1.1, sc.y / 48))
            else { s.cam.pan.x += sc.x; s.cam.pan.y += sc.y; }
        }
        // 空白处按下 → 平移（卡片上是卡片的 press，这里收不到）
        if (it.pressed and c.input.pressed and s.drag == null and s.panning == null)
            s.panning = .{ .from = c.input.mouse, .pan = s.cam.pan };
        if (s.panning) |p| {
            if (!c.input.down) s.panning = null
            else s.cam.pan = .{ .x = p.pan.x + (c.input.mouse.x - p.from.x),
                                .y = p.pan.y + (c.input.mouse.y - p.from.y) };
        }

        connectors(s, c);                              // ui.canvas 先画 → 在卡片下
        cards(s, c);                                   // 绝对卡片后画 → 在上面
        endDrag(s, c);
        tools(s, c, vp);                               // layer(1) 浮条
    }

    fn cards(s: *State, c: *ui.Context) void {
        for (&s.items, 0..) |*item, i| {
            ui.key(c, c.print("item-{d}", .{i}));      // 稳定 id
            const r = s.cam.cardRect(item.world);      // 屏幕矩形（含 origin+pan+zoom）
            const card = ui.div(c).absolute()
                .offset(r.x - s.cam.origin.x, r.y - s.cam.origin.y)
                .w(r.w).h(r.h).p(10 * s.cam.zoom).rounded(10 * s.cam.zoom)
                .bg(panel).border(line).control();
            const it = card.interaction();
            defer card.end();
            ui.text(c, item.title, .{ .size = 13 * s.cam.zoom, .weight = .semibold });
            if (it.pressed and c.input.pressed and s.drag == null) {
                s.selection = i;
                const w = s.cam.toWorld(.{ .x = c.input.mouse.x, .y = c.input.mouse.y });
                s.drag = .{ .item = i, .grab = .{ .x = w.x - item.world.x, .y = w.y - item.world.y }, .press_at = c.input.mouse };
            }
        }
    }

    fn endDrag(s: *State, c: *ui.Context) void {
        const d = s.drag orelse return;
        if (!c.input.down) { s.drag = null; return; }
        const dx = c.input.mouse.x - d.press_at.x;
        const dy = c.input.mouse.y - d.press_at.y;
        if (!d.moved and dx * dx + dy * dy < 3 * 3) return;   // 阈值自己判
        const w = s.cam.toWorld(.{ .x = c.input.mouse.x, .y = c.input.mouse.y });
        s.items[d.item].world = .{ .x = w.x - d.grab.x, .y = w.y - d.grab.y };
        if (s.drag) |*live| live.moved = true;
    }
};
```

`canvas.zig` 的全部投影就是一个函数：

```zig
pub fn toScreen(v: View, world: Vec2) Vec2 {
    return .{ .x = v.origin.x + v.pan.x + world.x * v.zoom,
              .y = v.origin.y + v.pan.y + world.y * v.zoom };
}
pub fn toBox(v: View, world: Vec2) Vec2 {                  // ui.canvas 内部的点
    return .{ .x = v.pan.x + world.x * v.zoom, .y = v.pan.y + world.y * v.zoom };
}
pub fn zoomAt(v: View, at: Vec2, factor: f32) View {        // 指针下的世界点不动
    const next = clampZoom(v.zoom * factor);
    if (next == v.zoom) return v;
    const a = v.toWorld(at);
    return .{ .origin = v.origin, .zoom = next,
              .pan = .{ .x = at.x - v.origin.x - a.x * next, .y = at.y - v.origin.y - a.y * next } };
}
```

对应断言（`.agentcache/spike-app/src/tests.zig`，9 条里挑 4 条）：

```zig
fn rectOf(t: *ui.Tester, id: u64) ui.Rect { return t.ctx.rects.get(id) orelse .{}; }

test "shell: 52-point bar, 248 sidebar, the rest for the canvas, 320 inspector" {
    var s: State = .{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, State.view), .{ .width = 1440, .height = 900, .scale = 1 });
    defer t.deinit();
    t.settle(0.3);
    try std.testing.expectEqual(@as(f32, 52), rectOf(&t, s.ids.bar).h);
    try std.testing.expectEqual(@as(f32, 248), rectOf(&t, s.ids.side).w);
    try std.testing.expectEqual(@as(f32, 872), rectOf(&t, s.ids.canvas).w);
    try std.testing.expectEqual(@as(f32, 320), rectOf(&t, s.ids.insp).w);
    // 三栏的父级都是 body：没有一个陷在别的面板里
    const body = indexOfId(&t, s.ids.body).?;
    try std.testing.expectEqual(body, t.ctx.nodes.items[indexOfId(&t, s.ids.side).?].parent);
}

test "canvas: a card follows the pointer while it is dragged" {
    /* t.down(卡片中心) → t.move(+60,+40) → t.up()
       断言 world 正好移动 (+60,+40)，pan 不变，其它卡片不动 */
}

test "canvas: a drag under one card is not a pan, a press on the canvas is" {
    /* 卡片上拖 300 点 → pan 仍 48,40；画布空白处拖 (-40,-30) → pan 8,10 */
}

test "canvas: the wheel pans, Control with it zooms about the pointer" {
    /* t.scroll(±48) → pan += 48；ctrl+scroll → zoom>1 且指针下的世界点不动 */
}
```

---

## 14. 已知的坑与对策（速查）

| 坑 | 对策 |
|---|---|
| `scale()` 后点击不准 | 别用它做缩放；缩放折进坐标与字号（§1.2） |
| `transform` 下文字发虚、`c.rects` 不可信 | 同上；`transform` 只用于旋转/翻转/过渡动画 |
| Windows 只加 `wheel()` 收不到滚轮 | 同时设 `c.wants_wheel = true`（§3.2） |
| Tester 里滚轮能过、真机不行 | 同上；Tester 走 `wheelAt()` 而 Windows 不走 |
| `Div.pivot()` 以为能改缩放枢轴 | 它改的是 `rotation_anchor`；缩放枢轴是 `style.scale_anchor`（默认中心） |
| `cmd` 在 Windows 恒 false | 用 `Shortcut{.cmd}` + `c.shortcut()`，`native()` 自动折成 Ctrl |
| `file_picker.open` 拿不到路径 | 用 `nanoui.dialog.open`（返回路径数组） |
| 模态对话框在视图里弹、导致重入 | 设标志 + `View.after_frame` 里弹（§7.6） |
| `std.json.stringify` 不存在 | 用 `std.json.Stringify` writer 式，或 `std.json.fmt` |
| `parseFromSlice` 忘了 `deinit` | 用 `parseFromSliceLeaky` + arena |
| 中文没字 | 不存在这个问题；要换字体才 `registerFontFace` |
| 1000 节点卡 | 自己做视口裁剪（`if (x > vp.x+vp.w) continue;`），实测 1.1ms/帧 |
| 拖拽时每帧重复应用位移 | 用"按下锚点"而不是"帧间增量"（§2.2） |
| `ui.key` 放错位置 | 必须紧接在被标记盒子之前；它只影响下一个 `open`/`leaf` |
| 600 行超限 | 按职责拆文件（§11.2） |
| 快照断言像素坐标不对 | 记得乘 `t.scale`；颜色是 BGRA 预乘 |
| 侧栏/右栏跑到顶栏右端、画布消失 | 兄弟没关闭 → 四层嵌套。一个面板一个函数（§1.1–1.2） |
| 深底黑字、快照一片发糊 | 只设了 `bg(深色)`，主题还是浅色；窗口选项里加 `theme = ui.Theme.dark_theme`（§10.1） |
| 顶栏内容上下贴不住/溢出 | `h(52).p(16)` 内高=20；改 `.px(16)`（§1.4） |
| 第一帧卡片堆在左上角 | `c.rects.get(area.id())` 为 null；在 `frameIn(0)` 里等一帧，别用 0 当尺寸（§1.8） |

---

## 15. 与 `docs/ui-contract.md` 的偏差（照抄会编译不过）

`docs/ui-contract.md` 是团队的界面层约定。它的大方向与本笔记一致（手算坐标、不用 `div.scale`、自己命中测试），
但有 **5 处与源码不符**（前 4 条照抄会编译不过）。以下每条都对着源码核过：

| 契约里的写法 | 实际可用的 | 证据 |
|---|---|---|
| `ui.textfield(c, &buf, .{})` | **`ui.textField`**（大写 F）；多行是 **`ui.textArea`**。没有小写别名 | `ui/ui.zig:240` `pub const textField = textfield.textField;`、`:262` `textArea` |
| `Result.committed` | 不存在。`Result` 只有 `changed, submitted, focused, accepted, caret, vim_normal, vim_visual, history, line, lines` | `ui/textfield.zig:155-173`；全库无 `committed` 字段 |
| `nanoui.file_picker` … `返回路径后 attachFile` | `file_picker.open` 返回 `{name, bytes}`，**没有路径**。要路径用 `nanoui.dialog.open(gpa, .{...})` → `?[][]u8` | `file_picker.zig:19-22, :50`；`dialog_types.zig:12` |
| `nui.key` Escape 取消重命名 | `ui.key(c, "…")` 是**稳定 id**，不是键盘。Escape 读 `c.input.key == .escape`（吃掉后置 null） | `ui/widgets.zig:14`；`ui/input.zig:272` |
| （未提到）滚轮 | 画布容器要同时 `.wheel()` **和** `if (hovered) c.wants_wheel = true;`，否则 Windows 真机收不到滚轮 | `windows/surface.zig:500-506`；§3.2 |

另外两处描述与实测有出入，值得改：

1. 「`div.scale` 与 `ui.canvas` 的原点不一致」—— 真正的原因是 **`scale()` 完全不移动命中矩形**（`ui/paint.zig:269` 只改 `items`，不改 `next_hits`），
   不只是原点问题。结论（不用它）对，但理由写清楚才不会有人后续又把它拾起来。
2. 「拖拽阈值 4px」—— 对，但那是 `ui.drag_payload.threshold`（`:23`）的值；自己写的拖拽没有现成阈值，
   需要自己在 `State` 里判（spike 用 3px），`ui.dock` 的默认是 6（`ui/dock_view.zig:125`）。

正确的“窗口选项”字段是对的：`WindowOptions{ .title, .width, .height, .theme: ?ui.Theme, .min_width, .min_height }`（`window_types.zig:279-350`，`theme` 在 `:342`）。
