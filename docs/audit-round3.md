# 第三轮复核：5 条交互缺陷的成立性

审计人：@auditor。对象：主控在 `docs/interaction-review.md` 里的 5 条判定 + 3 条顺带观察。
方法：`src/` 的**逐字节副本**（SHA-256 核对）建成只读探针工程 `.agentcache/audit/probe3/`，
用 `ui.Tester` 离屏驱动真实视图（`view_shell.build`），逐条测量状态、像素位置与落库结果；
每条判定都做了**变异测试**（把修复放进去 / 把守卫拿掉，看探针是否翻面）。
未修改 `src/` 任何文件；真实库 `%LOCALAPPDATA%\ProjDesk\projects.db` 复核前后均为 19 节点 / 1 项目 / 1 组（只读查询确认）。

门禁：`nui check --lines` → EXIT=0；`zig build test` → 86/86 通过（与主控一致）。

---

## 结论

**5 条全部成立，但其中 3 条的现象描述需要修正，1 条顺带观察需要部分推翻。**

| # | 条目 | 判定 | 严重度 | 主控描述与实测的差异 |
| --- | --- | --- | --- | --- |
| 1 | 非画布视图「＋ 节点」→ 不可见节点 + 键盘锁死 | **成立**（含跨视图泄漏） | P1 | 「切回画布后卡片显示普通标题、无输入框」**不准确**：输入框**有**，而且**抢到了焦点**，只是卡片在屏幕外。真正的危害是**看不见的焦点吞掉打字** |
| 2 | 「＋ 项目组」永远无反应 | **成立**，但不止于此 | P1 | 不是「永远」：之前开过「新建项目」并输入过名字再取消，`new_buf` 会留着那段文本，此时点它会**真的创建一个用残留文本命名的组** |
| 3 | 新节点默认阶段永远 `stages[0]` | **成立**，且比描述更严重 | P2 → **P1** | demo 的 `stages[0]`「立项」`is_done = true`：新节点**一出生就被标记为已完成**，`isOverdue` 恒假、进度条算它已完成。这已经不是「阶段不对」 |
| 4 | 新节点落位与 autoLayout 不一致、常在视野外 | **成立**，但归因要改 | P2 | 「autoLayout 会把它放进视野」**错**：autoLayout 给 y=1584，比现状 1258 **更远**。两个位置都在屏幕外，根因是**没有 `centerOn`**，不是公式不同。另有一个更硬的连带：**新卡片出生即压住别的卡片**（不经 `freeSpot`） |
| 5 | 整组视图跨项目写坏数据（P0） | **成立**（两半都成立） | **P0** | 其中一句机制写错：该行 `project_id=1`，在 Atlas 视图里**会被加载**（不是被 `WHERE project_id=1` 滤掉），只是**不可见**——它的父节点属于另一棵树。后果相同，但修法不同 |
| a | 选中不跟视野 | **成立** | P2 | 与描述一致 |
| b | 周刻度糊成一片 | **成立** | P2 | 「cell 宽 44px」不是原因：标签按 `ppd` 定位，间距 6.5pt 而文字 12pt 宽 → 必然重叠 |
| c | 确认弹层 Esc 不关 | **部分推翻** | — | 删除确认 **Esc 会关**（实测）。只有「新建项目」弹层 Esc 不关 |
| d | 文件视图的「＋ 添加文件」随选中消失 | **成立**（主控自查项） | P3 | 实测 `Esc` 后**两个都消失**（文件栏的被 `if (s.selection)` 门控，右栏的因为整栏换成了空态）；无选中时整屏无入口，也没有提示 |
| e | 顶栏项目切换菜单一帧消失 | **成立**，但危害不同 | P2 → **P1** | 不是「一帧」：它画 26 帧，但 opacity 第 4 帧达峰 0.135 后就掉头 → 下一帧状态已死。**而且那行不可见的菜单仍然可点**（行矩形 `{755,506,104,18}`）——点一下就静默切走视图 |

另发现 4 条主控清单外的缺陷（第 3 节），其中 **toast 让顶栏失效 3.2 秒**影响面最大。

补做的主控自查项（`d`）与上一轮漏写的 `e` 都已并入上表，详见 2.d / 2.e。

---

## 1. 逐条复核

### 条目 1｜非画布视图「＋ 节点」：成立，但危害点在别处

**代码位置（与判定一致）**
- `src/app.zig:341-367` — `insertNodeAt` 末尾 `s.select(id); s.renaming = id; s.rename_buf.set("新节点"); s.rename_buf.focus();`
- `src/view_canvas.zig:338-355` — 重命名字段只在卡片里绘制
- `src/view_shell.zig:122-123` — `if (s.confirm != null or s.renaming != null) return;`

**实测（文件视图，点一次「＋ 节点」）**

```
[probe] p3: nodes 19 -> 20, renaming = 20, ctx.focus = 0, mode = files
[probe] p3: text fields on the frame = 6 (the rename field is not drawn here)
[probe] p3: rename_buf = "新节点", want_focus = true
[probe] p3: after Delete: confirm = null, nodes = 20
[probe] p3: after Escape: selection 1 -> 20      ← 未清空，键被吞
[probe] p3: after Enter: nodes = 20 (was 20)
```

六个 `text_field` 全部来自右栏（`title_buf`/`start_buf`/`due_buf`/`draft_buf`/`kind_buf`/`notes`），没有一个是卡片的。
`want_focus = true` 而 `ctx.focus = 0`：`ui.TextBuffer.focus()` 只是置一个标志，
真正的取焦发生在字段被绘制时（`nanoui src/ui/textfield.zig:338` `if (buffer.want_focus)`）。
字段没画 → 标志一直挂着。

**因果证明（变异测试）**：把 `keys()` 的 `or s.renaming != null` 拿掉，同一脚本立刻恢复：

```
[probe] z2-no-keys-guard: Delete: confirm = .{ .delete_node = 20 }
[probe] z2-no-keys-guard: Enter: nodes 20 -> 21
[probe] z2-no-keys-guard: Ctrl+Enter: nodes 21 -> 22
```

**跨视图泄漏：成立，但现象与主控的描述相反。**
主控说「切回画布后卡片显示成普通标题（没有输入框）」。实测切回画布后：

