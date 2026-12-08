# ProjDesk 交互评审：用户会撞到的问题与改法

对象：`D:\dev\myproj`（nanoui 0.14.13 / Zig 0.17），`nui check --lines` 通过、86 项测试全绿。
方法：读 `src/` 全部界面代码 → `nui snapshot --script` 逐条复现（截图见 `shots/`）→ 用临时 `%LOCALAPPDATA%` 造双项目库验证整组视图 → 直接查库确认落盘结果。

 方法上的四个坑（踩过，记下来）：`--script` 的 `key:` **只接受单个 `Key` 枚举**（`tester_script.zig:82-83`），组合键要用 `chord:`（`:98-100`），否则整条脚本 `UnknownKey` 中止、只会得到 `no picture`；`at:x,y` 与截图像素**是同一空间**（PNG 就是 1440×900、`scale = 1.0`），按控件矩形的**实际坐标**命中，估偏 15pt 就打不中——我后来用 `at:48,114` 点侧栏「生命周期」**实测选中成功**，所以这条不是我原先猜的坐标系问题，而是坐标估值；**`--script` 的每一步之后都会 `settle(2)`**（`tester_script.zig:29`），所以「上一帧残留状态」类的缺陷（幽灵行、淡入中的弹层、退场动画里的可点元素）用 `--script` 永远复现不出来，必须用 `ui.Tester` 逐帧控制；app 启动时打开的是**最近更新的项目**（`app.zig:164` + `store_schema.zig:35` 的 `ORDER BY updated_at DESC`），做项目切换的 A/B 必须先控住这个变量；以及**上一步的 toast 会盖住顶栏 3.2 秒**（N1），测顶栏前先等 3.6 秒。

**第三轮独立复核**：@auditor 用 `src/` 的逐字节副本建只读探针工程，以 `ui.Tester` 离屏驱动真实视图，逐条测量状态、像素位置与落库结果，并对关键判定做**变异测试**（把修复放进去 / 把守卫拿掉，看探针是否翻面）。报告见 [audit-round3.md](</D:/dev/myproj/docs/audit-round3.md>)。

复核结论：**5 条全部成立，但其中 3 条的现象描述需要修正，1 条顺带观察被部分推翻，并补出 4 条清单外缺陷。** 本文已按复核结果改写；被推翻或修正的地方都标了「复核修正」。

真实库 `%LOCALAPPDATA%\ProjDesk\projects.db` 全程只读核对：复核前后均为 19 节点 / 1 项目 / 1 组。

结论先说：**界面观感是过关的，坏在跨视图的状态机。** 有 1 条会写坏数据（整组视图），5 条让功能实际不可用（toast 遮挡顶栏、非画布视图新建节点、项目组、新节点落进已完成阶段、顶栏菜单幽灵行），其余是「能用但别扭」。测试全绿却漏掉这些，是因为现有测试只覆盖数据层和画布几何，没有一条走「在 A 视图做 B 动作」的路径。

---

## 一、优先级总表

| 级别 | 问题 | 位置 | 用户感受 |
| --- | --- | --- | --- |
| **P0** | 整组视图下新建节点 / 改阶段跨项目串号，产出孤儿节点 | `app.zig:341-351`、`view_inspector.zig:54-66` | 数据坏了，且无法从界面修复 |
| **P1** | toast 的遮挡层压住整个顶栏 3.2 秒（**N1**，复核补出） | `view_shell.zig:183` | 「刚建完项目，顶栏就死了」 |
| **P1** | 非画布视图点「＋ 节点」→ 幽灵焦点静默改写标题 + 键盘全锁死 | `app.zig:341-367`、`view_shell.zig:122-128` | 打三个字就把标题改了，还删不掉 |
| **P1** | 「＋ 项目组」无输入框；输入过名字后点它会建出**错误命名的组** | `view_sidebar.zig:87` | 「点了没反应」→「怎么突然多了个怪名字的组」 |
| **P1** | 新节点阶段永远 `stages[0]`，而它是 `is_done = true` → **出生即已完成** | `app.zig:343` | 新建的活被记成历史，永不过期提醒 |
| **P1** | 顶栏项目切换菜单：淡入峰值 13.5% 不透明度，**看不见但仍可点** → 静默切项目 | `view_shell.zig:60-99`、`kit/overlay.zig:104` | 「没反应」→「项目自己变了」 |
| **P2** | 新节点落在视野外、出生即压住别的卡片；没有 `centerOn` | `app.zig:344-351`、`canvas_layout.zig:297` | 「建了但找不到」 |
| **P2** | 选中不跟视野（大纲 / 产物表 / 文件表 / 时间轴） | `view_sidebar.zig:171` 等 4 处 | 「点了不知道去哪了」 |
| **P2** | 时间轴周视图 71 个标签、间距 6.5pt，必然重叠 | `view_timeline.zig:93-112` | 看不懂刻度 |
| **P2** | `Delete` 在任何视图都删节点 | `view_shell.zig:136-139` | 看着文件表，删的是节点 |
| **P2** | 右栏阶段控件 `labels: [8]` 静默截断（**N3**） | `view_inspector.zig:57` | 项目有 11 个阶段，只看到 8 个 |
| **P2** | 输入框里按 `Ctrl+Enter` 也会建节点（**N4**） | `view_shell.zig:124` | 写备注写着多出一个节点 |
| **P3** | 产物/优先级/项目三项「有数据没入口」 | 见第六节 | 信息到不了用户 |
| **P3** | 无搜索、无命令面板、无撤销；文件视图无选中时整屏没有加附件入口 | 全缺 | 规模一大就难用 |

