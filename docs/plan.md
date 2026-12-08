# ProjDesk · 本地项目管理台（nanoui / Zig 0.17）

一份本地优先、单文件可携带的项目管理工具：以思维导图节点为骨架，把生命周期、
日程、产物、关联文件四个维度挂在同一棵树上。

## 已定产品决策（用户确认）

| 维度 | 决定 |
| --- | --- |
| 画布 | 完整可编辑：拖动节点、拉线建父子、折叠子树、滚轮缩放、空白拖动平移、双击改名 |
| 数据 | SQLite 单库（一个 `.db` 存多个项目），默认 `%LOCALAPPDATA%\ProjDesk\projects.db`，可另开/新建 |
| 关联文件 | 打包为 tar.gz 存进库（BLOB），文件改动后自动重打包；包内文件可解出并用系统程序打开 |
| 日程 | 起止日期 + 底部时间轴（周/月刻度条带，点选联动画布） |
| 界面 | 中文、深色、信息密度偏高的工具型界面 |

## 界面结构

```
┌──────────────────────────────────────────────────────────────┐
│ 顶栏：库 · 组/项目切换 · 保存状态 · 新建节点 / 自动布局 / 适应画布 │
├──────────┬───────────────────────────────────┬───────────────┤
│ 左栏      │ 主视图                             │ 详情 Inspector │
│ 项目/组   │ 画布 / 生命周期 / 产物 / 文件        │ 标题 类型 阶段  │
│ 视图切换  │                                   │ 起止 备注       │
│ 阶段进度  │                                   │ 产物 附件       │
├──────────┴───────────────────────────────────┴───────────────┤
│ 时间轴：周 / 月刻度，节点条带，今天竖线，可折叠                  │
└──────────────────────────────────────────────────────────────┘
```

### 项目与项目组（第二轮需求）

- 库里有**项目组**与**项目**两层：项目可属于某个组，也可以不属于任何组。
- 顶栏的项目选择器列出「组 → 组内项目」，切换项目即换画布；另有一个「查看整组」项。
- 查看整组时，组内所有项目的根节点**同屏**出现在一张画布上（多个根节点），可以点选、拖动、缩放；
  **不**允许跨项目改父子，也不做跨项目连线（组视图是只读结构，改结构请进入具体项目）。
- 组内节点的阶段、类型仍来自各自项目，因此同一画布上可能同时出现不同项目的阶段色。

### 自定义阶段与类型（第二轮需求）

- 阶段与节点类型都是**每个项目自己的行**，可在详情栏里编辑：增删、改名、改色、调序。
- 删除一个类型时必须指定「改挂到哪个类型」，节点不会丢；删除阶段时同理。
- 新建项目自动带默认三档类型（里程碑 / 分组 / 任务）与六个默认阶段。

### 画布交互（第二轮需求）

- **右键节点**打开上下文菜单：新建子节点、新建兄弟节点、重命名、复制标题、推进阶段、
  折叠/展开子树、改类型（子菜单）、删除。
- **子节点数与折叠按钮在卡片右侧**：`−3` / `+3` 气泡，点一下折叠或展开。
- **拉线改父子的手柄在卡片左侧**：选中后左边缘出现圆点，从它拖到另一张卡即改父。
- **节点不允许重叠**：拖动松手时若与其它卡片相交，自动推开到最近的空位；自动布局也保证不重叠。
- 其余不变：拖动移动、空白拖动平移、滚轮平移、Ctrl+滚轮以指针为锚点缩放、双击改名。


## 数据模型（SQLite，schema v3）

```sql
meta(key TEXT PRIMARY KEY, value TEXT)                    -- schema_version
groups(id INTEGER PRIMARY KEY, name TEXT, ord INT)         -- 项目组
projects(id INTEGER PRIMARY KEY, name TEXT, goal TEXT,
         created_at TEXT, updated_at TEXT, group_id INT NULL REFERENCES groups(id) ON DELETE SET NULL)
kinds(id INTEGER PRIMARY KEY, project_id INT, name TEXT, color TEXT, ord INT)   -- 每项目可自定义的类型
stages(id INTEGER PRIMARY KEY, project_id INT, name TEXT, ord INT, color TEXT, is_done INT)
nodes(id INTEGER PRIMARY KEY, project_id INT, parent_id INT, title TEXT, kind_id INT,
      stage_id INT, prio INT, start_at TEXT, due_at TEXT, notes TEXT,
      x REAL, y REAL, collapsed INT, ord INT, updated_at TEXT)
edges(id INTEGER PRIMARY KEY, project_id INT, from_node INT, to_node INT, label TEXT)  -- 跨分支依赖
artifacts(id INTEGER PRIMARY KEY, node_id INT, title TEXT, kind TEXT, uri TEXT, state TEXT, updated_at TEXT)
files(id INTEGER PRIMARY KEY, project_id INT, node_id INT, name TEXT, entry TEXT, size INT,
      mtime INT, digest INT, added_at TEXT)
packages(project_id INTEGER PRIMARY KEY, blob BLOB, built_at TEXT)  -- 该项目全部附件的 tar.gz
```

