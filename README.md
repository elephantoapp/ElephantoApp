# Elephanto v1.138.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-11-02 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Choose separate custom archive locations for Primary and Secondary Elephanto. Partial choices cannot be saved; existing archives remain at their recorded locations.

## 🔧 Improvements & Stability

- Add publisher-authenticated update metadata and installer verification for the test channel, using a pinned Ed25519 public key. Altered, unsigned, expired and replayed updates are rejected. Installation still uses Restart and Update.
- Add subtle section-header shades and slightly shorter headers across the app, tighter Restore-point spacing, and a full-width Restore separator.
- Refine Dashboard filter emphasis and overview-card headers, Explorer introduction spacing, and History's nested surfaces.

## 🐞 Bug Fixes

- Restore now rejects both file and folder recovery into the backup root or its child folders, while preserving recovery to an outside folder.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
