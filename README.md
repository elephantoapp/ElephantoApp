# Elephanto v1.74.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-11 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Add Elephanto Live for continuous one-way mirroring of source additions, modifications, and deletions while retaining Elephanto Snapshot for scheduled additive backups.
- Let new and existing plans switch between Live and Snapshot, persist the chosen mode, and restore the saved mode when edits are discarded.

## 🔧 Improvements & Stability

- Keep Live and Snapshot status, actions, History, Activity Timeline, worker logs, archival changes, failures, and notifications mode-aware.
- Keep Live mirroring active when skipping an archive, and show Skip Archive only when the saved Live plan has archival enabled.
- Refresh the saved Live start timestamp at save time so plans created across midnight do not retain the previous minute or date.
- Default Pause Schedule to Until I Resume, keep the popover stable between options, and play the selected interaction sound when the option changes.
- Keep the Live and Snapshot selector compact, fully bordered, edge-to-edge filled, and aligned in both appearances.

## 🐞 Bug Fixes

- Prevent Live file events and plan saves from hiding or reopening the Elephanto window by delivering worker feedback directly to the running owning app.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
