# Elephanto v1.109.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-04 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Verify persistent Keychain access before reporting success; Lock Elephanto revokes saved approvals across app generations. Protected archives continue to wait when access is unavailable.
- Batch file and folder metadata reads to reduce full-scan time; preserve partial-access, identity, hard-link, alias, selection and cleanup checks.
- Preserve completed rows on refresh and reject preview/completion callbacks from cancelled scans or previous locations.

## 🐞 Bug Fixes

- Repair Unlock Elephanto after an app update by authorizing the verified archive key for the current app and background worker. Preserve existing passwords, recovery keys and protected archives.
- Restore top-level folder previews during initial Storage Explorer scans while keeping the count at Preparing results until completion. Display the final count and elapsed scan time together.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
