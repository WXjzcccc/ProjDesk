# ProjDesk 数据层 / 画布几何层 缺陷与风险复核

审计人：@auditor。范围：`store.zig`、`store_schema.zig`、`seed.zig`、`archive.zig`、`model.zig`、
`canvas_layout.zig`，以及命令层 `app.zig` / `app_files.zig` 的「写库失败是否被吞 / 重载后是否还用旧切片 /
附件打包失败路径」。不看视觉与配色。未修改 `src/` 下任何文件；所有探针在
`.agentcache/audit/`（`src/` 的只读副本 + 新加的探针文件）。

## 0. 结论

**存在阻塞级缺陷，不能按「已验收」交付。** 一条是正常的用户点击可触发的 use-after-free：探针在
`std.testing.allocator`（释放即 unmap）下直接段错误；换成普通 GPA 时它常被重载后的新分配盖成同样的字节，
所以现在看起来「碰巧正常」，但这仍是读已释放内存、随时可能乱码或崩溃。另一条是产品对用户的备份承诺
（「拷走 `.db` 即完整备份」）在应用运行时不成立，按此操作会丢掉全部最近的写入（实测连表结构都丢）。

高严重度的还有：坏行会让 `loadProject` 在 `@intCast` 上 panic（用「打开库…」指向任意 `.db` 即可触发）、
`migrate` 在对更高版本库报错**之前**已经写入、`重新同步`永远无法收敛（每次都说有改动、一直重打包，
文件列表的大小停在添加时）。

可以确认**没有**的问题：SQL 全部参数绑定（无字符串拼接）；`pack` 字节级确定；`../`、绝对路径、
`a\b.md`、`C:x.md` 这类条目名都被拒绝；1969–2200 的 `epochDay/fromEpochDay` 往返正确；
`ProjectDoc.deinit` 的释放顺序正确；`src/` 里没有 `@panic` / `unreachable` / `catch unreachable`。

另需说明：审计期间 `seed.zig`（11:48）与 `canvas_layout.zig`（11:51）被其他人改动，11:48 时
`nui check --lines` 曾因 fmt 失败、`nui test` 41/42（`tests_views` 的绝对日期断言与改动后的相对日期
seed 不一致）；11:55 复核时两条命令均已回到 EXIT=0。下面的发现均已逐条对**当前**文件核对过
（用文件哈希确认探针副本与 `src/` 一致；`canvas_layout.zig` 的 `connector` 重写后单独复读过，无新问题）。

## 1. 验证环境与命令

```
2026-12-03 11:48  首轮
$ nui check --lines     → EXIT=1  (src\seed.zig: formatting check failed)
$ nui test --portable   → 41 pass, 1 fail
  tests_views.test.views: a date that is not a date is not written
  expected 2026-11-02, found 2026-11-03

2026-12-03 11:55  复核（期间 seed.zig / tests_views.zig / canvas_layout.zig 被改）
$ nui check --lines     → CHECK_EXIT=0
$ nui test --portable   → TEST_EXIT=0
$ nui build             → BUILD_EXIT=0

探针（src 的只读副本，23 项 + 1 项坏行探针）
$ cd .agentcache/audit/probe
$ $env:LOCALAPPDATA="D:\dev\myproj\.agentcache\audit\appdata"
$ $env:ZIG_GLOBAL_CACHE_DIR="C:\Users\admin\AppData\Local\zig"   # 不联网取包
$ zig build test -Dportable=true   → 22 pass, 1 crash（崩溃即第 3 节的阻塞项复现）
$ zig build panic-probe            → panic: integer does not fit in destination type
                                     （store_schema.zig:529，loadProject）
```

探针输出原文（与下面的结论一一对应）：

