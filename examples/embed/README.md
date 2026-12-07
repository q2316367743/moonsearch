# 嵌入使用示例（`examples/embed`）

最小闭环：**构造一条索引 → 持久化为 MSDB 数据库 → 从磁盘重新打开 → 编译一条查询 →
执行 → 打印命中路径**。52 行 MoonBit，只用 facade 包的公开接口，不经过 CLI。

## 运行

在仓库根目录：

```bash
moon run examples/embed --target native
```

实际输出（`moon 0.1.20261126`，macOS arm64）：

```text
query: ext:md size:>1kb -> 1 hit(s)
/demo/docs/note.md
```

示例把数据库写在 `@fs.tmpdir` 建的临时目录里，退出前整目录删除，因此不落任何文件到
仓库；重复运行结果一致。

## 用到的公开接口

| 符号 | 定义位置 | 是否稳定公开 API |
| --- | --- | --- |
| `Builder::new` / `add_root` / `add_folder` / `add_file` / `set_child_counts` / `set_root_stats` / `finish` | `src/index/builder.mbt` | 是。`src/index` 的 `pub fn`，由 facade 以 `pub using @index { type Builder, … }` 再导出 |
| `Index::build` | `src/index/index.mbt` | 是（同上，`Index` 由 facade 再导出） |
| `Index::write_database` / `Index::read_database` | `src/index/db.mbt` | 是。`pub async fn`，CLI 的 `index`/`update`/`search` 走同一入口 |
| `Index::store` | `src/index/index.mbt` | 是 |
| `parse` | `src/query/parser.mbt`，facade 再导出 | 是。查询语言的唯一入口 |
| `exec_scan` | `src/exec/scan.mbt`，facade 再导出 | 是。线性扫描引擎，同时是位图引擎的 oracle |
| `Store::entry_path` | `src/core/store.mbt` | 是 |

以上接口自 0.2.0 起已发布到 mooncakes.io，0.3.0 保持同一公开接口（`src/pkg.generated.mbti` 可见），不是
whitebox 测试或 `src/testkit` 专用代码。库在 0.x 阶段按语义化版本演进：补丁版不改接口，
次版本可能调整签名。

## 为什么先写库再读库

`Store` 是内存结构（名字池 + 文件夹/文件数组 + 根），`Index` 在它之上加字典、范围索引
与 trigram posting。本示例用 `Builder` 造 3 个条目，`write_database` 落盘，再用
`read_database(verify=true)` 深校验后重开——这条路径与 CLI 完全一致，用来证明"索引可以
被进程外构造、被别的进程加载"。真实嵌入场景里，第 1 步换成 `@moonsearch.scan` 或
CLI 建好的库即可，后面的 3 步不变。