---

## 二、P0：整组视图会写坏数据

这是唯一一条「点两下就能造成不可逆损坏」的问题，先说。

### 2.1 现象

双项目库（Atlas 属于项目组，Beta 也在组里）。在**整组视图**里选中 Beta 的根节点，点顶栏「＋ 节点」：

```
新增节点: id=21, project_id=1, parent_id=20(Beta 的根), stage_id=1(Atlas 的「立项」)
```

（我最初那次复现是反方向的另一组：`project_id=2, parent_id=1`。取决于选中哪一边，同一个撕裂的两种表现。）

落库结果是一行**跨项目的节点**：`project_id`、`parent_id`、`stage_id` 分别属于两个项目。`parent_id` 有外键但没有「同项目」约束，所以 SQLite 照单全收。

后果（**复核修正**）：

- 打开 Beta 单项目视图，画布上只有根节点，新建的那行消失了。
- 打开 Atlas 单项目视图，那一行**会被加载**（`store_read.zig:132-134` 只按 `project_id` 过滤），但**不被绘制**——`treeOrder` 从 `parent_id == null` 的根往下走（`model.zig:337-342`），而它的父节点属于另一棵树。
- 侧栏阶段进度、泳道、时间轴都对不上账；生命周期板上 19 个节点只画 18 个。

我最初写的是「`WHERE project_id = 1` 过滤掉了」——**不准确**。后果相同，但机制不同，这一点直接决定修法（见 2.4）。

### 2.2 根因

```zig
// app.zig:341-351
fn insertNodeAt(s: *State, parent: ?i64, ord: i32) void {
    const stage_id = if (s.doc.stages.items.len > 0) s.doc.stages.items[0].id else 0;
    ...
    const id = schema.insertNode(st, s.io, .{
        .project_id = s.project_id,     // ← 仍是上次单项目视图的项目
        .parent_id = parent,            // ← 可能属于另一个项目
        .stage_id = stage_id,           // ← 整组文档里 stages[0] 是第一个项目的阶段
```

三个字段各自来自不同的「当前」：`project_id` 是 `State` 上的旧值，`parent` 来自整组文档，`stage_id` 取整组文档里第一个项目的第一个阶段。单项目视图下三者恰好一致，整组视图下必然撕裂。

### 2.3 同一个洞的另一半：跨项目改阶段

整组视图里，右栏的阶段分段控件把两个项目的阶段并成一个控件（`view_inspector.zig:54-66` 直接遍历 `s.doc.stages.items`，没有按节点所属项目过滤）。实测点 Beta 的「构思」（`x=1323`，位于右栏）作用在 Atlas 的根节点上：

```
node: project_id=1, stage_id 1 → 6   （6 属于 project_id=2）
之后：stageName() = ""，生命周期板上该节点不绘制，19 个节点只画 18 个
```

同样的问题在「类型」分段控件上不存在：`view_inspector.zig:89` 有 `if (k.project_id != n.project_id ...) continue;`，**这一处是对的**——说明作者知道要过滤，只是阶段那处漏了。

### 2.4 改法

最小闭环，按顺序做：

1. `insertNodeAt` 里**从父节点推导项目与阶段**，不要读 `s.project_id` / `stages[0]`：

```zig
const parent_node = if (parent) |p| s.doc.findNode(p) else null;
const pid = if (parent_node) |pn| pn.project_id else s.project_id;
const stage_id = if (parent_node) |pn| pn.stage_id   // 继承父节点阶段
    else s.doc.firstOpenStageOf(pid);                  // 见 3.3：第一个 is_done=false（需新增）
```

2. 整组视图下**关掉所有写入口**（`openGroup` 的注释已经写了「结构是只读」，但界面没落实）：
   - 顶栏「＋ 节点」「自动布局」置灰（`kit.ghostButton(..., enabled=false)` 已支持，它会同时把 `clicked` 置 false）；
   - 右栏标题/阶段/类型/优先级/日期/备注/产物/附件整块换成一行提示 + 「打开所属项目」，或用 `kit.tooltip` 解释「整组视图只读」；或按 `n.project_id` 只显示该项目自己的阶段与类型；
   - 画布拖动、reparent、删除一律拒绝。

   只读比「看似能编辑、实则串号」安全得多，而且改动量小（`if (s.group_id != null) return;` 加在命令入口）。

3. 数据层兜底：`insertNode` / `updateNode` 前校验 `parent.project_id == node.project_id` 且 `stage.project_id == node.project_id`，不满足返回 `error.CrossProject`。

   **复核修正**：只校验「`project_id` 等于当前项目」挡不住这条——2.1 里那行的 `project_id` 与当前项目是一致的，坏的是 `parent`。必须校验**父子同项目**。这是防止将来任何新入口再踩坑的唯一可靠手段。

4. 校验会让现有入口直接失败，所以**先锁写入口、再加校验**。

---

## 三、P1：三条「点了没反应」

### 3.1 「＋ 项目组」：没有输入框，但会拿残留文本建组（`view_sidebar.zig:87`）

