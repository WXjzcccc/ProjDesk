# 审计与交互评审的落实记录

对象：`docs/audit.md`、`docs/audit-round2.md`、`docs/audit-round3.md`、`docs/interaction-review.md`。
执行：@master 直接改代码，@developer 先在 schema v3 与类型自定义上落过一轮；每条修复都配一条回归测试，
关键几条另做**变异测试**（把修复改回 bug，看测试是否变红），结果记在「变异」列。

门禁：`nui check --lines` EXIT=0；`nui test` 94 项全绿；`nui test --portable` EXIT=0；
`%LOCALAPPDATA%\ProjDesk\cache` 目录数测试前后 1 → 1。

---

## 一、阻塞与高危（数据完整性）

| # | 问题 | 改法 | 测试 | 变异 |
| --- | --- | --- | --- | --- |
| P0 条目 5 | 整组视图下新建节点把 `project_id`（旧 State）、`parent_id`（另一项目的节点）、`stage_id`（`stages[0]`，又一个项目）拼成一行跨项目节点，任何视图都画不出来 | ① `insertNodeAt` 的 `project_id`/`stage_id` **从父节点推导**；② 整组视图下所有结构性写入口关闭（命令层 `readOnly()` + 顶栏置灰 + 右键项 disabled + 画布不拖不连线 + 右栏换成说明）；③ 数据层兜底 `checkSameProject`：父子不同项目、或阶段不属于该节点项目 → `error.CrossProject` | `canvas: a group's view refuses structural writes`、`canvas: a group's node keeps its own project's stage` | KILLED（去掉 `readOnly()` 守卫 / 去掉 `checkSameProject` 均变红） |
| P0 条目 5.2 | 整组视图里右栏阶段控件把两个项目的阶段并成一个控件，点一下把节点改到别的项目的阶段 | `view_inspector.stageField` 改用 `doc.stagesOf(n.project_id, …)` 只列本项目阶段；`Stage` 增加 `project_id` 以便过滤 | 同上一行 | KILLED |
| P1 条目 3 | 新节点阶段永远 `stages[0]`，而 demo 它是 `is_done = true` → 出生即「已完成」，永不逾期 | `insertNodeAt`：子节点继承父节点阶段；根节点取 `doc.activeStageId(pid)`＝该项目**第一个未完成**阶段，退化为第一个阶段 | `canvas: a new child starts in its parent's stage, not the project's first`（含根节点分支） | KILLED（`activeStageId` 改回「取第一个」变红） |
| 第二轮 N1 | `tests_layout.zig` 从未被导入，9 条几何测试从不执行 | `src/tests.zig` 补 `_ = @import("tests_layout.zig");` | 测试数 62 → 71（现在 94），几何测试逐条可见 | — |
| 第二轮 N2 | `openDb` 只看「有没有 `meta` 表」，恰好有 `meta` 表的外来库会被写入 8 张表 | 判据改成 `versionOf` 三态：无 `meta` → null（新库）、有 `meta` 无版本号 → 0（外来，拒绝）、有版本号 → 迁移 | `app: 打开库 refuses a file that has a meta table of its own`、`attachments: a library with a meta table of its own has no version` | KILLED（去掉 0 判断后 toast 变「已打开项目库」） |
| 第二轮 N3 | `unpack` 的「同名同大小就不动」让同长度改写被静默覆盖 | `freeName` 改成**读出字节比较**，不同就写 `x (2).ext` | `attachments: unpacking does not overwrite a same-length rewrite` | — |
| 第二轮 N4 | `restore` 只在目录完全为空时解包，半途失败永远补不齐 | 新增 `Cache.restoreMissing`：逐条判断，缺的补上，已有的不碰；`open` 只在条目缺失时调用 | `attachments: restoreMissing fills in what an interrupted unpack left out` | — |
| 第二轮 B2 盲点 | 原测试只开一个连接，而 `close_v2` 是最后一个关闭时 SQLite 自己会 checkpoint → 删掉 `checkpoint()` 仍通过 | 新增**双连接**测试：开 A、写、开 B、**关 A**（不是最后关闭）、拷 `.db`、副本开库 | `store: a checkpoint while another connection is open still copies whole` | KILLED（删 `self.checkpoint()` → 副本 `error.Sqlite`，正是原始症状） |

---

## 二、P1：功能实际不可用

