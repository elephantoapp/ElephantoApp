# Elephanto v1.120.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-13 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Support local filename qualifiers such as README file/files and folder/folders while retaining quoted literal names and explicit type filters. Add a route from Search to retained archives in Restore; protected folders remain subject to macOS permissions.

## 🔧 Improvements & Stability

- Refine Restore points with separate selection controls, backup-type and encryption badges, destination/time details, consistent typography and shared icon sizing. Selecting a restore point loads its contents; the redundant Browse backup action is removed.
- Give the Restore folder tree colors by nesting level, keep siblings consistent, widen file contents relative to folders, and remove empty disclosure spacing for flat roots.
- Keep removed destinations out of current status cards and today's Calendar status while retaining their historical activity and archives. Scope recovery, failure notices and Next Run to the selected Primary or Secondary destination.
- Show previous destinations in a separate collapsed Previous Elephantos paths section below Schedule, preserving original roles and recorded change dates. Use hover-only path links, show actual archive paths, align row status beside its heading, and place date and size together below the path. Disabled archival reads Not enabled.
- Treat schedule-control lock contention as temporary, retain scheduled occurrences for retry until their outcome is recorded, preserve destination-specific recovery events through other waits, and retain underlying read/decode errors. Replace a stale control warning with a verified storage blocker without claiming backup success.
- Preserve all confirmed archive roots across repeated destination moves and exclude directories/symbolic links from archive metrics. Refresh History size after a completed backup and avoid reporting unreadable folders as complete measurements.
- Use vector-generated 16pt/32pt app icons enlarged by 5%, verify every small ICNS representation, and stage icon generation before replacing active assets. Refine Tusks icons/alignment, add 5pt horizontal padding to Create New Elephanto, and distinguish orange Stop from red Remove actions.

## 🐞 Bug Fixes

- Reject destination drive roots through picker, saved settings and worker validation, and reject unsupported worker sync modes. Keep keyboard End correction scoped to its own window.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
