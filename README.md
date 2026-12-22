<img src="Resources/AppIcon.png" alt="SessioX icon" width="96" height="96">

# SessioX

A native macOS app for organizing Codex, Claude Code, and OpenCode sessions by project folder, reviewing history, and continuing work in a terminal.

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md)

![CI](https://github.com/gooplexsle/SessioX/actions/workflows/ci.yml/badge.svg) ![Latest Release](https://img.shields.io/github/v/release/gooplexsle/SessioX) ![GitHub downloads](https://img.shields.io/github/downloads/gooplexsle/SessioX/total) ![GitHub stars](https://img.shields.io/github/stars/gooplexsle/SessioX?style=social) ![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white) ![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white) ![License](https://img.shields.io/badge/license-MIT-green)

Version **0.0.5 (build 5)**. Choose System, English, or Simplified Chinese in Settings; language changes take effect immediately. System follows the preferred language configured in macOS, falling back to Simplified Chinese for unsupported languages. Session content, project paths, and underlying system or agent error messages remain in their original language. [Release](https://github.com/gooplexsle/SessioX/releases/latest) · [CI workflow](.github/workflows/ci.yml) · [Build packages workflow](.github/workflows/build-packages.yml)

## Features

- Switch between Codex, Claude Code, and OpenCode sessions. Search project names and paths in the sidebar; project rows asynchronously show the current Git branch or detached HEAD, with no branch row for non-Git projects.
- Manually check Settings for a newer published public GitHub stable release. SessioX reports the version and links to its Release page; it does not download or install updates automatically.
- Group sessions by their Codex working directory (`cwd`), distinguish projects by full path, and favorite or hide projects. Discovered projects remain in the sidebar after their last session is deleted, including after a refresh or app restart. SessioX does not scan your disk for projects.
- Add a project folder from the sidebar before starting its first session. New projects show 0 sessions and remain after a refresh or app restart. Adding a folder does not scan its contents or create a Codex session.
- Search session titles, first messages, paths, branches, and IDs. Load earlier messages on demand and view Markdown, code, and tool output.
- Favorite, archive, restore, or permanently delete sessions. Select or invert filtered project or archive lists for batch deletion.
- Open a project or continue a session in Ghostty, Apple Terminal, or iTerm2. Copy a `cd` and `codex resume` command when preferred.
- Use native SwiftUI/AppKit appearance with system, light, and dark options.

## Session behavior

- Hiding a project removes it from the sidebar and clears its project favorite. Its sessions and session favorites remain available under All Sessions or Archived. Add the folder again or use a session's Show Project action to restore it to the sidebar.
- If an OpenCode project directory is missing, its sidebar row is dimmed and its conversations remain viewable from OpenCode's local SQLite database. The trash button can permanently delete all active and archived OpenCode sessions and conversations associated with that missing path: SessioX cleans up sessions found only in legacy records locally and deletes all other sessions through the OpenCode CLI. The data is not moved to macOS Trash and cannot be restored from Trash; the project folder is not deleted. The separate remove button only hides the project in SessioX and keeps its session data without deleting or changing an existing project directory.
- Archiving uses the Codex API. Archived sessions can be restored or deleted. Restoring a session does not restore its spawned children.
- Codex and OpenCode deletion is permanent and requires confirmation. Claude Code sessions are moved to the macOS Trash and can be restored in Finder; project folders are not deleted. If normal Claude Code deletion finds unrecognized sidecar contents, it stops without moving files. A separate confirmation can move that session's transcript and its associated directory, including unrecognized regular files and directories, to Trash. Symbolic links and special files are rejected.
- Batch deletion proceeds one session at a time and stops when a result is uncertain. An `attached thread` blocker can be inspected and deleted only after separate confirmation.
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

Diagnostic logs are stored in `~/Library/Logs/SessioX/` and are not uploaded automatically. They contain app and system details, deletion stages, error types, sidecar item categories and counts, and run-local anonymous tokens. They omit project names, absolute paths, session IDs, filenames, conversation text, and environment variable values. Manual exports combine up to 1 MiB of logs. Review a diagnostic export before sharing it. Conversation exports are separate and contain sensitive session data; do not attach them to public reports. See [Security and privacy](SECURITY.md) for reporting guidance.

For Codex API support and limitations, see [API boundaries](docs/API-BOUNDARIES.md), currently in Chinese.

## Development

See [Contributing](CONTRIBUTING.md) for development and test instructions.

## License

[MIT](LICENSE). SessioX is an independent project and is not an OpenAI product.
