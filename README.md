# Elephanto v1.59.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-09 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Show complete, compact tooltips only on intended hover targets; add missing help for empty states and archive controls, and reliably dismiss stale tooltips.
- Standardize control widths and heights across Preferences, Elephanto Plan, and Help while preserving the existing control text size.
- Align the welcome screen, empty states, and default window layout; use distinct empty-state artwork and keep baby-elephant artwork uncropped.
- Clarify plan-creation buttons and keep the app version and build on one line.
- Show paused schedules in orange and stopped schedules in red in both Status and the schedule control row without shifting panel borders.
- Center smaller confirmation and success alerts in the content area.
- Launch background schedules through the Elephanto worker executable and remove temporary manual-backup configuration files after each run.
- Clear obsolete unsaved-edit state when the final Elephanto Plan is removed so closing the empty app does not show a save prompt.

## 🐞 Bug Fixes

- Correct the new-plan Daily Sync Start Date so it starts from the current system date and time.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
