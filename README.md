# Elephanto v1.22.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-09 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Download updates inside Elephanto, validate the trusted host, DMG checksum, embedded version, bundle identifier and code signature, then replace and relaunch the installed app.

## 🔧 Improvements & Stability

- Require a first-use agreement before the main app can be used; Disagree quits and Agree & Continue records acceptance.
- Check the public release feed and clearly report when no newer version is available.
- Defer notification permission until the first-use agreement is accepted.
- Harden the in-app installer against LaunchServices arguments and Gatekeeper failures.

## 🐞 Bug Fixes

- Restore the DMG drag-to-Applications artwork and verify its Finder layout during packaging.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
