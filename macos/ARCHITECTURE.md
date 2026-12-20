# Elephanto source map

## Final policies and EULA acceptance

`App/ElephantoPolicies.swift` loads the full finalized v1.0 EULA, Privacy and
Support policies from `assets/ElephantoPolicies.json`. The importer
`scripts/sync-final-policies.py` preserves the published policy paragraphs and
records source/text SHA-256 values; `--check` rejects drift. Readers work offline
from Help and Support and can export the complete document as a multipage PDF.

The importer defaults to the active shared website checkout, with `--source`
available for an exact reviewed candidate. Current publisher and public brand
text is `Elephantoapp.com`. A branding change refreshes policy hashes; an old
acceptance receipt never silently accepts the changed EULA text.

The full EULA has its own review/affirmative-acceptance gate and atomic local
version, text hash and timestamp receipt. Missing, corrupt or different terms
require review. The finalized EULA is the only first-use agreement; the superseded backup
acknowledgement no longer appears or gates entry. Opening a policy or declining
does not accept it. Functional app/menu actions, notification permission and
launch/update presentation wait for the exact current EULA receipt. The main
native content remains opaque and mounted while its first-use sheet is open.
Decline, Escape and native Close dismiss that sheet first, then request normal
app termination from its dismissal callback without writing assent or announcing
Dashboard readiness. The guard restores its previous modal-termination policy
when it detaches. Body paragraphs use selectable, noneditable TextKit justification;
headings and controls retain their normal alignment. Consent and its license-only explanation share one
bordered row; after reading, an unchecked box has an explicit continuation hint.
Checking consent disables Decline until unchecked. Appearance choices remain available during license review.
This UI gate does not modify existing worker jobs or
backup files. No account, activation request or analytics consent is introduced.

Native implementation and isolated QA are separate from packaging, publication
and installed acceptance. See `docs/qa/native-policies-20261112`.

## No in-app usage analytics or local support ID

The owner excluded usage reporting and then withdrew its unused local support ID
on November9. No profile UUID service, ID row/Copy control, initialization,
preference storage or legacy-ID migration remains in the active app. The first-launch
agreement no longer mentions that ID. Existing preferences are not deleted.
Actual plan identifiers, first-launch installation fingerprint and updater
in-flight operation IDs remain independent and unchanged.
There is no usage reporter, analytics consent UI, event/timer hook or telemetry configuration.
Update checks/downloads still use the network; user-selected cloud/network storage
keeps its normal behavior. Historical ID evidence remains outside active source.
See `docs/requirements/local-installation-id.md` and the no-ID QA report.

## Development and release version display

Help/About shows `Development · <target>-beta.<iteration>` and
`QA · <target>-beta.<iteration>`. The current app Debug build setting
`ELEPHANTO_DEVELOPMENT_VERSION` supplies the actual value through
`ElephantoDevelopmentVersion`; this document does not maintain a separate target.
Release leaves that setting empty and uses its validated semantic release label.
A strict numbered beta.N label is required. Missing/malformed development metadata
falls back to true numeric baseline information. Local target labels do not allocate
an internal release sequence or alter updater validation.
Official packages keep validated semantic beta/production labels, while legacy
installers retain their truthful original metadata. No unnumbered Dev label.

## Update authentication

`Services/AuthenticatedUpdate.swift` verifies exact signed manifest bytes using
embedded Ed25519 public keys, binds app/channel/platform/build/URL/size/digest and
validity, and authenticates streamed archive bytes. Production uses
`www.elephantoapp.com`; testing uses `test.elephantoapp.com`. `AppUpdateChecker`
authenticates before showing release details and retains accepted sequence/time
floors. Its bounded loader permits official origins and rejects cross-origin
redirects/responses. The installer verifies its private archive copy before
mounting. The independent replacement helper reauthenticates and restages after
the parent exits, rather than trusting a caller-supplied app directory.

If a manual install precedes channel-feed publication, a fully authenticated
older feed produces an informational installed-newer result without exposing an
installable release. This applies only when the installed build matches the
policy sequence and no higher release has already been trusted. Sequence/time
floors never decrease; later replay below a higher trusted release remains an
error, and installation always uses the unchanged strict verifier.

Trust configuration is public, embedded before signing; no usable default key
is in source. Production also pins the Developer ID publisher and uses
Gatekeeper. Signed test updates have a separate configured root. The packaging
and private-key handling contract is in `UPDATE_RELEASES.md`; no production key,
certificate, feed or installed app is provisioned by local development tests.

## Navigation pages

Bordered section headers use `elephantoSectionHeaderBackground` from
`Shared/PanelStyle.swift`: a pale blue band in Light appearance and a restrained
navy band in Dark appearance. Shared list groups, Tusks, destination status,
Archival Security and Restore points use the same decorative surface. The owning
panel clips the top corners. Restore points separates its full-width header and
single divider from the inset content. The surface adds no input targets or
accessibility elements. Shared section headers have a 44 pt minimum; Tusks keeps
its 34 pt artwork slot with 6 pt vertical padding. Cache-category headers trim
their vertical inset to 10 pt while expanded body-bottom spacing stays at 12 pt.
Restore points uses tighter grouping and row padding without reducing font,
icon, selection-button or archive-link target sizes.

Standalone inline errors and cautions use a shaded notice with one inset
border: red for a failed operation, amber for a caution or recovery guidance.
Use `elephantoInlineNoticeSurface` from `Shared/PanelStyle.swift` around existing
content and controls; keep related messages in one notice, not stacked frames.
Semantic icon and text convey the outcome without relying on tint. Keep opaque
shades and visible borders with Reduce Transparency, without reflection, and
retain stronger edges with Increase Contrast. Respect the existing size and
focus order of field validation; its small notice can add paint without
changing the field lane. Success states, neutral statuses, destructive actions,
and separately styled native confirmation dialogs do not borrow warning styling.
Use Search's accented glass for explicit Retry/Check again controls inside
recovery paths. The compact dialog style can opt in directly. Controls with
established native or custom geometry use `elephantoRetryControlGlass` so their
size, contrast, border, disabled state and interaction do not change. Normal
glass and Reduce Transparency keep the existing solid bezel. A neutral Scan,
successful Copy, and Cancel or Stop must not inherit Retry styling.

| Page | File |
| --- | --- |
| Dashboard | `Features/Dashboard/DashboardView.swift` |
| Dashboard plan details and actions | `Features/Dashboard/DashboardPlanDetails.swift` |
| Shared calendar | `Features/Dashboard/DashboardCalendar.swift` |
| Shared destination and history reads | `Features/Dashboard/DashboardDataStore.swift` |
| Explorer workspace and map | `Features/Explorer/StorageCachePage.swift` |
| Explorer storage/cache review and Dashboard summaries | `Features/Explorer/StorageReviewView.swift` |
| Elephanto Plan | `Features/ElephantoPlan/ElephantoPlanView.swift` |
| Plan schedule controls and History summary | `Features/ElephantoPlan/PlanScheduleControls.swift` |
| History | `Features/History/HistoryView.swift` |
| Restore Center | `Features/Restore/RestoreView.swift` |
| Preferences | `Features/Preferences/PreferencesView.swift` |
| Help and Support | `Features/HelpSupport/HelpSupportView.swift` |

The Plan route uses its compact editor composition in `ElephantoPlanView.swift`.
The previous-layout disclosure and its old setup/folder editor are removed.
Its real per-destination status badges remain visible; labeled eye controls keep
sync details hidden on entry and plan/mode changes;
shown timing/recovery content reuses `DashboardDataStore` under a destination-tinted
surface. Visibility is view state only. Original helper assets/copy and the shared
keyboard, motion and reduced-motion contracts remain in use. The History selector
keeps its default presentation; Plan opts into its compact label-only header.
That Plan name reads saved stop/pause state directly: readable red for stopped,
readable orange for paused, neutral otherwise. Stop takes precedence, and its
selector accessibility value includes the lifecycle state. Draft titles stay neutral.
Source and destination paths reuse `FinderFolderLink` hover/keyboard/Finder behavior.
Plan Tusks uses full-width rounded, subtly filled and bordered fields with equal
Source, Primary and configured Secondary edges. The visible frame begins at its
heading's leading edge, with 8-point horizontal and 4-point vertical inner padding.
The first breadcrumb therefore begins 8 points inside the frame. There is no
background outset or extra trailing padding. The fixed field slots and trailing
Choose/removal columns retain their widths. Primary Choose stays available for
an explicit per-plan override. Advanced Settings stores the optional default
base folder; a new draft snapshots it and suggests a source-named child folder.
Saved plans store a concrete destination; preference edits do not move backups. Archive paths retain their compact, clear, content-width presentation
with zero horizontal inset. Nonempty folder columns use zero additional
heading-to-path stack spacing while keeping header and toggle hit sizes.

