# Elephanto v1.130.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-29 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Add retained Notifications paging and a cross-tab Dismiss All action that preserves authoritative backup history.

## 🔧 Improvements & Stability

- Fixed manual archive recovery updating a temporary runtime instead of the saved destination hold.
- Kept Primary and Secondary recovery independent; failed or cancelled retries retain their holds.
- Linked archive, Live and Snapshot completion sizes to their captured run records, including legacy wording compatibility without inventing missing measurements.
- Keep Dashboard pins in saved order across sorting and restarts, with a small pin above the folder icon.
- Load cleanup receipts independently of retained-backup measurements, preserve cached Savings across restarts and show updates without replacing known values with zero.
- Show disabled archival for selected Calendar days using recorded archival settings where available.
- Replace sample Explorer and Cache Review diagrams with real background-loaded overview maps while preserving the detailed Scan action.

## 🐞 Bug Fixes

- Prevent a cache-scan crash when macOS returns a short directory record, and keep requested Cache Review scans and selections across tab changes.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
