# Elephanto v1.117.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-09 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Ordinary user caches no longer require review merely because their names contain updater/install/Elephanto text or use shared/Apple prefixes. Specific service caches, own caches, personal libraries, active-app and filesystem protections remain in place.
- Clarify scan, size-checking, cleanup and rescan feedback in Storage Explorer and Cache Review. Keep progress inside the active review, consolidate preparation messages and reduce excess spacing.
- Keep large selections responsive and show the selected size without truncating the cleanup button. Add folder icons beside parent disclosure arrows, a selected-folder card and grouped filter controls.
- Check only selected cache folders before confirmation; block cleanup for incomplete or inaccessible measurements. Retain freshly measured sizes when a post-cleanup rescan fails, and share overlapping manual refreshes.
- Show the same scan/rescan subtitle on both Dashboard cache cards, keeping idle cache-recreation guidance out of active scans.
- Close an empty new-plan editor without a Save/Discard prompt; preserve protection for source-entered drafts and edited saved plans.
- Keep History folder sizes tied to the selected destination when older measurements finish late. Keep Dashboard and Cache Review consistent for a measured zero Ready amount after a partial scan.
- Distinguish completed archives from future scheduled archives in Calendar and use consistent white utility-action text in dark mode.

## 🐞 Bug Fixes

- Restore Unicode archive filenames consistently across process locales.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