Typed path displays share read-only breadcrumbs across Dashboard, Plan, History,
Restore, Explorer, Cache Review, Preferences and Search: role-tinted current-folder
capsules and the original adaptive ancestor-ellipsis fallback when space is limited,
on pages outside the Available Elephantos chooser. Available Elephantos alone
retains its original plain slash Text(path) beneath the folder title: caption
font, existing secondary-text palette, 3-point stack spacing, one-line middle
truncation. Its source-folder icon, choice/checkmark styling and original full-path
row actions remain unchanged. No breadcrumb/chip decoration is shown there.
Other path links retain their current breadcrumbs, intrinsic hit widths and full
raw paths in help/actions.
The shared folder link
uses this presentation by default; friendly primary Sync History file-subject aliases
explicitly retain plain text. Custom path labels reuse the decoration inside their
existing selection/Finder row without nested or ancestor actions. Activity prefixes
retain their original attributed body-medium role colors: Primary destination
purple, Secondary teal and mirrored files blue. Full-path accessibility, help, Copy
and existing Finder actions remain intact. Oversized current-folder names truncate
in the middle. Dark current-folder text uses the existing readable role foreground;
Light keeps its literal role tint. Chip fills and row selection colors do not change.
Editable fields, raw error/log prose and name-only tree rows remain unchanged; Help
has no actual path display to replace.

Plan header hover and expanded-state feedback reach only the heading glyph; the
background disclosure keeps its single action, with help and enable controls
independent. The existing section icon style owns its one entrance. New-plan rail
markers reuse finite entrance and expanded-step feedback in fixed32-point slots.
Existing motion policy gates active scenes, enabled state and Reduce Motion; no
continuous loops or extra controls are introduced.
Native folder-path context menus present Open in Finder first, then Copy Path, and retain confirmed
destination removal/promotion; there are no separate folder overflow, Copy or Finder buttons.

Create New alone adds a blue numbered Tusks/Schedule Info/Archival Refresh rail;
Modify keeps its existing page structure and status eyes. Both editors share
Schedule Info and enabled Archival summary/disclosure headers, collapsed on page,
plan and New/Modify entry. Only an explicit archival enable toggle opens its body;
loading an enabled plan remains collapsed. Disabled archival has the plain header
and switch without a disclosure or details. Header icons/tints and the separate
protection/enable controls retain their native presentation. Stopped Schedule
controls remain read-only while their header stays browsable; existing archival
control guards are unchanged.

Explicitly collapsing enabled Archival preserves the pending custom-location
choice in the same editor context through live bindings. Refresh-off, actual page
exit, plan or New/Modify change clear that transient pending flag even when its
child is already collapsed. Chosen locations and saved configuration are not
cleared. A canceled navigation does not exit or reset the draft. Create uses the
same 156-point archive values with tighter card side insets for four vertical
cards at desktop widths; 12/24-hour controls remain complete. New and Modify share
the original Secondary setup row. The Create footer aligns with its inset panels.

History's Where and When, Config History, Previous Elephantos paths and Activity
Timeline opt into one full-header disclosure action. The shared `listGroup`
default remains unchanged for other callers. Their Expand/Minimize chips are
decorative labels for that action. Detailed Cache Review uses the same pattern
for Ready to Crush and Review to Crush; its eligible chips stay independent
foreground controls with the existing review confirmation. Disclosure preserves
selection and does not invoke cleanup. Header actions end before body controls.

Archive location keeps a destination-keyed `archiveStorageFolders` override map,
with `archiveStorageFolder` retained as the legacy shared fallback. Custom mode
renders one labeled chooser per configured destination; partially chosen pairs
cannot save. App and worker configuration models both decode the optional map.
Saved lineage chooses each future root independently and retains older locations
for Restore and retention. Resetting Default clears current overrides without
moving or deleting prior archives.

`Features/Search/SearchFeature.swift` owns the shared header search field,
responsive results popover, location and file-type filters, Spotlight query
lifecycle, mounted-device discovery, app navigation results, and Finder actions.
Search terms and results remain in memory and are never persisted.
A fully gathered empty header search can use one optional Spotlight pass for
unquoted words of 6–24 letters, using local Home metadata or eligible plan
roots within Home only. It compares one changed, missing, extra or reversed
adjacent letter against complete filename words. It considers at most 128
candidates and stops gathering after 550 ms; this does not cap exact search.
Quoted, path-like, and dedicated external/iCloud searches remain literal.
Hidden plans suppress suggestions. Local workspace filters are unchanged.

The shared Search header uses a native `NSSearchField` with recent-search menus
and automatic completion disabled. An explicit native editing binding supports
Command-F and header clicks without refocusing an editor already created by the
mouse event. The prior generic SwiftUI text field could still create a transient
SafariPlatformSupport completion window on first focus despite completion being
disabled and contentType being nil. The actual application Scene first-click
regression records native editing/window notifications and initial frames; a
reconstructed content-window pass alone does not establish absence of that popup.

Anchored Search waits for usable header bounds, then prepares its explicit
appearance, final frame and native content layout while hidden. Child-window
attachment happens last because AppKit can make a child visible immediately.
Deferred layout callbacks respect dismissal and cannot publish a queued popup
after Search closes.

Explorer search keeps the measured rows authoritative. A separate background
shortlist runs only after the current exact search has settled empty, and only
against the current measured location, category and size floor. It uses a shared
one-edit matcher, bounded by 8,192 inspected records, a cooperative 100 ms budget,
and six suggestions. Applications validate matching, measured direct children
as unchanged local app bundles; Duplicates supplies only already verified copies;
AI Models can match its measured display names. Close matches are search
refinements, not selectable results: activation applies the real name to the
literal field. Map geometry, cleanup identities and counters stay exact. Changing
scope or rescanning invalidates the suggestions, and a truncated or incomplete
fallback does not produce a definitive no-results cue. The shared header
continues to use its own scoped Spotlight policy; local Explorer suggestions
start neither a scanner nor a Spotlight query.

`Navigation/Sidebar.swift` owns a fixed 96-point icon sidebar. Expanded mode and its persisted toggle are removed; every page and Help retains named keyboard controls and immediate hover tips. Update dialogs center in the same detail canvas. `Navigation/DetailRouting.swift`
selects the page and renders the shared page header.

Disabled content pauses decorative motion, including Dashboard timelines covered by Notifications. Notifications controls use the shared configurable control sound once per activation.

Profile Sync History is a bounded overlay in the main content window, owned by
`RemindersContentView`. `SyncHistoryView` renders activity/errors and safe Finder
links; reads, reconciliation and display preferences live in `Shared/SyncHistory`.
Display dismissal and unread-run markers never rewrite authoritative journals.
The profile tooltip is Notifications; the overlay subtitle is Sync activity and
backup alerts. Today starts expanded in both tabs; older days start collapsed.
Activity and Errors keep independent manual expansion overrides during a visit.
The existing refresh loop resets these overrides when the local day or calendar
context changes. Older records remain available through each date header.
Unmatched Activity completions remain available after structured history begins.
Sync History captures complete successful file-size evidence and archive-file sizes
before retention; older summaries with no such evidence remain unknown.
Live deletion file rows without a recorded historical size display 0 KB and add
zero to the day total; their persisted size remains unknown. Measured deletion
sizes stay intact, and missing copied-file sizes still make the total incomplete.
The change is presentation only; run summaries and archive/savings evidence retain
their existing measurement rules. A pinned
Size heading and every row share the same scroll viewport. Log-lane ancestor
validation precedes legacy Activity imports, so rejected links cannot create history
files through an unsafe lane.
The worker distinguishes changed Live runs, unchanged verification and recovery.
Routine unchanged polls do not create Sync History records. The reader hides only
positively identified older check-only records without rewriting their journals;
file evidence and source/destination-scoped recovery boundaries remain visible.

Cache Review measures known developer cache leaves and separates eligibility from
size. Tool-owned uv, Go modules, Playwright browsers and Hugging Face hub roots are
inspection-only; their policy is enforced again during confirmation and cleanup,
including stale generic selections and path-case variants. Personal app data and
unselected projects are outside these recipes. Coverage help describes this scope.
First-use Dashboard, Plan, History, Restore and Explorer reuse the compact
`ElephantoOnboardingCard`: illustration, heading, short description and one action.
An opaque neutral surface keeps both appearances consistent without material tint.
Explorer has one combined introduction to Storage Explorer and Cache Review. Tabs
and folder controls are constructed only after Start Explorer, which selects
Storage Explorer and loads its real default-folder map. The profile remembers that entry and its first created plan across app launches. Dashboard storage/cache card actions bypass this introduction.
The starlit full-screen first-launch welcome remains separate. Its full-resolution opaque background is stored as a quality-95 JPEG; the asset source is budgeted below 1 MB.

Dashboard expanded plan details use `DashboardScheduleSummary` for the calendar action and saved archive cycle/retention. The display reuses History's `ScheduleIconPalette`; Days retention remains an archive count, while Weekly/Monthly retain their existing units. For a single healthy destination, the calendar column matches the source card plus connector so Cycle starts at the destination left edge and Retention ends at its right edge. Narrow summaries stack without adding keyboard targets.

