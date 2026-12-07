# 基准测试与调优记录（S12/S13）

本文说明 `moonsearch` 的基准口径、复现方式、实测结果和后续调优清单。S12 起主口径改为
可由干净克隆重建的确定性合成数据集；私有工作树只作为补充快照，不再作为验收依据。
S13 在同一数据集、同一机器上重跑 12 项基准，验证 DB 格式优化的体积收益并确认其余
目标不回退。

原始报告由 `bench/run_bench.py` 生成：

- `bench/results.md` / `bench/results.json`：**主口径**，`synthetic-1m`，
  1,030,056 条目。
- `bench/results-private.md` / `bench/results-private.json`：**补充口径**，私有三根
  快照，1,030,289 条目；无法由干净克隆重建。
- `bench/fsearch-compare/results-synthetic-300k.md`：可复现的 FSearch 同条件对照，
  300,000 条目。
- `bench/fsearch-compare/results-plugin.md`：2026-11-18 的私有历史快照，仅作参考。

## 1. 测量口径

| 指标 | 工具 | 口径 |
| --- | --- | --- |
| 建索引 | `index --stats` + `/usr/bin/time -l` | 扫描、构建 `Store`、字典/范围/posting、原子写库的总墙钟；RSS 为进程峰值 |
| 数据库加载 | `moonsearch-bench` | `Index::read_database` 单次调用的墙钟，不含查询 |
| 引擎延迟 | `moonsearch-bench` | 一次加载后，对 `exec_indexed` / `exec_scan_with` 采样；包含查询编译，与 CLI 每次调用一致。`moonbitlang/core/bench` 用原生单调时钟，批量到约 100 ms，取中位数 |
| CLI 墙钟 | `bench/run_bench.py` | 正常可执行文件的一次完整调用：解析参数、加载数据库、执行、格式化、退出；一次热身后的 3 次中位数 |
| 查询态 RSS | `/usr/bin/time -l` | 一次 `count --engine bitmap report` 的进程峰值 |
| 索引体积 | `info` | 各 section 的字节数；基础体积分别按“序列化 NAMES”和“原始 NamePool”两种口径计算，见 §3.4 |

引擎延迟与 CLI 墙钟刻意分开：前者回答“索引结构本身多快”，后者回答“用户敲一次命令
等多久”。当前 CLI 每次调用都要重新加载数据库，所以 CLI 墙钟由加载时间主导。

**冷/热缓存。** 本文所有加载与查询数字都是**热页缓存**：数据库刚由建索引写出或刚被
基准进程读过，没有执行 `purge`/`drop_caches`。因此它们不代表冷盘首次读取；冷启动可能
更慢。建索引本身是对目录树的一次性扫描，文件元数据是否在缓存中取决于运行前的系统状态，
本文没有单独控制。没有测量冷缓存数字，也不把热缓存数字说成冷启动。

**单次/中位数。** 建索引和数据库加载是单次墙钟；引擎延迟是进程内 5 次采样的中位数；
CLI 是 3 次采样的中位数；RSS 是单次峰值。

**环境。** Apple M4 Pro、48 GiB、macOS 26.6.2、MoonBit `0.1.20261126 (ccd306a
2026-11-26)`、release 构建。S13 的 12 项复测在 2026-11-28 18:35（本地）前后进行，
测量窗口内 1 分钟 load average 为 15–22、15 分钟为 42–48；同日 18:33 的前后格式
对比另有一次索引构建，1 分钟 load 峰值为 62。机器并非空闲，绝对延迟偏保守；前后
对比使用同一时段内交替构建的两个二进制，方向和量级不受负载影响。测量提交见
`bench/results.json` 的 `machine.commit` 字段。

S12 的环境记录保留在历史结果中：测量期间（2026-11-28 15:10–15:21）1 分钟 load
12–17、15 分钟 32–54。

## 2. 复现

主基准完全由仓库内脚本生成，不读取用户目录：

```bash
# 1. 生成确定性数据集：1,030,056 条目，稀疏文件，固定 mtime
python3 bench/gen_dataset.py --dir bench/.data/synthetic-1m --entries 1030056 \
  --reference-time 2026-11-28T00:00:00Z \
  --manifest-json bench/.data/synthetic-1m.manifest.json

# 2. 构建 release 二进制并跑 12 项基准
moon build --target native --release
python3 bench/run_bench.py --label synthetic-1m \
  --root bench/.data/synthetic-1m --rebuild-index

# 3. 随时重新计算 manifest（不生成文件）
python3 bench/gen_dataset.py --manifest-only --dir bench/.data/synthetic-1m
```

生成器对固定 `--reference-time` 是确定性的：名字、扩展名、大小和相对 mtime 都由条目
序号推导，不使用随机数；文件是稀疏文件，不写内容。主数据集 manifest：

```text
entries              1,030,056 (103,006 folders + 927,050 files)
total_file_bytes     7,870,520,001
manifest_sha256      d907e16671e4547db803a128098df08f28c139e56c776e7a19d69c46aaed6c81
manifest_fields      relative_path, type, size, mtime_seconds
```