```zig
if (kit.ghostButton(c, "＋ 项目组", 22, true).clicked) s.newGroup(s.new_buf.text());
```

`s.new_buf` 只在「新建项目」弹层里被写入（`view_shell.zig:222`）。侧栏这个按钮旁边没有输入框，`newGroup` 里 `if (name.len == 0) return;`（`app_groups.zig:59`）静默返回：没有弹层、没有 toast、按钮像坏了一样。

**复核修正：不是「永远」无反应。** `new_buf` 是共享的，弹层的「取消」不清它。先开「新建项目」、输入名字、取消，再点「＋ 项目组」：

```
after cancelling 新建项目: new_buf = "组名残留"
点击 ＋ 项目组: groups 1 -> 2, newest group = "组名残留", toast = "已新建项目组"
```

于是这个按钮**有时会工作，而且用的是另一个弹层里残留的文本**。用户会看到「我点了一次，突然多了一个组，名字还是我刚才打错的」——比稳定不工作更难查。

改法：换成 `kit.dialog`（`kit/dialog.zig:74`，自带 Esc 与点外部关闭），弹层里 `kit.bareField` + `s.group_buf.focus()`（字段会被绘制，所以 `focus()` 有效）。顺手补上 `renameGroup` / `deleteGroup` 的入口——两个函数都已实现，零入口。

### 3.2 非画布视图的新建节点：幽灵焦点吞打字 + 键盘锁死

`app.zig:341-367` 里，任何视图下点「＋ 节点」都会：写库 → `s.renaming = id` → `s.rename_buf.focus()`。

而重命名输入框只在画布卡片里绘制（`view_canvas.zig:338-355`）。在产物/文件/生命周期视图下，这一帧的 6 个文本框全部来自右栏，卡片的那个根本没画（复核探针逐个数过）。用户只看到右栏多了一个「新节点」。

**危害一：键盘失效。** `view_shell.zig:123`：

```zig
fn keys(s: *State, c: *ui.Context) void {
    if (s.confirm != null or s.renaming != null) return;   // ← 整个键盘处理直接 return
```

重命名态挂着期间，`Delete` / `Enter` / `Esc` / 方向键全部失效。变异测试证实因果：拿掉 `or s.renaming != null`，同一脚本立刻恢复（`Delete` 弹出确认、`Enter` 建兄弟）。

**危害二（复核修正，比危害一更危险）：幽灵焦点吞掉打字。** 切回画布后，输入框**存在**（第 7 个字段），而且**抢到了焦点**——只是卡片画在 `y=1057`，而画布底边是 732，在屏幕外。于是：

```
屏幕上没有任何可见输入框
敲 "abc" 再按 Enter
→ nodes: title 从 "新节点" 变成 "新节点abc"，renaming 清空
```

我实测复现：`click:存储层;＋节点;type:abc;key:enter` → 库里 `title='新节点abc'`。用户完全看不见自己在改什么。

我最初写「切回画布后卡片显示成普通标题（没有输入框）」——**不准确**。输入框在、有焦点、只是看不见。

**唯一的出路**（实测）：用鼠标点大纲任意一行，`select()` 里会清 `renaming`。

改法（两条，且**顺序不能反**）：

1. **先把 `Ctrl+Enter` 移到焦点检查之后**（`view_shell.zig:124` 现在在 `:128` 的 `if (c.focus != 0) return;` **之前**，见 N4）；否则删守卫后「重命名时按 Ctrl+Enter」也会建节点，情况会更糟。
2. 非画布视图不设 `renaming`（`s.renaming = if (s.mode == .canvas) id else null;`），并去掉 `keys()` 里的 `or s.renaming != null`——`if (c.focus != 0) return;` 已经挡住了打字冲突。

nanoui 的 `TextBuffer.focus()` 只在字段被绘制的那一帧生效（`ui/textfield.zig:338`），所以「先设 `renaming`、等用户切到画布再聚焦」这个设计本身是错的，不是少了一行。

### 3.3 新节点默认阶段永远 `stages[0]`，而它是「已完成」

```zig
// app.zig:343
const stage_id = if (s.doc.stages.items.len > 0) s.doc.stages.items[0].id else 0;
```

在「存储层」（阶段 3「开发」）下建子节点：

```
落库：stage_id = 1（「立项」）
侧栏：立项 3/3 → 4/4，开发 0/7
泳道：新卡片画在 x=289（第 1 列），父节点在 x=617（第 3 列）
```

**复核修正：这条比「阶段选错了」严重得多。** 种子库里 `stages[0]`「立项」是 `is_done = true`（`立项 3/3`、`设计 3/3` 是刻意做出来的「正在跑的项目」门面，`docs/seed.md:21-22`）。于是：

1. `model.zig:418-422` 的 `stageProgress`：`done = if (stageIsDone) total` → 新节点**一出生就算「已完成」**；
2. `model.zig:444-448` 的 `isOverdue` 对已完成阶段直接返回 false → 即使 `due_at` 早于今天，永远不标红；
3. 泳道把它放进「立项」列，看起来像一件早就结束的事。

**是设计意图吗？不是。** `stages[0]` 是「历史起点」的语义，拿它当新节点的默认值，是把起点误当成当前。对照新建项目：默认阶段是 `model.default_stages[0]`「构思」，`is_done = false`——所以这个坑只在 demo 库与整组视图里炸。