Returning profiles and Start Explorer retain the existing scan intro heroes.
Their 218-point diagrams are real measured overviews of the selected default
folder and Cache Review scope. Only the visible tab loads an overview. Explorer
reuses a retained overview, full review cache or Dashboard summary; a cold utility
scan uses the production summary scanner with 200,000-entry/ten-second cooperative
bounds. Cache reuses or joins the shared bounded recipe scan. Partial and failed
measurements remain explicit. Lightweight amounts alone never become map sectors.
Overview results never populate detailed Explorer indexes, Cache review groups or
the direct-review-completed flag. Scan remains the explicit entry to detailed
results; genuine completed detailed sessions and explicit Dashboard card entries
keep their existing behavior. Cancellation generations reject late overview work.
The intro center keeps its icon and folder name without a visible size. Exact
measured bytes remain in the map model, provenance marker and accessibility summary.
The intro overview only highlights a measured sector on hover and shows its
name/size in the compact info chip. It has no drill-down, click action, selection, zoom or extra keyboard targets.
Sector crossing reuses the existing preference-aware dial; initial entry, center,
exit/reentry, same-sector movement, loading, hidden, disabled and muted states do
not repeat it. Its compact info chip uses actual folder/file kind and sector tint. Drawing and hover publication require the exact current root
revision, preventing previous-folder sectors from appearing under new totals.
Cold/failure rendering uses a stable preparation identity and no numeric zero.
Positive structured EACCES/EPERM evidence distinguishes denied/partially readable
folders from budget stops. A real root enumeration probe precedes cached/session
overview publication. Access-needed states retain existing Scan/Choose folder
recovery; completed raw maps stay private while each return revalidates access.
Keyed captured-operation cancellation cannot erase a newer tab visit; successful
return reuses the exact completed map without another recursive scan. Shared Cache
snapshots retain their scan-start root identity: same-path root replacements and
unidentified snapshots cannot relabel old folders, and publication rechecks identity.
If another shared Cache client retires a scan without cancelling the visible
overview owner, the owner retries at most three times, rechecks access off the
main actor and joins current work without forcing a replacement scan. Exhausted
cancellation settles to an interrupted state with the existing Scan recovery.
Prepared map paths stay private through access checks and are reused only for
the same node revision, viewport size and inner fraction after approval. The
artwork and caption keep fixed envelopes through pending, approved and denied
states; this does not remove the required asynchronous permission check.
Quick-location capsules own one animated hover fill. Their native cursor and
keyboard focus remain shared, while passive tracking areas survive unchanged
layout instead of manufacturing repeated entry/exit feedback. Intro context
chips animate locally without becoming actions. Cache category glyphs use the
same 17-point artwork and 30-point tiles as Explorer feature glyphs.
Dashboard preview hover/dial respects disabled and hidden states. Successful fstat
identity mismatches remain race evidence; only syscall failures capture errno.
The detailed
map footer resolves Home from the profile root and otherwise uses folder/file kind.
Quick-location chips retain their registered keyboard actions/focus and one press
cue. Pointer hover adds a soft fill and slight scale inside reserved space; Reduce
Motion keeps the fill and suppresses growth. The three feature-card glyphs reuse
local entrance/hover feedback; cards remain still, and hidden, disabled, inactive
or reduced-motion states suppress glyph motion. Detailed maps/lists, 20/34-point
page margins and existing list width remain unchanged. First-use onboarding stays
one combined introduction and does not measure before Start Explorer.

Finder View is the first type option and the initial/reset default, represented
by a Mac file-browser window icon in the selector and menu. It retains the legacy Folders enum value for saved settings. It builds
a hierarchy of measured folders and every indexed file, including files beyond
the largest-file preview. Disclosure expansion reads this prepared index without
scanning; root files and nested files share the existing selection and Trash rules.
Visible rows stay bounded and hierarchy counts are prepared off the main actor.
Unsearched Finder View groups lexical scan records before sorting siblings;
unrelated branches do not enter one global sort. Its bulk summary reuses the
tree roots with existing canonical deduplication, while full membership and
cleanup identity checks remain intact. Large preparations log per-stage timings.
Complete Mac displays the local computer name (or This Mac) in the location
heading and map, preserving `/` as its real path. Storage size readouts use one
text layout for digits and units so numeric transitions cannot split their spacing.
Map-to-list reveal handles `/` as the volume descendant prefix, expands every
ancestor inside the scanned root, and raises the visible-row limit before
requesting the scroll. Deep Complete Mac targets can therefore appear and retain
their row highlight without rescanning or changing cleanup selection.
File and folder icons share name actions: single-click highlights files and
newly expanded folders. Collapsing a folder clears the list/map focus and any
map-local identification without changing checkbox selections. Double-click reveals the real item
in Finder. Names remain the keyboard action, with no additional icon stop. Busy,
Trash confirmation and hidden workspaces block pointer activation. The root map
heading uses a storage-chart symbol beside Elephanto View. Icon activation uses
the selected shared control sound; names retain their existing button sound and
the double-click reveal callback adds no extra sound.
The Explorer map center at the root, main root-name controls and Home restore the existing
scan's initial view: clear checked selections and map focus, collapse the list,
reset local search and filters to Finder View / Any size / Size sort, and scroll
to the top. A reset generation invalidates pending search publication and map
navigation so delayed work cannot restore the previous query or branch. This
does not request a scan. In a child folder, both the center back arrow and the
separate Back control go up one map level; Home always returns to the scan root. Both Back controls also collapse the departed folder and its remembered child expansions in the Explorer list, then reveal its collapsed row in the still-open parent. Other branches and checked items stay unchanged. Back validates the live branch at activation and again after deferral. Render-time action tokens do not disable an unchanged Back button after a file activation; queued navigation still uses cancellation generations.
Entering a deeper map ring retains all measured intermediate ancestors, so Back
still reaches its actual parent when those ancestors were not clicked first.
Cache Review uses the same center Home/back symbols, shows the current branch
name inside a category, and keeps a separate Home button available in every
nested branch. Cache Home clears map focus and local search using the existing
measurement; location filters and cleanup checkboxes stay unchanged. Cache map
presentation refreshes rebase the current trail onto the updated measured tree
instead of resetting it. If a branch disappears, the nearest surviving ancestor
becomes current. Explicit Home/reset still clears the trail. Cache map
targets use measured folder IDs rather than display names, so highlighting a
folder can reveal its review row without rewriting Search or replacing the map.
Files retain the current level; folders and measured category groups can enter.
Native double-click counts choose folder entry in the same Button action as
single-click highlighting, avoiding competing tap-gesture callbacks. A separate
single click on the same sector clears focus, including the hover outline until
the pointer leaves that sector; checked selections remain independent.
Explorer and Cache Review bind this highlight directly to their owning row-focus
state. Retained native sector actions read that binding when clicked, and the
visible border/details read the same value. A drawing refresh cannot clear only
a map-local toggle state while leaving the owning row highlighted.
Both map context menus offer Add to Search for real measured items. This stages
the displayed item name in that workspace's local search field and waits for
the Search icon or Return. Ordinary typing retains its debounce. A draft/reset
generation rejects stale typing tasks, and Home discards any staged query.
Cache context menus expose search staging without adding file/cleanup commands.
The center shows a Home symbol at the measured root and a back arrow inside a
child branch. Checked Explorer sectors keep a cyan/blue halo with a white core,
drawn as one combined path without a repeating animation. The list paints a
persistent blue background for map focus and a lighter background for checked
rows, independently of pointer hover. Focus alone does not check an item.
The file/folder glyph in map details uses the sector's exact fill, including the
current palette and cache depth shading. The folder glyph beside Home uses the
current branch's assigned color after drilling in, retaining its scan-root color
while child files show their individual colors. At the scan root, its folder
glyph matches Home's navigation tint. Names keep the standard text tint.

Dense map sectors reuse native `KeyboardControlAnchor.View` subclasses beneath one canvas graph. This avoids rebuilding hundreds of SwiftUI Button/menu/preference graphs when a cold parent replaces its shallow map. Retained layers remain keyed by measured branch, hidden ancestors exclude keyboard discovery, and native targets keep exact wedge hit paths, accessibility labels, focus callbacks, checked markers and dispatch-time click counts. Context menus are constructed only on demand. The cold deep-route regression measures the main runloop through entry, loading and every parent publication rather than timing only the button callback.

Shared KeyboardButton, KeyboardMenu and KeyboardToggle controls request the
selected control sound by default, including workspace tabs and horizontal tab
navigation. Event-scoped activation coalesces existing explicit cues; a new event
inside a modal dialog remains independent. Native time/value popup openings and
choices, segmented pickers, steppers, sync-mode radio choices and command actions
use the same player. Native model updates and hover remain silent. Value setters
apply the setting before their cue, and the sound-choice menu keeps its explicit
preview so it plays the newly chosen sound. The global mute preference gates all
selected control cues. Successful-operation and map-dial feedback keep their
existing roles.

Selected control cues take priority over map and sidebar dial ticks. Starting a
cue stops any current tick; pending or playing cues suppress further ticks until
their Audio Services completion callbacks release their individual tokens.
Duplicate completions cannot release another cue. Audio loading stays on the
serial background queue, and normal hover/drag ticks resume without delayed ticks.

