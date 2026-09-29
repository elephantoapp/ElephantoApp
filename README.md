# Elephanto v1.101.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-29 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Add plan-specific progress and cancellation for manual backup and Retry. Keep destination locks until a cancelled transfer exits, and leave automatic schedules unchanged.

## 🔧 Improvements & Stability

- Refine the Schedule, Plan, Dashboard, History, Restore, sidebar, and shared help layouts. Add an optional icon-only sidebar, 0.6-second color-matched sidebar hover tips, selected-mode motion, and refresh feedback for Storage and Cache.

## 🐞 Bug Fixes

- Correct weekly archival scheduling so the selected day, including Sunday, is passed to macOS unchanged. Keep the chosen archive retention and repair existing schedule jobs on startup.
- Stop passive foreground folder-access probes that can prompt for Documents permission; Check Again still performs an explicit access check. Explain temporary file-read conflicts separately from access denial.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
