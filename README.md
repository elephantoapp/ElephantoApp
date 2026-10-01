# Elephanto v1.102.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-01 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Protect shared app-group data and installed-app support folders from leftover cleanup; preserve per-destination permissions and consumed archive skips when checking access again.
- Load Dashboard and Restore destination details in the background, cache repeat Dashboard visits, and keep Restore listings current without blocking navigation. Bound archive browsing and reject incomplete listings.
- Polish full-month calendars, archive markers, destination status, Tusks action icons, sidebar hover tips, typography and shared alerts. Disable fullscreen and resizing from launch while preserving close and minimize.
- Align the Plan archival controls, with Cycle followed by Retention and uniform value frames. Offer monthly days 1–31, using the final day for shorter months without changing the saved choice.

## 🐞 Bug Fixes

- Stop app-owned background work when its enclosing application is removed or replaced. Preserve transfer locks until active child tools exit, and stop archival refresh safely if its destination changes.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
