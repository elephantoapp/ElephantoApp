# Elephanto v1.108.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-04 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Show Explorer top-level results while a full scan continues; reduce repeated tree preparation and preserve completed results during refresh.
- Ask before aborting a scan to change folders; retain the previous location when the picker is cancelled and reject stale scan results.
- Standardize Ready to Clear, Review to Clear and Reviewed controls, category sorting, icon sizes, colors and compact confirmations.
- Require Reviewed and confirmation for protected content; retain ownership, identity, path, link and macOS permission checks.
- Include /Library/Caches review coverage, omit empty and unavailable rows, and align dashboard and review totals after cleanup.
- Keep cache preparation and icon decoding off the UI thread; paginate large groups and distinguish deletion from refreshing totals.
- Improve pending background-service status and reduce startup delays in short-lived backup workers.
- Reduce installer size while preserving support for Apple Silicon and Intel Macs.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
