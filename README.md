# Elephanto v1.125.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-20 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Preserve unfinished New Plan setup when visiting Schedule or History and returning to Elephanto Plan. Keep the draft in New Plan until the user explicitly chooses another plan.
- Show scheduled archive outcomes for both configured destinations across Days, Weekly and Monthly cycles. Distinguish scheduled, completed and verified unchanged archives without inventing new restore points.
- Reduce calendar preparation work for failure-heavy plans while preserving authoritative storage, failure and in-progress classifications.
- Identify recorded Primary and Secondary roles in Notifications with their existing colors. Remove repeated headings and duplicate destination wording while retaining causes, recovery instructions and original history.
- Give Notifications and Activity Timeline shared date cards with full dates and separate activity totals. Refine the expanded 26-week calendar, selected-day details and keyboard controls. Keep daily grouping without a separate Group by control.
- Keep measured zero Ready to Crush separate from incomplete Review measurements. Show Full Disk Access refresh progress and completion, explain profile-wide history totals, and preserve the current page when opening Notifications. Discover Search locations in the background and allow immediate reopening.
- Ignore macOS provenance bookkeeping alone when comparing archive contents; continue detecting file and meaningful metadata changes. Reuse an existing verified unchanged archive when applying retention after older archives are explicitly authenticated, avoiding an unnecessary duplicate. Unverified older encrypted copies remain protected and may temporarily exceed the saved limit.

## 🐞 Bug Fixes

- Reject archive locations that overlap the source or either backup destination, including saved configurations and worker invocations, before creating or rotating archives.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
