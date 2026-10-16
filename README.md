# Elephanto v1.122.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-15 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Move reviewed cache contents to Trash instead of permanently deleting them. Show a shared, colored Trash measurement and a separate Empty Trash confirmation. Keep blocked and unreadable items distinct from eligible cleanup.

## 🔧 Improvements & Stability

- Make Eligible a select-all/deselect-all toggle with a visible checkmark. Improve cleanup result cards, rolling counts, folder labels and supported cache-location descriptions.
- Browse large Restore points with bounded folder and file pages. Keep displayed contents steady during selection, separate browsing from restore checkboxes, add compact paging controls and a draggable divider with a visible grip.
- Preserve real directories beside symbolic links, restore literal archive filenames correctly, retain safe executable permissions, validate selections on refresh and measure current-backup sizes independently.
- Reduce large Explorer preparation memory through compact verified indexes and lazy bulk selection. Update successful Trash results immediately while preserving failed items and avoiding a full-root rescan.
- Keep the five-minute Storage and Cache refresh policy, close-time cancellation, working-data release and bounded cached reopen. Preserve every measured file in search.
- Use dark appearance by default for new preferences, retain existing appearance choices, and align finite icon and numeric animations. Status and Tusks fade in place instead of flying into the Dashboard. Use a modifying-folder icon for Modify actions.
- Bound updater staging and rollback copies while retaining recovery after failed replacement or launch.
- The full native run and all skipped/failed followups are documented separately. All originally skipped methods have now executed and passed. Earlier intermittent scheduler footprint failures remain under investigation; protected-home measurement is partial.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