改法：「父节点的阶段，否则该项目**第一个 `is_done = false` 的阶段**」。与 2.4 第 1 点是同一行代码，一起改。纯状态机，与 nanoui 无关；数据层加 `stage.project_id == node.project_id` 校验作兜底。

---

## 四、P2：能用但别扭

### 4.1 新节点落在视野外：根因是「没有 centerOn」，不是落位公式

`app.zig:344-351` 的落位是 `parent.x + gap_x, parent.y + (1 + childCount) * gap_y`；`canvas_layout.zig:297` 的 `layoutSubtree` 把子节点块垂直居中方在父节点上。两者算出来的坐标确实不同，但**方向和我最初写的相反**：

```
种子库，78% 缩放，根节点 world y = 726
新建第 7 个子节点：world y = 1258 → 屏幕 y 1057（画布 52..732）
点「自动布局」后：world y = 1584（+326）→ 屏幕 y 1312，仍在视野外
```

**复核修正**：我在 4.1 原文里暗示「按 autoLayout 的规则落位就能看见」——错。两个位置都在视野外，而且 autoLayout 更远（它按整棵子树的高度居中，根节点有 7 个带孙子的子树时，块整体上移、新卡片反而更靠下）。真正的原因是**新建之后没有任何 `centerOn`**：`pan` / `zoom` / `fitted` 一个都不动（探针逐项测过）。

另有一条更硬的连带（复核补出）：**`insertNodeAt` 不经 `freeSpot`，新卡片出生就压在别的卡片上**。实测新卡片落在 `(640,294)`，压在「画布交互规范」`(640,264)` 上，直接违反 `docs/plan.md:51`「节点不允许重叠」。对照 `reparent`（`app.zig:544-550`）：它用**同一个**公式，但随后走 `moveNodeTo → clearSpot → freeSpot`，所以最终位置是 `(860,898)`，不重叠。修 `insert` 时抄 `reparent` 的做法即可。

`fitted` 无连带影响：新建不改它，也不触发重新 fit。

改法（按这个顺序）：

1. 新建后 `centerOn(node)`（见 4.2），先把「建了找不到」解决；
2. 落位改为经 `freeSpot`（复用 `reparent` 的路径）；
3. 若父节点是折叠态，新建时自动展开。

### 4.2 选中不跟视野

大纲行、产物表行、文件表行、时间轴条带都只做 `s.select(id)`（`view_sidebar.zig:171`、`view_assets.zig:62`、`view_assets.zig:167`、`view_timeline.zig:145`）。`State` 里没有任何 `centerOn` / `scrollIntoView`，所以选中一个视野外的节点时，右栏变了、画布**一动不动**。

复核实测：产物表点「安装包」→ 切到画布、选中了、`pan/zoom` 一位不动，卡片在 `y=1106`（画布底边 732）。

这是这类「三栏 + 画布」工具最伤手感的一处：用户点大纲就是为了「带我去那儿」。

nanoui **没有**画布用的 `centerOn`——画布是 app 自己算 `pan + world * zoom`（`app_canvas.zig`），`ui.scroll` / `setScrollOffset` 只作用于 `scrollY()` 容器。得自己写，5 行：

```zig
/// 把节点带到画布中心（大纲、产物表、时间轴、新建节点共用）。
pub fn centerOn(s: *State, id: i64) void {
    const n = s.doc.findNode(id) orelse return;
    const vp = s.viewport;
    s.pan = .{
        vp.w / 2 - (n.x + palette.node_w / 2) * s.zoom,
        vp.h / 2 - (n.y + palette.node_h / 2) * s.zoom,
    };
}
```

过渡用 `ui.motion`（弹簧参数已有 `motion.Spring.snappy`），180ms 后 `!animating`，现有测试的 `t.settle(0.5)` 能等到。注意 `div.scrollEdgeFade` 只对滚动容器有效，**不要**误用到画布。

### 4.3 时间轴周视图刻度糊成一片

`view_timeline.zig:93-112`：

```zig
const step: i32 = if (s.scale == .weeks) 1 else 7;   // 周视图 = 每天一条
...
if (scale == .weeks) return c.print("周{s}", .{names[...]});   // 标签「周一…周日」
```

周视图下每天一条竖线、每条都标「周X」。

**复核修正**：我说的「cell 宽 44px」不是原因。44 是 `view_timeline.zig:98` 那个 `ui.div(...).w(44)` 的宽度，而标签是 `absolute().offset(x, 0)` 定位的，真正决定间距的是 `ppd`（约 6.5pt/天）。探针实测：**71 个标签在画，每个 12pt 宽，相邻最小间距 6.5pt** → 必然重叠。44 只让相邻 cell 互相压住（无害，里面没有可点的东西）。

另有一层语义问题：**月视图按周画刻度、周视图按天画刻度**，而标签文案都写成「周几」，两个尺度下都不对。

改法：周视图保持 `step = 1`，但标签改成 `d`（`3`）且只在每周一标 `12/01`；月视图保持 `step = 7`、标签 `M/d`。关键是**别让相邻标签重叠**，不是收 cell。

### 4.4 弹层与按键的一致性

三个问题：