```
[probe] p3: back on the canvas: renaming = 20, focus = 7466807044103474109, fields = 7
[probe] p3: the new card is at screen x 607.6..760.4, y 1057.2..1100.9; canvas 248.0..1120.0 x 52.0..732.0
[probe] fa: the card is now on screen (y 364..420); text fields inside it = 1
[probe] fa: ctx.focus = 7466807044103474109, focus is a text field = true
```

输入框**在**（第 7 个字段），**有焦点**。只是卡片在 y=1057，画布底边 732 —— 在屏幕外。
用户看到的是「画面没变、点卡片没反应、键盘像坏了」，而不是「没有输入框」。

**这一条真正的危害（比键盘失效更危险）**：看不见的焦点会吞掉打字，并把内容写进那个节点。

```
[probe] g1: on the canvas: renaming = 20, focus_is_text = true, the card's screen y = 1057 (canvas 52..732)
[probe] g1: its title before typing = "新节点"
[probe] g1: after typing "abc" with nothing visibly focused: title = "新节点"
[probe] g1: after Enter: title = "新节点abc", renaming = null
```

用户看不见任何输入框，敲三个字母按回车，**节点的标题被静默改成了「新节点abc」**。

**唯一的出路**（实测）：点大纲任意一行 → `select()` 里 `s.renaming = null`。

```
[probe] z2: after clicking the outline: selection = 2, renaming = null
[probe] z2: Escape now: selection = null
```

**修复难点**
- `TextBuffer.focus()` 在 nanoui 里存在，但**不能跨视图用**：它只在字段被绘制的那一帧生效。所以「先设 `renaming`，等用户切到画布再聚焦」这个设计本身是错的，不是少了一行。
- 正确修法（两条一起）：① 非画布视图不要设 `renaming`（`s.renaming = if (s.mode == .canvas) id else null;`）；② `keys()` 去掉 `or s.renaming != null`（`if (c.focus != 0) return;` 已经挡住了打字冲突）。
- **注意 ② 的副作用**：`Ctrl+Enter` 在 `view_shell.zig:124` 被**放在焦点检查之前**，所以它本来就会在输入时触发（见 N4）。去掉 `renaming` 守卫会让「正在重命名时按 Ctrl+Enter」也建节点。稳妥的做法是**把 `Ctrl+Enter` 移到 `if (c.focus != 0) return;` 之后**，再删 `renaming` 守卫。
- 加一条回归测试即可锁住：`文件视图点＋节点 → 按 Delete 必须弹确认`（现有 86 项里没有这一条）。

---

### 条目 2｜「＋ 项目组」：成立，但「永远」不准确

**代码位置（与判定一致）**
- `src/view_sidebar.zig:87` — `if (kit.ghostButton(c, "＋ 项目组", 22, true).clicked) s.newGroup(s.new_buf.text());`
- `src/app_groups.zig:59` — `if (name.len == 0) return;`
- `src/view_shell.zig:222` — `new_buf` 只在「新建项目」弹层里被写

**实测（干净状态）**

```
[probe] p2: groups before = 1, new_buf = ""
[probe] p2: groups after = 1, new_buf = "", toast_len = 0, confirm = null
[probe] p2: text fields on the whole frame = 6
```

无弹层、无 toast、组数不变。成立。

**但「永远无反应」不成立**：`new_buf` 是共享的，`取消` 不清它。先开「新建项目」、输入名字、取消，再点「＋ 项目组」：

```
[probe] p2b: after cancelling 新建项目, new_buf = "组名残留"
[probe] p2b: groups 1 -> 2, newest group = "组名残留"
[probe] g3: ＋项目组: groups 1 -> 2, newest = "残留的名字", toast = "已新建项目组"
```

也就是说，这个按钮**有时会工作，而且用的是一个和它毫无关系的弹层里残留的文本**。这比「永远不工作」更难查——用户会看到「我点了一次，突然多了一个组，名字还是我之前打错的」。

**修复难点**
- nanoui 有现成的 `kit.dialog`（`src/kit/dialog.zig:74`），它**自带** `c.shortcut(.{ .key = .escape })` 关闭与 backdrop 点击关闭（`:76-77`）。比复制 `newProjectModal` 更好：复制那份会连「Esc 不关」一起复制过去（见顺带 c）。
- 弹层里的字段用 `kit.bareField(...)` + `s.some_buf.focus()` 即可；这里字段**会**被绘制，所以 `focus()` 有效（与条目 1 相反）。
- 顺带：`renameGroup` / `deleteGroup` 已实现但零入口，用同一个弹层就能补上。

---

### 条目 3｜新节点阶段永远 `stages[0]`：成立，且严重度应上调

**代码位置（与判定一致）**
- `src/app.zig:343` — `const stage_id = if (s.doc.stages.items.len > 0) s.doc.stages.items[0].id else 0;`

**实测（「存储层」= 开发，id 3，下建子节点）**

```
[probe] p4: stages in document order = 立项(1,done=true) 设计(2,done=true) 开发(3,done=false) 验收(4,done=false) 发布(5,done=true)
[probe] p4: 存储层 stage = 开发 (3), children = 2
[probe] p4: created "新节点" id=20 parent=8 stage=立项 (1)
[probe] p4: 立项 4/4, 开发 0/7
```

主控说的「立项计数跳升、开发不变、泳道跑到立项列」全部复现。泳道列位置：

```
[probe] p2: lane 1 "立项" head at x 285..333
[probe] p2: lane 3 "开发" head at x 617..677
[probe] p2: the new card's stage = "立项"; its title drawn at x = { 289, 1152, ... }
```

卡片画在 x=289（第 1 列），父节点在第 3 列（x=617）。

**比描述更严重的一点：`stages[0]` 是 `is_done = true`。**

```
[probe] q4b: the new node's stage "立项" has is_done = true
[probe] q4b: isOverdue(new node, today) = false (a finished stage hides overdue)
[probe] q4b: sidebar 立项 4/4
```

后果链：
1. `model.zig:418-422` 的 `stageProgress`：`done = if (stageIsDone) total`，所以新节点**一出生就算「已完成」**，侧栏 `3/3 → 4/4`；
2. `model.zig:444-448` 的 `isOverdue` 对已完成阶段直接返回 false —— 即使它的 `due_at` 早于今天，也永远不会标红；
3. 泳道把它放进「立项」列，看起来像一件早就结束的事。

这不是「阶段选错了」，是**「新建的活被记成已经完成的历史」**。

