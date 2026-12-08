# 第二轮复核：审计修复的成立性

审计人：@auditor。对象：上一轮 `docs/audit.md` 里 2 条阻塞 + 5 条高 + 7 条中 + 低危项的修复。
方法：重读全部改动代码 → 重建探针工程 `.agentcache/audit/probe2/`（当前 `src/` 的逐字节副本，56 项探针）→
**变异测试**（把每个修复改回 bug，看项目自己的 62 项测试是否变红）。未修改 `src/`。

---

## 结论

**仍需修。** 修复本身**绝大多数是真的**（B1/B2/H1–H5/M2–M5/M7 与 L2/L5/L6/L11 都成立，且有测试真正能抓住回归），
但发现 1 条新的**阻塞级**缺陷、1 条**测试基础设施**缺陷，以及若干「修了但测试抓不住」的薄弱点：

| 级别 | 条目 | 一句话 |
| --- | --- | --- |
| **阻塞（新）** | **N1** | `tests_layout.zig` 的 9 个测试**根本没有被 `tests.zig` 导入**，从项目入口跑一次都不会执行；`nui test` 的 62 项里不含它们 |
| 阻塞（上一轮） | B1 / B2 | **已真修**，且变异测试能杀（见 Q1、Q2） |
| 高（新） | **N2** | `openDb` 的「不是 ProjDesk 库」判据只看 `meta.schema_version` 是否存在，一个**恰好有 meta 表**的外来库仍会被写进 8 张表 |
| 中（新） | N3 | `unpack` 的「同名同大小就不动」让**同长度改写被静默覆盖**（`{"v":9}` → `{"v":1}`） |
| 中（新） | N4 | `restore` 只在工作副本**完全为空**时解包；半途失败的目录永远补不齐 |
| 测试薄弱 | W1–W6 | M1 / M6 / L9 / L1 / L11b / H4-digest 的变异**存活**（把 bug 放回去，测试仍全绿） |

**为什么是「仍需修」而不是「可通过」**：N1 意味着画布几何层（`canvas_layout.zig`：`zoomAt`/`hit`/`autoLayout`/`connector`）
自始至终**没有任何测试在跑**——而这一层正好是上一轮审计里改动最多、`connector` 被重写过两次的地方。
主控说「62 项测试全绿」，数字是对的，但那是 62 项，不是 71 项；差的 9 项就是几何层。

---

## 三个必须回答的问题

### Q1. B1 是否真的「写库后不再碰旧切片」？—— **成立，且比要求做得更彻底**

逐行看三处：

**`view_inspector.zig:140-176`（`artifacts`）**
```zig
var ids = std.ArrayList(i64).empty;
defer ids.deinit(c.alloc());
for (s.doc.artifacts.items) |a| {          // 只读 id，不保存切片
    if (a.node_id == n.id) ids.append(c.alloc(), a.id) catch {};
}
for (ids.items) |id| {
    const fresh = artifactById(s, id) orelse continue;   // 每行重新查
    artifactRow(s, c, fresh);
}
```
`a` 的生命周期到循环体结束；循环结束后只留下 `i64`。**写库发生在 `artifactRow` 内部**，此时外层循环的 `a` 早已不在作用域。

**`view_inspector.zig:178-225`（`artifactRow`）**
```zig
defer ui.end(c);          // ← 捕获的是 row_ 的 id，不是任何切片
const done = a.state == .done;
const title = a.title;    // 写之前取出
const kind = a.kind;
const id = a.id;
const dot_hit = ui.pressable(c, ...);
c.end();                  // 圆点在标题之前关闭（否则标题会成为圆点的子节点）
if (dot_hit.clicked) {
    app.files.toggleArtifact(s, id);   // 这里 refresh() 释放 arena
    return;                            // ← 立刻返回，后面一行都不执行
}
kit.textCell(c, .{ .px = 150 }, title, ...);   // 只有没点圆点时才走到
ui.spacer(c);
ui.text(c, kind.label(), ...);
if (row_.hovered) {
    if (kit.ghostButton(c, "×", 20, true).clicked) app.files.deleteArtifact(s, id);
}
```
- `defer ui.end(c)` 只捕获 `c`，不捕获文本切片——**判为安全**。
- `title` / `kind` 是写库**之前**取出的**切片**，但它们只在 `return` 之后的分支里被使用；点圆点这条路径 `return` 之后不再触碰。
- 末尾 `deleteArtifact(s, id)` 之后函数立即结束（`if` 是最后一条语句），`defer ui.end(c)` 只做 `c.end()`，不读文本。**判为安全**。