1. **「新建项目」弹层 `Esc` 不关**（**复核修正：只有它**）。`ui_kit.zig:216-247` 的 `modal` 确实不读 `escape`，但两个删除分支在 `view_shell.zig:201/208` 用 `else if (choice == .secondary or c.input.key == .escape)` 兜底，而且**有效**——因为 `keys()` 在 `s.confirm != null` 时先 return，`escape` 没被别处消费。复核实测：删除确认 `Esc` 会关、节点数不变；只有 `newProjectModal`（`view_shell.zig:214-231`）整段不读 `escape`，`Esc` 后弹层仍在。

   我最初写「删除确认的 `Esc` 兜底失效」——**推翻**。要修的是「新建项目」那一份，并把这种「靠调用方各自兜底」收敛掉：`kit.modal` 里加一行 `if (c.shortcut(.{ .key = ui.Shortcut.escape })) return .secondary;`，或整体换成 `kit.dialog`。

2. **`Delete` 在任何视图都删节点**。`view_shell.zig:136-139` 只看 `s.selection`，不看 `s.mode`。在「文件」视图里按 `Delete`，弹出的是「删除这个节点？」——而用户此刻看着的是文件列表（`shots/13-delete-anywhere.png`）。改法：`Delete` 只在 `.canvas` / `.lifecycle` 生效；文件视图里作用于选中的文件，产物视图里作用于选中的产物。

3. **输入框一聚焦，快捷键全失效**（`if (c.focus != 0) return;`）。这条本身是对的，但用户没有明显信号：右栏标题框是无边框的（`kit.bareField`），点进去和没点进去长得一样。改法：聚焦时给一层 `accent` 描边（`dateField` 已有这个模式，`ui_kit.zig:191-199`）。

### 4.5 顶栏项目切换菜单：看不见，但仍可点（复核后升 P1）

```zig
var open = false;
if (kit.ghostButton(c, c.print("{s}  ▾", .{name}), 30, true).clicked) open = true;
_ = nanoui.kit.menu(c, "project-switcher", &open, null, items[0..n], .{ ... });
```

`open` 是函数局部变量，每帧重建为 `false`。`kit.menu` 内部用 `motion.present(c, id, open.*, ...)`，而 present 在 `open.* == false` 时**走退出动画**、不返回 null——所以菜单不是「一帧就不见」，而是**存在约 26 帧（0.43s）、沿 0 → 0.135 → 0 的不透明度弧线走一遭**。深色底上的 13px 文字、峰值 13.5%，肉眼等于不存在；十次连点能把峰值推到 0.326。这就是我四种 wait 全拍到空帧的原因。

**复核补出的更硬的危害：那行看不见的菜单照样可点。** 菜单行是 `panel()` 里无条件绘制的（`kit/menu.zig:123-131`），只是外层 popover 在淡出。审计员的三态对照（用只存在于菜单里的 `整组：…` 行，避开和按钮文字混淆）：

```
[probe] j1: the row is at x 755..859 y 506..524       ← 窗口正中（anchor = null）
A（从未打开）在该处点 → group_id = null        ← 对照：没反应
C（菜单已完全消失）在该处点 → group_id = null  ← 对照：没反应
B（幽灵帧，立刻点）→ group_id = 1，openGroup 生效 ← 视图静默切到整组
[probe] j1: B: hitAt the row = false                    ← 命中表里根本没有它
```

最后一行是关键：**`hitAt` 返回 false，点击却生效**——菜单行是在 popover 里用 `ui.pressable` 算命中的（`menu.zig:131-133`），不经过 `hitAt` 那张表。所以不能靠「`hitAt` 没打到它」来判断安全，也不能靠「行数」判断开关是否还活着（退出动画照样画 26 帧）。

> **更正（审计员续报）**：这一条一度引用成行矩形 `{x=27, y=280, w=203, h=16}`、"点一下切到 project 2"——**那是错的**。那个矩形是**侧栏**的项目行（x<240）；原实验里 `newProject` 留下的 toast 挡住了顶栏按钮（就是 N1），菜单根本没打开，点击落到了侧栏上。上表是重做后的结果，结论仍是「可点」，但机制与取点都不同。

我自己的补充：`anchor = null` 时 popover 的锚点是**窗口中心**（`kit/overlay.zig:104`），所以幽灵行不在按钮下方，而在屏幕正中——用户点「空白画布」就中招。

 **我的复现局限（根因已找到）**：我在 1440×900 的真窗口里用 `at:x,y` 始终没打到那一行，后来按审计员测到的正确矩形 `{755,506,104,18}` 点 `(800,512)` 也**没进整组视图**。这不是坐标问题——`at:` 与截图像素确实是同一空间。真因是**脚本的步骤边界**：`tester_script.zig:29` 每一步之后都 `t.settle(2)`，而菜单的退场动画只有 27 帧，完全在 settle 里跑完。审计员实测：

```
[probe] y1: after the button click: rows = 1
[probe] y1: after settle(2) — the step boundary: rows = 0      ← 幽灵行已经没了
[probe] y1: after the second click at 800,512: group_id = null
[probe] y2: clicking 800,512 with no settle: group_id = 1      ← 同一帧内点就中
[probe] y3: frames until the row is gone = 27
```