| # | 问题 | 改法 | 测试 | 变异 |
| --- | --- | --- | --- | --- |
| N1 | toast 的 `wFull + fixed + occlude` 覆盖整条顶栏 3.2 秒，期间 5 个按钮与侧栏首行全死 | 遮挡只留给 `pill` 那个小盒子，外圈行只做布局 | `canvas: a toast does not lock the top bar`（toast 存活时点「＋ 节点」仍生效） | KILLED（把 `.occlude()` 加回外圈行，测试立刻变红：94 项里 1 fail） |
| 条目 1 | 非画布视图「＋ 节点」把 `renaming` 设在一个没被绘制的字段上：键盘全锁死；切回画布后焦点被幽灵字段吃掉，敲字静默改标题 | ① 只在 `mode == .canvas` 时进入重命名；② `keys()` 去掉 `or s.renaming != null`（焦点检查已足够） | `canvas: a node made from another view never holds the keyboard` | KILLED |
| N4 | 备注/标题框里按 `Ctrl+Enter` 也建节点 | `Ctrl+Enter` 移到 `if (c.focus != 0) return;` **之后** | `canvas: Ctrl+Return in a field does not add a node` | KILLED |
| 条目 2 | 「＋ 项目组」旁边没有输入框，却拿「新建项目」弹层残留的 `new_buf` 建组 | 换成 `Confirm.new_group` / `Confirm.group` 弹层 + 独立 `group_buf`（与 `new_buf` 彻底分开）；顺带补 `renameGroup` / `deleteGroup` 入口（侧栏组行的 `⋯`） | 手动验（弹层、改名、删除） | — |
| 条目 e | 顶栏项目切换菜单的 `open` 是每帧重建的局部量 → 淡出弧线峰值 13.5%，**不可见但仍可点**；`anchor = null` 时菜单落在窗口正中 | `State.switcher_open` 持久化 + `anchor` 传按钮自己的 rect | `canvas: the project switcher menu stays up after the click` | KILLED（改回局部 `open` 变红） |

---

## 三、P2：手感

| # | 问题 | 改法 |
| --- | --- | --- |
| 条目 4 | 新节点落在视野外；且不经 `freeSpot`，出生即压住别的卡片 | `insertNodeAt` 走 `clearSpot`；新建后 `centerOn`（新增 `State.centerOn`）；父节点折叠时自动展开 |
| 顺带 a | 大纲/产物表/文件表/时间轴选中后画布不动 | `centerOn` 接到四处调用点（只在画布视图下生效） |
| 顺带 b | 周视图 71 个标签 6.5pt 间距糊成灰带 | 步长按「目标 34pt 间距 / 每天像素」推导，周视图逐日、月视图按 7 的倍数；周视图标签改为日期（月首 `M/d`，其余只写日） |
| 顺带 c | 「新建项目」弹层 Esc 不关 | `kit.modal` 自己读 Esc；两个自绘弹层也各加一行 Esc 处理 |
| 顺带 d | 无选中时整屏没有「＋ 添加文件」入口 | 按钮常驻，无选中时置灰并显示「先选一个节点」 |
| N3 阶段截断 | 右栏阶段控件 `[8]` 静默截断 | 按项目过滤后自然够用，上限提到 16，超出时提示「还有更多阶段」 |
| 4.4.2 | `Delete` 在任何视图都删节点 | 只在 `.canvas` / `.lifecycle` 生效；表格视图不响应 |
| 4.6 | 缩放控件压住卡片；大纲底部半行残影；11px `muted` 对比度不足 | 缩放条加实底圆角板（`.bg(palette.canvas).occlude()`）；大纲加 `scrollEdgeFade(16)`；`muted` `#7A8296 → #8B93A7`、逾期文字改 `danger_text #F0666A` |
| 4.4.3 | 无边框输入框聚焦时没有信号 | 标题框与备注框聚焦时描 `accent` 边 |
| P3 大纲截断 | 硬截断 400 行且无提示 | 上限提到 2000（画布本身就不再是几千节点的设计，但不再静默丢行） |

---

## 四、这一轮（用户反馈的四项）

| # | 问题 | 根因 | 改法 | 测试 |
| --- | --- | --- | --- | --- |
| 1 | **右键菜单的选项点了没反应** | 画布的 `handleInput` 每帧先处理指针，任何一次左键按下都会走 `press()`，而 `press()` 一进来就 `closeMenu()` —— 菜单在它自己的行收到点击之前就被画布关掉了。`kit.menu` 本身没问题 | `handleInput` 在菜单/切换器/搜索任意一个打开时**完全不处理指针**；关菜单交给弹层自己的“点外面关闭” | `canvas: a menu row acts on the card the menu was opened on`（点「新建子节点」「折叠子树」「复制标题」三条真点行）、`canvas: a click outside the menu closes it and touches nothing` |
| 2 | **新建项目时不能选组** | 弹层只有名称一个字段 | 弹层加「所属项目组」分段（不归组 / 每个组），`newProjectIn(name, group)` 建完直接归组 | `canvas: a new project can join a group from its dialog` |
| 3 | **无边框 + 自绘窗口控件** | 原来是系统标题栏 | `.title_bar = .hidden`（保留 `decorations`，于是缩放框、DWM 阴影、Win11 圆角与吸附都还在）+ 新建 `view_chrome.zig` 画标题栏：`window_drag` 整条可拖、最大化按钮用 `window_maximize` 拿系统吸附、三个按钮调 `Window.close/minimize/zoom` | `tests_chrome.zig` 4 项（开发员 @developer 交付，我复核并跑过变异） |
| 4 | **按文档要求改进** | — | 见下一节 | 见下一节 |
| 5 | （自查）**「项目设置」弹层挤成一行** | `defer box.end()` 在 `panel` 里开、在函数末尾才关，于是之后的所有盒子都成了它的子节点、被塞进一个 `row()` | 每个盒子单独用 `{ }` 作用域，`defer` 随作用域关 | `canvas: the project dialog stacks its parts instead of running them on one row`（断言「目标」在标题下方、「删除项目」在「目标」下方） |