```
[probe] parse("-026-01-01") = .{ .year = -26, .month = 1, .day = 1 }
[probe] format(parse("-026-01-01")) = 0000-01-01
[probe] parse("0000-01-01") = .{ .year = 0, .month = 1, .day = 1 }
[probe] Date.empty.epochDay() = -719560, weekday = 1
[probe] Date.empty.format = 0000-00-00
[probe] pack#1 92 bytes, pack#2 92 bytes, equal=true
[probe] same-size rewrite: mtime 1796270083 -> 1796270083 (seconds), changed=false
[probe] unpack entry ../escape.md    -> refused
[probe] unpack entry /abs.md         -> refused
[probe] unpack entry nested/inner.md -> refused
[probe] unpack entry a\b.md          -> refused
[probe] unpack entry C:x.md          -> refused
[probe] unpack entry CON             -> ACCEPTEDCON
[probe] unpack entry trailing.md.    -> ACCEPTEDtrailing.md.
[probe] bomb: blob 65205 bytes -> file 67108864 bytes (max_package_bytes=268435456)
[probe] unpack over existing file -> package copy
[probe] VersionTooNew: files table recreated=true, version still=2
[probe] copy of a live WAL db: query failed with Sqlite (err: no such table: projects)
[probe] tables after two migrations = 8
[probe] seed files=2, deleting node 6 that owns 竞品要点.md
[probe] after delete: file rows=0
[probe] package still carries the deleted node's entry: true
[probe] advanceStage on last stage 5: stage became 1 (first=1)
[probe] openDb(foreign): status=saved, projects=0, toast="已打开项目库"
[probe] openDb(foreign): projdesk tables now in that file=3, customers rows=1
[probe] after a layout whose writes all failed: status=saved, toast="no such table: nodes…"
[probe] uaf: doc arena capacity before = 24498
Segmentation fault at address 0x284534a168a
  probe_data.zig:408 in test.probe app: the artifact row reads a freed title after its own write
```

## 2. 阻塞级

### B1. 产物列表的「状态点 / ×」在写库后继续读已释放的标题 → use-after-free（实测段错误）

`src/view_inspector.zig:143` `src/view_inspector.zig:188-189`、`src/view_assets.zig:71` `src/view_assets.zig:75`

```zig
// view_inspector.artifacts
for (s.doc.artifacts.items) |a| {          // 捕获的是 doc 的 arena 里的数组
    ...
    artifactRow(s, c, a);
}
// artifactRow
if (it.clicked) app.files.toggleArtifact(s, a.id);   // → s.refresh() → doc.deinit() → arena 整块归还
kit.textCell(c, .{ .px = 150 }, a.title, .{ ... });  // ← a.title 指向已释放内存
```

`view_assets.artifactRow` 是同一条链：`71` 行写库，`75` 行读 `a.title`。

why：`app.files.toggleArtifact`（`app_files.zig:28-37`）与 `deleteArtifact` 都以 `s.refresh()` 收尾，
`refresh → loadCurrent` 先 `s.doc.deinit()`（`model.zig:162-170`：`arena.deinit()`）再装入新 doc。
`a` 是循环元素的**值拷贝**，其中的 `title/name/uri` 仍指向旧 arena。`ui.text` 立刻读这些字节做排版，
因此不是「下一帧才炸」，而是同一帧、同一次点击。

判据（实测）：按上面完全相同的调用顺序（先取元素、再调 `toggleArtifact`、再读 `a.title`）跑探针，
在 `std.testing.allocator` 下**段错误**（`Segmentation fault at address 0x28…`，崩溃点就是读 `a.title`）。
应用用的是 `app.gpa`（`main.zig:23`）：它通常不会立刻 unmap，`loadProject` 又常常在同尺寸上重新分配，
于是旧地址被复写成同样的字节——所以现在「看起来没事」。一旦 doc 的形状变了（多个/少个产物、标题长度变了），
就是乱码；分配器一旦把块还给系统，就是崩溃。这是未定义行为，不能靠「眼下看不出来」验收。

对照：`view_lifecycle.zig:42-53` 与 `view_assets.assets` 已经写对了——先收集 id、每行重新 `findNode`。
`view_inspector.artifacts` 与 `view_assets.artifactRow` 是漏掉的两处；`view_lifecycle.zig:73-77` 的
`advanceStage` 之后有 `return`，也是对的。**这就是全项目唯一还在犯这个错误的位置。**