所以幽灵行可点是真的，但**任何 `--script` 脚本都到不了那个窗口**。这一条的「可点」证据只能来自 `ui.Tester` 的逐帧控制，不是屏幕复现——这不是我没试对坐标，而是这个工具路径结构上复现不了它。

另一个陷阱是真的：**app 启动时打开的是「最近更新的项目」**（`app.zig:164`、`store_schema.zig:35` 的 `ORDER BY updated_at DESC`）。我一度把「启动就会显示的 Beta」误当成「点击切换的结果」。做项目切换的 A/B 必须控住这个变量。

**两处必须一起改**：

1. **新建一个字段**（如 `s.switcher_open`），每帧读写。**不要复用 `s.menu.open`**：那是画布右键菜单的状态，`contextMenu` 在 `menuNode()` 为 null 时会调 `closeMenu()` 把它关掉（审计员试过复用，变异无效）。
2. `anchor` 从 `null` 改成按钮自己的 rect。

只改 1、不改 2：菜单会稳定出现但停在窗口正中（离按钮 600pt 远），从「看不见」变成「看得见但跑错地方」。只改 2、不改 1：仍然淡出一帧就死。

只把 1 改了的实测（审计员的 State 化变异）：`opacity` 一路升到 **1.000 并停住**（基线是第 4 帧达峰 0.135 后掉头）——这就是“下一帧开关是否还活着”的精确判据。

回归测试要断言**不透明度**，不能只断言「菜单还在」：现在这种 13.5% 的「假可见」会骗过 `t.hasText("整组：…")`。

### 4.6 视觉上值得顺手改的三处

- **缩放控件压住卡片**（`view_canvas.zig:60`、`:423-439`）。控件是 `absolute` 且没有底色遮挡的层级隔离，卡片从它下面穿过去（`shots/01-canvas.png` 右上角）。命中区有 `over_zoom_bar` 保护，不会误点，但读起来像渲染错误。改法：给 `zoomBar` 外面加一层 `palette.canvas` 底的圆角遮罩，或移到画布左下角。
- **大纲底部有一个孤零零的「···」**（`shots/01-canvas.png` 左下）。是 `outline` 的 `scrollY()` 在裁切处露出的最后一行文本残影。改法：给大纲容器加 `scrollEdgeFade(16)`（`ui/div.zig:216`），既遮残影也提示「下面还有」。
- **11px 的 `muted` 文字对比度不够**：`muted on panel_alt` = 4.34:1、`accent on accent_dim` = 3.94:1、`danger on raised` = 3.92:1，都低于正文 4.5:1。节点卡片第二行（阶段 · 截止日）就是 11px `muted`/`danger`，缩到 78% 后约 8.6px。改法：`muted` 从 `#7A8296` 提到 `#8B93A7`（约 5.2:1），`danger` 在 `raised` 上改用 `#F0666A`。

---

## 五、复核补出的四条（主控清单外）

### 5.1 N1（P1）toast 让整个顶栏失效 3.2 秒

`view_shell.zig:183`：

```zig
const row_ = ui.div(c).fixed().wFull().itemsCenter().justifyCenter().pt(palette.top_bar_h + 12).occlude();
```

`wFull()` + `fixed()` + `pt(64)` + `occlude()` 复合成一个覆盖 `x 0..1440, y 0..94` 的透明拦截层，压住全部 5 个顶栏按钮（`＋ 节点`/`自动布局`/`适应画布`/`打开库…`/`新建项目`，都在 y 18..34）和侧栏第一行「画布」（y 71..89）。而每个动作都会留一条 3.2 秒的 toast。

我用自己的脚本做了 A/B（隔离库）：

```
新建项目 → 创建 → 立刻点「＋ 节点」→ 新项目里 nodes = []
新建项目 → 创建 → 等 4.2 秒 → 点「＋ 节点」→ nodes = [(20, 2, null, '新节点')]
```

审计员的变异测试更直接：删掉那行的 `.occlude()`，toast 期间点击立刻有效。

**这条会污染所有顶栏交互的复现**（审计员踩到、我也踩到）：`newProject` → toast → 顶栏按钮被遮住 → 点「▾」根本不打开菜单 → 后续点击落到别处。所以复现任何顶栏交互，先等 3.6 秒让 toast 过期，或绕过按钮直接调 `s.openGroup()`；**修 N1 之前测顶栏，结果不可信**，修完之后同一份脚本会变。

用户感受是「刚建完项目，接下来三秒顶栏全是死的」，而 toast 自己不可点，没有任何线索。这是全局性的，比单条功能坏掉更容易劝退。

修法：toast 那行只做布局，不要 `occlude()`；要挡就只挡 `pill` 那个小盒子（它本来就是独立 div，`view_shell.zig:185-186`）。

### 5.2 N3（P2）右栏阶段控件 `[8]` 静默截断

```zig
// view_inspector.zig:55-57
var labels: [8][]const u8 = undefined;
...
const count = @min(s.doc.stages.items.len, labels.len);
```

整组视图 11 个阶段 → 右栏只画前 8 个（5 个 Atlas + 3 个 Beta），Beta 剩下的 3 个静默消失，用户以为项目只有这几个阶段。`model.default_stages` 已经是 6 个，加自定义阶段很容易越过 8。按项目过滤之后自然够用，但仍建议 `count == labels.len` 时提示「还有 N 个」。

### 5.3 N4（P2）`Ctrl+Enter` 在输入框里也会建节点

