# Project Agents.md Guide

This is a [MoonBit](https://docs.moonbitlang.com) project.

You can browse and install extra skills here:
<https://github.com/moonbitlang/skills>

## 项目铁律

- **`APPLICATION.md` 默认冻结**：只有「新一轮申报」获得明确授权时才能修改，改完立即重新冻结。
  2026-12 的 `0.3.0` 重新申报已获授权，正文统一为 MSDB v3.3，并补入默认 full CRC、
  损坏索引退出码 2、v2/v3.0–v3.2 重建与 0.28 s 加载口径。定稿后，实现与申报书不一致
  只在计划书和实现文档里记录差异，不回写申报书。
- **开发目标以计划书为准**：
  - `MIGRATION_PLAN.md` 是主计划书，定义架构、性能目标与建设线 S01–S14；
  - `plan/补漏计划书.md` 是补漏/验收计划书，定义补漏线 S01–S13 与验收清单；
  - 两者冲突时，以 `MIGRATION_PLAN.md` 的 §10 性能目标与 §11 建设步骤为准，并在
    补漏计划书中记录差异。
- 持久化格式、CLI 契约等实现细节以 `docs/` 和源码为准；计划书中的设计草案若已
  被实现取代，应标注「历史草案」而不是继续当作当前规范。

## Project Structure

- MoonBit packages are organized per directory; each directory contains a
  `moon.pkg` file listing its dependencies. Each package has its files and
  blackbox test files (ending in `_test.mbt`) and whitebox test files (ending in
  `_wbtest.mbt`).

- In the toplevel directory, there is a `moon.mod` file listing module
  metadata.

## Coding convention

- MoonBit code is organized in block style, each block is separated by `///|`,
  the order of each block is irrelevant. In some refactorings, you can process
  block by block independently.

- Try to keep deprecated blocks in file called `deprecated.mbt` in each
  directory.

## Tooling

- `moon fmt` is used to format your code properly.

- `moon ide` provides project navigation helpers like `peek-def`, `outline`, and
  `find-references`. See $moonbit-agent-guide for details.

- `moon info` is used to update the generated interface of the package, each
  package has a generated interface file `.mbti`, it is a brief formal
  description of the package. If nothing in `.mbti` changes, this means your
  change does not bring the visible changes to the external package users, it is
  typically a safe refactoring.

- In the last step, run `moon info && moon fmt` to update the interface and
  format the code. Check the diffs of `.mbti` file to see if the changes are
  expected.

- Run `moon test` to check tests pass. MoonBit supports snapshot testing; when
  changes affect outputs, run `moon test --update` to refresh snapshots.

- Prefer `assert_eq` or `assert_true(pattern is Pattern(...))` for results that
  are stable or very unlikely to change. For snapshot tests that record
  structured debugging output, derive `Debug` and use `debug_inspect`, rather
  than deriving `Show` for debugging. For solid, well-defined results (e.g.
  scientific computations), prefer assertion tests. You can use
  `moon coverage analyze > uncovered.log` to see which parts of your code are
  not covered by tests.