Restore Center uses the same compact illustrated empty-state card as Elephanto Plan
when no plans exist. It offers explicit Use default folder and Choose another folder
actions. The default is Documents/Elephanto Restores; each operation creates a
unique new subfolder inside the selected parent. Cancelling the folder picker
keeps the current destination. Custom parent identity validation remains required;
returning to the default restores its existing create-if-missing behavior. The
available, backup and dated count badges share compact passive geometry and
distinct icons. Restore never writes over the original source location.
Create Elephanto Plan routes through the shared new-plan action. Installed plans are
scanned for an existing destination and retained Elephanto tar.gz archives in
both legacy hash folders and new source/date folders. On a later archival run,
an unambiguous legacy folder is renamed in place without copying its contents;
an empty destination is not presented as an available backup. Restore Elephantos
keeps Restore Points visible as a dated vertical timeline above the folder,
file, and restore panels at both standard and compact widths. It shows the
backup type, availability, and size when all file sizes are known. Older encrypted archives without integrity receipts are authenticated after an explicit session unlock,
in a cancellable background task restricted to current archive roots. Successful authentication adds
verification metadata without changing or pruning archive bytes. The next successful new archive
applies the saved retention count; locked or damaged legacy files remain protected. History and
Restore explain counts above the configured limit. History and Restore offer Run archive now for active over-limit destinations through the existing confirmed manual archival path; viewing or unlocking never prunes. Retired and external roots remain browse-only.
Every
retained archive is a separate dated choice;
the page also states whether archival is currently enabled for the plan and
distinguishes its latest Live or Snapshot backup. Existing archives remain
browsable after archival is turned off. The selected archive can be revealed in Finder;
the file search searches paths across the entire chosen restore point, including nested folders.
Folder and file binocular controls browse or preview without changing selection.
For archived folders, Finder reveals the archive file without unpacking it. Quick Look
opens a current file directly or safely stages one archive member in a temporary folder,
which is removed after preview. Search offers Restore Center as a quick
action and can hand a result inside a current backup to Restore with that item
selected. Folder and whole-plan selection expand to explicit file choices, so
individual children can be removed. A whole-plan restore preserves empty
folders. The Restore action copies selected files into a new timestamped folder under the
chosen restore destination, preserving relative paths and leaving current
files untouched. Every current-backup restore validates its output parent outside the backup for both file and folder selections, including aliases and not-yet-created descendants, before creating output. The shared parent check retains chosen-folder identity validation. Archive-file recovery keeps its existing selected-entry route. Success and failure alerts report the outcome.
Restore-point discovery and destination status/metrics run in cancellable background tasks,
with a visible loading state instead of blocking navigation or showing a premature empty state.
Generation checks reject old plan, refresh, and contents results. Return visits reuse completed
browsing and selections. Completed-run/state changes refresh contents, including changes while the page
was closed; revisits older than 30 seconds also refresh. Refresh preserves valid explicit selections,
folder expansion and preview, prunes missing items, and never auto-selects newly added files.
Notifications during a scan or restore coalesce into a follow-up refresh. Configuration changes
invalidate discovery. Search handoff IDs are consumed once so returning cannot overwrite manual choices.
Unreadable roots or descendants reject the entire listing and block restore rather than claiming
complete success from partial contents. Folder children and selection totals are cached per contents
or selection change, preserving eager keyboard controls without per-row full-list scans. Destination comparisons use
the canonical paths captured during discovery rather than resolving them repeatedly in rendering.
Archive members are streamed individually rather than
extracting the whole archive. Symbolic links and unsafe archive paths are
excluded. Original-location replacement is intentionally unavailable.

## State and behavior

`ElephantoApp.swift` contains the app entry point and commands.
`App/RemindersContentView.swift` owns the single shared `BackupController`,
navigation selection, alerts, and window layout. Page files extend this same
view: they do not create new controllers or duplicate state. Members shared
across these extensions use internal access because Swift's private access
does not cross source files.

`Services/BackupController.swift` owns settings, schedule installation/removal,
backup requests, and status. `Models/BackupConfig.swift` defines configuration
and status types. `Services/BackupPaths.swift` and `BackupSafety.swift` contain
path and safety helpers.

Preferences writes global backup exclusions to `backup-exclusions.json` through
`BackupController`. `BackupSyncWorker.swift` reads those settings for every manual
and scheduled run and converts them into rsync exclusion and maximum-size arguments.
Excluded items already present in a destination or safety archive are preserved.

`BackupSyncWorker.swift` and `main.swift` belong to the separate worker target:
they execute backups and archives. Do not add UI files to that target.

## Dashboard presentation reads

Dashboard presents the saved-plan overview. The original page layout and its unused full-screen preview state have been removed. The old Dashboard and Schedule raw destinations remain compatibility aliases for Dashboard and History; direct initial selections and Search resolve them to the current pages. Shared Calendar, action and recovery components remain in the named Dashboard component files. Schedule controls used by Plan and History live under ElephantoPlan; there is no separate Schedule feature folder. Its
single cancellable utility read gathers each plan's independent destination and
runtime state without selecting plans. Calendar and Tusks expand inside the
table after the existing unsaved-change selection guard accepts the plan.
The shared Search/profile, Calendar history and backup/recovery actions remain
in use. Expanded Tusks retains Modify, source/destination Finder links, pause-duration detail and all shared plan actions. The redundant source Copy action and chosen-destination footer have been removed. Direct cleanup stays in Explorer. Recorded protected archive locks are green; future protected archive locks are blue; unprotected locks are orange. Storage Explorer starts with a single Scan action and a compact folder illustration before measurement; completed scans retain the measured file list and map. Storage Explorer and Cache Review share the Explorer sidebar page,
with Dashboard and Search entry points. The page retains both visited tabs until
navigation leaves the page; each tab reuses the existing scan, selection and
confirmed Trash workflows. Measured radial maps explore paths without selecting
cleanup. The older modal review views remain available to existing callers. Explorer and Cache Review share an in-workspace Trash confirmation card and a compact static completion receipt. Cache Review remeasures the selection quietly off the main thread while retaining one content-sized summary with the original spacing; confirmation waits for fresh validation. Cache confirmation counts use Selected Cache, and popup/inline receipts use cache finished and cache fully cleared. Both dialogs color the selected count blue and estimated size amber. Explorer keeps one mixed-state selection checkbox beside Name; its receipt preserves file-specific failures and returns to Explorer.
The new dashboard adds Storage Explorer and Cache Review summaries beneath Add New
Elephanto. They reuse capacity health and cache eligibility accounting. A bounded
folder scan has its own expiring cache and cannot replace Explorer's full index.
The miniature map uses a bounded two-ring folder composition; disk capacity and
complementary used/free percentages appear beside it. Hover outlines a sector and shows its
original name/size in a reserved readout below the map, without covering capacity
or navigating or selecting cleanup. Its hub displays total whole-disk space used as static text, independently of
scanned folder amounts. Dashboard artwork and its animation have been removed.
Before the first summary result, illustrated dashboard panels explain the scan and retain available disk capacity; prior results remain visible during refresh. The miniature map shares the existing throttled dial feedback and sound preferences. Protected cache map sectors and summary accents share one theme-aware lavender palette; numeric summary sizes retain neutral text.
Entry buttons open the existing workspace tabs.
Scan qualifications stay in tooltips while the cards use the selected mockup's
compact Used presentation. Healthy, Running Low and Almost Full remain data-driven.
Table widths derive from the detail
viewport and its padding, never the table's own measured width, so sidebar and
inline expansion retain the right margin and natural row heights.
Healthy plan cards have a faint blue gradient; plans needing attention retain
their amber surface. These decorative backgrounds do not intercept clicks.
Expanded Tusks combines the source, destination status and backup actions in one
section, with each path shown once. Each plan has its own rounded card; Calendar
and Tusks remain inline within that card. Primary and Secondary retain independent
status and timing. Compact destination pipelines animate while expanded and active,
with distinct failure markers and static Reduce Motion, inactive, paused and stopped states.
Scheduled Snapshot nodes use a camera with an outer pulse and a gap in the rail.
Expanded cards retain their row order and filter membership during background
status changes; explicit sorting or filtering remains available. Checking stays
in the filter strip so a transient check cannot insert a new filter row.
Source, Primary and Secondary sizes reuse History's cancellable utility
measurement, keyed by folder and completed run. Unreadable sizes stay unavailable. Their blue size labels sit at the trailing edge of the folder-name row; paths keep the full card width.
The summary row has one registered expand/collapse target across its full bounds.
Calendar and Review remain separate foreground buttons. Summary clicks close either
inline section; the Calendar button switches directly to its own section.
Add New Elephanto is an outlined creation card below the plan list, with a soft
violet gradient, a solid folder-plus badge, short hint and circular arrow.
Brief entrance, hover and press feedback reuse the shared Reduce Motion and scene
gates. Its registered keyboard control opens the blank plan editor, resolving unsaved edits through
Save, Discard or Cancel before replacing them. Opening a draft never installs it.
Live mode icons and text use readable blue; Snapshot uses readable purple and
Archival uses readable green. Mode colors remain visible when another plan is open.
Summary errors and destination error badges select that destination without
collapsing the plan. When both destinations fail, Primary/Secondary issue buttons
switch the recovery panel and keep every recovery action scoped to its destination.
Last Archive shows a closed/open lock only for known recorded encryption states.
Closed locks use readable green and open locks readable amber in both themes.
Next Archive Run uses the shared future-archive protection indicator from the saved
configuration, independently of the previous archive. Snapshot runs and disabled
archival do not imply an upcoming archive.
Between full reads, a two-second utility check observes the existing worker guard
and its bounded, owner-matched activity metadata. A reconciliation check displays
Checking; verified transfer/archive phases display Running. Released guards and
stale in-progress diagnostics cannot leave a plan appearing to run.