```zig
fn keys(s: *State, c: *ui.Context) void {
    if (s.confirm != null or s.renaming != null) return;
    if (c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) {   // ← 在焦点检查之前
        s.createChild();
        return;
    }
    if (c.focus != 0) return;                                        // ← 焦点检查在后面
```

标题框、备注框聚焦时按 `Ctrl+Enter` 都会建一个子节点（探针实测 `nodes 19 → 20`），且新节点立刻进入重命名态（叠加 3.2）。弹层打开时反而安全（`confirm != null` 先 return）。

代码上这条无须测量就能成立：判断在 `if (c.focus != 0) return;` **之前**，而 `c.focus != 0` 正是「现在有输入框在收键盘」的唯一可靠信号（`c.focus_is_text` 同源）。

**关于我先前那条「未能独立验证」**：那是我自己的脚本写错了——`key:ctrl+enter` 不是合法步骤，`key:` 只接受单个 `Key` 枚举（`tester_script.zig:82-83`），`ctrl+enter` 不是枚举值 → `UnknownKey` → **整条脚本中止**，所以只能得到 `no picture`。换成 `chord:ctrl+enter`（`:98-100`）后我重跑：节点 20 → 21 确实建出来了（`shots/15-ctrl-enter-node.png`）。

我没能把焦点放进备注框，但那**不是坐标系的问题**（已推翻，见文首）：备注框在 `y 347..395`，我点的 `330` 在框外 17pt。审计员实测同一点 `(1280,371)` 是能聚焦的（`focus is text = true`），所以「有焦点时也触发」已有两组独立证据（他们的 `title field focused = true → nodes 19→20`，加上这一处）。

修法：把 `Ctrl+Enter` 移到 `if (c.focus != 0) return;` 之后。**这一条与 3.2 相互依赖**：先移，再删 `renaming` 守卫。

### 5.4 N5（P3）输入框里按 `Esc` 只退焦点，不清选中

```
Escape in a focused field: focus = 0, selection 仍在
```

`Escape` 的处理在 `if (c.focus != 0) return;` 之后，所以第一下只退焦点、第二下才清选中。这是合理的两级取消，但 3.2 里提的「`Escape` 永远有效」需要这一处配合才成立。

---

## 六、P3：有数据没入口，或缺整块能力

这些不是 bug，是「产品到此为止」的边界。按对用户的伤害排序：

1. **产物只有草稿/完成两态**。`ArtifactKind` 有四种（文档/设计/代码/其他），`Artifact.uri` 从种子起就有值（`notes/竞品对比.md`、`https://figma.com/…`、`src/store.zig`），但界面从不显示 URI，点产物行也没有「打开」；`schema.updateArtifact` 存在但无调用点。产物列表因此只是一个勾选清单——用户看不出「这个产物在哪」。改法：产物行加「打开」（`nanoui.shell.openPath`，附件那边已有现成用法 `app_files.zig:209`）+ 右键改类型。
2. **优先级是死数据**。种子 19 个节点 `prio` 全是 1（中），右栏三档控件改了之后画布、泳道、时间轴、大纲都不显示优先级——改了等于没改。要么在卡片上加色点/角标，要么在产物表旁加「按优先级排序」。
3. **项目不能改名、不能删、不能写目标**。`renameProject` / `deleteProject` / `projects.goal` 都在，界面零入口；「新建项目」弹层也没有目标字段。
4. **没有搜索**。19 个节点靠大纲滚动还能忍，50 个就不行。nanoui 有 `kit.picker`，做一个 `⌘K` 命令面板（跳节点、切视图、建节点、打开库）是这类工具的标准解法。
5. **没有撤销**。删除是硬删（有确认弹层，但确认之后不可恢复）。至少给「删除节点」做一次「刚删除的 N 个节点，撤销」toast。
6. **大纲硬截断 400 行**（`view_sidebar.zig:146-149`），且没有任何提示。
7. **文件视图无选中时，「＋ 添加文件」整屏消失**（`view_assets.zig:124-126`：`if (s.selection) |id| { ... }`）。**复核已确认（顺带 d）**：按 `Esc` 清掉选中后，文件栏那个按钮和右栏整条附件区**一起消失**（`x {1020,1146} → {}`），右栏换成「选一个节点看看」。所以因果链比我最初写的多一环：不只是「按钮被条件隐藏」，而是**无选中时整屏没有加附件的入口，也没有任何提示**。改法：按钮常驻 + 无选中时置灰（`kit.ghostButton(..., enabled=false)` 已支持），点一下用 `kit.tooltip` 说明「先选一个节点」。

---

## 七、工程侧：两个会伤到用户数据的工具问题

**1. `nui snapshot --script` 直接用真实库。** `--script` 里的 `click:＋ 节点` 会真的写进 `%LOCALAPPDATA%\ProjDesk\projects.db`。我复现时就往真实库里写进过 4 个「新节点」并手工清掉；后续全部改在隔离副本上跑（复制目录 + 改 `LOCALAPPDATA`）。而 `--script` 正是 AGENTS.md 指定的验证手段。

改法（两行级别，收益很大）：`State.init` 认 `PROJDESK_DB` 环境变量，或 `comptime builtin.is_test` 时走临时路径。现在只有 `initAt` 支持 override，而 `main.zig:23` 调的是 `State.init`，快照路径没有出口。