**`view_assets.zig:39-87`（`artifactRow`）**
```zig
const done = a.state == .done;
const title = a.title;
const kind = a.kind;
const id = a.id;
const node_id = a.node_id;
const node_title = kit.nodeTitle(&s.doc, node_id);   // 写之前查好
...
if (it.clicked) { s.select(node_id); s.mode = .canvas; }   // select 不写库
...
if (dot_it.clicked) {
    app.files.toggleArtifact(s, id);
    return;                                          // ← 立刻返回
}
kit.textCell(c, .fill, title, ...);
label(c, kind.label(), 60);
label(c, node_title, 160);
```
`node_title` 在写库前取出，且只在 `return` 之后使用。**判为安全**。

**更强的判据（你要的那个）**：探针 `q1: the inspector's artifact row after a toggle` 在 `std.testing.allocator`
（释放即 unmap）下，按 inspector 完全相同的顺序「收 id → 逐行重查 → 取局部量 → 写库 → return」跑通，
`status == .saved`，重载后的标题完好。同时 `q1: a stale slice is really freed` 证明**旧写法确实会失效**：
```
[probe] q1: stale title ptr=0x2402743168a len=15 (the arena that held it was freed)
```
（上一轮同样的探针在这个位置是 `Segmentation fault`；现在不再崩，因为代码不再读它。）

**变异测试**（把 B1 改回去，跑项目自己的测试）：
```
KILLED    B1 inspector reads a.title after the write
KILLED    B1b inspector keeps the loop element (no id refind)  <- tests_views: the artifact status dot ... exited with code 3
KILLED    B1 产物 table reads a.title after the write
```
两条回归测试（`tests_views.zig:192`、`:219`）**真的能抓住**这个 bug：`B1b`（去掉 id 重查、直接遍历 `doc.artifacts.items`）
在 `std.testing.allocator` 下直接段错误。这是本项目最有说服力的一条修复。

**一处仍需注意（不算缺陷）**：`view_inspector.attachments`（`:227-244`）与 `fileRow`（`:246`）仍是「边遍历边可能写库」
的形状——`重新同步` 按钮在循环**之后**，`打开`/`显示`/`移除` 在 `fileRow` 内部。`移除` 走的是 `s.confirm`（弹窗），
真正写库在下一帧，所以安全；`打开`/`显示` 不写库。**结论：不是缺陷，但这条路径依赖「按钮都在循环后」这个隐含前提，
值得加一句注释。**

### Q2. 新增测试里哪些「太弱」？—— 逐条