建议：`view_inspector.artifacts` 改成与 `assets()` 相同的「先收集 id、逐行重查」；`artifactRow` 里把
`a.title` / `a.kind` 先取成局部量，且在任何可能写库的调用之后**立即 `return`**（或在写库前结束本行绘制）。
`view_assets.artifactRow` 同理（`toggleArtifact` 之后不得再用 `a.title`）。

补测试：点击 inspector 与「产物」视图里的状态点，断言 `!t.ctx.animating`、标题仍在、`status == .saved`。
现有 41 项测试没有任何一项点到产物状态点，所以这条一直没被发现。

### B2. 「拷走 `.db` 即完整备份」在应用运行时是假的（实测备份里连表都没有）

`src/store.zig:118`（`PRAGMA journal_mode=WAL`）、`src/store.zig:124-131`（`close` 只调 `close_v2`，无 `wal_checkpoint`）

why：WAL 模式下建表与写入先进 `-wal`，`-db` 可能还是空文件。产品文档把「拷 `.db` 就是整库备份」
当成卖点。按这个承诺操作的用户会得到一个**没有 schema** 的文件。

判据（实测）：开库 → `migrate` → 建项目 + 插节点（不关库）→ 只读 `.db` 字节写一份副本 → 用新连接打开副本
→ `SELECT count(*) FROM projects` 直接 `no such table: projects`。也就是说丢的不只是最近几笔，是全部。

建议（二选一，别只改文案）：
1. `close()` 前 `PRAGMA wal_checkpoint(TRUNCATE)`（并 `PRAGMA optimize`），保证退出后 `.db` 是完整的；
   同时在「打开库…」/备份说明里写清「应用运行时不要直接拷，或先退出」。
2. 提供 `备份` 动作：用 SQLite 的 backup API（或 `VACUUM INTO '<path>'`）生成一份快照。
另外：进程被强杀时 WAL 仍会在下次打开时自动恢复，所以这不是「日常会丢数据」，而是**备份路径**丢数据。

## 3. 高

### H1. `loadProject` 在坏行上 panic（`prio` / `ord` 的 `@intCast`），可从「打开库…」触发

`src/store_schema.zig:529`、`src/store_schema.zig:536`

```zig
.prio = @fromBackingInt(@intCast(@as(u8, @intCast(@min(st.int(5), 2))))),  // 529
.ord  = @intCast(st.int(12)),                                              // 536
```

why：`@min(…, 2)` 只夹上界，不夹下界；`prio = -1` 时 `@intCast` 到 `u8` 在 safe 构建 panic
（release-fast 里是未定义值）。`ord` 的 `i64 → i32` 同理。数据虽然由本应用写入，但「打开库…」
允许指向任意 `.db`（包括手改过的、别的工具生成的），所以这条路径真实可达。

判据（实测）：把某行 `prio` 置为 -1 后 `loadProject` → `thread panic: integer does not fit in
destination type`，位置 `store_schema.zig:529`（`tests_panic.zig`）。

建议：`prio` 用 `std.math.clamp(st.int(5), 0, 2)`；`ord` 用 `std.math.clamp(…, minInt(i32), maxInt(i32))`
或 `@truncate` 后再夹；读入非法值时回落到默认值而不是 panic。同一文件里 `Kind.parse` / `ArtifactState.parse`
已经是「不认识就用默认值」的风格，`loadProject` 应保持一致。

### H2. `migrate` 在版本检查之前就执行 DDL，对更高版本的库也会写

`src/store_schema.zig:20-71`（建表）与 `src/store_schema.zig:73-79`（检查 `VersionTooNew`）

why：顺序反了。打开一个「未来版本」的库时，先跑 `CREATE TABLE IF NOT EXISTS …`，再报
`VersionTooNew`。对新版本删掉的表、改过的表，这里都会补建/不动，等于在别人的文件里留下本版本的痕迹；
而注释写的是「opening it read-write would corrupt what it understands」。

判据（实测）：建 v1 库 → 把 `meta.schema_version` 改成 2 → `DROP TABLE files` → 重新打开并 `migrate`
→ 返回 `VersionTooNew`，但 `files` 表**已被重建**（`files table recreated=true`，版本仍是 2）。