**2. 86 项测试没有一条覆盖交互缺陷。** 建议补（都能用 `ui.Tester` 写）：

- `文件视图点 ＋ 节点后，Delete 必须弹确认`（3.2）
- `整组视图下新建节点，其 project_id 与 parent 的 project_id 相同`（2.1）
- `整组视图下把节点改到别的项目的阶段被拒绝`（2.3）
- `toast 期间点顶栏「＋ 节点」仍生效`（N1）
- `备注框里按 Ctrl+Enter 不建节点`（N4）
- `点击顶栏项目名后，菜单可见**且 opacity > 0.5**`（4.5；只断言可见会放过现在这种 13.5% 的假可见）

---

## 八、建议的落地顺序

顺序有两条硬依赖：**先锁写入口再加校验**（否则现有入口直接失败）；**先移 `Ctrl+Enter` 再删 `renaming` 守卫**（否则会让情况变糟）。

**必须先修（数据完整性）**

1. **条目 5**：`insertNodeAt` 从父节点推导 `project_id` / `stage_id`；整组视图关掉写入口；`insertNode` / `updateNode` 加**父子同项目**校验。
2. **条目 3**：`stages[0]` 换成「父节点的阶段，否则该项目第一个 `is_done = false` 的阶段」。与 1 是同一行代码，一起改。

**紧接着（功能实际不可用）**

3. **N1**：toast 行去掉 `occlude()`。**先修这条**——它一行，但会污染所有顶栏交互的手测与回归，不先修的话后面几条用脚本验出来的现象都不稳定。
4. **N4**：`Ctrl+Enter` 移到焦点检查之后。
5. **条目 1**：非画布视图不设 `renaming`；去掉 `keys()` 里的 `or s.renaming != null`。
6. **4.5**：**新建** `switcher_open` 字段（别复用 `s.menu.open`）+ anchor 传按钮 rect（**两处一起改**，只改一处反而更糟）。
7. **条目 2**：换成 `kit.dialog`。

**然后（手感）**

8. **条目 4**：`centerOn` + 落位改用 `freeSpot`（抄 `reparent`）。
9. **a / b / c**：`centerOn` 接四个调用点、周刻度隔几天标一个、`kit.modal` 读 `Esc` 并换掉「新建项目」弹层。
10. **N3 / N5**：阶段控件按项目过滤（顺带解开 `[8]` 截断）、`Esc` 的两级取消。
11. **4.6 / P3**：缩放控件遮挡、`scrollEdgeFade`、对比度；产物 URI、优先级可视化、项目改名/删除；文件视图的「＋ 添加文件」常驻置灰。

---

## 九、什么不要改

- **画布缩放自己算坐标**（`app_canvas.zig` / `canvas_layout.zig`）是对的，`div.scale` 的命中区不跟缩放，`ui_kit.zig` 的注释解释过。不要换成 `scale`。
- **写库后立刻重载文档 + 每行重新查 id** 这套模式（`view_inspector.zig:169-184`、`view_assets.zig:39-87`）是被审计反复验证过的 UAF 修复，别为了「性能」缓存切片。
- **`saved` / `failed` 状态胶囊**只在两条路径都成功时才显示「已保存」（`app.zig:237-249`），这个保守方向是对的。
- **面板一个函数一个 `defer end()`** 的外壳结构（`view_shell.zig:22-41`）不要合并，`ui_kit.zig` 里记了合并会整块错位。

---

## 附：证据

| 文件 | 说明 |
| --- | --- |
| `docs/audit-round3.md` | 第三轮独立复核：变异测试、逐帧测量、4 条新发现、nanoui 能力对照 |
| `shots/01-canvas.png` | 主界面；缩放控件压住「竞品拆解」卡片，大纲底部有「···」残影 |
| `shots/02-lifecycle.png` | 生命周期泳道基线 |
| `shots/03-assets.png` | 产物表基线 |
| `shots/04-files.png` | 文件表基线 |
| `shots/05-timeline-week.png` | 周视图 71 个「周一…周日」标签挤成灰带 |
| `shots/06-new-node-offscreen.png` | 点「＋ 节点」后新卡片在视野外，只看到父节点被选中 |
| `shots/07-files-view-keyboard-trap.png` | 文件视图新建节点后按 `Delete`/`Esc` 均无反应（隔离 profile 重拍） |
| `shots/08-group-cross-project-node.png` | 整组视图新建的节点跨项目 |
| `shots/09-group-orphan.png` | 打开单项目视图，那个节点凭空消失 |
| `shots/10-outline-no-follow.png` | 大纲点远处节点，画布不跟视野 |
| `shots/11-new-project-modal.png` | 新建项目弹层：输入框无聚焦描边，`Esc` 不关 |
| `shots/12-group-lifecycle.png` | 整组视图泳道：两个项目的阶段并排，无法区分归属 |
| `shots/13-delete-anywhere.png` | 文件视图里按 `Delete` 弹出「删除这个节点？」 |
| `shots/14-files-empty.png` | 清掉选中后的文件视图；「＋ 添加文件」跟着消失 |
| `shots/15-ctrl-enter-node.png` | 备注区点击后 `chord:ctrl+enter` 建出节点（20 → 21），顺带看到新节点落入「立项 4/4」 |