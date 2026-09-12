# Elephanto v1.76.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-11 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Add a When column to the four Config History rows, show Not enabled for disabled archival, and create a dated activity-table.tsv beside the raw logs when Logs is opened.

## 🔧 Improvements & Stability

- Keep distributed installers free of saved personal configuration, schedules, logs and machine-specific home paths.
- Keep folder-loss, folder-recovery, timed-resume, and auto-stop Activity events unique when the app and worker act together; show missing folders without a second generic failure.
- Keep the Finder activity table aligned with the Timeline's grouped Live entries while preserving every raw diagnostic event; lock log reads and recover an incomplete final row before later writes.
- Defer the completed-update dialog until Quick Tour finishes and Dashboard is visible, and play the selected control sound when its OK button is clicked.
- Play the selected control sound for Activity Timeline filtering, Show All, Hide All, Clear Filter, and individual date expansion controls.
- Replace the duplicated Elephanto History run list with Elephanto Config History, which shows only the selected plan's folder, schedule, archival, size, and retention details.
- Show the Elephanto icon for its background worker in Activity Monitor.
- Update Quick Tour and Search wording to distinguish Activity Timeline events from Elephanto Config History.

## 🐞 Bug Fixes

- Restore the binocular Finder button beside the Backup folder path in Elephanto Config History, including its existing click sound and folder-unavailable alert.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