`bench/.data/` 与 `bench/.work/` 在 `.gitignore` 中，生成物不提交；脚本、manifest
命令和哈希提交。FSearch 对照的生成与运行命令见 §6 和
`bench/fsearch-compare/README.md`。

**根路径长度会影响数据库体积。** NAMES 里的根条目和 PARENT_PATHS 保存绝对根路径，
trigram 也会索引根名；同一棵 manifest 相同的树放在更短路径下，数据库会更小。S12
在临时克隆 `/tmp/moonsearch-s12-clean` 上按上面的命令复测，得到 1,030,056 条目、
相同 manifest 哈希，但数据库 108,016,661 B（2.78×）、构建 25.1 s、加载 184 ms、
查询态 RSS 326.8 MiB；S12 工作区记录的是 110,179,928 B（2.86×）、28.4 s、
183 ms、332.4 MiB。条目数、manifest 哈希和查询命中完全一致，差异来自根路径前缀长度
和运行时负载。S13 的前后对比在同一个工作树内、对同一个根路径字符串构建 v3.2 与 v3.3
数据库，因此 section 体积可直接比较；换到长度不同的路径时绝对字节会变，比值基本不变。
比较索引体积时应同时记录根路径，或统一在固定长度路径下测量。

### 2.1 干净克隆验证

S12 曾用 `git clone --branch moonsearch-s12 --single-branch <repo>
/tmp/moonsearch-s12-clean` 后执行同一组命令，得到 12 项中 11 项达标、体积
2.78×（序列化 NAMES）/ 1.61×（原始 NamePool）。该会话的数字属于 v3.2 格式，保留作
历史记录。

S13 没有重复干净克隆，而是在 s13 工作树内用同一 `gen_dataset.py` 和同一
`--reference-time` 重新生成数据集（manifest 哈希与 S12 完全一致），再用同一份
`run_bench.py` 复测。格式对比另外用 HEAD `1b92b27` 的二进制在同一数据集上先构建一次
v3.2 数据库，两个数据库的根路径字符串相同，因此 section 体积可直接比较。需要更严格
的独立复现时，按上面的命令在干净克隆中重建即可；v3.2 不能读取 v3.3 数据库，反之亦然，
升级路径是重新执行 `index`。

`bench/results*.json` 的 `machine.commit` 记为 `1b92b27-dirty`：记录由基于 `1b92b27`
的 S13 工作树产生，该工作树未再改动地提交为 `2faef06`（`fix(S13)`）。提交后在同一
机器上复跑一次确认，数据库仍为 60,335,517 B、1.11× / 0.46×、查询态 RSS 265.8 MiB，
加载 169 ms；§3 的延迟数字保留首次记录，两次的差异属于同机负载噪声。

FSearch 一侧需要外部 FSearch checkout，不能由本仓库单独重建；S12 已用按
`bench/fsearch-compare/README.md` 构建的 harness 验证命中数与 TSV 一致，S13 不修改
查询语义，因此 §6 的对照结果不变。

`run_bench.py` 在数据库缺失或传入 `--rebuild-index` 时先建索引，并把建索引的时间、
RSS 和 `--stats` 摘要写进 `<work-dir>/<label>-index.json`；复用数据库时读取该文件。

`moonsearch-bench` 也可以单独使用：

```bash
moon run cmd/moonsearch-bench -- --database DB --engine bitmap --runs 10 'report'
moon run cmd/moonsearch-bench -- --database DB --engine scan   --runs 10 'report'
moon run cmd/moonsearch-bench -- --database DB --engine bitmap --count 'ext:mp4'
moon run cmd/moonsearch-bench -- --database DB --engine bitmap --first 20 ''
```

它每次输出一行 `LOAD` 和若干行 `BENCH`（TSV，最后一列是核心库的 JSON 摘要），不
打印命中路径，因此适合脚本和录屏之外的精确测量。

## 3. 主口径：确定性合成数据集（1,030,056 条目）

数据：103,006 个文件夹、927,050 个文件、145,930 个不同名字；S13 v3.3 数据库
57.5 MiB（60,335,517 字节），S12 v3.2 为 105.1 MiB（110,179,928 字节）。构建参数与
manifest 见 §2；下列 12 项为 S13 复测值。

### 3.1 十二项验收目标

目标来自 `MIGRATION_PLAN.md` §10.1，建索引/加载/RSS 按条目数线性折算
（1,030,056 / 1,000,000 = 1.030056）。

