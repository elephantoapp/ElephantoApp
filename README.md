# Elephanto v1.126.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-21 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Reissued release v1.126.0-beta.1 with the Days Keep 1 archive retry fix: verify checksum receipts privately before exposing completed archives, roll back failed pre-refresh publication, and clean owned interrupted staging. Failed attempts preserve prior good archives without accumulating completed files. Add clearer integrity diagnostics. Existing release v1.126.0-beta.1 installations require a manual reinstall because its release identity is unchanged.
- Bring archival scheduling, storage and protection into one Archival Refresh section. Match Schedule Info typography and controls, fit expanded sidebars, restore motion feedback, and show password setup guidance only when action is needed.
- Reduce repeated Archival On Hold presentation while preserving recorded failures, recoveries and attempt boundaries. Keep the original history journals intact.
- Make recorded History file and destination paths actionable with hover feedback. Open each archival bar at its corresponding Restore point, preserving destination identity and encrypted archive locking.
- Explain retention pending a successful new archive and offer Run archive now through the existing confirmation workflow. Keep old copies after failures and preserve the new-archive safety rule. Show saved retention in History even when Plan has unsaved edits.
- Improve colored text contrast, emphasize unverified access and stored history size in Preferences, shorten history/log guidance, and remove the generic access warning from Dashboard, Plan and launch screens.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