`DashboardDataStore` in `Features/Dashboard/DashboardDataStore.swift` gathers current
per-destination status, archive metrics, availability and calendar timelines in
a utility task. The view body reads a snapshot rather than repeatedly enumerating
logs and archives. First visits show loading details; later visits retain cached
same-plan data while refreshing. Requests include the saved configuration, log
location and controller presentation revision. A revision change or cache age of
30 seconds requires a read; repeated requests coalesce, and cancelled/outdated
results cannot publish over a newer request. The cache retains at most 12 plans.
The controller's existing status refresh and background-worker behavior are unchanged.

Destination identities are resolved once while constructing read results. Calendar
lane histories are sorted and indexed by day once per month model, and each card
body constructs one model shared by its cells, controls and expanded presentation.
Calendar lifecycle, primary/secondary status and scheduled-archive rules are retained.

## Shared UI

`Shared/BackupActions.swift` contains action buttons and their handlers.
`Shared/StatusSection.swift` contains the common status card. Calendar/time
controls, folder permission notices, row layouts, and panel styling also live
in `Shared`. Changes there may affect multiple pages.

For an issue, start at the relevant page, follow the action into
`Shared/BackupActions.swift`, then into `Services/BackupController.swift` and
the worker as needed. Date/time display issues start in the shared pickers
and `BackupTimeDisplay.swift`; scheduling execution issues start in the
controller and worker.

## Verification

Build and test the `Elephanto` scheme. Existing tests are in `macosTests`;
see `../XCODE_TESTING.md` for safe testing instructions. This file split
preserves existing executable statements, state ownership, and target
membership; it does not change schedule or backup semantics.

## Shared background scheduling

`com.elephanto.scheduler.plist` is embedded under `Contents/Library/LaunchAgents`
and registered once with `SMAppService`. Its `BundleProgram` resolves the bundled
ElephantoWorker, which enters `BackgroundScheduleManager` with `--manage-schedules`.

Per-plan daily/archival descriptions live in `Application Support/Elephanto/ScheduleJobs`.
They are data files, not macOS registrations. `ManagedScheduleJob` validates them
and calculates calendar occurrences; persisted cursors coalesce missed occurrences
without replaying completed runs after restart. A due finite operation stays pending
until an exact fingerprint/occurrence worker result is written atomically. A
private wrapper lock prevents an overlapping restarted manager from replaying
in-flight work. Temporary exit 75 leaves the occurrence pending. A successful
archive consumes its occurrence; failed archives remain pending with durable,
bounded retry backoff. Non-archive permanent failures still consume their occurrence.
A receipt also closes the crash window
between worker completion and cursor acknowledgement. Control initialization
contention does not create a Primary failure for a Secondary lane.
A due finite operation also stays pending
while its external or network destination is unavailable or its optional connected-power
requirement is unmet. The manager polls those conditions and resumes the same coalesced
run when they clear. A schedule missed during sleep or scheduler downtime follows the
same path. Delay and resume events are written to Activity History so Dashboard Calendar
can show both states. Existing worker modes retain folder validation, per-destination
locking, pause/skip controls, and separate plan logs.

A plan may also store a secondary destination. The manager expands each job description
into primary and secondary execution lanes in memory. Each lane has a destination-specific
worker configuration, process label, cursor, runtime-control file, lock, diagnostic directory,
activity history, and archive tree. UI commands fan Pause, Resume, Stop, and Skip state out to
both lane controls; separate files let each worker consume its own Skip flag exactly once.
An unavailable rotating destination therefore remains pending without
blocking a connected destination. Elephanto Now runs the same lanes sequentially, and
History reads their last-run, archive, and verification state independently. Dashboard
Calendar combines the lanes without collapsing them: each day keeps one status indicator
per destination, and a mixed day names both results in its detail view. Older plan JSON
without `secondaryTarget` continues to decode as a single-destination plan.

Startup prepares descriptions for installed plans, enables the shared service, then
retires only matching Elephanto LaunchAgents after confirming they unloaded. The
manager skips any description whose legacy plist still exists. Failed registration
therefore leaves legacy scheduling intact. Removing one plan removes its descriptions;
removing the last plan unregisters the shared service. No global macOS Background
Task Management reset is performed.

Managed Live monitors finish their current copy before exiting and detect scheduler
loss. A per-config advisory lock prevents duplicate watchers during replacement.
`--scheduler-root` and `--legacy-agents` support isolated integration tests without
registering a real macOS service; they are not present in the bundled service plist.

## Consolidated diagnostic logs

Each destination writes one nonempty `diagnostics.log` under its plan's Logs
folder. Records have the same newest-first timestamped block format and an
operation channel (Live, Snapshot, manual backup, archive, or folder availability;
error channels remain distinct). Workers receive
`ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY` and write complete records directly. Finite
command output is captured without pipe-buffer blocking. Unchanged Live checks
produce no diagnostic or activity noise. No empty error placeholders are created.

Mode-specific filenames remain logical reader channels and compatibility paths
for older workers and job descriptions. Health and completion readers filter the
consolidated records by channel and use the original event timestamp. An unrelated
operation cannot turn an old error into a new failure. Immutable parsed records
are cached by inode, size and nanosecond modification time, so atomic replacement
invalidates the cache even when migration preserves the timestamp.

`ElephantoDiagnosticLog` preserves multiline records and sorts by date. A stable
sidecar lock and owner-only atomic replacement serialize writers. Preparation
imports old mode logs, removes obsolete quiet-check messages, and preserves exact
filesystem dates. Undated legacy diagnostics remain explicitly undated; their
original file date is retained separately for compatibility with health readers.
Every retired file is copied to one private timestamped `Legacy Logs_bkp_…`
directory and byte-verified against its unchanged original before removal.
Interrupted imports are retryable without duplicating records. Links, multiply
linked files and files owned by another user are rejected.

Timeline and Calendar events live in one `History/<Elephanto ID>/plan-history.json`
journal, including both actual destination roles. Records retain their original source
and destination paths. A shared process lock and atomic replacement serialize app and
worker writes; workers pass the configuration identity captured for their operation.
New events no longer create duplicate `activity.log` files under Logs.
Legacy activity mirrors are retired only after their retained events are verified
in durable history. Opening Logs no longer generates `activity-table.tsv`.
Existing generated tables are preserved in the same verified migration backup;
the explicit table-writing API remains available for intentional export.
Preparation runs off the main thread when Logs is opened; a cancelled request or
changed selected plan cannot open a stale Finder destination.

### Local signing and background-service health (build 80)

Background-service registration and automatic repair are restricted to the release
bundle identifier directly inside `/Applications` or `~/Applications`. Development,
mounted installer, and backup copies cannot take ownership of the user's scheduler.
This location gate is independent of signing; disposable native scheduler tests use
their own registration explicitly.

Apple-signed builds retain the bundled SMAppService agent. Ad-hoc local builds
use exactly one ordinary user LaunchAgent, `com.elephanto.scheduler`, with an
absolute path to the same worker and `--manage-schedules`. Per-plan files remain
private descriptions in ScheduleJobs. The controller selects the route from the
running app's code-signature flags, not from a failed permission request.

When moving from the bundled registration to a local registration, the controller
unregisters the old service and confirms it is unloaded before bootstrapping the
replacement. Denied SMAppService consent and disabled launchd overrides are
honored. No `launchctl enable` or global Background Activity reset is used. A
changed worker revision refreshes the single local registration. A later
Apple-signed app retires the local registration before using SMAppService again.

Health requires both a running launchd PID and the scheduler's held lock. A
registration with EX_CONFIG, or an old unlocked scheduler.lock file, is unhealthy.
`scripts/test-native-scheduler.py` exercises native launchd using only a unique QA
label and temporary folders, then removes that registration. It is an explicit
manual test, not an automatic build/install hook.

### Archive creation and integrity

`ArchiveIntegrity.CreatedArchive` opens a new private output exclusively and keeps
that descriptor alive through format/authentication verification and publication.
Plain tar writes to the descriptor; encrypted archives are authenticated through
the same descriptor. A payload proof pins its inode, size and full SHA-256.
Exclusive receipt-first publication and identity-bound rollback never overwrite
foreign files. The original proof survives mirroring, retention and content-state
commit, so rereading a replacement receipt cannot establish a new baseline.

An additional hard-link name does not invalidate proven archive bytes. Read-only
payload/receipt verification uses owned regular files, no-follow opens and the
original checksum. Ctime/link bookkeeping changes trigger bounded complete
revalidation, including add/remove cycles with equal final link counts. There
are no sleeps or whole-backup retries. Only a validated metadata cache advances;
the checksum and pinned identity remain fixed. Cancellation interrupts checksum
reads. Unproven adoption, legacy authentication, recovery exports, stage ownership
and worker locks retain their stricter boundaries.