| # | 项目 | 目标（1M） | 折算目标 | 实测 | 结论 |
| ---: | --- | ---: | ---: | ---: | --- |
| 1 | 扫描 + 建索引 | < 90 s | 92.7 s | 28.4 s | 达标 |
| 2 | 数据库加载 | < 800 ms | 824 ms | 173 ms | 达标 |
| 3 | `ext:jpg` bitmap | < 1 ms | — | 42.3 µs | 达标 |
| 4 | `ext:jpg size:>1mb` | < 5 ms | — | 67.6 µs | 达标 |
| 5 | `ext:jpg size:>1mb dm:lastweek` | < 8 ms | — | 88.5 µs | 达标 |
| 6 | `report` | < 20 ms | — | 2.15 ms | 达标 |
| 7 | `report pdf` | < 40 ms | — | 2.22 ms | 达标 |
| 8 | `*.pdf`（glob） | < 120 ms | — | 78.39 ms | 达标 |
| 9 | `count ext:mp4` | < 1 ms | — | 38.2 µs | 达标 |
| 10 | 空查询 + `-n 20` | < 1 ms | — | 37.3 µs | 达标 |
| 11 | 索引额外体积 | < 1.5× | — | 1.11× / 0.46× | 达标 |
| 12 | 查询态常驻内存 | < 400 MB | 412 MiB | 265.8 MiB | 达标 |

第 11 项的两个数字分别是“序列化 NAMES”与“原始 NamePool”口径，定义和拆分见 §3.4。
S13 在 1,030,056 条目主口径上 12 项全部达标。

### 3.2 引擎延迟

`moonsearch-bench` 一次加载后采样，包含查询编译。中位数：

| 查询 | 目标 | bitmap 中位数 | scan 中位数 | 命中 | 结论 |
| --- | ---: | ---: | ---: | ---: | --- |
| `ext:jpg` | < 1 ms | 42.3 µs | 46.80 ms | 927 | 达标 |
| `ext:jpg size:>1mb` | < 5 ms | 67.6 µs | 53.98 ms | 3 | 达标 |
| `ext:jpg size:>1mb dm:lastweek` | < 8 ms | 88.5 µs | 61.42 ms | 0 | 达标 |
| `report` | < 20 ms | 2.15 ms | 50.23 ms | 30,805 | 达标 |
| `report pdf` | < 40 ms | 2.22 ms | 52.57 ms | 930 | 达标 |
| `*.pdf` | < 120 ms | 78.39 ms | 74.17 ms | 930 | 达标 |
| `source map` | < 40 ms | 10.81 ms | 52.40 ms | 2,111 | 达标 |
| `count ext:mp4` | < 1 ms | 38.2 µs | — | 925 | 达标 |
| 空查询 + `-n 20` | < 1 ms | 37.3 µs | 40.7 µs | 1,030,056 | 达标 |

与 S12 相比，bitmap 查询都在微秒到毫秒量级内小幅波动（`report` 1.96 → 2.15 ms、
`*.pdf` 72.71 → 78.39 ms），处于同机负载噪声范围；查询路径本身未改动。

### 3.3 CLI 墙钟

每次 CLI 调用都重新加载数据库，因此这一列是用户可见成本，不是 §3.2 的引擎成本。
一次热身后的 3 次中位数：

| 命令 | 引擎目标 | 中位墙钟 | 最小墙钟 |
| --- | ---: | ---: | ---: |
| `search 'ext:jpg'` | 1.0 ms | 206.3 ms | 203.8 ms |
| `search 'ext:jpg size:>1mb'` | 5.0 ms | 191.5 ms | 189.3 ms |
| `search 'ext:jpg size:>1mb dm:lastweek'` | 8.0 ms | 180.1 ms | 176.6 ms |
| `search 'report'` | 20.0 ms | 215.1 ms | 214.2 ms |
| `search 'report pdf'` | 40.0 ms | 212.4 ms | 206.2 ms |
| `search '*.pdf'` | 120.0 ms | 288.5 ms | 286.0 ms |
| `search 'source map'` | 40.0 ms | 223.0 ms | 220.2 ms |
| `count 'ext:mp4'` | 1.0 ms | 193.6 ms | 189.5 ms |
| `search -n 20 ''` | 1.0 ms | 203.5 ms | 193.5 ms |

CLI 墙钟由约 173 ms 的数据库加载主导；引擎本身是几十微秒到几十毫秒。交互式反复查询的
瓶颈在加载，不在查询算子。

### 3.4 索引体积：两种口径

第 11 项目标写作“< 1.5× 名字池+条目”。这个分母有两种合理解释，本文同时报告：

| 口径 | 基础体积（分母） | S12 额外 | S12 倍数 | S13 额外 | S13 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 序列化 NAMES | 28,554,707 B（NAMES + FOLDERS + FILES） | 81,625,221 B | 2.86× | 31,780,810 B | **1.11×** |
| 原始 NamePool | 41,412,771 B（`name_bytes` + FOLDERS + FILES） | 68,767,157 B | 1.66× | 18,922,746 B | **0.46×** |

- 序列化口径对应数据库里实际写出的 NAMES 段（前向编码后 949,203 B），是
  `bench/run_bench.py` 的 base 定义，也是更严格的口径。
- 原始口径使用 `index --stats` 报出的 `name_bytes`（13,807,267 B，即名字原始字节
  总和），更接近“名字池”的字面含义，也更宽松。