**是设计意图吗？—— 不是。**
`docs/seed.md:21-22` 说得很清楚：立项与设计标完成，是为了让侧栏显示「一个正在跑的项目」，并让 `isOverdue` 跳过已完成阶段的节点。也就是说 `stages[0]` 是**「历史起点」**的语义。拿它当新节点的默认值，是把「起点」误当成「当前」。
对照新建项目：默认阶段是 `model.default_stages[0]`「构思」，`is_done = false`（实测 `q4c`），所以这个坑只在 demo 库与整组视图里炸。

**修复难点**
- 纯状态机，与 nanoui 无关。
- 但「继承父节点阶段」不能单独用：根节点没有父节点。需要一个「当前活跃阶段」的取法，demo 里应是**第一个 `is_done = false` 的阶段**（开发），而不是 `stages[0]`。
- 数据层兜底建议：`insertNode` 校验 `stage.project_id == node.project_id`，否则 `error.CrossProject`（同条目 5）。

---

### 条目 4｜落位与 autoLayout 不一致：成立，但归因与连带影响要改

**代码位置（与判定一致）**
- `src/app.zig:344-351` — `x = pn.x + palette.node_gap_x; y = pn.y + (1 + childCount) * palette.node_gap_y;`
- `src/canvas_layout.zig:297` — `node.y = top + (height - palette.node_h) / 2;`（子块居中）

**实测（种子库，78% 缩放）**

```
[probe] c4: root world y = 726, children = 6, zoom = 0.78, pan y = 24
[probe] c4: the 7th child: world y = 1258; screen y 1057..1101; canvas 52..732
[probe] c4: a box of the card's size at that y = 2; its title drawn = true
[probe] c4: 自动布局: y 1258 -> 1584 (moved 326); screen y now 1312..1355, inside = false
[probe] c4: the next one: world (352.0,1334.0) -> screen y 1116.5..1160.2, inside = false
```

**两处修正：**

1. **卡片是被画出来的**（`its title drawn = true`，两个同尺寸盒子），只是画在屏幕外。主控说「看不到新卡片」是对的，但原因不是「没画」。
2. **autoLayout 不会把它带进视野，反而更远**：1258 → 1584（+326），屏幕 y 1312，仍在 732 以下。所以「两者算出来的坐标不一致」成立，但**这不是「看不到」的原因**。真正的根因是：**新建之后没有任何 `centerOn`**——`pan`/`zoom`/`fitted` 一个都不动：

```
[probe] w5: ＋节点: pan { 85.000015, 24 } -> { 85.000015, 24 }, zoom 0.78 -> 0.78, fitted true -> true
```

按这个顺序修，才会真的解决「建了找不到」：先 `centerOn`，再谈落位公式。

**连带影响（主控问的两项）**

- **`freeSpot`：不参与 insert，于是新卡片出生就压在别的卡片上。** 这条比落位偏差更硬，因为它直接违反 `docs/plan.md:51`「节点不允许重叠」：

```
[probe] fb: created at world (640,294)
[probe] fb: it is born on top of "画布交互规范" at (640,264)
[probe] fb: the row says (640,294) - unchanged by any collision pass
```

  `insertNodeAt` 直接 `schema.insertNode`，没走 `clearSpot`。对照 `reparent`（`app.zig:544-550`）：它用**同一个**公式，但随后调 `moveNodeTo` → `clearSpot` → `freeSpot`，所以不重叠：

```
[probe] r1: the fixed formula says (640,822); the row says (860,898) = false
[probe] r1: it now overlaps = null
```

  即：同一个公式在两条路径上后果不同，`reparent` 有兜底、`insert` 没有。修 `insert` 时抄 `reparent` 的做法即可。

- **`fitted`：无连带影响。** 新建不改 `fitted`，也不触发重新 fit（`w5`）。`view_canvas.zig:36-47` 的首帧 fit 只在 `fitted == false` 时跑，与新建无关。

**修复难点**
- nanoui **没有** `centerOn` / `scrollIntoView` 给画布用：`ui.scroll`/`setScrollOffset` 只作用于 `scrollY()` 滚动容器，而画布是 app 自己算 `pan + world * zoom`（`app_canvas.zig`）。所以 `centerOn` 得自己写（5 行，主控 `interaction-review.md:170-178` 的草案是对的）。
- 过渡动画用 `ui.motion`（`motion.frame`/`present`，弹簧参数已有 `motion.Spring.snappy`），注意 180ms 后 `!animating`，现有测试的 `t.settle(0.5)` 能等到。
- `div.scrollEdgeFade`（`ui/div.zig:216`）只对滚动容器有效，与画布无关——不要误用。

---

### 条目 5｜整组视图跨项目写坏数据：成立（P0），两半都确认

**代码位置（与判定一致）**
- `src/app.zig:341-351` — 三个字段各取各的「当前」
- `src/store_read.zig:45-82` — `loadGroup` 把整组读进一个 `ProjectDoc`

**5.1 建节点（复现主控的脚本路径）**

双项目库：Atlas(1) 与 Beta(2) 同属组 1，Beta 自带 stages/kinds/一个根。

```
[probe] c5: group open: writer project_id = 1, Beta = 2, doc.projects = 2, nodes = 20
[probe] c5: selected "Beta 根节点" (project 2)
[probe] c5: the row: id=21 project=1 parent=20 stage=1
[probe] c5: its parent's project = 2; cross-project = true
[probe] c5: its stage = "立项" (Atlas's stages[0]); the parent's stage = "构思"
[probe] c5: SQL cross-project rows = 1
```

`select n.id,n.project_id,n.parent_id,p.project_id from nodes n join nodes p on p.id=n.parent_id where p.project_id<>n.project_id` → 1 行。与主控给的 `project_id=2, parent_id=1` 方向相反（谁当父节点取决于选中哪个），但**同一种撕裂**：`project_id` 取 `State` 的旧值、`parent_id` 来自整组文档、`stage_id` 取 `stages[0]`。

**可见性（这里要修正主控一句）**：`interaction-review.md:47` 写「打开 Atlas 单项目视图，也看不到它（`WHERE project_id = 1` 过滤掉了）」——**不准确**。该行 `project_id=1`，会被加载：

```
[probe] c5: in project 1's own view: nodes = 20, the row is loaded = true, drawn = false
[probe] c5: in project 2's view (the parent's): the parent has a child = false
```

