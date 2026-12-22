# Security and privacy

SessioX is a local macOS application that uses the official Codex App Server and terminal interfaces. It can display and export conversation content and, after confirmation, permanently delete session data. For OpenCode sessions associated with a missing project directory, SessioX cleans up legacy orphaned records locally and deletes all other records through the OpenCode CLI; these deletions cannot be restored from macOS Trash. Treat access to the application and its exports as access to your Codex history.

## Reporting a vulnerability

If this repository has GitHub private vulnerability reporting enabled, use **Security → Report a vulnerability** to send a private report. That option is available only when the repository has enabled it.

If no private reporting option is available, open a public issue asking for a private reporting channel. Include only a general description of the affected area. Wait for a private channel before sharing reproduction details, exploit code, credentials, or personal data. Do not post a vulnerability's sensitive details in a public issue or pull request.

A useful private report identifies the SessioX version, macOS version, Codex CLI version, affected behavior, impact, and minimal reproduction steps using synthetic data. Include a relevant terminal version when needed. Do not test against someone else's history or delete real sessions to demonstrate a problem.

There is no published response deadline or maintained-version support guarantee. Use the latest available release when checking whether an issue still occurs.

## Diagnostics and conversation exports

In SessioX 0.0.1 or later, **Help → 导出诊断日志…** saves a local diagnostic snapshot of the current and previous launch, up to 1 MiB in total. The diagnostic log records runtime information, anonymous project statistics, layout measurements, deletion stages, error types, sidecar item categories and counts, and run-local anonymous tokens. It is designed to omit raw project names, paths, session IDs, filenames, and conversation content. Exporting saves a file to a location you choose; it does not submit a report automatically.

Review the file before sharing it. Timestamps, system information, and usage statistics may still reveal context you prefer to keep private. Diagnostic exports are optional for both bug and security reports.

A conversation export is a separate feature and includes loaded conversation text, the project path, and the session ID. Do not attach it, your Codex history files, authentication files, tokens, or unredacted screenshots to a public report. Prefer demo data, a minimal synthetic example, or a carefully redacted excerpt.

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and validation practices, and [the API boundaries](docs/API-BOUNDARIES.md) for the scope of official integrations.
