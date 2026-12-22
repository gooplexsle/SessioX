# Changelog

## 0.0.5 — build 5

### Improved

- Show projects with missing directories in a dedicated sidebar section and let users delete all associated sessions in one confirmed action. Remove the project from the sidebar after every session deletion succeeds.
- Clean up OpenCode sessions found only in legacy records locally; keep using the OpenCode CLI for sessions in the current database.
- Add structured Claude Code deletion diagnostics for preflight, sidecar inspection, Trash moves, and partial failures, with run-local anonymous tokens.

### Fixed

- Make long deletion failure details scrollable while keeping the dismiss button visible.
- Preserve failed deletion targets and report partial results so users can retry safely.

## 0.0.4 — build 4

### Released

- Publish the cumulative 0.0.2 and 0.0.3 improvements as a stable release, including language settings, multi-agent session management, faster agent switching, and manual update checks.
- Include the existing OpenCode missing-project handling: dim unavailable project directories, permanently delete their associated sessions from the sidebar, or only hide the project while preserving its session data.

### Fixed

- Correct the executable path used by CI to match the SessioX application bundle.

## 0.0.3 — build 3

### Added

- Select the app language in Settings, or follow the macOS system language.
- Switch between Codex, Claude Code, and OpenCode sessions, with agent-specific project favorites and a visible agent indicator in the session list.
- Manage local Claude Code sessions and OpenCode session history.
- Search project names and paths in the sidebar; project rows asynchronously show a Git branch or detached HEAD, and omit the branch row for non-Git projects.
- After normal Claude Code deletion stops on unrecognized sidecar contents, confirm separately to move the selected transcript and its associated directory, including unrecognized regular files and directories, to the macOS Trash for later restoration in Finder. Symbolic links and special files are rejected.
- Check manually in Settings for a newer published public GitHub stable release; SessioX reports it and links to the Release page without downloading or installing it.
- Dim OpenCode projects whose directories are missing while keeping their local SQLite conversations viewable. A dedicated sidebar action can permanently delete active and archived sessions and conversations associated with that path; the separate remove action only hides the project in SessioX, preserves its session data, and does not change an existing project directory.

### Improved

- Cache agent session snapshots and Claude session summaries to make agent switching faster.
- Preserve Codex session lists across agent switches and ignore empty soft refreshes that could otherwise clear existing sessions.
- Correct Codex session counts after switching agents.

## 0.0.1 — build 1

### Added

- Batch selection and permanent deletion for archived sessions, including search-scoped selection and confirmation.
- Bounded local diagnostic logs for startup, session refresh, and sidebar layout, with manual export from the Help menu.
- Per-launch salted project tokens for correlating diagnostic events without recording project names, absolute paths, session IDs, or conversation text.

### Fixed

- Improved sidebar project-name layout so names remain readable.
- Full-history loading rejects malformed non-string pagination cursors instead of silently treating them as the end of history.

Diagnostic logs retain the current and previous launch, up to 512 KiB each; manual exports are at most 1 MiB. Exported diagnostics omit project names, absolute paths, session IDs, and conversation text.
