# Elephanto v1.88.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-09-12 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Add click sounds to Search controls, a Clean Cache Quick Action that opens Dashboard Cache Review, darker Quick Actions/File Type/Sort labels, and a visible background around the selected sort.
- Add per-category Select only and name/size sorting in Cache Review. Put a confirmed Delete action beside Review Cache to clean every eligible folder, then rescan so the measured total updates immediately; render the measured status in regular weight.

## 🔧 Improvements & Stability

- Show the current app icon in the glossy Get Started tile, including after update restarts; wait until Dashboard has been visible for one second before showing the retained update result.
- Filter Activity Timeline directly by multiple event categories, with a Clear Filter action; keep Search's Sort label fixed as the sort choice changes.
- Give every Search Quick Action a one-line description, match File Type and Sort input typography and borders, darken the Search footer guidance, and add compact icons to Review Cache and Delete.
- Color the protected and cache category icons, style "measured (partial)" like the storage card's "available" label, and place smaller search direction arrows immediately after the sort choice.
- Put a bold category selection checkmark beside each cache category icon, with a direct Name/Size sort menu in its header. Replace Search's Asc/Desc menu with a one-click up/down direction toggle.
- Group eligible personal caches by Browser, App, Thumbnails, and Logs with expandable folder rows and real measured sizes; keep protected folders separate and cleanup eligibility unchanged.
- Keep both ears inside the 16pt and 32pt app icon canvases by scaling the complete high-resolution head instead of cropping from its height; rebuild the macOS icon resource. Make Review Cache and its selection, category, folder, and cleanup hover help use the shared prompt tooltip behavior.
- Move Available Elephantos Copy and Modify up to the selected folder's top edge, use Elephanto's prompt hover help without duplicate native tooltips, and make Storage/Cache equal-width columns with a small gutter and outer edges aligned with Tusks; Cache Review retains the Tusks width. Enlarge the measured cache amount and keep it readable above the path and Review Cache action.
- Align Available Elephantos Copy and Modify controls with the Tusks row edge, enlarge the Elephanto sidebar app icon, and restore hover help for Copy, storage, and cache review controls.
- Make the user storage card reflect capacity: healthy below 75% used, amber from 75%, and red from 90%, with a matching status label, icon, and progress bar.
- Replace the illegible full-body 16pt and 32pt app icon variants with the simpler Elephanto head mark; retain the supplied elephant-and-butterfly artwork at larger sizes.
- Keep the two storage cards in the same horizontal layout when Cache Review opens; show Cache Review below them at the full Tusks panel width in regular and full-screen windows.
- Use the supplied 1254-pixel transparent elephant-and-butterfly artwork as the app icon master, regenerating all app icon sizes, the sidebar app icon, and the worker icon from that one source.
- Align both Dashboard storage cards and Cache Review with the Tusks panel borders at full-screen and regular widths; stack the cards in narrow windows.
- Match the Available Elephantos header to the Status header while retaining its icon, source selector, Copy and Modify actions, and the selected plan's Elephanto Live status inside the card at regular and compact widths.
- Group non-cleanable cache folders under a collapsed Protected from cleanup section in Cache Review.
- Count readable protected and unavailable cache contents in the measured user cache folder total while keeping them excluded from cleanup; show the eligible cleanable total separately and refresh measurements when Cache Review opens or the app becomes active.

## 🐞 Bug Fixes

- Correct cache directory enumeration so a folder containing an ineligible link cannot be undercounted during the display-only size pass.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