Retention counts physical archive identities once, preserving extra names without
letting them displace distinct restore points. Unchanged input still reuses the
exact verified archive. Source content identity continues to include file names,
empty directories, source hard-link names, permissions, ACLs and user metadata.

### Folder access denial and recovery (build 81)

`Shared/FolderAccess.swift` distinguishes EPERM/EACCES and Cocoa permission errors
from missing paths. Root enumeration detects denial even when stat succeeds; worker
batches additionally probe destination root writes with an exclusive temporary
file after path-separation validation. A read-only rsync checksum preflight uses
the same exclusions to catch unreadable nested source files before transfer or
archive creation. This adds a read/checksum pass; large trees can take longer to
start. Backup and archive retention semantics remain unchanged.

Permission incidents are recorded atomically per source/destination in the plan journal,
with one diagnostic block and notification on transition. Permission-denied batches
exit 77 rather than recording a second generic failure. Live keeps pending work,
waits ten seconds between permission retries, and reattaches FSEvents on recovery.
It keeps polling if a stream cannot initially attach. Recovery is emitted only after
a successful worker retry, preventing repeated recovery/denial events when nested
destination writes are still blocked. Manual runs use --permission-activity-log
separately so the app still owns their normal completion event.

Passive controller launch, activation, selection, and timer refreshes do not run
the foreground root-enumeration probe, which could request protected-folder consent.
Explicit Check Again actions and manual validation still check access. The foreground
controller may detect denial, but never clears a background worker incident based
on its own permissions. Previously denied Live lanes now recheck on a monotonic
ten-second cadence; explicit Retry access can still check immediately. A retained
shared hold does not permanently suppress the worker after access is re-granted.
Finite jobs revalidate at their next scheduled or explicit invocation; no extra
Snapshot/archive run is scheduled. Successful guarded worker completion clears
only the exact original incident captured for that endpoint. Newer, unrelated
and unreadable holds remain intact. A paused Live plan can confirm source read
access without copying; destination-write recovery waits for a guarded operation.
No TCC database, privacy setting or app identity is reset.
It reads persisted incident/recovery state
and displays the access-required notice, activity, and Files and Folders settings
link. An existing Snapshot schedule retries at its next configured time, or through
Elephanto Now; granting access does not add an unscheduled Snapshot run.

Tests cover actual mode/ACL restrictions, concurrency, state, and sandbox-enforced
EPERM. `scripts/test-permission-denial.py` does not change TCC settings and is not
a replacement for clicking Don't Allow / Allow on a fresh macOS consent prompt.
Permissions revoked during an in-flight transfer are not transactional: already
completed writes cannot be rolled back. The blocked run remains unsuccessful.

## Plan names in logs

`ElephantoLogContext` in `Shared/ElephantoActivityHistory.swift` stores the current
source and destination in a private `.plan-context.json` file beside each plan's
logs. The Elephanto name follows the Schedule picker: the source folder name.
The controller, scheduler, and worker supply saved configuration, so new and
existing plans gain context without saving or reinstalling the plan. Opening Logs
also prepares older files. Context is runtime user data, never a bundled resource.

The consolidated diagnostic file has one current-plan comment header containing
folder names and full paths. Parsers ignore this context. Header updates use the
same atomic replacement and locks as logging and preserve modification dates;
unchanged context causes no rewrite. Current labels describe the saved plan,
without relabelling historical events as a historical folder configuration.

## Failed status retry and diagnostic channels

`retryFailedBackup` uses the saved plan through the existing manual execution
path and respects stopped, paused, missing-folder, permission and in-flight
checks. Retry requests and validation failures enter durable Activity Timeline.
Manual and archive error channels contribute independently to health; worker
startup exceptions are persisted to the consolidated file before configuration
context exists. Retry requests a manual backup, not an out-of-schedule archive.
Background-service startup is checked before retrying a managed plan; tests
bypass real service maintenance and inject the manual process result.

## Live archival coordination

Live refresh and manual archive retry reserve a destination-specific `.archive-priority`
kernel guard before waiting for the existing worker/transfer guardian to finish.
The active transfer is never interrupted. New Live batches return their coalesced
waiting status until the archive finishes. Other destinations use independent
guards. Cancellation releases only the retry's reservation, and a 30-minute
monotonic deadline reports an archive conflict with a Retry archive recovery action.
Unmarked legacy locks and linked/shared/non-owned guard files are never stolen.
Manual progress reports waiting, checking, archiving and refreshing through a
private ephemeral progress file; existing cancellation and plan-scoped UI remain.

Explicit macOS read conflicts use the existing two-retry bound. Permission,
storage, structural and signal failures are not retried as a transient read race.
Exact tool diagnostics remain in the lane's consolidated diagnostic file;
file-busy summaries retain the recorded error line and direct users to Logs.

Replacing a Primary rotates its diagnostics and saved context, while the source-ID
journal stays in place. Current status remains specific to the selected destination.
Previous paths are labelled Last Primary/Secondary Elephanto with a sequence number,
and shown as Previous Elephanto Backup Folder in Config History rather than duplicate
status cards when the role has a current destination.
Calendar preparation merges replacement paths into their role's timeline, so a former
Primary cannot create a fictitious Secondary indicator. Calendar role grouping, history
filters, badges and colors read only the role before the folder-name separator;
folder names cannot move or merge genuine Primary and Secondary lanes. Source-label edits preserve
original event metadata; explicit table exports include all roles and original paths.

Archive configuration persists volume UUID and directory file ID, independently of
mutable timestamps. New archives live under an Elephanto ID folder on the destination
device (external volume root/Elephanto Archives/ID). Retention groups inside that
folder stay separate for replacements and actual Primary/Secondary destinations.
Existing archive locations remain readable in place. The worker refuses archive roots
on a different device or redirected paths; a disconnected device never falls back
to startup storage. A confirmed rename carries the archive identity and verified
volume locations. A replacement starts a new retention group; prior locations remain
available to Restore but are excluded from current retention. Unknown legacy identity
is treated conservatively as a replacement. An unexpected same-path replacement
requires a saved plan repair before archival. Retention runs only after a newly
verified archive and successful mirror; failed archival or an empty archive source
cannot prune prior restore points. An unchanged first Live verification records one
completion without advancing the last changed-sync timestamp.

## Folder-availability diagnostics

Persisted source/destination unavailable events use the `folder-error.log` logical
channel in `diagnostics.log`; recovered events use the `folder.log` channel. This shared activity writer covers both the
app's health polling and Live monitoring, which can stop before spawning rsync.
A stable event-kind/timestamp marker deduplicates diagnostic writes under the
existing log lock. A repeated availability check backfills its original event
if an older build omitted the diagnostic; activity normalization on opening Logs
also backfills historical folder incidents using their original dates. Logs preparation
backfills already-migrated journals even when Activity has been retired, using the
recorded role to include previous locations without mixing Primary and Secondary.
Repeated preparation preserves diagnostic dates and deduplicates incidents.

Folder diagnostics use separate channels from transfer errors: current folder
availability continues to determine Source/Destination Unavailable status, while
preserved historical folder incidents cannot keep a recovered plan Failed.

## Build 82 service-route and Retry verification

Service-route detection reads the bundle with SecStaticCodeCreateWithPath. Ad-hoc
and unsigned local builds use the one shared local LaunchAgent; a signing lookup
error stops with a diagnostic instead of silently selecting SMAppService. Apple-
signed bundles retain SMAppService. A loaded but non-running local registration
is replaced through the existing denied/unload/startup checks. Startup timeout
diagnostics report observed state and exit information without inferring folder
access denial. The Retry controller test now invokes the actual isolated worker
and verifies destination bytes rather than returning a synthetic success.

## Keyboard control registration

`Shared/PanelStyle.swift` owns keyboard navigation. SwiftUI actions use
`KeyboardButton`, `KeyboardToggle`, and `KeyboardMenu`; their noninteractive
AppKit overlay anchors retain the action and current control bounds. The focus
outline is drawn inside that same control view; there is no floating focus window
or geometry polling timer. Native
text fields, segmented controls, steppers, and popup buttons use their actual
AppKit controls. Do not traverse SwiftUI's private accessibility objects or send
same-process AX messages to implement Tab navigation.

Use `keyboardControlLabel` to preserve the accessibility label and identify the
keyboard target. Search is a separate Command-F/click scope and is excluded from
page traversal. New popovers and sheets need `keyboardNavigationScope` with
their own Escape dismissal. The sidebar region is ordered after current-page
controls. Page changes invalidate old targets; scrolling recomputes the outline
from the focused view, and mouse clicks keep their normal actions. Native archive
and time pickers live in `Shared/BackupTimePicker.swift`.

## App instance lifetime and bounded archive input