- 树骨架用 `nodes.parent_id`；`edges` 只放跨分支依赖（画布上虚线）。
- `nodes.id` / `stages.id` / `kinds.id` 是**全局唯一**主键（不是每项目自增），所以一组里多个项目的节点
  可以同时装进一个 `ProjectDoc` 而不会撞 id —— 组视图「多个根节点同屏」靠的就是这一点。
- 阶段与类型都是项目级可编辑的行，默认：阶段 `构思 / 计划 / 执行 / 验收 / 完成 / 归档`（`is_done` 用于进度）、
  类型 `里程碑 / 分组 / 任务`。
- 删除节点级联删除子节点、产物、文件条目；`foreign_keys=ON` + `journal_mode=WAL`。
- 所有写入走同一份 `Store` 连接，主线程执行（毫秒级，不引后台线程）。
- 迁移：**先读版本再建表**，DDL 与版本号同一事务；更高版本的库直接拒绝、不写任何东西。

## 附件包（tar.gz）

- `packages.blob` 是该项目所有附件的 tar.gz，单库即可携带全部文件。
- 工作副本目录：`%LOCALAPPDATA%\ProjDesk\cache\<db 指纹>\<project_id>\`（打开项目时若缺失则解包）。
- 操作：添加（选择文件 → 复制进工作副本 → 重打包）、打开（确保解包 → 系统默认程序）、显示（explorer `/select`）、移除、重新同步（比对 `mtime`+`size`，变了就重打包）。
- 打包/解包全部用 `std.tar` + `std.compress.flate`，内存流；单包上限 256 MB，超出提示。

## 模块划分（每文件 ≤600 行，`nui check --lines` 强制）

```
src/main.zig              窗口与启动（保持模板形状）
src/app.zig               State、命令、主布局与视图分发
src/app_canvas.zig        取景与缩放（首帧可读 vs 适应画布）
src/app_files.zig         产物与附件命令
src/model.zig             Node/Stage/NodeKind/Group/Artifact/FileRef、树辅助、日期
src/store.zig             winsqlite3.dll 动态加载 + 语句封装
src/store_migrate.zig     建表与版本迁移（先读版本再建表）
src/store_schema.zig      各表 CRUD + 加载项目/组
src/seed.zig              示例项目种子
src/archive.zig           tar.gz 打包解包、工作副本、同步
src/canvas_layout.zig     自动布局（含防重叠）、命中测试、坐标/缩放数学、连线采样
src/view_shell.zig        顶栏、三栏分发、时间轴挂载、弹层与键盘
src/view_canvas.zig       画布绘制与全部指针交互（含右键菜单）
src/view_sidebar.zig      项目/组切换、视图切换、阶段进度、大纲
src/view_inspector.zig    右栏：字段编辑、类型/阶段编辑、产物与附件
src/view_timeline.zig     底部时间轴
src/view_lifecycle.zig    阶段泳道看板
src/view_assets.zig       产物表 + 附件包清单
src/ui_kit.zig            日期输入、徽章、色条、空态、确认弹层、菜单等小件
src/tests_*.zig           数据层 / 几何 / 画布 / 视图 / 端到端测试
```

## 交互细节（画布）

- 缩放：`scale = clamp(0.35, 2.5)`，滚轮/捏合以指针为锚点；`+`/`-`/`0`（适应）。
- 平移：空白处按住拖动；中键拖动始终平移。
- 节点：单击选中，双击进入标题编辑，拖动改 `x/y`（按住 4px 阈值后才算拖动，避免误触）。
- 改父子：从卡片**左侧**手柄拖到目标节点松开（右侧留给折叠气泡）；目标不能是自己的子孙。
- 折叠：卡片**右侧**气泡显示子节点数（`−3` 展开态 / `+3` 折叠态），点一下切换。
- 右键：卡片上右键打开上下文菜单（新建子/兄弟、重命名、复制标题、推进阶段、折叠、改类型、删除）。
- 不重叠：拖动松手时若与其它卡片相交，自动推到最近空位；自动布局也保证不重叠。
- Esc 取消当前拖动/重命名。
- 自动布局：横向树布局（根在左，子节点向右展开，兄弟纵向分布），带 0.25s 弹簧动画。
- 键盘：`Delete` 删除选中节点（确认）、`Ctrl+Enter` 建子节点、`Enter` 建兄弟节点、方向键在树中移动选择。

## 验收标准

1. `nui check --lines` 通过（fmt + ≤600 行 + 构建 + 离屏测试）。
2. `nui test` 全绿，覆盖：Store CRUD 与迁移幂等、schema v2→v3 迁移、项目组增删与归组、加载整组多根、
   自定义类型增删改与 fallback、附件打包/更新/删除、画布选中/拖动/缩放/折叠/改父/右键菜单/不重叠、
   详情编辑回写、时间轴点选、端到端重开。
3. `nui snapshot` 出的 PNG 目视检查：深色界面、节点卡片、连线、右侧详情、底部时间轴都真实可见，
   不重叠、不缺字、按钮组文字居中。
4. 空闲时不掉帧：`t.settle()` 后 `!t.ctx.animating` 且 `t.ctx.frame_in == null`（有动画的断言在动画结束后）。
5. 中文正常显示（含中文标题、路径、备注）。
6. 库文件可移动：拷走 `.db` 到别处打开，数据与附件都在。
