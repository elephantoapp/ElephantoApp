# Elephanto v1.112.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-05 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Keep Storage Explorer selection totals steady, prepare bulk selection before controls become available, and keep Select All and Deselect All responsive for large and filtered results. Show scanning and cleanup progress consistently with Cache Review.
- Rename Dashboard and Cache Review categories to Ready to Crush and Review to Crush, including badges, legends, keyboard and screen-reader names. Restore optional control sounds in both review windows.
- Give scheduled archives a fair turn alongside Live mirroring, show waiting and archival progress, and let users cancel only the pending archive retry for one destination.
- Explain insufficient archive space independently for Primary and Secondary. Check conservative available capacity before transfer, retain disk-space evidence from long error logs, and keep current missing-folder or disconnected-drive information ahead of stale errors.
- Consolidate destination diagnostics into one lazily created log with tagged channels. Preserve legacy logs during migration and keep activity/calendar history outside diagnostic Logs. Retain correct destination attribution when sources or destinations change.
- Show Primary and Secondary status and recovery actions on Schedule, keep Check again readable, and align destination details and guidance.
- Add restrained interaction feedback to Tusks, page headings, Help and Support and other controls; respect Reduce Motion and inactive windows, and retain the previous sidebar motion.
- Open archives through the renamed + Open Any Archive or Elephanto File action.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