它在 Atlas 视图里**被加载但不被绘制**——因为 `treeOrder` 从 `parent_id == null` 的根往下走，而它的父节点属于 Beta 的树。后果与主控描述一致（两边都看不见），但机制不同：不是查询过滤，是**树遍历不到**。这个区别影响修法——「加 `WHERE project_id` 校验」修不了它，必须校验 `parent.project_id == node.project_id`。

**5.2 改阶段（同一个洞的另一半）**

```
[probe] c5b: selection = "Atlas 客户端 1.0" (project 1); Beta = 2
[probe] c5b: doc.stages = 11 rows (Atlas 5 + Beta 6)
[probe] c5b: the inspector shows 9 stage names at once
[probe] w1: a 构思 cell at (24,500) 93x16
[probe] w1: a 构思 cell at (1323,140) 22x15      ← 右栏，x>=1120
[probe] w1: after the click: stage = 6, it belongs to project 2 (Beta = 2) = true
[probe] w1: in project 1's view: stageName() = "" (empty = unknown stage)
[probe] p1: 生命周期 with an Atlas node in Beta's stage 6: its title drawn in the middle column at x = { -1, ... }
[probe] p1: nodes belonging to one of the board's stages = 18 of 19
```

点一下右栏那个 Beta 的「构思」格子（x=1323，位于右栏），Atlas 节点的 `stage_id` 变成 6：
- 右栏阶段名变空（`stageName` 找不到就返回 `""`）；
- 生命周期板上它**完全不被绘制**（中间列 x 全是 -1），19 个节点只画了 18 个；
- 泳道列头仍是 5 个（属于 Atlas），所以它不属于任何一列。

**对照：类型控件是对的**（与主控判断一致）

```
[probe] c5c: doc.kinds = 6 rows, of the selected node's project = 3 (Beta = 2)
[probe] c5c: the 类型 row draws 3 cells for the node's project (3 by default)
```

`view_inspector.zig:88-94` 有 `if (k.project_id != n.project_id ...) continue;`，阶段那处（`:57-61`）没有。

**修复难点**
- 与 nanoui 无关，是状态机 + 数据层。
- 但有个**放大问题**：`view_inspector.zig:57` 是 `var labels: [8][]const u8`，`count = @min(len, labels.len)`。整组 11 个阶段时，第 9 个以后**静默不显示**。所以「按项目过滤」不只是语义修正，也是让控件不越界的前提。
- 数据层兜底是唯一可靠手段：`insertNode` / `updateNode` 前校验 `parent.project_id == node.project_id` 且 `stage.project_id == node.project_id`，否则 `error.CrossProject`。这能同时挡住 5.1 与 5.2，也能挡住将来任何新入口。

---

## 2. 顺带确认

### a) 选中不跟视野 —— 成立

```
[probe] x1: 更新说明: inside before = false, after select = false
[probe] x1: screen y = 1208.6 (canvas y 52.0..732.0), pan { 85.000015, 24 } -> { 85.000015, 24 }, zoom 0.78 -> 0.78
[probe] w4: after the row click: mode = canvas, selection = 18
[probe] w4: pan { 85.000015, 24 } -> { 85.000015, 24 }, zoom 0.78 -> 0.78
[probe] w4: the node's card is on screen = false (screen y 1106, canvas 52..732)
```

产物表点「安装包」→ 切到画布、选中了、**pan/zoom 一位不动**，卡片在 y=1106，屏幕外。
四个调用点（`view_sidebar.zig:171`、`view_assets.zig:62`、`view_assets.zig:167`、`view_timeline.zig:145`）都是裸 `s.select(...)`，`State` 里没有 `centerOn`。

### b) 周刻度糊成一片 —— 成立，但原因要改

```
[probe] x2: week tick labels drawn = 71
[probe] x2: label width = 12.0 pt, smallest gap between two = 6.5 pt
[probe] x2: labels overlap = true
```

71 个标签、每个 12pt 宽、相邻只隔 6.5pt → 必然重叠。
主控说「cell 宽 44px」——44 是 `view_timeline.zig:98` 那个 `ui.div(...).w(44)` 的宽度，但标签是 `absolute().offset(x, 0)` 定位的，**真正决定间距的是 `ppd`（约 6.5pt/天）**，与 44 无关。44 只让相邻 cell 互相压住（无害，因为里面没有可点的东西）。改法不是收 cell，而是「隔几天标一个」或换短标签。

### c) 确认弹层 Esc —— 部分推翻

| 弹层 | Esc 是否关闭 | 证据 |
| --- | --- | --- |
| 删除节点 / 移除附件 | **会关** | `[probe] w3: 删除确认: opened = true, after Escape still open = false, nodes = 19` |
| 新建项目 | **不关** | `[probe] w3: 新建项目: opened = true, after Escape still open = true` |
| 新建项目（点「取消」） | 会关 | `[probe] w3: 新建项目: after 取消 still open = false` |

原因：`view_shell.zig:201` / `:208` 的 `else if (choice == .secondary or c.input.key == .escape)` **确实在**两个删除分支里，而且有效——因为 `keys()` 在 `s.confirm != null` 时先 return，`escape` 没被别处消费掉。
真正没有 Esc 的是 `newProjectModal`（`view_shell.zig:214-231`），它整段不读 `escape`。

所以主控写的「`ui_kit.zig:216-247` 的 `modal` 不处理 escape，`view_shell.zig:193-212` 靠 `c.input.key == .escape` 兜底」→ 前半句对，后半句「兜底」是**有效的**（不是失效）。要修的是「新建项目」那一份，以及把这种「靠调用方各自兜底」的做法收敛到 `kit.modal` / `kit.dialog`。

nanoui 现成能力：`kit.dialog` 自带 `escape` + backdrop 关闭（`src/kit/dialog.zig:76-77`），`kit.popover` 同样（`src/kit/overlay.zig:111`）。`kit.modal` 是本项目自己写的（`ui_kit.zig:216`），加一行 `if (c.shortcut(.{ .key = ui.Shortcut.escape })) return .secondary;` 即可。

### d) 文件视图的「＋ 添加文件」随选中消失 —— 成立，但要说准

`view_assets.zig:124-126` 把按钮包在 `if (s.selection) |id|` 里：

```zig
if (kit.ghostButton(c, "重新同步", 24, true).clicked) app.files.sync(s);
if (s.selection) |id| {
    if (kit.ghostButton(c, "＋ 添加文件", 24, true).clicked) app.files.pick(s, id);
}
```

