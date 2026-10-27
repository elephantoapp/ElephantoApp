# Elephanto v1.129.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-27 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Surface archive verification holds consistently with destination-specific retry actions. Keep cancellation and later scheduled work distinct from a successful archive.
- Complete Dashboard naming, plan transition and control-feedback refinements. Open the selected plan's Activity Timeline from Dashboard.
- Show captured daily copied bytes and separate archive sizes in Calendar and History, with sizes beside event times. Distinguish proven zero copies from historical sizes that were never captured.
- Improve Explorer and Cache Review scan introductions, circular previews, location controls, spacing, applications coverage and accessible labels.
- Keep History and Restore entry responsive with background metadata reads, bounded caches and quiet automatic refreshes. Add mode icons to Restore groups and a backup icon to Data backed up.
- Existing archive verification holds require an explicit retry; this update does not silently clear them.

## 🐞 Bug Fixes

- Fix false archive integrity failures caused by extra hard links to an archive created and authenticated by Elephanto. Preserve owned-file identity, checksum, replacement, cancellation and retention safeguards.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