建议：先 `readVersion`，`have > current_version` 立刻返回，**不执行任何 DDL**；`have < current_version`
时把 DDL 与 `writeVersion` 包在一个事务里（见 H3）。

### H3. 迁移没有事务，中途失败会留下半张表；版本号解析失败被当成 0

`src/store_schema.zig:80-83`、`src/store_schema.zig:86-91`

why：`current_version` 现在还是 1，所以暂无升级步骤；但这套代码是给 v2 准备的，`writeVersion` 与建表
不在同一事务，一次 `disk full` / `SQLITE_BUSY` 就会留下「表建了一半、版本号已经写成 2」的库，
下次启动会认为已升级完成。另外 `readVersion` 里 `parseInt(...) catch 0`：一个 `schema_version` 被打成
垃圾值的库会被当成「全新库」重新写版本号，而不是报错。

判据：读代码推断（当前只有 v1，无法用真实升级复现）；`migrate` 连开两次幂等这一条已实测通过
（8 张表，无重复报错）。

建议：`BEGIN; …DDL…; writeVersion; COMMIT;`，`errdefer rollback`；`readVersion` 的解析失败返回
`error.BadSchemaVersion` 并提示「库文件损坏」，不要静默归零。

### H4. `重新同步`不会收敛：打包后不回写 `size/mtime`，每次都判断为「有改动」

`src/app_files.zig:72-90`（`sync`）、`src/store_schema.zig:431-438`（`updateFileTimes` **全项目零调用**）

why：`sync` 用 `doc.files` 里记录的 `size/mtime` 判断变更，重新打包后只 `savePackage`，不更新行。
于是用户改一次文件后，之后每次点「重新同步」都会再打一次包并提示「附件已重新打包」，
而文件列表里的大小永远停在「添加时」。这既是假提示，也让「已同步」这个状态无法表达。

判据（实测）：`changed` 用行里的旧 size/mtime 对比磁盘 → 重打包后行未变 → 再比仍然 `changed`；
`updateFileTimes` 在 `src/` 里只有定义、没有调用点（grep 确认）。

建议：`syncAndPack` 成功后，对每个 `changed` 的条目调 `updateFileTimes`（`statFile` 的 size/mtime），
并 `refresh`；或者干脆让 `sync` 返回新状态列表由调用方写回。补一条测试：改文件 → 同步 → 再同步 →
第二次必须提示「没有改动」。

### H5. 同一秒内、同样大小的改写被漏检（`changed` 只到秒）

`src/archive.zig:227-229`

```zig
if (@as(i64, @intCast(st.size)) != f.size) return true;
if (@as(i64, @intCast(st.mtime.toSeconds())) != f.mtime) return true;
```

why：NTFS 的 mtime 有 100ns 精度，这里截断到秒。用户用编辑器保存两次（`abc` → `xyz`，长度相同、
同一秒内）时 `changed` 返回 false，包不重打，界面说「没有改动」——用户以为同步了，实际没有。
`archive.zig:449-484` 的测试标题已经写明「changed sees size and mtime, not content」，所以这是已知取舍，
但它与「重新同步」按钮给用户的承诺冲突。

判据（实测）：同秒内把 `abc` 改成 `xyz`（size 不变）→ `changed=false`。

建议：至少把两条判据合起来看（同秒内 size 相同就再比一次 mtime 的纳秒部分，或记 `mtime_ns` 而不是秒）；
更稳的做法是记录内容哈希（`Wyhash` 一次 4KB 读够快），代价是添加时多读一遍文件——这在 `addFile`
里本来就已经把整个文件读进内存了。

## 4. 中

### M1. 写库失败后顶栏仍显示「已保存」

`src/app.zig:194-198`

```zig
fn afterWrite(s: *State) void {
    if (s.db()) |st| schema.touch(st, s.io, s.project_id) catch {};
    s.refresh();          // 失败时会 status = .failed
    s.status = .saved;    // ← 无条件覆盖
}
```

why：`refresh()` 里的 `loadCurrent() catch { s.failure(); return; }` 已经把状态设成 `.failed`，
下一行又改回 `.saved`。再叠加下面 M2 的吞错，用户看到的是「已保存」，而实际一笔都没写进去。

