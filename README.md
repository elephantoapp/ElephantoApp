# Elephanto v1.127.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-21 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Protect saved archives when choosing a backup destination. Block paths overlapping current, former, retired or legacy archive locations, identify the affected plan in the alert, and independently stop unsafe worker runs. Preserve protection when archival is disabled or saved locations cannot be checked.
- Preserve the literal names of Primary and Secondary backup folders, including spaces and other valid whitespace, throughout scheduling, runtime controls and promotion to Primary.
- Bound installer downloads to 300 MiB while receiving bytes, including unknown-length responses. Reject oversized advertised downloads and clean up partial files on cancellation or failure.
- Bound update feeds to 64 KiB during transfer, discard HTTP error bodies, and preserve useful access/network errors and recovery after a failed check.

## 🐞 Bug Fixes

- Correct History and diagnostic-log discovery beside symbolic links and skipped backup files, keeping neighboring history folders included in size and retention calculations.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
