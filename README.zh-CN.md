<img src="Resources/AppIcon.png" alt="SessioX 图标" width="96" height="96">

# SessioX

macOS 原生会话管理工具，可按项目文件夹整理 Codex、Claude Code 和 OpenCode 会话、查看历史并在终端继续工作。

[English](README.md) · [贡献指南](CONTRIBUTING.md) · [更新记录](CHANGELOG.md) · [安全与隐私](SECURITY.md)

![CI](https://github.com/gooplexsle/SessioX/actions/workflows/ci.yml/badge.svg) ![最新版本](https://img.shields.io/github/v/release/gooplexsle/SessioX) ![GitHub 下载量](https://img.shields.io/github/downloads/gooplexsle/SessioX/total) ![GitHub Stars](https://img.shields.io/github/stars/gooplexsle/SessioX?style=social) ![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white) ![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white) ![许可证](https://img.shields.io/badge/license-MIT-green)

版本 **0.0.5（构建 5）**。可在设置中选择“跟随系统”、English 或简体中文，切换后立即生效。“跟随系统”使用 macOS 的首选语言；如果首选语言不在支持范围内，则回退为简体中文。会话正文、项目路径以及底层系统或 agent 错误信息保留其原始语言。[发行版](https://github.com/gooplexsle/SessioX/releases/latest) · [CI 工作流](.github/workflows/ci.yml) · [打包工作流](.github/workflows/build-packages.yml)

## 功能

- 可在 Codex、Claude Code 和 OpenCode 会话间切换。在项目侧栏按名称或路径搜索；项目行会异步显示当前 Git 分支或分离 HEAD，非 Git 项目不显示分支行。
- 可在设置中手动检查 GitHub 上已公开发布的正式版更新。SessioX 会报告版本并提供 Release 页面链接，不会自动下载或安装更新。
- 按 Codex 会话工作目录（`cwd`）整理项目，以完整路径区分同名项目，并可收藏或隐藏。已发现的项目在最后一个会话删除后仍保留在侧栏，刷新或重启应用后也会保留。SessioX 不扫描磁盘寻找项目。
- 可从侧栏手动添加项目文件夹，无需先创建会话。新项目显示 0 个会话，刷新或重启后仍保留；添加文件夹不会扫描其内容或创建 Codex 会话。
- 搜索会话标题、首条消息、路径、分支和 ID。按需加载更早消息，查看 Markdown、代码和工具输出。
- 收藏、归档、恢复或永久删除会话；可在项目或归档筛选列表中多选、全选或反选并批量删除。
- 在 Ghostty、Apple Terminal 或 iTerm2 中打开项目或继续会话，也可复制 `cd` 与 `codex resume` 命令。
- 使用 SwiftUI/AppKit 原生外观，支持跟随系统、浅色和深色模式。

## 会话行为

- 隐藏项目会将其从侧栏移除并清除项目收藏。会话及会话收藏仍保留，可在“全部会话”或“已归档”中找到；可重新添加文件夹，或通过会话菜单重新显示项目。
- OpenCode 项目目录不存在时，侧栏会将该项目行置灰；仍可从 OpenCode 本地 SQLite 数据库查看对话。垃圾桶按钮可永久删除该缺失路径关联的全部活动和已归档 OpenCode 会话及对话：仅存在于旧版记录中的会话由 SessioX 在本地清理，其他会话通过 OpenCode CLI 删除。数据不会移入 macOS 废纸篓，无法从废纸篓恢复；不会删除项目文件夹。另一个移除按钮只会在 SessioX 中隐藏项目并保留会话数据。
- 归档调用 Codex 官方接口。归档会话可以恢复或删除；恢复会话不会恢复其派生子会话。
- Codex 和 OpenCode 会话的删除需确认且无法撤销。Claude Code 会话会移入 macOS 废纸篓，可在 Finder 中恢复；项目文件夹不会被删除。普通删除遇到未识别的侧链内容时会停止且不移动文件；经单独二次确认后，可将该会话的 JSONL 正文和精确关联目录（包括未识别的普通文件及目录）一并移入废纸篓。符号链接和特殊文件会被拒绝。
- 批量删除逐个执行，结果不确定时停止。遇到 `attached thread` 阻塞时，可查看该会话，并在单独确认后删除。
- SessioX 无法可靠检测任意外部终端中正在运行的会话。状态仅代表当前连接的 App Server；“未载入”不代表已停止。会话列表在启动时和手动刷新时更新。

## 构建与安装

需要 **macOS 14 或更新版本**、Xcode Swift 工具链，以及 [Codex CLI](https://developers.openai.com/codex/cli/)。在仓库根目录构建并打开应用：

```sh
zsh scripts/build-app.sh release
open "dist/SessioX.app"
```

将 `dist/SessioX.app` 移到“应用程序”即可安装。构建使用本地 ad hoc 签名且**未经公证**，macOS 可能阻止下载的副本。架构和核验方法见[打包说明](docs/RELEASING.md)。

首次启动时 SessioX 会检测 Codex；如未检测到，可在设置中选择 CLI 可执行文件。数据目录默认使用 `CODEX_HOME` 或 `~/.codex`，也可在设置中更改。

Ghostty 会优先在最前的现有窗口中新开标签页，没有窗口时才新建窗口。需允许 macOS 自动化权限，并保持 Ghostty 的 `macos-applescript` 配置开启。Terminal 和 iTerm2 使用一次性、自删除的 `.command` 文件。打开终端仅代表命令已交接，Codex 的执行结果以终端为准。

## 隐私与诊断

SessioX 使用本机 `codex app-server --listen stdio://` 的公开 API，不直接读写 Codex 的 SQLite 或 JSONL 历史，也不修改 Codex 设置。浏览不会恢复会话；继续工作时由官方 `codex resume` CLI 执行，不附加权限绕过参数。Codex 自身的联网和存储行为遵循其配置。

会话正文缓存在内存中。对话导出包含当前已加载的消息、项目路径和会话 ID。应用偏好保存在 `~/Library/Application Support/CodexSessions/preferences.json`。SessioX 不会上传对话。

诊断日志保存在 `~/Library/Logs/SessioX/`，不会自动上传。日志包含应用和系统信息、会话删除阶段、错误类型、侧链内容类别与计数，以及仅在本次运行中可关联的匿名 token；不包含项目名称、绝对路径、会话 ID、文件名、对话正文或环境变量值。手动导出最多合并 1 MiB 日志。分享前请检查诊断导出。对话导出单独生成，包含敏感会话数据，请勿附在公开问题报告中。安全报告与分享建议见[安全与隐私说明](SECURITY.md)。

Codex API 支持范围与限制见[API 能力边界](docs/API-BOUNDARIES.md)。

## 开发

开发与测试说明见[贡献指南](CONTRIBUTING.md)。

## 许可

采用 [MIT 许可证](LICENSE)。SessioX 是独立项目，不是 OpenAI 产品。