| 测试 | 断言够硬 / 太弱 | 证据与改法 |
| --- | --- | --- |
| `app: 重新同步 settles`（H4） | **够硬** | 变异「sync 不回写行」→ `KILLED`（`tests_app: ... settles ... failed`）。探针还确认第二次 `package_built_at` 与 `package_bytes` 都不变（`built_at 12:44 -> 12:44, bytes 347 -> 347`），不只是 toast 文案。**但**它只测了「size 变了」这一种；`H4 sync ... ignores the digest`（只比 size+mtime、跳过 digest）**存活**——见 W6 |
| `attachments: unpacking refuses to expand past the package limit`（M4） | **够硬** | 200 KB 的零字节压成 295 B 的 blob，`limit = 8192`，解包返回 `PackageTooLarge`；变异「删掉上限判断」→ `KILLED`。探针还确认**什么都没写进工作副本**（`files left in the working copy = 0`），说明检查发生在写之前 |
| `attachments: unpacking never overwrites a file the user changed`（M4） | **够硬，但只覆盖「长度不同」** | 变异「总是覆盖」→ `KILLED`。但它用 `"package copy"`(12) vs `"my own, longer edit"`(19)，**长度不同**；探针 `m4c`/`m4e` 用**同长度**改写（`{"v":1}` → `{"v":9}`、`aaaa` → `zzzz`）时，`freeName` 因 size 相同返回原名 → **文件被静默覆盖成包里的旧版本**。这是 N3。改法：`freeName` 的判据从「size 相同」改成「digest 相同」 |
| `migrate: a newer library is refused before any DDL runs`（H2） | **够硬** | 真的 `DROP TABLE files` 再断言它**没被重建**（`count = 0`）；探针进一步比对**整个文件的字节数不变**（`bytes 49152 -> 49152`）。变异「DDL 提前」→ `KILLED` |
| `store: closing folds the log in...`（B2） | **够硬，且不依赖 `-wal` 不存在** | 它用 `readFileAlloc("projects.db")` 只读 `.db` 字节（我复核了源码 `tests_store.zig:429-431`），不拷目录。**但它有一个盲点**：测试里只开了一个连接，`close_v2` 本身就是最后一个连接的关闭，SQLite 会自己 checkpoint——所以这条测试在「把 `checkpoint()` 删掉」时**仍然通过**（变异 `B2 close() without a checkpoint` → **SURVIVED**）。真正能区分的判据是**开两个连接**：`openDb` 正是这么做的（新连接先开，旧连接后关）。探针 `b2-discriminator` 证明：<br>有 checkpoint → `the copy has 1 project(s)`<br>无 checkpoint → `the copy has NO schema`（exit 1）<br>**改法**：在 `tests_store.zig` 里加第二个 `Store.open` 再 close 第一个，然后拷 `.db` |

**Q2 的额外发现（W 系列，全部经变异测试确认）**

| # | 变异 | 结果 | 后果 |
| --- | --- | --- | --- |
| **W1** | `afterWrite` 的 `touch` 失败时仍报 saved | **SURVIVED** | `tests_app: a write that fails is not reported as saved` 只测了「`DROP TABLE nodes` 让节点写入本身失败」，没测「节点写入成功、只有 touch 失败」。探针 `m1c` 确认修复后的代码是对的（`status=failed`），但**没有测试守着它** |
| **W2** | `refresh` 在 reload 失败后仍置 `.saved` | **SURVIVED** | 同上，失败路径只覆盖了 `autoLayout` 一处 |
| **W3** | `initAt` 忽略 `cache_root_override` | **SURVIVED** | 62 项测试**全都**传了 override（grep 确认无一处传 `null`），所以「测试写真实 appdata」这个 bug 放回去，测试仍然全绿。我实测 `before=0 → nui test → after=0` 是真的，但那是靠**所有调用点都记得传**，不是靠测试 |
| **W4** | `seed` 先 commit 再 pack | **SURVIVED** | 正常路径无法区分；需要注入 pack 失败才能测（上一轮已注明无失败注入测试） |
| **W5** | `open` 的 PRAGMA 失败时漏关句柄 | **SURVIVED** | 需要「库能打开、PRAGMA 失败」（只读介质），测试环境难构造——上一轮已注明 |
| **W6** | `sync` 回写时只比 size+mtime、不比 digest | **SURVIVED** | 意味着「同长度改写后同步」这条路径**没有测试**：`digest` 存在但写回时被忽略也能过 |
| **W7** | `Date.parse` 接受带符号的年份 | **SURVIVED** | 见 L11b |