实测（按 x 坐标区分两个同名按钮：文件栏 x≈1020、右栏 x≈1146）：

```
[probe] o2: entering 文件 (selection 1): ＋添加文件 at x = { 1020, 1146 }
[probe] o2: after Escape (selection null): ＋添加文件 at x = {  }
[probe] o2: the inspector shows its empty state = true
```

按 `Esc` 清掉选中后，**两个都消失**——文件栏那个是被 `if (s.selection)` 门控，右栏那个是因为整个右栏换成了「选一个节点看看」。所以现象成立，但因果链比主控写的多一环：**右栏在无选中时根本没有附件区**，不是「按钮被条件隐藏」。

严重度：P3 合理，但「这一屏唯一能加附件的地方」这句话要改——无选中时**整屏**都没有入口，而且没有任何提示告诉用户「先选一个节点」。改法：按钮常驻 + 无选中时置灰（`kit.ghostButton(..., enabled=false)`，`ui_kit.zig:105-107` 已支持），或点一下用 `kit.tooltip` 说明（`overlay.zig:64`）。

### e) 顶栏项目切换菜单 —— 成立，且比「点了没反应」更硬

主控把这条标成「未经第三轮复核」，我上轮漏写了。现在补上：**逐帧测量 + 变异对照都做了。**

先回答他那个具体问题：**`s.switcher_open` 这个字段不存在**（`grep switcher_open src/` 零命中，那是他提议的修法，不是现状）。现状是 `view_shell.zig:81-84` 的一个函数局部变量：

```zig
var open = false;                                   // ← 每帧重建
if (kit.ghostButton(c, c.print("{s}  ▾", .{name}), 30, true).clicked) open = true;
_ = nanoui.kit.menu(c, "project-switcher", &open, null, items[0..n], .{ ... });
```

所以「下一帧开关是否还活着」只能从**画面**读。而「行数」不能当判据——`motion.present` 的退场动画会继续画 26 帧，两种情况下行数都是 1。**判据只能是 opacity 的走向：活着的状态会升到 1，被重建为 false 的会降到 0。**

```
[probe] l1: frame 0 (the click): rows = 1, opacity = 0.000
[probe] l1: frame 1: rows = 1, opacity = 0.046
[probe] l1: frame 2: rows = 1, opacity = 0.106
[probe] l1: frame 3: rows = 1, opacity = 0.132
[probe] l1: frame 4: rows = 1, opacity = 0.135   ← 峰值，然后掉头
[probe] l1: frame 8: rows = 1, opacity = 0.073
[probe] l1: frame 18: rows = 1, opacity = 0.000  ← 已不可见，仍在“画”
[probe] l1: over 30 frames: drawn 26, peak opacity = 0.135
[probe] l1: does opacity ever reach 0.5? = false
```

**同一个测量，把状态放进 State（主控提的修法）之后：**

```
[probe] l1: frame 2: rows = 1, opacity = 0.152
[probe] l1: frame 4: rows = 1, opacity = 0.419
[probe] l1: frame 8: rows = 1, opacity = 0.818
[probe] l1: frame 18: rows = 1, opacity = 1.000
[probe] l1: frame 30: rows = 1, opacity = 1.000   ← 停住
[probe] l1: over 30 frames: drawn 30, peak opacity = 1.000
[probe] l1: does opacity ever reach 0.5? = true
```

这是这条缺陷的决定性证据：**基线里开关在下一帧就死了**（opacity 开始下降，说明 `show = false`），**State 化后它活着并停在 1.0**。

两处一起改才完整：只把 `open` 持久化、anchor 仍传 `null`，菜单会停在**窗口正中**（实测落点 x 755、y 506，而按钮在 x 26..123、y 18..34）——从「看不见」变成「看得见但跑到屏幕中间」。

快速点十次峰值也只有 0.326（每次都从 0 重新开始淡入），所以“多点几下就出来了”不成立。

**比「点了没反应」更硬的危害：那行看不见的菜单仍然可点。**

这条我上一轮写错过一次，重做后结论不变，但证据换成了干净的三态对照。用 `整组：…` 这一行（它**只**存在于菜单里；按钮自己的文字是项目名，不会混淆）：

```
[probe] j1: open frame: rows = 1
[probe] j1: the row is at x 755..859 y 506..524
[probe] j1: after 1.0s: rows = 0, group_id = null
[probe] j1: C (menu fully gone) click at that spot: group_id = null   ← 对照：没反应
[probe] j1: B: rows right after the click = 1
[probe] j1: B: hitAt the row = false                                  ← 命中表里没有它
[probe] j1: B (ghost, clicked at once): group_id = 1 -> opened = true ← 但点了就生效
[probe] j1: A (never opened) click at that spot: group_id = null       ← 对照：没反应
```

也就是说：点一下顶栏名字 → 屏幕上看不到任何东西 → 用户在「以为没反应」的位置继续点 → **视图被静默切到整组**。

有一个细节值得单记：`hitAt` 返回 `false`，但点击仍然生效——`kit.menu` 的行是在它自己的 popover 里用 `ui.pressable` 算的命中（`menu.zig:131-133`），不经过 `hitAt` 那张表。所以不能靠「`hitAt` 没打到它」来判断安全。

**我上一轮那条证据是错的，已改正。** 原来写的是 `ghost row at .{ x = 27, y = 280 }` 并“切换了项目”——那是**侧栏**的项目行（x<240），不是菜单行。那次实验里 `newProject` 留下的 toast 挡住了顶栏按钮（就是 N1），菜单根本没打开，点击落到了侧栏上。重测必须先让 toast 过期（`advance(3.6)`）或改用不产生 toast 的路径。

主控定的 P2 偏低：按「不可见但可交互」建议定 **P1**。

**证据边界要说准**：这个“可点”是**同一帧内**点中的（`ui.Tester` 逐帧控制），**不是 `--script` 复现出来的**——因为脚本的步骤边界会 `settle(2)`，把 27 帧的退场动画跑完。详见下面的 e-补二。

修复难点：`kit.menu` 的行为是对的（`open` 是调用方持有的开关，`motion.present` 负责淡入淡出）；错在调用方每帧重建开关。改法就是 `view_canvas.zig:483-489` 已经写对的那一套（注释里还记了这个坑）：开关放进 `State`，`anchor` 传按钮的 rect。