- 两种口径在 S13 后都低于 1.5×：严格口径 1.11×，宽松口径 0.46×。

Section 明细（同一数据集、同一根路径字符串）：

| Section | S12 字节 | S13 字节 | 变化 |
| --- | ---: | ---: | ---: |
| names | 949,203 | 949,203 | — |
| folders | 3,502,204 | 3,502,204 | — |
| files | 24,103,300 | 24,103,300 | — |
| ranges | 50,678,777 | **12,792,885** | −74.8% |
| parent-paths | 13,439,312 | **1,480,793** | −89.0% |
| postings | 11,890,699 | 11,890,699 | — |
| order | 4,120,224 | 4,120,224 | — |
| dict | 1,495,802 | 1,495,802 | — |
| excludes | 4 | 4 | — |
| roots + checksum + header/table | 403 | 403 | — |
| **total** | **110,179,928** | **60,335,517** | −45.2% |

`ranges` 的五个核心字段在 S13 后逐字段字节（字段头 9 B + varint body）：

| 字段 | 条目数 | S12 字节 | S13 字节 |
| --- | ---: | ---: | ---: |
| size | 1,030,056 | 12,360,677 | 3,977,183 |
| mtime | 1,030,056 | 12,360,677 | 2,426,111 |
| depth | 1,030,056 | 12,360,677 | 2,064,410 |
| childcount | 103,006 | 1,236,077 | 206,100 |
| parent | 1,030,055 | 12,360,665 | 4,119,077 |
| **合计** | | **50,678,777** | **12,792,885** |

**S13 做了什么。** `RANGES` 原来对每个条目的每个核心字段都存一对定宽
`(i64 value, u32 id)`，共 12 B/条。S13 按 `(value, id)` 顺序编码：首值定宽，随后值列
写非递减的 `uvarint64` 增量，id 列写 `zigzag varint` 增量（同一值内递增、跨值可为
负）。`size`/`mtime`/`depth`/`parent` 的排序后值增量都很小，因此五个字段从 50.7 MB
降到 12.8 MB。`PARENT_PATHS` 原来每条写完整绝对路径，S13 改为与 `NAMES` 相同的前缀
压缩（`prefix_len` + 差异后缀），13.4 MB 降到 1.5 MB。`postings` 已是 delta-varint，
`order` 是稠密排列，二者未动。

**余额。** 额外体积剩余 31.8 MB（序列化口径）/ 18.9 MB（原始口径），主要是
`postings` 11.9 MB、`order` 4.1 MB、`dict` 1.5 MB 和压缩后的 `ranges` 12.8 MB；
都低于预算，S13 不再继续压缩。

### 3.5 数据库加载：S12/S13 前后

| 数据集 | S12 前 | S12 后 | S13 | 目标（折算） | 结论 |
| --- | ---: | ---: | ---: | ---: | --- |
| 私有三根，约 1,030,28x 条目 | 949 ms | 192 ms | 198 ms | 824 ms | 达标 |
| 合成，1,030,056 条目 | — | 183 ms | 173 ms | 824 ms | 达标 |

S13 在同一会话中交替构建 v3.2 与 v3.3 数据库后各测一次 `moonsearch-bench` 的
`LOAD`：v3.2 231.5 ms、v3.3 177.3 ms；`run_bench.py` 的正式复测为 173 ms。变快主要
因为读取的 RANGES 字节从 50.7 MB 降到 12.8 MB，varint 顺序解码没有抵消 I/O 收益。

S12 前，普通加载会用 `validate_canonical_order` 为每个同名条目物化完整路径，验证
ORDER 的 `(name, path)` 全序；在 1M 条目上这一步约占 740 ms。S12 把完整路径 tie-break
移入 `verify=true` 深语义分支（与 S08 的加载分层一致），普通加载保留：

- ORDER 是 `0..total-1` 的排列、无重复、id 在范围内；
- 相邻条目的名字非递减（按名字排序的查询不会在乱序 ORDER 上提前停止）。

`verify=true` 仍执行完整规范顺序、字典/范围/posting/父路径的语义重算。实测
`info --verify` 在 S13 合成库上 2.17 s（S12 合成/私有库为 2.13–2.23 s）；这是显式的
深度校验成本，不是普通加载路径。

当前 `search`/`count` 默认对持久化库做 full CRC 校验（`crc=true`），不重建派生索引。
在同一 1,030,056 条目、58 MB 数据库上，release CLI 的 5 次 `--stats` 加载读数为：
默认 273–287 ms（中位 278 ms），`--no-verify` 154–179 ms（中位 155 ms），即一次线性
CRC 扫描约 120 ms。上面的 `LOAD` 基准仍测原始解码成本，bench 显式传 `crc=false`；两者
不要混用，CLI 用户看到的是含校验的数字。

**1M 折算方法。** 目标按 `800 ms × 条目数 / 1,000,000` 线性折算；实测是单次
`Index::read_database` 墙钟，不含查询与进程启动。