这些不是「修复错了」，而是「修复对了但没有测试守着」。W1/W2/W6 属于**写库状态正确性**，建议补测；W3 建议加一条
「`initAt(..., null)` 时不写真实 appdata」的断言（或用 `%LOCALAPPDATA%` 计数）；W4/W5 可以接受为「已声明的无测试路径」。

### Q3. H5 改成内容哈希 + schema v2，有没有引入新风险？—— **基本成立，一处真风险**

**(a) v1 → v2 迁移是原子的吗？** 是。`store_migrate.zig:91-99`：`begin` → `errdefer rollback` → `ddl` → `ALTER TABLE` → `writeVersion` → `commit`。
实测：
```
[probe] v1 with a digest column already: migrate -> error.Sqlite
[probe]   after the failure: version=1, digest columns=1
```
中途失败（`duplicate column name`）后**版本仍是 1**，没有留下「版本号说 2、列却不在」的状态。
探针 `h3x` 进一步确认：一个**丢了 `files` 表**的 v1 库，两次 `migrate` 都返回 `error.Sqlite`、版本停在 1 —— 不会假装成功。

**(b) digest 的写回路径覆盖三处了吗？** 是。`addFile`（`archive.zig:253`）、`stamp()`（`:122`，`sync` 用）、
`seed`（`seed.zig:216`）都写了。探针实测三处的值都非 0：
```
[probe] seed rows: 2, digests: 5325886332494772710 -2001923097996800165
[probe] addFile digest=-6931542766078099122 (0 would be a bug)
[probe] empty file digest=290873116282709081
```
空文件的 digest 也非 0（`Wyhash` 对空串有值），所以「0 表示旧行」这个哨兵不会被真实数据占用。**成立。**

**(c) 重复 `addFile` 的 digest 与 entry 稳定吗？** 是。同一份字节两次 `addFile`：
```
[probe] twice: entry1=same.md digest1=-2045340963497564365 | entry2=same (2).md digest2=-2045340963497564365
```
digest 相同（字节相同），entry 不同（`uniqueName` 正常）。**成立。**

**(d) `changed` 在 digest=0 / digest≠0 两种情况下都不误判吗？** 是。探针覆盖四种：
```
digest=0 + 时间戳正确        -> changed = false
digest=0 + 时间戳差 1ns      -> changed = true
digest≠0 + 字节改了（同长度） -> changed = true
digest≠0 + digest 被改坏     -> changed = true
```
旧库的第一次同步也会自愈：探针 `h5b` 把行改成 v1 形状（秒级 + digest 0）后，第一次同步重打包、写回纳秒与 digest，
第二次 `附件没有改动`。**成立。**

**(e) `digest` 的绑定类型对吗？** 是。`digestOf` 返回 `i64`（`@bitCast` 自 `u64`），`bindInt` 绑 `i64`，读回 `st.int` 也是 `i64`。
最高位为 1 的值往返无损：`wrote -1, read -1`（`0xFFFF_FFFF_FFFF_FFFF`）。**成立。**

**(f) 新风险**：`ALTER TABLE files ADD COLUMN digest INTEGER NOT NULL DEFAULT 0` 只在 `version == 1` 时执行。
如果某个 v1 库**已经**有 digest 列（例如有人手动加过、或半途失败的迁移没回滚干净），这一步会 `duplicate column name` 失败，
整个迁移回滚、版本停在 1，**之后每次打开都失败**——库打不开。探针 `h3x` 就是这个形状（`DROP TABLE files` 后重建会带 digest），
两次 migrate 都失败、版本一直是 1。现实中要达到这个状态需要文件已被破坏，所以判为**低危**，但值得在 `migrate` 里
把 `ALTER TABLE` 包一层「列已存在就跳过」的判断（`pragma_table_info` 查一次）。

---

## 其它修复逐条成立性

