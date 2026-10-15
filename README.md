# Elephanto v1.121.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-15 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Bound background scheduler diagnostic history and release temporary Foundation allocations between idle checks to prevent accumulating worker memory.
- Store large Explorer measurements in file-backed metadata indexes, keep every measured file searchable, and release review indexes, icons and cancelled preparation when the review closes. Confirmed cleanup continues safely if its parent closes, then releases hidden review data.
- Update Explorer counts, measured sizes and category totals from successful Trash results without rescanning the root. Keep failed rows and their reasons. Photo and Mail groups retain their measured composition without regrouping unchanged paths.
- Share a five-minute Storage and Cache refresh policy, automatically expire retained measurements, and preserve manual Scan.
- Report an unreadable chosen Explorer folder as an error. Restore selection controls after a failed rescan, keep bulk selection available for an empty selection, and preserve the summary layout when cancelling a retained scan.
- Refine Cache Review section borders, folder counts, location/search controls, measured-size wording, blocked-category labels and cleanup receipts. Keep protected and unreadable folders explicit.
- Let completion icons animate once and settle. Pause decorative motion in inactive scenes and with Reduce Motion; preserve keyboard controls and add missing review/scan glyphs.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
