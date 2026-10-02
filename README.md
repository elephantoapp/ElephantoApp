# Elephanto v1.105.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-02 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Open existing encrypted .elephanto and legacy .tar.gz archives directly from Restore, including after reinstalling without saved plans. Unlock using the archive's original password or a matching recovery key and restore selected files into a new folder.

## 🔧 Improvements & Stability

- Separate deletable cache size from optional folders to review. Align both sections, show counts and totals, support minimize, name/size sorting, app icons and grouped selection, and consolidate cleanup guidance.
- Exclude whole app containers from cleanup to preserve documents and settings. Report actual deletion failures with a short outcome and expandable details instead of repeating misleading file-change errors.
- Protect iMovie, Photos, Final Cut, GarageBand and Logic libraries/projects from cache cleanup, including packages nested inside selected folders.
- Keep cache folder and app-icon discovery responsive. Preserve selections while sorting and collapsing lists; keep protected folders out of selection and review totals.
- Separate archive password setup from explicit Unlock Elephanto, provide Lock Elephanto, and move Keychain writes off the interface thread.
- Show upcoming Snapshot backups across eligible weekdays and respect stop-date boundaries.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