判据（实测）：`DROP TABLE nodes` 后调 `autoLayout`（它把每个 `updateNode` 的错误都 `catch {}`）→
`status=saved`，而 toast 是 `no such table: nodes…`。

建议：`afterWrite` 里先记住 `refresh` 的结果，只有成功才 `status = .saved`；`refresh` 改成返回 `!void`。

### M2. `autoLayout` / `repack` / `touch` 吞掉写库错误

`src/app.zig:464-472`、`src/app_files.zig:92-96`、`src/app_files.zig:66`、`src/app_files.zig:108-109`

why：`autoLayout` 的 `st.begin() catch {}`、逐行 `catch {}`、`st.commit() catch {}` 把布局写库的失败
全部吃掉，然后照常 `afterWrite()`。`repack` 的 `pack()/savePackage() catch {}` 同样：`attach` 已经
插入了 `files` 行，包却没存上，界面显示附件已添加，点「打开」才发现「附件包是空的」。

判据：`autoLayout` 的吞错已实测（M1 的复现同时证明）；`repack` 为读代码推断（要构造「文件系统可写、
BLOB 写入失败」的场景），但代码路径没有分支，`catch` 后直接返回。

建议：这两处至少 `s.failure()` 并保留 toast；`attach` 里包没存上应回滚 `files` 行（或把插入放到打包之后）。

### M3. 删除节点后附件包不再重新打包，包里留下孤儿条目

`src/app.zig:351-358`（`deleteNode`）→ `src/store_schema.zig:337-342`（FK 级联删 `files` 行）

why：级联只删数据库行，`packages.blob` 里的 tar 条目还在，工作副本里的文件也还在。包只增不减：
删得越多，包越大；把 `.db` 拿到别的机器上解包，会看到已删节点的文件。界面上「附件包」的大小
也会对不上文件列表。

判据（实测）：种子项目 → 删掉持有 `竞品要点.md` 的节点 → `files` 行 = 0，但重新解包 `packages.blob`
仍能取到该条目（`package still carries the deleted node's entry: true`）。

建议：`deleteNode` 里先收集将被级联删除的 `entry`，删除后 `c.remove(entry)` + `repack`；或者给包加一个
「只打包当前 `files` 行引用的条目」的约束（`pack` 改成接收 `files` 列表而不是扫目录——这样也顺带
解决 `attach` 失败留下的孤儿文件被打进包的问题）。

### M4. `unpack` 没有解压上限（zip bomb），并且会静默覆盖工作副本

`src/archive.zig:135-142`

why：`max_package_bytes` 只约束打包，不约束解包；`content` 用 `Writer.Allocating` 无 `.limited`。
一个 65 KB 的 blob 可以解出 64 MB（实测），再大一点就是内存耗尽；来源可以是「打开库…」拿到的
别人给的 `.db`。同处 `d.writeFile` 无条件覆盖同名文件——正常流程里 `restore` 只在目录为空时解包，
所以覆盖面有限，但 `unpack` 本身没有这个前提。

判据（实测）：65,205 字节 blob → 67,108,864 字节文件，过程无错误；覆盖测试中工作副本里本地改过的
`keep.md` 被包内副本替换。

建议：解包时累计 `written` 并对照 `max_package_bytes`（超了返回 `PackageTooLarge`）；每个条目写之前
若已存在，先比一次 size+mtime，不同则改名（`x (2).md`）而不是覆盖，或只在 `restore` 的空目录前提
下允许覆盖，并把这句话写进 `unpack` 的注释。

### M5. 「打开库…」把 ProjDesk 表写进任意 SQLite 文件，并报「已打开项目库」

`src/app.zig:251-270`

why：`openDb` 不做任何身份校验：任何 SQLite 文件都会被 `migrate` 建表，然后 `projects` 为空 →
界面上一片空白，toast 却是「已打开项目库」。用户的其他工具库被塞进 8 张表。