`WorkerNotificationRoute.swift` shares app lifetime validation across UI and worker targets.
Both capture the owning bundle and executable file identities before dispatch; the
main executable must have execute permission and a Mach-O header. This is lifecycle
validation, not independent publisher authentication. Release
workers require a direct Applications install; development bundles remain runnable in
isolated build folders. The UI permits a mounted installer to show the install prompt.
A 50ms monitor ends work when that instance is removed, moved or replaced. UI quit alone
does not invalidate ownership. Transfer guardians independently cancel and reap their
owned tool before releasing its lock. Guardians require an explicit validated config;
parents propagate the actual selected config, including legacy fallback selection.
UI child tools are registered under the same lifetime lock and killed/reaped before
the UI exits after removal, including restore tar and update validation tools.
The updater helper suspends its own monitor only for the already validated replacement
transaction, then captures the installed or rolled-back instance. Independent publisher
pinning is deferred; existing integrity and signature validation remains in place.

Archive creation passes `--` and `./` before the destination folder leaf to prevent option
and @ directive interpretation. Restore tar listings enforce 32MiB raw output, 100001 raw
records, 64KiB per record and a 30s deadline while streaming, before entry filtering.
The nonblocking reader kills and reaps tar on rejection instead of retaining unlimited
output. Parent-path synthesis additionally limits depth to 256 components, materialized
path bytes to 32MiB, item count to 100000 and processing to 30s. Dashboard shows one compact full-month calendar beside Available Elephantos;
the equal-column layout matches their borders without a duplicate calendar below.

Restore status cards show only current destinations; discovery retains previous locations.
Selecting a current role also exposes its previous archives, preserving selection on
refresh without mixing genuine Primary and Secondary copies. Saved archive browsing
uses the archive's validated original root rather than the current destination name;
inconsistent roots fail before restore selection. Journal normalization backfills
folder diagnostic channels with original event dates and deduplicates repeated opens.
Calendar successful
copy or archival clears resolved endpoint errors in that role timeline; earlier
failures remain logged, and a separate Secondary failure still affects its own lane.

After a successful plan modification, a changed Primary/Secondary path or a
confirmed same-path folder replacement starts an immediate saved-plan manual
backup in Live and Snapshot. Schedule-only changes and removing a Secondary alone
do not request a copy. This uses the ordinary validated backup path and does not
create an extra archival restore point; initial Snapshot installation still runs
its first backup. Folder unavailability by itself is not a destination edit.

Current Calendar and History role timelines project the immutable role on each source-ID journal record, even when Primary and Secondary swap folder paths. Historical event destination paths remain attached for History details. Current backup status and worker incident suppression continue to read the physical destination history; role projection does not change archive ownership or retention.
# Complete folder-size measurements

History and Config History accept a folder-size total only when root metadata,
enumeration and all regular-file metadata can be read. Missing/non-directory
roots, denied descendants, unavailable byte values, overflow and cancellation
remain unavailable; a completely measured empty folder is zero. Plan-save
capacity guidance preserves that optional result and reports unknown required
space instead of using a readable subtotal or zero. This guidance does not
replace the worker's separate transfer preflight.

Build 124 presentation follow-up: `SyncHistoryPresentationStore.compactRows` removes only redundant generic Live success summaries from the visible, query-filtered rows; authoritative history and unread run accounting are unchanged. Compact rows align filename and recorded size, keep plan/status/time and linked destination metadata, and preserve error details. Shared native motion declarations and relevant callers restore verified Build 121 behavior without rolling back keyboard, overlay or backup changes.

## Archive readiness presentation

Archive status getters read in-memory snapshots. Runtime-control locks, volume and
capacity metadata, permissions and power probes run on a utility task. A revision
and selected-plan check reject stale results after refresh, selection or saved
configuration changes. Matching observations remain visible during routine refresh
so existing hold notices do not repeatedly collapse and reappear. This is status
presentation only; workers revalidate their own execution and retention safety.

Global pause commits its durable gate independently from manual cancellation and
history. If cancellation cannot be written after the gate succeeds, the app reports
that automatic work is paused and current manual work needs attention. It never
reports that the persisted pause itself failed. Repeating Pause retries cancellation
without duplicating the transition event.

The new-plan editor omits operational status until its plan is saved. Draft folders
never enter the saved-plan collection, so History either stays empty or continues
showing existing saved plans. A saved plan retains History if its scheduler later
needs recovery; a missing scheduler is not evidence that its saved history is a draft.

Full Disk Access presentation uses a conservative protected-file probe, not a
public permission-status API. It tries the user and system TCC database paths,
because a Mac may not have the user database. It opens read-only, rejects
symlinks/nonregular files and closes without reading database contents. An EPERM/EACCES failure reports Access not granted; missing or otherwise inconclusive
probes report Access not verified. Neither state claims to read the Settings switch. Preferences refreshes coalesce in the background; actual folder-access
errors remain independent of this general access hint.

Dashboard filters use the union of destination phases: a healthy Primary and failed Secondary put one unique plan in Watching and Issues. All and sorting still operate on unique plans. Row folder/status glyphs and mode icons animate continuously within fixed slots while active; Reduce Motion and inactive scenes stay static. Paused/Stopped statuses do not animate. Other pages retain their existing short mode-icon entrance. The inline calendar keeps its compact Calendar · plan name heading, using a small blue calendar glyph, stronger title and tinted plan name. Removing the sidebar toggle retains its former 58-point footprint; the requested navigation offset is described below.

The former sidebar Expand position now holds a decorative 32-point SidebarAppIcon within the existing 44-point slot. It adds no keyboard stop. Navigation sits one full row (54 points) below its original position at the user's request; the logo and bottom Help stay in their existing slots. Dashboard folder glyphs use click-transparent native tracking, forwarding cursor entry to a short bounce/lift while the full row keeps its existing expand/collapse action. Only the glyph moves; Reduced Motion and inactive scenes suppress feedback.

Application, worker and sidebar identity now use the selected compact Option C elephant. The 16/32-point SVG masters render directly into all ten AppIcon slots, compiled Elephanto.icns, and exact 32-point 1x/2x sidebar resources. Existing glossy source artwork remains retained; build-time generation no longer restores it over the selected icon.

Dashboard zero-result filters show a contextual tinted card with a status icon and a registered Show all Elephantos control. It clears only the overview filter and inline expansion state; saved plans are unchanged. The first-plan empty state keeps creation in the existing Add New card below.

When no saved plans exist, both dashboard routes show a shared first-plan welcome instead of filters, sorting columns or storage/status cards. Search/profile and first-launch agreement/tour gating remain shared. Create your first Elephanto uses the existing unsaved-draft guard and opens the editor without installing. Empty-filter glyphs use a decorative pulse/lift gated by active scene and Reduce Motion. Multi-destination summary rows add a click-transparent divider spanning Status, Tusks and timing at the destination boundary.

The destination divider reads timing-label layout anchors, ending at the furthest rendered time/status text rather than the trailing edge of the timing column.

Explorer and Restore use the same title/subtitle component as Dashboard: 25-point title, 13-point supporting line, and a 5-point gap. The sidebar uses Explorer; page titles use Elephanto Explorer and Elephanto Restore.

Plan, History and Restore use the same folder-header insets, divider and Finder button. History’s Edit plan button opens the selected plan in the editor. On Restore an independently opened archive is revealed in Finder. Its own Expand/Minimize state hides the summary without changing plans or removing Schedule. Explorer uses the shared neutral app canvas in both themes, bounded maps, compact category/app review headers, matching card edges and rounded selection footers without a second top separator.


### History performance ownership (October 24)

History current/retired destination discovery uses a separate view-owned
`DashboardDataStore` utility reader. Rendering reads its in-memory snapshot;
request identities include saved configuration, journal root, key availability
and controller revision. Cancelled requests cannot publish, a cancelled in-flight
request is never reused on reopen, and cached entries stay bounded. Presentation
caches follow the published store generation so refreshed data cannot keep stale
incident rows.

Notifications prepares day counts, sizes and incident rows off the main actor.
Unchanged polls reuse prepared rows and do not rewrite seen timestamps. Detached
read cancellation follows overlay/badge lifetime. Incident attempts append once
in chronological order and reverse once, preserving recovery, lane and date
boundaries without repeated front insertion. Persisted hashed preference keys
retain their exact encoding.

Each Notifications tab has one rectangular hit area around its padded label,
including text, count badge and gaps. Section changes clear paging state in the
same animation-free transaction; they reuse the prepared history snapshot.

The controller's service-command pipe drains nonblocking with a two-second
deadline and one-MiB retained-output cap. Timeout retires only its owned child
and reports uncertainty; a timed-out unload probe cannot confirm service removal.
Service startup/unload retries also use an elapsed-time deadline.

## Passive background-service status

App activation, mounted-device changes, the passive minute refresh and the Status
service-check action share one utility-priority launchctl read per controller.
A two-second snapshot cache avoids repeated probes. Explicit registration and
schedule mutations retain their existing transactional path. Passive reads never
retry schedule migration or write agent registrations. Initial reads show checking;
command errors keep status uncertain instead of asserting that the scheduler stopped.
Generation checks discard cancelled or superseded results. Cancelling or releasing
a reader cannot publish stale state, and owned command children retire on cancellation.
Legacy cleanup requires the queried service's positive absence response; a timeout,
cancellation or unrelated error preserves the registration. Legacy retirement uses
the same drained, bounded command reader as the shared service.

