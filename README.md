<img src="Resources/AppIcon.png" alt="SessioX icon" width="96" height="96">

# SessioX

A native macOS app for organizing Codex sessions by project folder, reviewing history, and continuing work in a terminal.

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md)

![Version](https://img.shields.io/badge/version-0.0.1-blue) ![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white) ![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white) ![License](https://img.shields.io/badge/license-MIT-green)

Version **0.0.1 (build 1)**. The app interface is currently in Chinese. [CI workflow](.github/workflows/ci.yml) · [Build packages workflow](.github/workflows/build-packages.yml)

<!-- After publishing, replace OWNER/REPO with the canonical GitHub repository path and enable the relevant workflows/releases before showing these live badges:
[![CI](https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/ci.yml)
[![GitHub stars](https://img.shields.io/github/stars/OWNER/REPO?style=social)](https://github.com/OWNER/REPO/stargazers)
[![GitHub downloads](https://img.shields.io/github/downloads/OWNER/REPO/total)](https://github.com/OWNER/REPO/releases)
-->

## Features

- Group sessions by their Codex working directory (`cwd`), distinguish projects by full path, and favorite or hide projects. SessioX does not scan your disk for projects.
- Search session titles, first messages, paths, branches, and IDs. Load earlier messages on demand and view Markdown, code, and tool output.
- Favorite, archive, restore, or permanently delete sessions. Select or invert filtered project or archive lists for batch deletion.
- Open a project or continue a session in Ghostty, Apple Terminal, or iTerm2. Copy a `cd` and `codex resume` command when preferred.
- Use native SwiftUI/AppKit appearance with system, light, and dark options.

## Session behavior

- Hiding a project removes it from the sidebar and clears its project favorite. Its sessions and session favorites remain available under All Sessions or Archived.
- Archiving uses the Codex API. Archived sessions can be restored or deleted. Restoring a session does not restore its spawned children.
- Deletion is permanent, requires confirmation, and does not delete project files. Batch deletion proceeds one session at a time and stops when a result is uncertain. An `attached thread` blocker can be inspected and deleted only after separate confirmation.
- SessioX cannot reliably detect sessions running in arbitrary external terminals. Status describes only the connected App Server; “not loaded” does not mean stopped. Lists update at startup and on refresh.

## Build and install

Requires **macOS 14+**, the Xcode Swift toolchain, and [Codex CLI](https://developers.openai.com/codex/cli/). From the repository root, build and open the app:

```sh
zsh scripts/build-app.sh release
open "dist/SessioX.app"
```

Move `dist/SessioX.app` to Applications to install it. The build is locally ad hoc signed and **not notarized**, so macOS may block a downloaded copy. See [packaging notes](docs/RELEASING.md) for build architectures and verification.

SessioX detects Codex on first launch. If needed, choose the CLI executable in Settings. The data directory defaults to `CODEX_HOME` or `~/.codex` and can be changed in Settings.

Ghostty opens a tab in the frontmost existing window, or a new window if none exists. Allow macOS Automation access and keep Ghostty's `macos-applescript` option enabled. Terminal and iTerm2 run a one-time, self-removing `.command` file. Opening a terminal hands off the command; check that terminal for Codex's result.

## Privacy and diagnostics

SessioX uses the public API of a local `codex app-server --listen stdio://`. It does not directly read or write Codex's SQLite or JSONL history, or change Codex settings. Browsing does not resume a thread; continuing work runs the official `codex resume` CLI without permission-bypass flags. Codex's own network and storage behavior follows its configuration.

Conversation content is cached in memory. Conversation exports contain the messages currently loaded, project paths, and session IDs. App preferences are stored at `~/Library/Application Support/CodexSessions/preferences.json`. SessioX does not upload conversations.

Diagnostic logs are stored in `~/Library/Logs/SessioX/` and are not uploaded automatically. They contain app and system details, counts, name/path lengths, and layout dimensions. They omit project names, absolute paths, session IDs, conversation text, and environment variable values. Manual exports combine up to 1 MiB of logs. Review a diagnostic export before sharing it. Conversation exports are separate and contain sensitive session data; do not attach them to public reports. See [Security and privacy](SECURITY.md) for reporting guidance.

For Codex API support and limitations, see [API boundaries](docs/API-BOUNDARIES.md), currently in Chinese.

## Development

See [Contributing](CONTRIBUTING.md) for development and test instructions.

## License

[MIT](LICENSE). SessioX is an independent project and is not an OpenAI product.