判据（实测）：造一个只有 `customers` 表的库 → `openDb` → `status=saved, projects=0,
toast="已打开项目库"`，该文件里多出 `projects/nodes/packages` 等表（3 张被抽查命中），`customers` 原样保留。

建议：先读 `meta.schema_version`，没有该键就拒绝并提示「这不是 ProjDesk 项目库」；确认是自己的库
（比如存在 `meta.app = 'projdesk'`）才 `migrate`。顺带修 `openDb` 的 OOM 路径：`app.zig:259-260`
先 `free(s.db_path)` 再 `dupe(...) catch return`，分配失败时 `db_path` 留着已释放的指针与旧长度，
`deinit` 会二次释放（内存分配失败才可达，属低概率内存安全问题）。

### M6. 测试往真实 `%LOCALAPPDATA%` 写目录，从不清理

`src/app.zig:117-131`（`initAt` 里 `cache_root = archive.defaultCacheRoot(gpa)`）、`src/archive.zig:344-349`

why：测试用 `State.initAt(tmp.db)`，但工作副本根仍是真实 `%LOCALAPPDATA%\ProjDesk\cache`，
目录名由**临时库路径**的哈希决定，于是每跑一次测试就多一批目录。约定是「测试用 tmpDir，
生产用 appdata，绝不把 appdata 写进测试」。

判据（实测）：`C:\Users\admin\AppData\Local\ProjDesk\cache` 下现有 **521** 个目录（审计开始 11:50 时是 432，
期间跑了几次 `nui test` 后涨到 521），时间戳与 `nui test` 的运行时间对应。

建议：给 `State.initAt` 加 `cache_root_override: ?[]const u8`（`Archive.init` 已有这个形状），
`Bench.init` 传 `{tmp}/cache`；顺手清掉那几百个残留目录。

### M7. 「推进阶段」在最后一个阶段回卷到第一个

`src/app.zig:389-398`

```zig
var next = list[0].id;                                  // ← 默认值就是第一个阶段
for (list, 0..) |row, i| {
    if (row.id == n.stage_id and i + 1 < list.len) next = list[i + 1].id;
}
if (next != n.stage_id) s.setStage(id, next);
```

why：节点已在最后一个阶段（发布/归档）时，`next` 停在 `list[0].id`，于是「推进」把它退回「立项」。
生命周期泳道（`view_lifecycle.zig:73-77`）的双击/右键直接调它，用户很容易撞上，而且方向是反的
（已完成的项目被打回开头）。

判据（实测）：最后一个阶段（id 5）的节点 `advanceStage` → 阶段变成 1（第一个）。

建议：`if (i + 1 < list.len) next = … else return;`（或 `next = n.stage_id` 保持不动）。

## 5. 低

