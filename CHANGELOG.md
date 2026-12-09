# Changelog

## 0.0.1 — build 1

### Added

- Batch selection and permanent deletion for archived sessions, including search-scoped selection and confirmation.
- Bounded local diagnostic logs for startup, session refresh, and sidebar layout, with manual export from the Help menu.
- Per-launch salted project tokens for correlating diagnostic events without recording project names, absolute paths, session IDs, or conversation text.

### Fixed

- Improved sidebar project-name layout so names remain readable.
- Full-history loading rejects malformed non-string pagination cursors instead of silently treating them as the end of history.

Diagnostic logs retain the current and previous launch, up to 512 KiB each; manual exports are at most 1 MiB. Exported diagnostics omit project names, absolute paths, session IDs, and conversation text.