### e-补）`at:` 坐标是可用的 —— 主控的归因要推翻

主控把他的复现失败归因为「`--script` 的坐标空间与截图像素不一致」，并把这一条写进了文档文首的方法坑。**这个归因是错的，实测推翻。**

`at:` 与截图像素**是同一空间**：PNG 就是 1440×900（直接读 PNG 头），tester 的 `size` 与 `scale` 也是 1440×900 / 1.0。

```
[probe] v1: tester size = 1440 x 900, scale = 1.00
[probe] v1: context size = 1440 x 900, scale = 1.00
```

而且**精确坐标能点中，偏 15pt 就点不中**（正向对照）：

```
[probe] w1: 生命周期 row at x 22..74 y 105..123; centre (48,114)
[probe] w1: click 15pt above the row: mode = canvas (canvas = missed, as expected)
[probe] w1: click the row's centre: mode = lifecycle (lifecycle = hit)
[probe] w1: the notes field is x 1144..1416 y 347..395
[probe] w1: at 1150,330 (the master's point): focus is text = false
[probe] w1: at the field's centre (1280,371): focus is text = true
```

失败的原因是坐标本身就在控件外：

```
[probe] x1:   x 755..859 y 506..524          ← 菜单行的真实矩形
[probe] x1: master's at:700,470 -> inside the row = false
[probe] x1: master's at:800,480 -> inside the row = false
[probe] x1: deltas: 700 is 55pt left of the row; 470 is 36pt above it
```

备注框同理：它占 `y 347..395`，主控点的 `330` 在框外 17pt。

**结论**：`at:` 可以用，但必须先量控件矩形再点（`t.findText(...)` 拿矩形，或优先用 `click:TEXT`——它自己会取文字矩形的中心）。主控文档里那条「坐标空间不一致」的方法坑建议改成「`at:` 按控件实际矩形命中，估偏 15pt 就失效」。

### e-补二）主控按正确矩形点也不生效 —— 原因是 `settle(2)`

主控反馈：按我测到的 `755..859 / 506..524` 点在 `(800,512)`，**也没进整组视图**。这不是坐标问题，是**脚本的步骤边界**问题。

`tester_script.zig:29`：每一步执行完，**只要它返回 true，就 `t.settle(2)`**。而菜单的退场动画要跑 27 帧（实测），完全在 `settle(2)` 里跑完：

```
[probe] y1: after the button click: rows = 1
[probe] y1: after settle(2) — the step boundary: rows = 0      ← 幽灵行已经没了
[probe] y1: after the second click at 800,512: group_id = null (null = nothing happened)
[probe] y2: right after the button click: rows = 1
[probe] y2: clicking 800,512 with no settle: group_id = 1      ← 中间不 settle，就点中了
[probe] y3: frames until the row is gone = 27
```

所以：**幽灵行可点是真的（同一个帧内点就中），但 `--script` 的两步之间永远插了一个 `settle(2)`，脚本根本到不了那个窗口。** 这就是为什么主控无论用哪个坐标都测不出来。

这条对整个验证方法都重要：

- 任何依赖「上一帧残留状态」的缺陷（幽灵行、淡入中的弹层、退场动画里的可点元素）**用 `--script` 都无法复现**，必须用 `ui.Tester` 直接逐帧控制；
- 反过来，`--script` 能复现的交互，说明它在 settle 之后仍然成立——这反而是个有用的筛选条件。

我在报告里把 e 的“可点”证据来源写清楚：**来自 `ui.Tester` 同一帧内的点击，不是 `--script`**。主控文档里那句「坐标点击在本仓库视为未验证」可以保留，但理由要换成这一条。

另外他报告的另一个陷阱是真的、且值得记：**app 启动时打开的是「最近更新的项目」**（`app.zig:164` + `store_schema.zig:35` 的 `ORDER BY updated_at DESC`）。所以任何项目切换的 A/B，库里的「目标项目」必须比当前项目**更新更早**，否则一启动就在目标上，“切换”根本没发生。

---

## 3. 主控清单外的新发现

### N1（P1）toast 让顶栏与侧栏首行失效 3.2 秒

`view_shell.zig:183`：

```zig
const row_ = ui.div(c).fixed().wFull().itemsCenter().justifyCenter().pt(palette.top_bar_h + 12).occlude();
```

这个 `wFull()` + `pt(64)` + `occlude()` 的盒子覆盖 **y 0..94、x 0..1440**：

```
[probe] t1: occluder x 0..1440, y 0..94
[probe] t3: "＋ 节点" y 18..34 -> under the toast band = true
[probe] t3: "自动布局" y 18..34 -> under the toast band = true
[probe] t3: "适应画布" y 18..34 -> under the toast band = true
[probe] t3: "打开库…" y 18..34 -> under the toast band = true
[probe] t3: "新建项目" y 18..34 -> under the toast band = true
[probe] t3: "画布"（侧栏第一行）y 71..89 -> under the toast band = true
```

而每个动作都会留下一条 3.2 秒的 toast（`view_shell.zig:104-108`）。于是：

```
[probe] x1: click 画布 with a toast up: mode = files     ← 没反应
[probe] x1: the toast lived about 3.2s
[probe] x1: the same click without it: mode = canvas     ← 有反应
[probe] v1: toast up: nodes 19 -> 19
[probe] v1: toast cleared: nodes 19 -> 20
```

**因果证明**：把 `.occlude()` 从那一行删掉，toast 期间点击立刻有效（`x-no-occlude`: `mode = canvas`）。

用户感受是「刚建完项目，接下来三秒顶栏全是死的」，而 toast 自己不可点，没有任何线索。这是全局性的，比单条功能坏掉更容易劝退。
修法：toast 行只做布局，不要 `occlude()`；要挡就只挡 `pill` 那个小盒子（它本来就是独立 div，`view_shell.zig:185-186`）。

**这条会污染其他缺陷的复现，要注意。** 我第一轮测 4.5（顶栏菜单）时就被它骗了一次：`newProject` 留下 toast → toast 挡住顶栏按钮 → 点「▾」根本没打开菜单 → 点击落到了侧栏的项目行上，看起来像「幽灵行可点」。所以：

- 复现任何顶栏交互，先 `advance(3.6)` 等 toast 过期，或改用不产生 toast 的路径（直接调 `s.openGroup()` 而不是点按钮）；
- 反过来，**修 N1 之前不要测顶栏**：修完后同一份脚本的结果会变。