| 条目 | 成立 | 证据 |
| --- | --- | --- |
| **H1** `clampU8/clampI32` | **成立** | `store_schema.zig:137-143`；`prio`、`ord`、`stages.ord` 三处都用了（`:491`、`:511`、`:518`）。探针：`prio(-1)=low, ord(2^32)=2147483647, prio(99)=high, stage.ord(-7)=-7`——**都落在合法值上**，不是被夹成一个「看起来合法的错值」（-1→low 是最近合法值，2^32→maxInt 是上界）。变异 `H1 prio/ord without the clamp` → **KILLED**（panic） |
| **H2** 版本检查在 DDL 之前 | **成立** | `store_migrate.zig:80-93`：先 `versionOf`，`> current_version` 立刻返回，**DDL 在 `begin` 之后**。探针：`files` 表未被重建、文件字节数 49152 → 49152 不变。变异 → **KILLED** |
| **H3** 迁移事务 + `BadSchemaVersion` | **成立** | 事务见 Q3(a)；`versionOf` 的 `parseInt` 失败返回 `error.BadSchemaVersion` 且**保留原值**（`:116-119`）。探针：`"2abc"` → 拒绝，值仍是 `"2abc"`；空串 → 拒绝。变异「无事务」→ **KILLED**；变异「解析失败当 0」→ **KILLED** |
| **H4** 同步回写 size/mtime/digest | **成立** | `app_files.zig:119-123`：逐行 `stamp()` 后 `updateFileStamp`。探针：第二次同步 `附件没有改动`，`built_at` 与 `bytes` 都不变；v1 行第一次同步后 `mtime` 从秒变纳秒、`digest` 从 0 变真值。变异「不回写」→ **KILLED**。**但**「回写时忽略 digest」→ SURVIVED（W6） |
| **H5** 内容哈希 | **成立** | 见 Q3(d)。变异「`changed` 忽略 digest」→ **KILLED**（同秒同长度改写被抓到） |
| **M1** 写库失败不报 saved | **成立** | `afterWrite` 的 `touch` 失败 `return s.failure()`（`:206`）；`refresh` 失败 `return` 前不置 saved（`:212-215`）。探针 `m1`：六条写路径（rename/setDates/setStage/toggleCollapsed/setNotes/moveNodeTo）全部 `status=failed`；`m1b`/`m1c`：只有 touch 失败时也 `failed`。**但**变异 W1/W2 存活 |
| **M2** 吞错 | **成立** | `autoLayout` 逐行 `catch { rollback; return failure; }`（`:519-529`）；`repack` 返回 `!void`（`:137`），`attach`/`remove`/`forgetEntries` 全部 `catch return s.fail()`。探针 `m2`（无 packages 表）→ `rows=2`（没留行）、`status=failed`、文件已从工作副本删掉；`m2b`（remove 时包存不上）→ `failed`；`m2c`（源文件不可读）→ `rows` 不变、toast `这个文件打不开`。变异 `M2 repack swallows` / `M2b forgetEntries ignores` → **SURVIVED**（没有测试构造「包存不上」的 remove 路径） |
| **M3** 删节点清包 | **成立** | `app.zig:391-404`：先 `dupe` 出 entry（写库前），`deleteNode` 后 `forgetEntries`。探针：删掉持有两个附件的节点后 `rows=0 entries=0`——**行数与包内条目数一致**（我解包数过）。变异「不 forget」→ **KILLED** |
| **M4** 解包上限 + 不覆盖 | **部分成立** | 上限**成立**（Q2 表）；不覆盖**只对长度不同的情况成立**——同长度改写被静默覆盖（N3）。变异「删上限」/「总是覆盖」→ 都 **KILLED**（现有测试能抓） |
| **M5** 外来库拒绝 | **部分成立** | 对「没有 meta 表的库」**成立**：探针 `m5` 确认 `our tables=0`、`customers` 原样、文件大小不变。但对「**恰好有 meta 表**的库」**不成立**（N2） |
| **M6** 测试不写真实 appdata | **成立（但不是靠测试）** | 我独立复跑：`before=0 → nui test → after=0`。`initAt` 的 `cache_root_override` 生效（探针 `m6`：`cache_root` 以 temp 目录开头）。但变异 W3 存活——没有测试守着「不许传 null」 |
| **M7** 不回卷 | **成立** | `app.zig:441-450`：`if (i + 1 < list.len) setStage(...); return;`。探针：最后阶段的节点 `advanceStage` 后**仍在**最后阶段。变异「回卷」→ **KILLED** |
| **L1** PRAGMA 失败关句柄 | **成立** | `store.zig:120-123`。变异存活（W5，无测试，已声明） |
| **L2** `finalize` 返回错误 | **成立** | `store.zig:260-268`：`done` 标志可重入，返回码检查。探针 `l2`：`step` 与 `finalize` 都返回 `error.Sqlite`。变异「忽略返回码」→ **KILLED**（编译器报「unused」或测试红） |
| **L5** 保留名/尾点/冒号 | **成立** | `archive.zig:379-402`。探针：`CON`/`con.md`/`NUL.txt`/`COM1`/`LPT9.txt`/`trailing.md.`/`a b `/`a:b.md`/`x\x7f.md` 全部 `CorruptPackage`。变异「去掉保留名」/「去掉尾点」→ 都 **KILLED** |
| **L6** `entryPath` 校验 | **成立** | `archive.zig:94-102`：`isSafeEntry` + `startsWith(c.root)`。探针：`..\..\x.bat`、`C:\Windows\x.bat` 都拒绝，`fine.md` 通过且以 `c.root` 开头。变异 → **KILLED** |
| **L9** seed 先打包再提交 | **成立** | `seed.zig:219-222`：`pack` → `savePackage` → `commit`；`errdefer` 删已写文件。探针：`nodes=19 files=2 package_bytes=464`。变异「先 commit」→ SURVIVED（W4，正常路径无法区分） |
| **L11** 年份 1…9999 | **成立** | `model.zig:379-383`：先逐位查 `isDigit`，再 `if (y < 1) return null`。探针：`"-026-01-01"`/`"0000-01-01"` → null；`"0001-01-01"`/`"9999-12-31"` → 有效。变异「去掉 `y < 1`」→ **KILLED**。**但**「去掉逐位数字检查」→ SURVIVED（W7）：`parse("+026-01-01")` 会变成 `year = 26`（`parseInt` 接受 `+`），`parse(" 026-01-01")` 变成 `year = 26`。影响很小（负号仍被 `y < 1` 拦住），但「严格 `YYYY-MM-DD`」这个注释与实现不完全一致 |