## 五、本轮补上的文档缺口（`interaction-review.md` 第六节）

- **产物显示它在哪里**：行里加链接（路径只显示文件名，URL 显示域名），悬停出「打开」（`nanoui.shell.openPath`）。之前只是一张勾选清单。
- **优先级不再只在右栏**：卡片标题前加标记——高=实心暖色点，低=空心点，中不画（默认值，满屏小点就是噪声）。
- **项目可改名、可写目标、可删除**：侧栏项目行的 `⋯` 打开「项目设置」（名称、目标、删除项目），删除走确认弹层，删掉当前项目时会切到剩下的第一个项目。
- **快捷键搜索**：`Ctrl+K` / `⌘K` 打开快速跳转——输入片段过滤节点标题，回车或点行选中并把卡片带到画布中央。
- **`nui snapshot --script` 不再写真实库**：`PROJDESK_DB` / `PROJDESK_CACHE` 两个环境变量可指向隔离目录（`main.zig` 从 `nanoui.Init.environ_map` 读，交给已经支持 override 的 `State.initAt`）。
  已验证：带 `click:＋ 节点;type:隔离测试` 的快照跑完后，隔离库 `p.db` 里有 20 个节点（种子 19 + 新建 1），真实库 `%LOCALAPPDATA%\ProjDesk\projects.db` 的修改时间**未变**。

## 六、仍未做（有意留下）

- **撤销**：删除仍是硬删（有确认弹层）。真正的撤销要重建整棵子树（新 id、新产物、新附件），不是一次小改；文档里也只要求“至少一次 toast 撤销”。留作下一轮。
- **产物按优先级/状态排序**、**命令面板的“运行命令”部分**（只能跳节点，不能建节点/切视图）。
- 大纲长列表的虚拟化（上限提到 2000 行，超过仍不画）。

---

## 七、没做的（更早记录，保留）

- **N5（输入框里 Esc 只退焦点）**：两级取消是合理设计，保留。

---

## 八、这轮新增/移动的文件

| 文件 | 说明 |
| --- | --- |
| `src/app_nodes.zig` | 新：节点的全部写命令（改名/删除/类型/阶段/优先级/日期/备注/移动/折叠/改父/防重叠），从 `app.zig` 拆出 |
| `src/app_groups.zig` | 类型与项目组命令 |
| `src/app_library.zig` | 打开库/新建项目/项目改名与删除/文件对话框 |
| `src/app.zig` | 状态机、加载、选中、居中、只读判定、菜单与搜索的开关字段 |
| `src/store_schema.zig` | `checkSameProject`（`CrossProject`） |
| `src/model.zig` | `Stage.project_id`、`activeStageId`、`stagesOf` |
| `src/view_chrome.zig` | 新：自绘窗口标题栏（无边框窗口的三个按钮与拖动区） |
| `src/view_search.zig` | 新：`Ctrl+K` 快速跳转 |
| `src/view_shell.zig` | toast 遮挡、快捷键顺序、任务分流、项目切换菜单、项目/组设置弹层、搜索挂载 |
| `src/view_inspector.zig` | 整组只读说明、阶段按项目过滤、聚焦描边、产物链接与「打开」 |
| `src/view_sidebar.zig` | 组与项目的 `⋯` 入口（改名/删除/目标）、大纲跟随视野 + 边缘渐隐 |
| `src/view_timeline.zig` | 刻度步长与标签 |
| `src/view_canvas.zig` | 整组只读的交互拒绝、菜单期间不吃指针、优先级标记、缩放条底板 |
| `src/view_assets.zig` | 「＋ 添加文件」常驻 |
| `src/palette.zig` | `muted` 提亮、`danger_text`、标题栏高度 |
| `src/tests_actions.zig` | 新：菜单/组/项目/搜索/防重叠等交互测试（从 `tests_canvas` 分出） |
| `src/tests_chrome.zig` | 新：标题栏与窗口控件测试 |