The scan/rescan indicator follows the center rim with one native Core Animation sweep. It never republishes map state per frame or shifts text/sectors. Reduced Motion retains a stationary arc; hidden workspaces and completed scans remove rotation. Native mouse-up counts are captured before SwiftUI defers sector activation, then consumed once for the matching measured sector. Keyboard actions retain their independent explicit path.

## Shared Cache Review overview

Dashboard and the full-page Cache Review intro share a scope-keyed cache reader.
Each successful measurement prepares one compact overview on a utility task;
the overview survives expiry of the detailed folder arrays. At most three scope
entries are retained. The intro validates current root access and filesystem
identity before showing the shared map, keeps that map during a stale refresh,
and preserves its drawing revision when measured contents are unchanged.
Cleanup and scope invalidation retire both representations. Passive reads finish
independently of the initiating page; explicit Cancel and forced-read cancellation
still cancel the owned scan. A reused intro overview never enables detailed
selection or cleanup without the existing explicit Scan action.

## Dashboard savings and cleanup history

`Features/Dashboard/ElephantoSavingsCard.swift` owns the Savings presentation,
its Calendar-owned plan context, scope choices, yearly estimate, retained composition and calculation/cleanup disclosures.
`DashboardCalendar.swift` exposes it beside 26-week history, replacing only the
month/history body while selected; day details remain independent and there is
no additional Savings section below the storage cards.
`Shared/ElephantoSavings.swift` owns the dated offline Apple regional iCloud tier catalog (Mac region with US/USD fallback),
cancellation-aware retained metadata reader, bounded revisit cache and durable
cleanup receipt ledger. The comparison uses stored live/Snapshot copies and
current archive lengths, deduplicating shared filesystem objects; unavailable
measurements or unknown destination charges cannot produce an avoided-fee claim.
`BackupController.cleanupSavingsURL` isolates Development, QA and installed
history. Both Dashboard and full Cache Review receive that URL. Cleanup persists
confirmed moved bytes before view-generation checks, using locked atomic writes;
a notification updates an already visible savings card without rescanning backups.

## Historical copied-size presentation

`SyncHistoryCopiedActivity` projects one plan's structured journal into local-day copied-file totals. It prefers a complete captured run sum, otherwise counts distinct successful file rows once per run; removals add zero. Repeated runs and independent destination copies remain separate. Archive artifact bytes are excluded from copied-file totals. Missing, trimmed, unreadable or overflowing evidence stays partial or unavailable. Empty dates say “No activity on this day”; recorded syncs lacking sizes say “Size not captured”. No current-folder measurement is substituted for a past date.

Calendar reads the selected plan on a cancellable utility task and rejects stale requests. History reuses its background snapshot, scoped to the displayed destination and recorded role. Event sizes require a unique matching run completion in that scoped journal with matching completion text and a one-second timestamp bound; ambiguous or unmeasured events stay unavailable. The recorded journal is never rewritten by presentation.

The Dashboard's normal “Activity Timeline” action opens History for the selected plan and destination, expands the timeline and scrolls to its header. Recovery panels retain their diagnostic Open logs action.

The daily Calendar section uses compact Files copied and Archived tiles; archive bytes never substitute for copy bytes. Old recovery or preflight outcomes explicitly proving no changes can display zero without editing history. Old successful events that never captured sizes remain Size not captured, with a single explanatory note in History. History event decoration and its size index share `ElephantoHistoryPresentation.timelineEvent`, including immutable destination context.

History and Restore entry reuse selected-plan metadata. The root warms History's bounded snapshot and one short-lived Restore discovery result on utility tasks, keyed by the current request. Restore prefetch never selects a point, lists archive contents or unlocks an archive. Request changes invalidate its prefetched result; explicit refresh bypasses it. Cold entry renders neutral page structure rather than an animated progress row, and return visits retain the previous listing while refreshing quietly. Explicit user refresh and file/restore operations retain progress feedback. Cancelled shared History flights cannot publish. Restore group headings use passive mode symbols and singular/plural counts at the existing 28-point group height.

## Success popup outcomes

Shared AppKit dialogs use `ElephantoAlertDetails.success` for the app-icon tick badge. Controller alerts select it through `ElephantoAlert.hasSuccessfulOutcome`; explicit silent completion metadata keeps scheduler-removal sound behavior unchanged. Restore and updater result routes mark success explicitly. Failure, partial and informational payloads do not infer success from their title. The shared Cache/Explorer receipt keeps its outcome-sensitive app badge and uses `ElephantoDialogAction` for the compact destination-labelled return control.

All AppKit popup alerts share the configured native window controls. Inline Trash confirmation and completion cards reuse `ElephantoInlineAlertWindowControls`: native close invokes the supplied cancel/dismiss callback, with disabled minimize and zoom. These buttons are inside the card and do not close its owning application window. Native dialog captures include the theme frame so titlebar controls are part of visual evidence.

Alert badges classify known failures, warnings/partial outcomes, information and actions explicitly. `ElephantoAlertDetails.completion` maps controller outcome/sound metadata, including an attention flag for partial work/history warnings; `nativeAlert` maps NSAlert styles. Restore and updater routes pass their known badge directly. Shared generic content supplies information for unspecified non-destructive alerts and warning for unspecified destructive choices without dropping detail chips/rows. Severity never depends on title matching.

Alert visuals use explicit ElephantoAlert.badge metadata for pause/stop/skip/resume/removal, recovery-required notices, validation warnings and errors. attentionRequired overrides a state badge for partial outcomes. Tone and completedSuccessfully retain their existing sound/completion contracts; titles never determine badges.

Dashboard plan focus uses uniform2.5pt whole-card blur on other cards while a plan is expanded. Whole-card hover, selection and window-scoped keyboard focus reveal controls; accessibility contrast/transparency preferences suppress blur. A persistent inVisibleRect tracking area survives layout changes, with a cancellable90ms exit grace for brief boundaries. Disabled contexts and teardown stop tracking and pending exit work. Healthy outlines are blue; any destination issue makes the selected outline orange. The Light column header uses warm pearl to distinguish it from blue plan surfaces; Dark styling is unchanged. Unpinned pins use soft blue outlines with unchanged native targets; pinned icons remain filled blue.

The Dashboard summary uses one tint surface with selection taking precedence over hover. Its fill blocks inherited expansion animation and keeps hover feedback local to that fill, so moving a row under the pointer does not stack or remove a second bright wash.


StorageOverviewMap shows a compact lock/status/helper notice for positive access-denial metadata in its fixed28pt caption envelope. Hover information keeps priority; loading/error/complete and budget-only states retain their previous semantics. Its frame hugs the two-line message with horizontal padding and remains centered in the full-width footer. The notice is presentation only and introduces no scan, access request or keyboard target.

Notification dismissal preferences have an independent8MB bound rather than inheriting each journal’s retention byte limit. Version2 compacts exact recorded file-index ranges under hashed run IDs while retaining v1 exact-hash dismissals and seen markers. Gaps/later indexes and new runs remain visible. Dismiss All validates bounded retained-history pages, merges the exact selection and writes once atomically; unreadable/corrupt input never produces partial success. Notification date headers paint their hover fill inside their rounded surface before external spacing; the enclosing button keeps cursor and keyboard focus without another outer wash.

When Notifications covers the main canvas, its underlying HStack disallows hit-testing as well as disabling controls. Dashboard summary native hover trackers explicitly inherit the disabled environment, remove tracking areas and clear pending hover state, so blank popup space cannot tint the plan behind it. Tracker callbacks coalesce after SwiftUI updates; closing the popup restores pointer and keyboard behavior.

Fresh zero-plan pages retain the shared page heading and use `firstElephantoCreationAction` for the same blue folder-plus affordance. Dashboard preserves unsaved-draft confirmation; other empty-page actions preserve their existing draft routing. Explorer retains its Start action with the same filled blue treatment and its existing animated edge. `EmptyDashboardWelcome` and `EmptyRestoreRecovery` are transparent page-specific illustrations; Plan keeps its checklist. The sidebar brand artwork is 48pt inside unchanged 48/50pt slots and 96pt rail.

November 2 minor UI polish: see `docs/ui/minor-polish-20261102/README.md` for Dashboard/Explorer/History styling scope and source-bound focused verification.

Compact operation indicators use `ElephantoOrbitActivity` in `Shared/PanelStyle.swift`: one blue satellite orbits a muted center in a16pt slot. Shared working labels and Cache Review rescan reuse it. Core Animation owns rotation; motion policy, hidden and detached native views stop animation without moving layout or adding keyboard targets. Determinate bars and measured map visuals retain their semantics.

Shared recovery actions in `StatusSection.swift` use a flat graphite Dark surface and white Light surface with a stable subtle keyline. Their local hover/press changes fill only; label size, rounded6pt bounds, wrapping, busy-state contrast, tooltips, destination callbacks and keyboard targets remain unchanged. The scope is recovery controls, not the global secondary-button palette.

Preferences Full Disk Access centers its shield, visible heading/detail block and
Refresh/Open Settings controls in the same main row. The existing 14-point manual
refresh feedback lane is reserved separately below that row, aligned to the text
column (30-point icon plus 12-point gap). It cannot shift the visible status center,
and unchanged refresh feedback keeps the same overall footprint. Status copy,
keyboard/action owners, permission probing and appearance colors are unchanged.