---

## 新发现

### N1（阻塞）：`tests_layout.zig` 没有被任何文件导入，9 个几何层测试从不执行

`src/tests.zig:6-13` 只导入了 6 个文件，**没有 `tests_layout.zig`**。全仓库 grep `tests_layout` **零命中**（除了文件自身）。

后果：
- `nui test` 报 `62 pass`，而 `tests_layout.zig` 里还有 9 个测试（`zoomAt` 保持指针锚点、`hit` 取最上层、
  折叠子树不显示、`autoLayout` 子节点居中、`fit` 居中、`connector` 端点、`linkHandle` 位置、缩放夹取、坐标互逆）。
- 把 `tests_layout.zig` 加进入口后实测：**`71 pass`**（62 + 9）。也就是说，这 9 个测试一直是死代码。
- 几何层正是上一轮改动最多的地方：`connector` 被重写过两次（先是「短横段 + 三次曲线 + 短横段」，后来改成
  `exit` 随 `dy` 增长），`MinZoom` 从 0.78 降到 0.35。**这些改动完全没有测试在跑。**

判据（实测）：
```
$ zig build test --cache-dir .zig-cache-chk --summary all
+- run test 62 pass (62 total)
$ # 把 tests_layout 加进 tests.zig 后
+- run test 71 pass (71 total)
$ zig build test -Dtest-filter=connector     # 只在 tests_layout 里有的名字
+- run test 1 pass (1 total)                  # 说明过滤器能命中，但默认入口不含它
```
（注：`-Dtest-filter` 会按名字匹配，所以单跑 `connector` 能过——那正是「测试本身是好的，只是没被登记」的证据。）

