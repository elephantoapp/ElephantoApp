# Elephanto v1.147.0 (archived notes)

> **Historical release notes only.** Originally published 2026-11-27 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Choose whether to show the Explorer storage map.
- Review recognized developer-tool storage and available metadata while keeping protected managed data excluded from cleanup.
- Inspect local Docker usage explicitly when the supported local connection is available.
- Navigate folder paths with compact breadcrumbs and contextual folder actions.

## 🔧 Improvements & Stability

- Align Create and Modify Plan fields, and make Schedule and Archival summaries easier to expand and review.
- Keep shared backup-service notices together on the Dashboard, with recovery details attached to the affected source or destination.
- Refine duplicate-folder review, empty-state guidance and filter recovery actions.
- Show selected and eligible category counts in Ready to Crush and Review to Crush.
- Improve folder-path contrast and align Full Disk Access status with its controls.

## 🐞 Bug Fixes

- Ask for confirmation before pausing or resuming all backups.
- Ask for confirmation before selecting all eligible Review to Crush items, while keeping blocked items excluded.
- Count shared developer-file allocations once and keep inspected records visible when they add no exclusive allocation.
- Keep folder choices on a single row in Available Elephantos while preserving keyboard selection.

## ⚠️ Known Issues

- The Notifications panel may show a delayed unread count after a notification is dismissed.
- Some folder paths may still show an arrow cursor after returning from Finder. Right-click actions remain available.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
