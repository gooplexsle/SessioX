# Contributing to SessioX

[English README](README.md) · [中文 README](README.zh-CN.md) · [API boundaries](docs/API-BOUNDARIES.md) · [Release guide](docs/RELEASING.md) · [Security and privacy](SECURITY.md)

For a substantial change, describe its use case and expected behavior first. Keep pull requests focused, explain actual validation and remaining gaps, and update both README translations and the changelog when user-facing behavior changes.

## Environment and layout

Use macOS 14 or later with a Swift 6 toolchain. The package uses Swift 5 language mode and has no third-party dependencies. AppKit tests need a graphical macOS session.

| Path | Responsibility |
| --- | --- |
| `Sources/CodexSessionsCore` | App Server client, protocol mapping, repository, terminal commands, and preferences |
| `Sources/CodexSessions` | SwiftUI/AppKit views, application state, diagnostics, and conversation rendering |
| `Tests/CodexSessionsCoreTests` | Core logic and optional official CLI integration tests |
| `Tests/CodexSessionsUITests` | UI state, native rendering, diagnostics, and scrolling regressions |
| `Resources`, `scripts` | App resources and local build/package tooling |

The display name is SessioX. Package names, executable, bundle ID, and storage identifiers retain `CodexSessions`; do not rename them as incidental cleanup.

Use demo mode for synthetic UI inspection. It does not connect to Codex, save preferences, write diagnostics, or launch terminals:

```sh
swift run CodexSessions --demo
```

## Code style

Use the toolchain's `swift format` and repository `.swift-format`. Do not add SwiftLint, hooks, or formatting dependencies.

- Use four spaces and a target line length of 120 columns. Let the formatter wrap long expressions.
- Use `UpperCamelCase` for types and protocols, and `lowerCamelCase` for members, parameters, and local variables. Prefer descriptive names and established protocol terminology.
- Write one statement per line. Keep functions focused and reuse existing models and components.
- Keep UI state changes on `@MainActor`. Do not block the main thread with I/O, large parsing work, or history loading.
- Give asynchronous tasks a clear lifecycle and cancellation behavior. Validate the session ID, connection, and request snapshot before applying late results.
- Represent loading, empty, failed, and uncertain outcomes explicitly. Preserve useful official errors and keep unknown states unknown.

Format and lint from the repository root, then review the diff for unrelated churn:

```sh
swift format format --in-place --recursive Package.swift Sources Tests
swift format lint --strict --recursive Package.swift Sources Tests
```

## API and data boundaries

Follow [API boundaries](docs/API-BOUNDARIES.md) for supported Codex and terminal behavior. Check the official documentation, installed CLI help, and public protocol schema before changing an integration. Record the checked version and update that document when conclusions change.

- Use official interfaces only. Do not read private Codex storage, infer running activity from processes or file changes, or describe connection-scoped state as machine-wide activity.
- Do not automatically retry a deletion whose result is unknown. Keep attached-session inspection and deletion separately scoped and confirmed.
- Pass paths and IDs as structured arguments. When a shell command is required, use `TerminalCommand.quote` or the existing command builder.
- Keep real-history integration tests opt-in and disabled in CI. The synthetic suite must run with both integration flags set to `0`.

## Validation

Run focused regression tests first, then the synthetic suite:

```sh
CODEX_SESSIONS_INTEGRATION=0 CODEX_SESSIONS_UI_INTEGRATION=0 swift test
```

Add tests that reproduce behavior changes. For asynchronous mutations, cover cancellation, late replies, connection changes, and uncertain failures. For terminal commands, cover spaces, quotes, and Unicode. For UI changes, check appearance variants, empty states, and long conversations. Report commands, results, and unverified limits.

Real-history integrations read local history through an official App Server and are explicitly opt-in. Run them only when you intend to access real local history:

```sh
CODEX_SESSIONS_INTEGRATION=1 CODEX_SESSIONS_UI_INTEGRATION=0 \
  swift test --filter OfficialAPIIntegrationTests

CODEX_SESSIONS_INTEGRATION=0 CODEX_SESSIONS_UI_INTEGRATION=1 \
  swift test --filter TranscriptScrollingTests
```

The CLI integration accepts `CODEX_SESSIONS_EXECUTABLE` and `CODEX_HOME`. The scrolling integration uses the app's saved executable, data directory, and selected session, then falls back to the first listed session. Never enable these tests in CI or commit real conversations, preferences, or diagnostic exports as fixtures.

For packaging checks, follow the [release guide](docs/RELEASING.md). Synthetic tests do not establish that Automation permissions, real terminal handoff, or another CPU architecture work on a user's machine.

## Issues and pull requests

Use the [bug report template](.github/ISSUE_TEMPLATE/bug_report.yml) for environment and reproduction details. Follow [Security and privacy](SECURITY.md) for vulnerability reports and to distinguish diagnostic logs from conversation exports. Review any diagnostic export before sharing it; do not attach conversation exports or unredacted history to public reports.

Keep each pull request focused. Describe the trigger, resulting behavior, validation commands and results, and remaining gaps. For deletion, data-source changes, asynchronous state, or protocol compatibility, explain failure handling and operation scope. Do not commit build products, ZIPs, real history, or local preferences.

Contributions are covered by the repository's [MIT license](LICENSE).
