# Elephanto v1.133.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-30 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Reuse Dashboard's prepared cache overview in Cache Review for faster entry, retain the map during refresh, and share bounded background reads across pages while preserving scan and cleanup checks.
- Replace repeated All Elephantos measurement messages with compact measured, measuring and needs-attention groups. Rename the card to Estimated Savings and refresh its icon.
- Prepare Search's size, appearance and layout before first presentation to prevent the initial small-window flash.
- Focus the expanded Dashboard plan with a status-colored outline and uniform standard blur on other cards. The2.5pt blur reveals a card on stable whole-card hover, selection or keyboard focus, with a short exit grace to avoid flicker between controls. A single summary highlight prevents overlapping hover and selection washes while switching. Switching and collapsing preserve its controls. Accessibility display preferences suppress blur.
- Use a distinct warm-pearl Dashboard column-header background in Light mode and distinguish soft blue outline pins from filled blue pinned plans.
- Make Explorer and CacheReview access guidance a compact lock/status/helper notice, retaining the map position, measured data and existing permission checks.
- Dismiss retained notifications across all pages with compact dismissal preferences, keeping later notifications visible and recorded history intact.
- Keep Notifications date-card hover shading inside its rounded frame.
- Suspend Dashboard pointer feedback while Notifications is open and restore it when the panel closes.
- Align Dashboard Cycle and Retention Period to the destination card edges while preserving compact layout and the calendar action.
- Keep the page heading on a fresh Dashboard and use the same purple Create your first Elephanto action on Dashboard, Plan, History and Restore. Add distinct Dashboard and Restore illustrations.
- Set the sidebar app artwork to 48 points inside its existing slot, preserving the other sidebar icons, rail width and margins.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