### 3.6 建索引与 trigram

`--stats` 细节：`scan: 26,333 ms`，`database: 60,335,517 bytes`，
`names: 1,030,056 names, 13,807,267 bytes`，`extensions: 11`，`hidden: 916`，
`ranges: size=1030056 mtime=1030056 depth=1030056 childcount=103006 parent=1030055`，
`trigram: 872 keys, 11,745,410 postings, 0 short names, 2 stop-grams, 46,981,640 B`。

建索引峰值 RSS 489.9 MiB（S12 681.3 MiB；S13 不再为每个范围字段拼接完整的定宽
`(value, id)` 临时缓冲），查询态 RSS 265.8 MiB。trigram 在这个数据集上只增加 872 个
键，因为名字模板重复度高；它的收益仍集中在名字子串查询（§3.2 的 `report`、
`source map`）。

### 3.7 同会话前后对比与不回退检查

在 load average 13.8 / 17.6 / 23.5（1/5/15 分钟）的窗口内，用 HEAD `1b92b27` 的
二进制和 S13 二进制对同一数据集各跑一次完整 12 项（两个数据库的根路径字符串相同）：

| 指标 | S12/HEAD | S13 | 变化 |
| --- | ---: | ---: | ---: |
| 数据库字节 | 110,179,928 | 60,335,517 | −45.2% |
| 建索引墙钟 | 29.6 s | 28.4 s | −4.1% |
| 建索引峰值 RSS | 680.3 MiB | 489.9 MiB | −28.0% |
| `LOAD`（bitmap） | 187.2 ms | 173.0 ms | −7.6% |
| 查询态 RSS | 332.2 MiB | 265.8 MiB | −20.0% |

bitmap 查询中位数在 ±10% 内波动（`source map` +10.1%、`ext:jpg` +8.3%、
`ext:jpg size:>1mb` −17.1%），绝对值仍远低于各自目标（例如 `source map` 10.8 ms
对 40 ms、`*.pdf` 78.4 ms 对 120 ms）。scan 引擎中位数比 HEAD 高 5–13%；scan 只接收
`Store`，而 FOLDERS/FILES/NAMES/ORDER 两个格式逐字节相同，且同一个 S13 二进制在两个
同格式数据库之间稳定在 48.9–49.1 ms（HEAD 为 44.5–48.2 ms 且方差更大），因此这不是
DB 格式导致的查询回归，更可能是二进制布局与负载噪声。scan 是调试/oracle 路径，不在
12 项硬目标内，此处保留为观测项；需要严格判定时应在空闲机器上重复对拍。

## 4. 补充口径：私有三根快照（1,030,289 条目）

数据：`~/Documents/workspace/{app,dashou-plugin,plugin}`，93,693 个文件夹、
936,596 个文件、171,486 个不同名字；S13 v3.3 数据库 60.6 MiB（63,524,666 B），
S12 v3.2 为 109.7 MiB。该树是私有工作区，**不能由干净克隆重建**，只用于交叉验证
主口径，不替代主口径。S13 复测时树与 S12 略有变化（+12 条目），因此下面给出本次
manifest。

各根的 metadata manifest（字段同上）：

| 根 | 条目 | manifest SHA-256 |
| --- | ---: | --- |
| `~/Documents/workspace/app` | 302,307 | `33b3ab1702b22c5d9eddc81a645c356a430229c171708ff098fc967511e67a5b` |
| `~/Documents/workspace/dashou-plugin` | 705,457 | `a35a238845057f845b077aae232c95370b1c6b66265a68acb7913c1df7a16243` |
| `~/Documents/workspace/plugin` | 22,525 | `a1c91b0f02593e19c8a2ad3682bf0144670b93f99e6c4cab45127ee66990c3bc` |

实测：构建 32.4 s、加载 198 ms、查询态 RSS 303.0 MiB；索引额外体积
1.10×（序列化 NAMES）/ 0.44×（原始 NamePool）。S13 的 `ranges` 是 10,049,334 B
（S12 50,577,557 B），`parent-paths` 1,569,369 B（S12 13,439,xxx B），与合成库
方向一致，说明体积收益不是合成数据特有的。

| 查询 | 目标 | bitmap 中位数 | scan 中位数 | 命中 | 结论 |
| --- | ---: | ---: | ---: | ---: | --- |
| `ext:jpg` | < 1 ms | 38.4 µs | 50.00 ms | 73 | 达标 |
| `ext:jpg size:>1mb` | < 5 ms | 347.1 µs | 60.63 ms | 2 | 达标 |
| `ext:jpg size:>1mb dm:lastweek` | < 8 ms | 3.71 ms | 64.73 ms | 0 | 达标 |
| `report` | < 20 ms | 80.6 µs | 54.11 ms | 419 | 达标 |
| `report pdf` | < 40 ms | 284.1 µs | 57.39 ms | 0 | 达标 |
| `*.pdf` | < 120 ms | 87.73 ms | 82.70 ms | 4 | 达标 |
| `source map` | < 40 ms | 13.29 ms | 55.28 ms | 2,445 | 达标 |
| `count ext:mp4` | < 1 ms | 38.7 µs | — | 25 | 达标 |
| 空查询 + `-n 20` | < 1 ms | 38.6 µs | 42.1 µs | 1,030,289 | 达标 |