**修法**：`src/tests.zig` 加一行 `_ = @import("tests_layout.zig");`。这是一行改动，但它决定了 9 个测试是否存在。
**这条必须修，否则「62 项全绿」这句话对几何层没有任何保证。**

### N2（高）：`openDb` 的身份判据太弱——有 `meta` 表的外来库仍会被写入

`app.zig:272-280` 用 `versionOf` 判断：它先查 `sqlite_master` 里有没有 `meta` 表（`store_migrate.zig:107-112`），
有就再读 `schema_version`；**没有该行时返回 `0`**，而 `0` 不等于 `null`，所以 `openDb` 认为「这是我们的库」，
继续 `migrate`，把 8 张表写进去。

判据（实测）：
```
[probe] m5b: a foreign db with a meta table -> toast="已打开项目库"
[probe] m5b: our tables written into it = 3
[probe] m5c: tables in the foreign file after openDb: artifacts edges files meta nodes notes packages projects sqlite_stat1 sqlite_stat4 stages
[probe] m5c: schema_version row written into it: true
```
一个「key/value 设置表恰好叫 `meta`」的库（很常见：`meta(key,value)` 存 `theme`/`version`）会被塞进 8 张表 + 2 张
`sqlite_stat` 表，`notes` 表原样保留，用户看到「已打开项目库」但项目列表是空的。

**修法**：`meta` 里加一行自己的标记（`INSERT INTO meta VALUES('app','projdesk')`），`openDb` 只认这个标记；
或者要求 `schema_version` 行**必须存在**（把 `versionOf` 的「表在、行不在 → 0」与「表不在 → null」合并成同一个 `null`）。
后者更简单，但会破坏「v0 老库自动升级」的路径——本项目没有 v0，可以直接改。

### N3（中）：`unpack` 的「同名同大小就不动」会把同长度改写静默覆盖

`archive.zig:407-415` 的 `freeName`：同名文件存在且 `size` 相同 → 返回原名（覆盖）；不同 → `uniqueName`（不覆盖）。
判据（实测）：
```
[probe] m4c: user wrote {"v":9}, after unpack the file is {"v":1}
[probe] m4e: after a second unpack the file is "aaaa" (user wrote "zzzz")
```
用户在工作副本里改了配置（`1`→`9`），再触发一次解包（例如点「打开」时 `restore` 判断目录为空、或外部调用），
文件被包里的旧版本覆盖。上一轮的修复（「不覆盖用户改过的文件」）只对**长度不同**成立。
**修法**：`freeName` 的判据改成「内容相同（digest）才跳过」，与 `changed` 用同一把尺。

### N4（中）：`restore` 只在目录**完全为空**时解包，半途失败永远补不齐

`archive.zig:205-214`：遍历工作副本，见到任何一个文件就 `return`。判据（实测）：
```
[probe] m4d: after restore on a half-filled folder, b.md present: false
```
一次解包中途失败（磁盘满、进程被杀）会留下部分文件；此后 `restore` 认为「已经解包过」，缺的附件点「打开」只会得到
「没有能打开它的程序」。上一轮已记录（L7），本轮确认**未修**。
**修法**：逐条判断「该 entry 是否存在」，而不是判断目录空。

### 其它小项

- **`Date.parse` 的严格性与注释不符**（W7）：`parse("+026-01-01")` → `year = 26`，`parse(" 026-01-01")` → `year = 26`。
  `y < 1` 拦住了负号，所以不会出现负数年份，但「严格 `YYYY-MM-DD`」应拒绝 `+`/空格。修法：`if (y < 1)` 之前先查 `s[0]` 是数字。