| # | 位置 | 问题 | 判据 | 建议 |
| --- | --- | --- | --- | --- |
| L1 | `store.zig:118-120` | 三条 `PRAGMA` 任一失败时 `return error.Sqlite`，`self.db` 已打开却没 `close_v2`（`errdefer` 只 `FreeLibrary`） | 读代码推断 | 失败分支先 `_ = api.close_v2(handle)` |
| L2 | `store.zig:230-233` | `finalize` 的返回码被丢弃；`INSERT … RETURNING` 这类只在收尾时报错的语句会把失败当成功 | 读代码推断 | `finalize` 返回 `Error!void`，写路径 `try` |
| L3 | `store_schema.zig:177-182`、`:440-445` | `deleteProject` / `deleteFile` 不校验影响行数，删不存在的 id 也「成功」 | 读代码推断 | 与其它写一样 `requireRow` |
| L4 | `store_schema.zig:573-581` | `files.node_id` 为 NULL 时回落成 `0`，界面按 `node_id == n.id` 过滤，这条附件在任何节点下都看不见 | 读代码推断 | 存 `?i64`，或在文件表里显示「未归属」 |
| L5 | `archive.zig:291-298` | `isSafeEntry` 不拦 Windows 保留名（`CON`/`PRN`/`NUL`/`COM1`）、尾点/尾空格、冒号；`CON` 实测能写出来 | 实测：`CON` ACCEPTED、`trailing.md.` ACCEPTED | 加保留名与 `[:." ]` 结尾检查；`:` 一律拒绝 |
| L6 | `archive.zig:76-78` + `app_files.zig:120`、`:141` | `entryPath` 不做 `isSafeEntry`，`open`/`reveal` 也不做；外来 `.db` 的一条 `entry = "..\\..\\x.bat"` 会被拼成路径交给 `ShellExecuteW`（= 用户双击） | 读代码推断（`changed`/`remove` 是有校验的，`open`/`reveal` 没有） | 两个入口先 `isSafeEntry`，或断言最终路径以 `c.root` 开头 |
| L7 | `archive.zig:147-156` | `restore` 只在目录**完全为空**时解包；上一次解包中途失败会留下部分文件，之后永远不再解包，缺的附件点「打开」只会得到「没有能打开它的程序」 | 读代码推断 | 逐条判断「该条目是否存在」而不是判断目录空 |
| L8 | `archive.zig:302-314` | 重名到 1000 次时返回 `error.PackageTooLarge`，名字与原因不符 | 读代码推断 | 单独一个 `error.TooManyNames` |
| L9 | `seed.zig:195-217` | 文件先写盘、`commit`、再 `pack`+`savePackage`：pack 失败会留下「有项目、无包」的库；commit 失败则留下孤儿文件（下次 `pack` 会把它们打进包） | 读代码推断 | 打包放在 commit 前；或失败时删掉已写的文件 |
| L10 | `seed.zig:38-42` | 演示日期改成相对 `today` 的偏移后，任何断言绝对日期的测试都会随日期漂移（11:48 那次红门禁就是这么来的） | 实测：11:48 `tests_views` 期望 `2026-11-02`、实得 `2026-11-03` | 测试统一用注入的 `today` 加偏移推导期望值，不写死日期 |
| L11 | `model.zig:370-378` | `Date.parse` 接受负年份（`"-026-01-01"` → `year = -26`），`format` 又夹成 `0000-01-01`，往返不一致 | 实测 | 年要求 1..9999（或 0..9999） |
| L12 | `model.zig:367` | `Date.empty`（0-0-0）的 `epochDay` 是 -719560、`weekday = 1`；若哪天忘了给 `today` 赋值，逾期与时间轴会静默算错而不是报错 | 实测 | 给 `Date.empty` 加 `isSet()`，用到处断言 |
| L13 | `model.zig:237-259` | `treeOrder` / `childCount` / `depthOf` 都是「每层扫全表」，一帧里多次调用是 O(n²)；19 个节点无感，几千节点的项目会卡 | 读代码推断 | 先从 `nodes` 建一次 `parent → children` 索引 |
| L14 | `canvas_layout.zig:243-260`、`:301-303` | `fit()` 与 `snap()` 在生产代码里已无调用（`fit` 只被 `tests_layout` 用，`snap` 完全没人用） | grep 确认 | 删除或标注为「测试用」 |
| L15 | `archive.zig:234-246` | `openWithSystem`（已改成 `ShellExecuteW`）没有任何调用点，`app_files.open` 用的是 `nanoui.shell.openPath` | grep 确认 | 删掉，避免两份「打开文件」的实现 |
| L16 | `store.zig:139-160` | `errText` 把消息截到 300 字节、SQL 截到 120 字节，可能截在多字节字符中间（toast 里出现半截中文） | 读代码推断 | 截断点回退到 UTF-8 边界 |

## 6. 重点怀疑项逐条结论

