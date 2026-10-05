# Elephanto v1.111.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-04 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Create new encrypted archives automatically using a public encryption key. Ask for the password or a recovery key when opening/restoring an archive; remove the app-wide creation lock. Keep legacy archives readable and migrate retained protection settings once.

## 🔧 Improvements & Stability

- Archive retries use the saved protection profile. Cancel a pending archive retry for one destination while regular backups and future scheduled archives continue.
- Preserve activity, calendar and destination history outside diagnostic Logs. Migrate retained history on read and keep it available after Logs or Library cache cleanup. Previously removed history cannot be reconstructed by this change.
- Distinguish a busy backup destination from files that cannot be read, without disturbing an active transfer.
- New encrypted archives require version 1.110.0-beta.1 or newer to open; earlier encrypted and plain archives remain supported.
- Update Archival Security descriptions to explain automatic creation and password/recovery access.
- Search every measured file in Storage Explorer, including small nested files outside the 2,000-file browsing list. Keep filters, sorting, selected totals and identity checks consistent; use case and accent tolerant matching across search surfaces.
- Pair Retry, Needs attention and Failed statuses and failure dialogs with relevant recovery actions across Dashboard, Schedule, History, Calendar, Restore and Archival Security. Retry archival for the affected saved destination with confirmation, progress and cancellation; keep its failure visible until archival succeeds or that pending retry is explicitly cancelled.
- Hide Show More for small or fully displayed search/scan results, and while result preparation is in progress. While searching an active scan, show a stable Searching/scan-in-progress state instead of changing partial rows and charts; normal unfiltered live previews remain available.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