同一个坑也解释了为什么主控的 `nui snapshot --script` 有时「点了没反应」：脚本里上一步产生的 toast 会在下一步盖住顶栏 3.2 秒。

### N2（P1）看不见的焦点吞掉打字 —— 已并入条目 1

见条目 1 末尾 `g1`：屏幕外有焦点，`typeText` + Enter 会静默改标题。

### N3（P2）`view_inspector.zig:57` 的 `labels: [8]` 静默截断

```zig
var labels: [8][]const u8 = undefined;
const count = @min(s.doc.stages.items.len, labels.len);
```

整组视图 11 个阶段 → 右栏只画前 8 个，其中 5 个属于 Atlas、3 个属于 Beta，Beta 剩下的 3 个**静默消失**，没有任何提示：

```
[probe] i1: doc.stages = 11 (Atlas 5 + Beta 6)
[probe] i1: the first 8 stages are 5 from the node's project, 3 from Beta
[probe] i1: the inspector draws 8 stage cells
```

用户以为项目只有这几个阶段。`model.default_stages` 已经是 6 个，加上自定义阶段很容易越过 8。修法：过滤到当前项目（阶段 ≤ 6 个）后这个上限自然够用，但仍建议在 `count == labels.len` 时给出「还有 N 个」的提示。

### N4（P2）`Ctrl+Enter` 在打字时也会建节点

`view_shell.zig:122-128`：

```zig
fn keys(s: *State, c: *ui.Context) void {
    if (s.confirm != null or s.renaming != null) return;
    if (c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) {   // ← 在焦点检查之前
        s.createChild();
        return;
    }
    if (c.focus != 0) return;                                        // ← 焦点检查在后面
```

于是在任何输入框里打字时按 `Ctrl+Enter` 都会建一个子节点：

```
[probe] k1: title field focused = true, renaming = null
[probe] k1: Ctrl+Enter with the title field focused: nodes 19 -> 20
[probe] k2: notes focused = true, is text = true
[probe] k2: Ctrl+Enter in the notes area: nodes 19 -> 20
```

备注框里写东西时按 Ctrl+Enter 就凭空多出一个节点，且新建的节点立刻进入重命名态（叠加条目 1）。
弹层打开时反而安全（`confirm != null` 先 return，实测 `nodes 20 -> 20`）。
修法：把 `Ctrl+Enter` 的判断移到 `if (c.focus != 0) return;` 之后。这一条与条目 1 的修法相互依赖——先移，再删 `renaming` 守卫，顺序反了会让情况变糟。

**为什么你跑 `key:ctrl+enter` 得到 `no picture`：那一步本身就是错的。**
`tester_script.zig:82-83` 的 `key:` 只接受**单个** `Key` 枚举名（`stringToEnum(Key, arg) orelse return error.UnknownKey`），组合键要用 `chord:`（`:98-100`，`Shortcut.parse`）：

```
[probe] m2: chord:ctrl+enter parses = true
[probe] m2: chord:ctrl+enter is ctrl+enter = .{ .key = 13, .cmd = false, .ctrl = true, .alt = false, .shift = false }
```

所以 `--script "...;key:ctrl+enter"` 会以 `UnknownKey` 整条中止，快照自然没有画面。换成 `chord:ctrl+enter` 就能复现。

**你原脚本的完整复现**（`click:存储层; click:＋ 节点; type:abc; key:enter`），从库里读回：

```
[probe] n2: the file's newest title = "新节点abc" (len 12)
[probe] n2: it ends in "abc" = true
[probe] n2: text fields on the frame = 6; focus_is_text = false
[probe] n2: its card's screen y = 717 (canvas 52..732) -> visible = false
```

与你的隔离库结果完全一致（`title='新节点abc'`）。注：这一路没经过「文件视图」，所以 `focus_is_text = false` 是**预期**的（字段画在画布上、确实在收键盘）；六个字段都是右栏的，卡片里那个可见输入框不在其中——「字进去了但看不见输入框」就是这么来的。

你那张 `07-files-view-keyboard-trap.png` 对应的路径（先切到文件视图）我也测了，那里是 `focus = 0`：字段根本没被画，`want_focus` 一直挂着（`[probe] p3: rename_buf = "新节点", want_focus = true`），回到画布才取到焦点（`[probe] p3: back on the canvas: ... focus = 7466807044103474109`）。两条路径的差别只在「焦点什么时候拿到」，结果都是「看不见的字段在收键盘」。

### N5（P3）输入框里按 Esc 只退出焦点，不清选中

```
[probe] k2: Escape in a focused field: focus = 0, selection = 8
```

`Escape` 的处理在 `if (c.focus != 0) return;` 之后，所以第一下只退焦点、第二下才清选中。这是合理设计（两级取消），但如果要「Esc 永远能退出当前态」，需要改成先读键再判焦点。主控的 `interaction-review.md:140` 提的「Escape 永远有效」需要这一处配合。

---

## 4. 修复难点汇总（按 nanoui 能力）

| 需要的能力 | nanoui 是否有 | 说明 |
| --- | --- | --- |
| 把输入焦点交给某个字段 | **有，但有前提** `TextBuffer.focus()` | 只在字段被绘制的那一帧生效（`ui/textfield.zig:338`）。**不能**用于「跨视图稍后聚焦」——这正是条目 1 的根因 |
| 判断「现在有没有输入框在收键盘」 | **有** `c.focus != 0` / `c.focus_is_text` | 这就是 `keys()` 里已有的那条检查；`Ctrl+Enter` 被放在它前面是 bug（N4） |
| 弹层自带 Esc / 点外部关闭 | **有** `kit.dialog`（`kit/dialog.zig:76-77`）、`kit.popover`（`kit/overlay.zig:111`） | 「新建项目」与「新建项目组」都该换成 `kit.dialog` |
| 悬停提示（解释按钮为何不可用） | **有** `kit.tooltip` / `overlay.tooltip`（`overlay.zig:64`） | 0.5s 后出现，锚在 trigger 上；适合「整组视图是只读的」这类说明 |
| 过渡动画 | **有** `ui.motion`（`frame`/`present`/弹簧） | `centerOn` 的 180ms 过渡；空闲后 `!animating` 可被现有 `t.settle` 等到 |
| 按钮置灰 | **有** `kit.ghostButton(..., enabled=false)`（`ui_kit.zig:105-107`） | 会同时把 `clicked` 置 false，适合锁死整组写入口 |
| 命令面板 | **有** `kit.picker`（`kit/picker.zig`） | 不在本轮范围 |
| 画布「把节点带到中心」 | **没有** | 画布是 app 自己算 `pan + world * zoom`；`ui.scroll` / `setScrollOffset` 只作用于 `scrollY()` 容器。必须自己写 `centerOn` |
| 滚动容器边缘渐隐 | **有** `div.scrollEdgeFade`（`ui/div.zig:216`） | 只对滚动容器有效，与画布无关；适合大纲那条残影 |
| `ui.key` 当键盘用 | **不是** | 只是稳定 id（`docs/ui-contract.md:151` 已记）。判键一律读 `c.input.key` / `c.shortcut` |