完整的 section 表与两种体积口径见 `bench/results-private.md`。

## 5. 调优清单

按预期收益排序，均尚未实现；实现后需要重跑本文的两份报告。S13 已完成原清单中的
`RANGES` 增量编码与 `PARENT_PATHS` 前缀压缩。

1. **CLI 交互延迟**。每次调用加载约 173–198 ms；引擎只需几十微秒到几十毫秒。
   中期方案是常驻进程（daemon/keep-alive）或共享内存缓存；短期在文档中明确
   “单次 CLI 不是 1 ms 级路径”。
2. **稠密范围切片的位图构建**。`RangeIndex::slice` 先复制并全局排序 id，再逐个
   `Bitmap::add`；密集的 `size:>1kb`、`dm:thisyear` 仍达到十几毫秒。按 65536 分块
   排序或直接遍历小集合查值可把密集范围降到个位数毫秒。
3. **`*.ext` 的 glob 快路径**。`*.pdf` 与 `ext:pdf` 语义近似，编译器可在纯净
   `*.ext` 模式上直接取扩展名字典。需要扫描引擎保持等价，避免两引擎分叉。
4. **建索引峰值 RSS**。构建期 489.9 MiB（1M）/ 204 MiB（300k），查询态只有
   265.8 MiB。可把 trigram 构建拆成分片、尽早释放哈希表，或两遍扫描。
5. **冷缓存基准**。本文没有冷盘数字；如需验收冷启动，应在独立机器上用 `purge`
   或重启后测量，并单独列表。

## 6. 与 FSearch 的同条件对照

评审反馈要求补足上游依据和同条件对照。本节使用 FSearch 自身的 core library
（无 GUI）在同一棵确定性合成树上测查询，回答“单遍逐条目求值”与“索引候选生成 +
集合代数”在同数据、同查询下的实际差异。完整表格、原始 TSV 和复现脚本在
`bench/fsearch-compare/`；主报告是 `results-synthetic-300k.md`。

### 6.1 方法

- 上游：FSearch 0.3-dev，commit `1208a34`。查询路径是单遍、逐条目求值：
  `src/fsearch_database_index_store.c:227` 的 worker 对每个 entry 调用
  `fsearch_query_match()`；`:1401` 的 `index_store_search()` 按线程切分；
  `src/fsearch_query.c:138` 的 `matches()` 对查询树做 AND/OR 短路。因此不存在
  “每个条件遍历一遍”。
- 数据：`bench/.data/synthetic-300k`，30,000 个文件夹 + 270,000 个文件 =
  300,000 个条目；manifest SHA-256
  `4cc38f9684090e853b1583a03e9e503cf701a97e76ddf3ae3bd1da53d3db18cf`。
- 口径：FSearch worker pool 固定 1 线程，与单线程 moonsearch 对齐；预热 2 次后取
  11 次运行的中位数。FSearch 的构建 3.87 s 是内存索引构建，不含持久库写入。
- 缓存：查询都在索引驻留后测量（FSearch 先建内存索引并热身，moonsearch 先加载
  数据库）；构建与加载是单独的冷路径，不计入查询延迟。均为热缓存。
- 结果模式：`bitmap` 只取集合基数；`bitmap full` 额外按规范顺序遍历并物化命中
  （`--first 400000`，大于命中数），与 FSearch 完整搜索同形。两者分开，避免把
  “集合大小”当成“完整搜索结果”。
- moonsearch 的扫描引擎与位图引擎共用词法/语法/谓词，FSearch 与扫描引擎在语义上
  同构，因此“扫描 → 位图”的差异可以归因于候选源替换。
- Everything 闭源，只作语义参考，不作为性能基线。

### 6.2 可复现结果（300,000 条目，毫秒）

