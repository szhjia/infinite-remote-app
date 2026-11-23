# Swift 本地 Lint 与格式化实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 Swift 6 macOS 应用增加可重复执行的本地 SwiftLint 与 SwiftFormat 检查、显式格式化命令及使用文档。

**Architecture:** 工具配置位于仓库根目录，只扫描 `Sources` 和 `Tests`。Shell 脚本统一工具入口并处理缺失依赖，Homebrew 负责安装；应用 SwiftPM 依赖和正常构建流程保持不变。

**Tech Stack:** SwiftLint、SwiftFormat、Homebrew Bundle、POSIX shell、Swift 6 / SwiftPM

**Spec:** `docs/superpowers/specs/2026-11-18-swift-lint-design.md`

## Global Constraints

- 保留所有现有未提交工作，不批量修改业务源码。
- 使用四空格缩进，目标语言版本为 Swift 6。
- 不接入 CI、Git hooks、Xcode 构建阶段或应用 SwiftPM 依赖。
- 不提交、推送或部署。

## Review Focus

- 从任意工作目录调用脚本：脚本应先定位仓库根目录，避免扫描错误目录；由 Task 1 的脚本测试覆盖。
- 缺少工具：脚本应给出 `brew bundle` 提示并返回非零，而不是执行部分检查；由 Task 1 的模拟 PATH 测试覆盖。
- 构建产物与第三方代码：检查范围只能是 `Sources` 和 `Tests`；由 Task 2 的实际 lint/format 命令覆盖。
- 检查命令不得改写文件：Task 2 在检查前后比较工作区 diff。
- 格式化是独立、显式操作：Task 2 只以 lint 模式验证 SwiftFormat，不在验证阶段运行自动格式化。

---

### Task 1: 工具配置与本地命令

**Files:**
- Create: `.swiftlint.yml`
- Create: `.swiftformat`
- Create: `Brewfile`
- Create: `scripts/lint.sh`
- Create: `scripts/format.sh`

**Interfaces:**
- Consumes: 项目现有 `Sources`、`Tests` 目录和四空格 Swift 6 风格。
- Produces: 可从任意目录执行的 `./scripts/lint.sh` 与 `./scripts/format.sh`；`brew bundle` 可读取的工具清单。

- [ ] **Step 1: 声明并安装工具**

在 `Brewfile` 中声明 `swiftlint` 和 `swiftformat`，运行 `brew bundle --file=Brewfile`，然后确认 `swiftlint version` 与 `swiftformat --version` 均能执行。

- [ ] **Step 2: 添加与项目匹配的两种配置**

`.swiftlint.yml` 仅包含 `Sources`、`Tests`，排除 `.build` 和 `dist`，以常见默认规则为主并为行长、文件长度、类型/函数体长度设置明确阈值。`.swiftformat` 指定 Swift 6、四空格、LF 和 120 列，并排除 `.build` 和 `dist`。不添加宽泛的规则禁用列表。

- [ ] **Step 3: 实现两个脚本**

`lint.sh` 使用脚本位置切换到仓库根目录，先验证两个工具存在，再执行 `swiftlint lint --strict` 与 `swiftformat Sources Tests --lint`，收集两者结果而非首个失败后退出。`format.sh` 使用相同定位与依赖检查，只执行 `swiftformat Sources Tests`。两个脚本均启用 `set -euo pipefail` 并添加可执行位。

- [ ] **Step 4: 验证脚本语法、任意目录定位和缺失工具提示**

运行 `bash -n scripts/lint.sh scripts/format.sh`；从 `scripts` 目录调用 `./lint.sh`；用只含基础命令的临时 PATH 模拟工具缺失，确认输出包含 `brew bundle` 且返回非零。

### Task 2: 规则校准、文档与集中验证

**Files:**
- Modify: `.swiftlint.yml`
- Modify: `.swiftformat`
- Modify: `README.md`
- Modify: `README.zh-CN.md`

**Interfaces:**
- Consumes: Task 1 的配置、`Brewfile` 和两个脚本。
- Produces: 中英文一致的安装、检查和格式化说明，以及经验证的本地工作流。

- [ ] **Step 1: 收集首轮 lint/format 结果**

运行 `./scripts/lint.sh` 并完整保存输出。若既有源码触发规则，仅调整明显与项目约定冲突或噪声过高的配置，不修改业务源码、不批量关闭规则。

- [ ] **Step 2: 回归检查并确认未改写业务文件**

再次运行 `./scripts/lint.sh`。比较检查前后的 `git status --short` 和 `git diff -- Sources Tests`，确认检查命令没有修改任何业务源码；若仍有既有违规，在最终结果中明确列出，不宣称检查通过。

- [ ] **Step 3: 添加中英文开发文档**

在两个 README 的开发与构建章节加入相同的三个命令：`brew bundle`、`./scripts/lint.sh`、`./scripts/format.sh`，说明检查不修改源码、格式化只处理 `Sources` 和 `Tests`。

- [ ] **Step 4: 集中验证**

运行 `bash -n scripts/lint.sh scripts/format.sh`、`./scripts/lint.sh`、`swift build` 和 `swift test`。记录每项退出状态；构建或测试若受已有未提交改动影响，应与本次 lint 文件改动区分并如实报告。

- [ ] **Step 5: 审查最终差异**

使用 `git diff -- .swiftlint.yml .swiftformat Brewfile scripts/lint.sh scripts/format.sh README.md README.zh-CN.md docs/superpowers` 审查全部新增内容，并再次确认没有意外修改或暂存用户文件。
