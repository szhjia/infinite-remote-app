# Swift 本地 Lint 与格式化设计

## 目标与原因

为 Infinite Remote 的 Swift 6 代码提供常见、可重复执行的静态检查与格式检查，让开发者在本地用同一套规则发现问题并统一格式。

## 范围

- 添加 SwiftLint 配置，覆盖 `Sources` 和 `Tests`，排除构建产物及第三方代码。
- 添加 SwiftFormat 配置，遵循项目已有的四空格缩进和 Swift 6 约定。
- 提供显式的检查与自动格式化脚本；检查命令不修改源码，格式化命令只在开发者主动运行时修改源码。
- 通过 `Brewfile` 声明本地工具，并在中英文 README 记录安装和使用方法。
- 验证脚本语法、lint/format 检查以及现有 Swift 构建和测试。

## 非目标与约束

- 不批量格式化或修复现有业务源码，不改变现有未提交工作。
- 不修改应用的 SwiftPM 依赖，不接入 CI、Git hooks 或 Xcode 构建阶段。
- 不为了通过检查而大面积禁用合理规则；如既有代码触发规则，优先采用与项目风格一致的小范围配置，并如实报告剩余问题。
- 不提交、推送或部署。

## 方案比较

1. **SwiftLint + SwiftFormat 本地命令（已选择）**：职责清晰，配置和脚本可审查，不影响应用依赖与正常构建；需要开发者通过 Homebrew 安装两个工具。
2. **在本地命令基础上接入 CI**：能强制后续提交遵守规则，但本次用户选择暂不增加 CI。
3. **只加入 SwiftLint**：改动更少，但不能统一自动格式化，因此未采用。

## 实施要点

- 新增 `.swiftlint.yml`、`.swiftformat`、`Brewfile`、`scripts/lint.sh` 和 `scripts/format.sh`。
- `scripts/lint.sh` 同时执行 SwiftLint 严格检查与 SwiftFormat 的 lint 模式，并在缺少工具时给出安装提示。
- `scripts/format.sh` 仅对 `Sources` 和 `Tests` 执行 SwiftFormat。
- README 的中英文开发章节使用一致的命令说明。