| # | 怀疑项 | 结论 |
| --- | --- | --- |
| 1 | 悬垂切片 | **是缺陷**，两处（B1），实测段错误。其余 30+ 处已按 id 重查，是对的 |
| 2 | arena 生命周期 | 无缺陷。`deinit` 先逐个 `ArrayList.deinit(arena)`（对 arena 是 no-op）再 `arena.deinit()`，顺序正确；界面层的临时列表要么 `defer deinit`，要么用 `c.alloc()`（`Context.arena`，每帧回收，不 deinit 不是泄漏） |
| 3 | SQL | 无注入。所有值都走 `bind*`，`src/` 里没有把 `allocPrint` 结果拼进 SQL 的语句（grep 确认）；没有 `LIKE`；`createProject`/`deleteStage`/`seedDemo` 有事务；`migrate` 与 `autoLayout` 没有（H3/M2） |
| 4 | 符号与 ABI | 26 个入口（不是 36），签名逐个对过 sqlite3 文档，无错配：`bind_text/blob` 用 `SQLITE_TRANSIENT = -1`（`@bitCast(@as(isize,-1))` 正确）；`step` 区分 100/101；`column_blob` 与 `column_bytes` 配对、NULL 安全；DLL 缺失 → `error.LibraryMissing`，由 `State.broken()` 显示「打不开项目库」 |
| 5 | tar.gz | `pack` 确定性成立（同目录两次打包字节相同，实测）；`../`、`/abs`、`nested/x`、`a\b`、`C:x` 全部拒绝；但保留名/尾点可进包（L5），解包覆盖且无上限（M4） |
| 6 | sync 判定 | 秒级粒度会漏检（H5）；`syncAndPack` 返回 `null` 仅表示「一条都没变」，语义没问题，问题是 `sync` 从不回写行（H4） |
| 7 | 日期 | `2026-02-30` → `null`；闰年与 1969–2200 往返正确；`weekday` 用 `@mod`（非负）；`isOverdue` 依赖 `stage.is_done`，与 `stageProgress` 的「阶段标记完成即全完成」自洽（是设计选择，不是 bug）；两个小问题见 L11/L12 |
| 8 | 迁移 | 连开两次幂等（8 张表）；`VersionTooNew` 会写（H2）；无事务（H3） |
| 9 | 附件与库文件 | 承诺不成立（B2） |
| 10 | 崩溃面 | 无 `@panic`/`unreachable`/`catch unreachable`；树的递归/回溯都有 64 层 guard；崩溃点两个：`@intCast`（H1）与 UAF（B1） |

## 7. 残余风险（修完上面的条目后仍需知道）

1. **附件包全在内存里**：打包/解包峰值约为包大小的 2–3 倍，256 MB 上限下最坏 ~700 MB。这是已声明的
   取舍，但「打开库…」拿到的外来库可以把包做得更大（M4），叠加后是真实的 OOM 面。
2. **WAL + 单连接 + 主线程**：没有并发问题，也没有崩溃恢复测试；建议加一条「写到一半杀进程再打开」
   的恢复测试（`PRAGMA integrity_check`）。
3. **测试覆盖缺口**：产物状态点（B1）、重新同步（H4）、`advanceStage`（M7）、删除后的包（M3）、
   外来库（M5）都没有测试。这五条正好是本次发现里最容易回归的几条。
4. **`openDb` 的 OOM 路径**（M5 末）是唯一一处内存安全问题，只在分配失败时可达。

## 8. 探针与复现

```
.agentcache/audit/
  probe/                     src/ 的只读副本 + 探针
    src/probe_data.zig       23 项：日期边界、pack 确定性、同秒改写、恶意条目、zip bomb、
                             覆盖、VersionTooNew 写入、WAL 备份、迁移幂等、删除后的孤儿条目、
                             advanceStage 回卷、UAF、外来库、吞错后仍显示已保存
    src/tests_panic.zig      坏行（prio=-1 / ord=2^32）→ loadProject
    src/tests.zig            只 import 上面两个
  appdata/                   探针运行时被重定向的 LOCALAPPDATA
```

重跑：

```powershell
cd D:\dev\myproj\.agentcache\audit\probe
$env:LOCALAPPDATA="D:\dev\myproj\.agentcache\audit\appdata"
$env:ZIG_GLOBAL_CACHE_DIR="C:\Users\admin\AppData\Local\zig"   # 复用已缓存的 nanoui，不联网
zig build test -Dportable=true    # 22 pass + 1 crash（crash 是 B1 的复现）
zig build panic-probe             # H1 的复现
```

注意：`probe/` 里是 11:50 的 `src/` 快照；除 `canvas_layout.zig`（之后有人重写了 `connector`，已复读、
无新问题）外，其余文件与当前 `src/` 逐字节一致。
