# Elephanto v1.119.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-11 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Keep one history journal per Elephanto ID while preserving original Primary and Secondary roles and destination paths, including after renames, replacements and folder swaps.
- Start an immediate backup after Save Changes when a destination folder changes, for both Live and Snapshot.
- Keep old archives browsable and restorable after destination renames. Preserve safe retention groups for replacement folders and keep external archives on their destination device under the Elephanto ID.
- Use matching storage-cabinet icons for Primary and Secondary, with a top plus badge for Secondary. Refine destination card spacing, recovery actions, attention icons, archive protection indicators and Stop/Remove colors.
- Wait for destination capacity or drive recovery without repeatedly retrying a known blocked transfer.
- AI Search, AI Cache Review and AI Explorer are deferred to a future release.

## 🐞 Bug Fixes

- Correct Calendar recovery status after a successful backup and show previous backup locations in Config History instead of duplicate destination status cards.
- Restore older missing-folder incidents in Logs after history migration, retaining original dates and avoiding duplicate entries.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