---

## 5. 判定与落地顺序（我的建议）

**必须先修（数据完整性）**

1. **条目 5**：`insertNodeAt` 从父节点推导 `project_id`/`stage_id`；`insertNode`/`updateNode` 加 `CrossProject` 校验；整组视图关掉写入口。**先止血再加校验**，因为校验会让现有入口直接失败。
2. **条目 3**：`stages[0]` 换成「父节点的阶段，否则该项目第一个 `is_done = false` 的阶段」。它和条目 5 是同一行代码，一起改。

**紧接着（功能实际不可用）**

3. **条目 1**：非画布视图不设 `renaming`；`keys()` 去掉 `or s.renaming != null`。两行——**但先把 `Ctrl+Enter` 移到焦点检查之后**（N4），否则删守卫会让「重命名时按 Ctrl+Enter」也建节点。
4. **条目 2**：换成 `kit.dialog`。
5. **N1**：toast 行去掉 `occlude()`。一行，影响面最大。**先修这条**，否则后面测顶栏会被它干扰。
6. **e（顶栏菜单）**：开关放进 `State`（新建一个 `switcher_open`，不要复用 `s.menu.open`——那个字段被画布右键菜单的 `closeMenu()` 占用）、`anchor` 传按钮 rect。两处必须一起改——只持久化开关会让菜单跳到窗口正中。而且它不只是「看不见」，是「看不见但能点」。

**然后（手感）**

7. **条目 4**：`centerOn` + 落位改用 `freeSpot`（抄 `reparent`）。
8. **a / b / c / d**：`centerOn` 接四个调用点、周刻度隔天标、`kit.modal` 读 Esc、无选中时附件按钮常驻并置灰。
9. **N3 / N4 / N5**：阶段控件按项目过滤（顺便解开 `[8]` 截断）、`Ctrl+Enter` 移到焦点检查后、Esc 的两级取消。

**建议补的回归测试（现有 86 项一条都不覆盖）**

- `文件视图点＋节点 → Delete 必须弹确认`（条目 1）
- `整组视图下新建节点，其 project_id 与 parent 的 project_id 相同`（条目 5.1）
- `整组视图下把节点改到别的项目的阶段被拒绝`（条目 5.2）
- `点顶栏项目名后，菜单在下一帧仍可见且 opacity > 0.5`（e）——只断言「可见」会漏掉现在这种 13.5% 的假可见，因为退场动画也会画 26 帧
- `toast 期间点顶栏「＋节点」仍生效`（N1）
- `备注框里按 Ctrl+Enter 不建节点`（N4）

---

## 6. 探针与复现

```
.agentcache/audit/probe3/          src/ 的逐字节副本（SHA-256 核对）+ 探针
  src/probe3.zig   条目 1/2/3/4/5 与 3 条顺带观察的主测量（含逐帧菜单追踪）
  src/probe4.zig   阶段语义、组视图归属、折叠父节点下的重命名
  src/probe5.zig   双项目库：条目 5 两半 + 类型控件对照
  src/probe6..9    阶段语义、toast 遮挡带、重命名守卫的因果验证（含变异）
  src/probe10.zig  右栏阶段控件（用户点击路径）、泳道落列、Esc 归属
  src/probe11.zig  孤儿节点是否在任何泳道（按绘制坐标判定）
  src/probe12/13   重命名态下滚轮/拖拽/点击的行为
  src/probe14.zig  幽灵焦点吞打字、残留 new_buf 建组
  src/probe15.zig  reparent 是否复用同一公式（它经过 freeSpot，不重叠）
  src/probe17/18   Ctrl+Enter 在输入框/弹层后的行为（N4、N5）
  src/probe19.zig  文件视图「＋添加文件」随选中消失（d，主控自查项）
  src/probe21.zig  N4 按主控原脚本复现 + chord/key 语法差异
  src/probe23.zig  顶栏菜单逐帧 + 变异对照（e）
  src/probe27.zig  幽灵行三态对照（从未打开 / 幽灵帧 / 完全关闭）
  src/probe29.zig  用 opacity 走向判定「下一帧状态是否存活」+ State 化变异
  src/probe30/31   `at:` 坐标空间的正向对照（精确能中、偏 15pt 不中）
  src/probe32.zig  主控两个菜单坐标相对真实行的偏差
  ..\*.py          每条判定的运行器 + 变异测试（probeN.py 对应 probeN.zig）
```

重跑：

```powershell
cd D:\dev\myproj\.agentcache\audit\probe3
$env:LOCALAPPDATA="D:\dev\myproj\.agentcache\audit\appdata3"   # 探针库全在临时目录
$env:ZIG_GLOBAL_CACHE_DIR="C:\Users\admin\AppData\Local\zig"
# src/tests.zig 现在是项目原样的入口；要跑探针，临时换成只 import 探针的版本
zig build test -Dportable=true --cache-dir .zig-cache-a --summary all

cd ..
python mutate_interaction.py   # 条目 1/2 的变异（修好则探针翻面）
python c5c4.py                 # 条目 5 两半（生成 probe5.zig）
python probe7.py               # toast 遮挡 + 重命名守卫的变异
```

`src/` 未被修改：复核前后逐文件比对，正文逐字节一致（`view_shell.zig` / `view_sidebar.zig` / `view_canvas.zig` 的副本仅换行符不同）。
真实库 `%LOCALAPPDATA%\ProjDesk\projects.db` 复核前后：19 节点 / 1 项目 / 1 组（只读查询）。