| 查询 | 命中 | FSearch 1T | scan | bitmap count | bitmap full | FSearch/full |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 空查询 | 300,000 | 0.439 | 4.353 | 0.032 | 0.695 | 0.63× |
| `ext:jpg` | 269 | 5.663 | 11.987 | 0.034 | 2.627 | 2.16× |
| `ext:jpg size:>1mb` | 0 | 5.610 | 14.085 | 0.041 | 0.436 | 12.86× |
| `report` | 8,972 | 7.148 | 12.705 | 0.660 | 1.347 | 5.31× |
| `report pdf` | 271 | 7.502 | 13.309 | 0.673 | 3.404 | 2.20× |
| `source map` | 614 | 10.556 | 13.354 | 2.439 | 5.849 | 1.80× |
| `*.pdf`（glob） | 271 | 6.608 | 19.323 | 21.343 | 24.043 | 0.27× |
| `regex:^report.*\.pdf$` | 270 | 6.351 | 19.893 | 21.287 | 24.182 | 0.26× |
| `a`（1 字节） | 119,812 | 7.275 | 13.190 | 15.175 | 17.227 | 0.42× |
| `ab`（2 字节） | 0 | 8.331 | 13.784 | 15.398 | 15.956 | 0.52× |
| `size:>1kb`（稠密） | 283,530 | 4.578 | 6.644 | 15.082 | 15.741 | 0.29× |
| `dm:thisyear` | 233,916 | 5.099 | 6.758 | 9.456 | 10.064 | 0.51× |
| `path:src` | 150,760 | 66.992 | 104.297 | 105.228 | 105.936 | 0.63× |
| `package.json` | 0 | 7.593 | 12.076 | 0.035 | 0.430 | 17.66× |
| `node_modules` | 3,750 | 10.214 | 11.997 | 0.231 | 4.022 | 2.54× |
| `.js` | 54,138 | 9.560 | 13.832 | 4.097 | 4.823 | 1.98× |

完整 34 条查询见 `bench/fsearch-compare/results-synthetic-300k.md`。

关键读数：

- 选择性高且可索引的完整搜索相对 FSearch 单线程快 1.15–24.67×（`size:>1mb` 1.15×、
  `source map` 1.80×、`report` 5.31×、`package.json` 17.66×、`ing` 24.67×）；对这些
  可索引查询，count 路径为 0.032–4.097 ms，FSearch 同查询为 3.007–10.965 ms
  （同会话逐查询配对）。
- 退化查询（短 needle、stop-gram、glob/regex/`path:`、稠密范围、空查询）的
  `FSearch/full` 为 0.26–0.63，即 moonsearch 慢 1.6–3.8×。`path:src` 两边都在
  100 ms 级，是共同瓶颈。
- 结果物化不可忽略：空查询 0.032 → 0.695 ms，`report` 0.660 → 1.347 ms，
  `source map` 2.439 → 5.849 ms。
- 成本由 posting 长度/候选规模决定，不由命中数决定：`source map` 614 命中要
  2.439 ms，`package.json` 0 命中只要 0.035 ms。
- 两处命中数差异是解析语义，不是缺条目：`ext:jpg OR ext:png` 差 14 个隐藏
  `.png`（moonsearch 把前导点视为无扩展名，FSearch 报 `png`）；`dm:lastweek`
  FSearch 解释为上一个日历周，moonsearch 解释为过去 7 天，268 个 0–4 天前的文件
  只落在后者。
- **FSearch 绝对值受机器负载影响**。同一天两次干净克隆会话的 `report` 为
  7.15/8.86 ms（`FSearch/full` 5.31/6.58×），更早一次工作区测量为 19.71 ms
  （14.06×）。本表取 11 次采样的干净克隆会话，**表中倍数与本段所有倍数都是同会话测量，
  跨机器、跨负载不可逐位复现**；方向性结论稳定：可索引的高选择性查询明显更快，
  短 needle / stop-gram / glob / regex / `path:` / 稠密范围更慢。跨会话比较时应重测
  两侧，而不是只引用倍数。

### 6.3 历史私有快照（2026-11-18，297,595 条目）

`results-plugin.md` 使用 `~/Documents/workspace/plugin` 的 2026-11-18 快照，
不是主口径，也不能由干净克隆重建。代表性读数：

| 查询 | 命中 | FSearch 1T | bitmap count | bitmap full | FSearch/full |
| --- | ---: | ---: | ---: | ---: | ---: |
| `report` | 192 | 14.403 | 0.049 | 2.730 | 5.3× |
| `source map` | 450 | 15.995 | 3.741 | 6.874 | 2.3× |
| `a`（1 字节） | 172,894 | 10.110 | 10.942 | 11.841 | 0.85× |
| `*.pdf` | 0 | 13.866 | 14.415 | 14.757 | 0.94× |
| `path:src` | 14,367 | 80.982 | 123.016 | 127.574 | 0.63× |
| `size:>1kb` | 201,582 | 6.729 | 10.454 | 11.470 | 0.59× |

它与合成主口径的方向一致：可索引的高选择性查询领先，glob/regex/`path:`/短 needle/
稠密范围落后。旧表里的符号链接计数差异只适用于该私有树，不适用于合成树。

### 6.4 构建、更新与内存

合成 300k（可复现）：

| 指标 | moonsearch + trigram | moonsearch `--no-trigram` | FSearch 1T |
| --- | ---: | ---: | ---: |
| 构建 | 5.93 s | 3.67 s | 3.87 s |
| 构建峰值 RSS | 179.4 MiB | 160.5 MiB | 未测 |
| 数据库 | 30.4 MB | 27.1 MB | 未测 |
| 加载 | 55.3 ms | 未测 | 未测 |

