# Elephanto v1.96.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-16 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Keep Archive Contents compact and use the existing Restore points list to select among retained archives; the folder and file panels show only the selected point's contents.
- Reveal an archived folder's `.tar.gz` in Finder without extracting the whole archive to a temporary folder; individual file previews and selected restores still stream only the requested members.
- Name new archive folders for the source and archive date, with a short plan identifier to keep similarly named plans separate. Rename an unambiguous old hash folder in place on the next archival run, keep older folders readable, and count archives across both layouts for retention and storage summaries.
- Name each new archive file `Elephanto_Weekly_<Source Folder>_<date-and-time>.tar.gz` or `Elephanto_Monthly_<Source Folder>_<date-and-time>.tar.gz`; existing archive filenames continue to restore normally.
- Start Tab and Shift-Tab navigation inside the page that is already open before continuing through the header and sidebar. Let Tab focus every enabled control, keep Search typing and result arrows native, scroll long pages from the keyboard, and preserve mouse clicks after keyboard use. In the History, Schedule, and Plan Elephanto folder picker, Space or Enter selects the focused folder, arrow keys move between rows immediately, and Escape closes the picker.
- Keep Search outside the ordinary page Tab order, open it with Command-F or a direct click, and return focus cleanly when Search or Finder closes.
- Review cache data across Caches, Movies, Logs, Containers, and `.ollama`, while measuring and deleting only displayed eligible folders. Exclude protected, unreadable, linked, and loose root files from both the total and cleanup, and refresh immediately after a confirmed deletion.
- Keep Dashboard Status, Tusks, storage, cache, History, and their compact/full-window snapshots aligned with the latest design; retain the restored small app icons and clear bordered refresh controls.

## 🐞 Bug Fixes

- Reject unsafe absolute or parent-directory archive members during Restore browsing and restoration, including malformed directory entries.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
