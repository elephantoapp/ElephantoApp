# Elephanto v1.124.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-18 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Pause and resume all backup work from Advanced Settings. Preserve each plan’s own pause, stop and skip settings across restarts, stop active transfers safely, and record pause/resume in Sync History and Activity Timeline. Report partial cancellation or history-write failures without claiming all work stopped.
- Choose a folder for future archives while existing archives retain their paths and remain browsable. Keep independent Primary and Secondary retention across old and new locations. Show archival holds for unavailable drives, permissions, source or capacity, and retry pending work automatically after recovery with bounded backoff for repeated failures.

## 🔧 Improvements & Stability

- Redesign profile Notifications with compact Sync History and Errors tabs, date groups, recorded sizes, per-entry and bulk dismissal, matching soft blue controls, and contained keyboard scrolling. Keep older days through paging and reopening. Dismissing changes display preferences only; authoritative history and backups stay intact. Routine unchanged checks and duplicate success summaries stay out of the file activity view.
- Capture complete file-size totals and archive sizes at run time. Preserve zero-byte files and explicit unknown or incomplete historical sizes. Apply one local retention period and per-file size setting to Sync History, Activity Timeline and diagnostic logs, preserving corrupt evidence instead of overwriting it.
- Keep the newest configured number of verified archives per destination across Days, Weekly and Monthly cycles and archive-location changes. Authenticate older encrypted archives after an explicit unlock before allowing retention to prune them; explain protected or unavailable older copies rather than silently deleting or hiding them. Failed attempts preserve prior successful archives.
- Refresh Restore’s public archive list and counts even when its selected encrypted archive remains locked. Keep contents locked and clear stale selections. Reflect external deletion of one or all archives without inventing restore points, and create the next verified archive when its recorded predecessor is missing.
- Refine Restore with compact system typography, separate current-backup and archive groups, role-specific Primary/Secondary names, orange archive icons, blue availability and Change location controls with a gear-folder icon, blue selection and inset outlines. Make archive paths independently clickable with full hover/accessibility text. Remove disclosure controls from folders without subfolders and update them after refresh. Keep backup and retention collapsed initially.
- Align shared text colors, icon backgrounds, archive-location controls and compact Calendar outcome rows across pages. Keep Primary archive-location names purple and Secondary names teal, using the same destination colors in both themes. Unsaved Plan drafts omit operational status; saved History remains visible. Describe an inconclusive Full Disk Access probe as Access not verified, with nonblocking refresh, instead of asserting that an enabled permission is off.
- Show no upcoming archive in History when no archive job is installed, even when its folders are ready. Keep parent Storage Explorer headers fully clickable for expansion while path links and selection remain independent; leaf rows stay free of disclosure controls.
- Update Quick Tour for Live, Snapshot, Archive Only and every-N-days archival. Describe Cache Review as a confirmed move to Trash, with contents recoverable until Trash is emptied.
- Inspect uv, Go modules, Hugging Face and Playwright cache coverage without treating shared tool-managed stores as directly cleanable. Show only eligible review bytes, preserve blocked or incomplete measurements, and explain review scope and removal effects.
- Skip an unchanged scheduled archive only when the recorded artifact, checksum receipt, protection settings and content identity remain valid. Check both destinations independently. Retry missing, failed or unfinished archives; manual archival remains available. Preserve volume bindings through path aliases and reject changed destinations before creating archival attempt state.

## 🐞 Bug Fixes

- Restore release v1.121.0-beta.1 icon feedback with reduced-motion and inactive-window limits. Keep scan and cleanup feedback contained, and finish profile-name editing when clicking empty app space while preserving the clicked action.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