FSearch 的数字是内存索引构建，不建 trigram、不写数据库；这不是同工作量的对比。
moonsearch 的构建成本不占优，用构建/更新/内存换查询。Trigram 的代价约为 +2.26 s、
+3.8 MB 数据库、+18.9 MiB 峰值 RSS；收益集中在名字子串（`report` 22.2×、
`the` 25.5×、`node_modules` 60×、`package.json` 393×），对 glob/regex/`path:`/
短 needle 没有帮助。历史私有树的构建/更新/内存数字见
`bench/fsearch-compare/costs.md`。

### 6.5 结论

优势应表述为条件化的：大索引 + 选择性高且可索引的谓词，完整搜索相对 FSearch
单线程快 1.15–24.67×，这些查询的 count 路径为 0.032–4.097 ms、FSearch 同查询为
3.007–10.965 ms；短 needle、stop-gram、glob/regex/`path:`、稠密范围、小树和一次性
搜索不占优，完整结果物化与 FSearch 多线程相比也可能落后。
代价是 0.2 s/1M 量级的每进程加载、1M 条目 28.4 s 构建与 489.9 MiB 构建峰值内存。
FSearch 的绝对值随机器负载波动；上表是 11 次采样的干净克隆会话，跨会话比较时应重测
两侧，而不是只引用倍数。

复现命令：

```bash
# 1. 生成 300k 确定性树
python3 bench/gen_dataset.py --dir bench/.data/synthetic-300k --entries 300000 \
  --reference-time 2026-11-28T00:00:00Z

# 2. 构建 FSearch core harness（需要 FSearch 1208a34 checkout 与 glib/pango/pcre2/icu）
PKG_CONFIG_PATH="$(brew --prefix icu4c)/lib/pkgconfig" \
  bash bench/fsearch-compare/build.sh /path/to/fsearch /tmp/bench_fsearch

# 3. moonsearch 建库
moon build --target native --release
_build/native/release/build/cmd/moonsearch/moonsearch.exe \
  -D bench/.work/synthetic-300k.msdb index -r bench/.data/synthetic-300k --stats

# 4. 两边的查询集合见 results/*.tsv；合并报告
python3 bench/fsearch-compare/compare.py \
  --fsearch bench/fsearch-compare/results/synthetic-fsearch.tsv \
  --scan bench/fsearch-compare/results/synthetic-scan.tsv \
  --bitmap bench/fsearch-compare/results/synthetic-bitmap.tsv \
  --bitmap-full bench/fsearch-compare/results/synthetic-bitmap-full.tsv \
  --no-trigram bench/fsearch-compare/results/synthetic-bitmap-notrigram.tsv \
  --label synthetic-300k \
  --markdown bench/fsearch-compare/results-synthetic-300k.md \
  --json bench/fsearch-compare/results-synthetic-300k.json
```

## 7. 演示与录屏

`bench/demo.sh` 在临时目录生成一棵小树，依次演示建索引、trigram 查询、位图 ×
范围、`--explain`、`count`、排序/JSON、扫描引擎对照和 `info --verify`。脚本只依
赖仓库自身的 release 二进制，不读写用户的数据库：

```bash
bash bench/demo.sh
```

录屏产物是 `bench/demo.cast`（asciicast v2，由 `bench/record_demo.py` 实际运行
`bench/demo.sh` 捕获，不是手工拼接）。有 `asciinema` 时：

```bash
asciinema play bench/demo.cast
```

没有 `asciinema` 时，`bench/record_demo.py` 可以重新生成同一条录制：

```bash
python3 bench/record_demo.py bench/demo.cast
```

## 8. 已知限制

- **旧数据库需重建**：v3.3 读取器拒绝 0.1.0 的 v2.0 与 v3.0–v3.2；RANGES 与
  PARENT_PATHS 的载荷布局已变，无法安全地按旧布局解码。升级路径是重新执行 `index`。
- **CLI 每次调用都加载数据库**：默认 full CRC 约 0.28 s/1M，`--no-verify` 约
  0.16 s/1M，远大于引擎延迟；没有 daemon 或共享缓存。单次 CLI 不是 1 ms 级路径。
- **冷缓存未测**：本文全部加载/查询数字是热页缓存；没有 `purge`/`drop_caches`。
- **机器负载偏高**：S13 复测窗口 1 分钟 load 15–22、15 分钟 42–48（另一次索引构建
  峰值 62）；S12 为 1 分钟 12–17、15 分钟 32–54。绝对数字偏保守，跨日比较应在空闲
  机器上重跑。
- **verify 成本**：`info --verify` / `verify=true` 在 1M 条目上约 2.1–2.2 s，是显式
  深度校验，不是普通加载；`search`/`count` 默认的 full CRC 只做一次线性扫描，约
  120 ms/1M（§3.5），不触发语义重算。
- **私有快照不可重建**：§4 与 §6.3 的数字只作补充，不替代 §3 的合成主口径。
- **FSearch 对照条件**：FSearch 是内存索引构建，moonsearch 包含 trigram 与持久库
  写入；构建数字不是同工作量对比。日期与隐藏文件扩展名存在已记录的解析差异。
