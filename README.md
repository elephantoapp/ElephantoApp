# Elephanto v1.118.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-10 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Let the End key follow delayed row growth in large reviews, cancelling that adjustment when new input or focus changes occur.

## 🔧 Improvements & Stability

- Show Last Live Sync or Last Snapshot Sync using the latest successful transfer of source changes. Keep idle checks and archival times separate.
- Simplify destination recovery guidance, reveal destination details on selection, and route Dashboard View details to the affected destination.
- Improve new-plan spacing, responsive plan actions, collapsed-sidebar help, status feedback, destination selection transitions and Reduce Motion behavior.
- Redesign Restore points with clearer selection borders, distinct Live/Snapshot/Archive symbols, aligned availability badges and consistent typography. Refine the time-format control border.
- Keep Archival Security setup guidance relevant to enabled archival settings. Preserve readable History and Explorer recovery layouts.
- Record one History completion per destination for manual Live, Snapshot and archive-retry runs. Advance Last Sync when archival work successfully copies source changes; unchanged and failed runs preserve the prior time.
- Label former destinations neutrally and complete the selected destination's detail fade. Retain destination identity checks before backup and archival work.
- Retain the existing app icon; experimental mascot SVGs are deferred and excluded from the app bundle.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