- **`afterWrite` 的 `touch` 失败会连累一次本来成功的写入**：节点写入成功、`touch` 失败时，`status = .failed`，
  但数据已经写进去了。这是**保守方向**（宁可说失败），可以接受；只是 `toast` 会是 `没有找到要改动的记录`
  （`requireRow` 的消息），对用户不准确。建议 `touch` 失败单独给一条文案。

---

## 残余风险

1. **几何层没有测试在跑（N1）**——修完一行后，`71 pass` 才是真实数字。在此之前，`connector` 的两次重写、
   `MinZoom` 的 0.35 改动都没有回归保护。
2. **M1/M2 的失败路径测试薄弱（W1/W2/W6）**：三条「写库失败要报失败」的代码路径里，只有 `autoLayout` 一条有测试。
   `rename`/`setDates`/`toggleArtifact` 的失败路径靠代码正确，不靠测试。
3. **M6 靠调用点自觉（W3）**：所有测试都记得传 `cache_root_override`，但没有一条测试**禁止**传 `null`。
   将来有人加一个测试忘了传，真实 appdata 就会重新长目录。
4. **`openDb` 的身份判据（N2）**：`meta` 这个名字太常见，外来库被写入的概率不低。这是**数据完整性**问题，不是崩溃。
5. **v1 库已有 digest 列时迁移会永久失败**（Q3(f)）：需要文件先被破坏才可达，低危。
6. **`unpack` 覆盖（N3）/ `restore` 补不齐（N4）**：两者叠加时，用户改过的附件可能被旧版本覆盖且无法恢复。
   包本身还在库里（`packages.blob`），所以不是数据丢失，但用户的编辑会丢。

---

## 探针与命令

```
.agentcache/audit/probe2/           当前 src 的逐字节副本（哈希核对过）+ 探针
  src/probe2.zig    Q3 迁移/digest、Q1 UAF、Q2 五条测试的独立复现、M1/M2/M3/M5/H1/H2/H3/L5/L6/L9/L11
  src/probe3.zig    B2 的 wal/db 字节数、M4 同长度覆盖、restore 半途、m1b/m2b、m6、l2
  src/probe4.zig    m5b（有 meta 表的外来库）、h5b（v1 行自愈）、l11b（年份字符串）、count2（种子不变量）
  src/probe5.zig    b2x/b2y（checkpoint 与多连接）
  src/probe6.zig    h3x（丢表的 v1 库）、h3y（新库版本）、m5c（外来库最终表清单）
  src/probe7.zig    b2z/b2w
  src/probe8.zig    b2z2
  src/probe_b2_disc.zig   B2 的决定性判据（两连接）
.agentcache/audit/mutations{,2,3}.json   三轮变异清单（共 39 条）
.agentcache/audit/mutate.py              变异执行器
.agentcache/audit/b2disc.py              B2 的 with/without checkpoint 对照
```

重跑：

```powershell
cd D:\dev\myproj\.agentcache\audit\probe2
$env:LOCALAPPDATA="D:\dev\myproj\.agentcache\audit\appdata2"
$env:ZIG_GLOBAL_CACHE_DIR="C:\Users\admin\AppData\Local\zig"
zig build test -Dportable=true --cache-dir .zig-cache-z   # 56 pass

cd ..
python mutate.py            # 变异测试（会临时改 probe2/src，跑完自动还原）
python b2disc.py            # B2 的 with/without checkpoint 对照
```

门禁（我在本机复跑，独立于主控）：

```
$ nui check --lines                    CHECK_EXIT=0
$ zig build test --cache-dir .zig-cache-chk --summary all
  +- run test 62 pass (62 total)       ← 注意：不含 tests_layout 的 9 项
$ %LOCALAPPDATA%\ProjDesk\cache 目录数：before=0 → nui test → after=0
```
