import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers

// Global, privacy-conscious Spotlight search and its responsive header popover.

/// The results pane owns this cue; the search field and toolbar stay still.
struct ElephantoSearchProgress: View {
    let tint: Color
    let titleColor: Color
    var title = "Searching for files…"
    var detail: String? = nil
    var marker = "search-pending"
    var compact = false
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    @State private var startedAt = Date()
    private var motion = ElephantoMotion()

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(tint.opacity(0.10))
                RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.24))
                Image(systemName: "doc.text")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(tint.opacity(0.52))
                    .offset(x: -4, y: -2)
                if motion.enabled && workspaceIsVisible {
                    TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                        lens(phase: context.date.timeIntervalSince(startedAt) * .pi)
                    }
                } else {
                    lens(phase: 0)
                }
            }
            .frame(width: 54, height: 54)
            .scaleEffect(compact ? 0.8 : 1)
            .frame(height: compact ? 44 : 54)
            .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(titleColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(NativeLayoutMarker(marker + "-content").allowsHitTesting(false))
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NativeLayoutMarker(marker + "-bounds").allowsHitTesting(false))
    }

    private func lens(phase: Double) -> some View {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(tint)
            .rotationEffect(.degrees(cos(phase) * 9))
            .offset(x: 7 + CGFloat(sin(phase)) * 8, y: 7 + CGFloat(cos(phase)) * 4)
    }
}

enum ElephantoSearchFileType: String, CaseIterable, Identifiable, Hashable {
    case folders
    case pdf
    case word
    case spreadsheets
    case presentations
    case text
    case images
    case videos
    case audio
    case archives

    var id: String { rawValue }

    var title: String {
        switch self {
        case .folders: return "Folders"
        case .pdf: return "PDF"
        case .word: return "Word"
        case .spreadsheets: return "Spreadsheets"
        case .presentations: return "Presentations"
        case .text: return "Text"
        case .images: return "Images"
        case .videos: return "Videos"
        case .audio: return "Audio"
        case .archives: return "Archives"
        }
    }

    var systemImage: String {
        switch self {
        case .folders: return "folder.fill"
        case .pdf: return "doc.richtext.fill"
        case .word: return "doc.text.fill"
        case .spreadsheets: return "tablecells.fill"
        case .presentations: return "rectangle.on.rectangle.angled"
        case .text: return "doc.plaintext.fill"
        case .images: return "photo.fill"
        case .videos: return "film.fill"
        case .audio: return "waveform"
        case .archives: return "archivebox.fill"
        }
    }

    func matches(url: URL, isDirectory: Bool, typeIdentifiers: [String]) -> Bool {
        if self == .folders { return isDirectory }
        guard !isDirectory else { return false }

        let fileExtension = url.pathExtension.lowercased()
        func conforms(to type: UTType) -> Bool {
            typeIdentifiers.compactMap(UTType.init).contains { $0.conforms(to: type) }
                || UTType(filenameExtension: fileExtension)?.conforms(to: type) == true
        }

        switch self {
        case .folders:
            return isDirectory
        case .pdf:
            return fileExtension == "pdf" || conforms(to: .pdf)
        case .word:
            return ["doc", "docx", "rtf"].contains(fileExtension)
        case .spreadsheets:
            return ["xls", "xlsx", "csv", "tsv", "numbers"].contains(fileExtension)
                || conforms(to: .spreadsheet)
        case .presentations:
            return ["ppt", "pptx", "key"].contains(fileExtension)
                || conforms(to: .presentation)
        case .text:
            return ["txt", "md", "markdown", "rtf"].contains(fileExtension)
                || conforms(to: .plainText)
        case .images:
            return conforms(to: .image)
        case .videos:
            return conforms(to: .movie)
        case .audio:
            return conforms(to: .audio)
        case .archives:
            return ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg"].contains(fileExtension)
                || conforms(to: .archive)
        }
    }
}

struct ElephantoSearchFileFilter: Hashable {
    var types: Set<ElephantoSearchFileType> = []
    var customExtensions: Set<String> = []

    var isEmpty: Bool { types.isEmpty && customExtensions.isEmpty }
    var count: Int { types.count + customExtensions.count }

    var menuTitle: String {
        guard !isEmpty else { return "All Files" }
        if types == [.pdf, .word], customExtensions.isEmpty { return "Documents (2)" }
        return "File Types (\(count))"
    }

    var summaryTitle: String {
        isEmpty ? "All Files" : menuTitle
    }

    var chips: [ElephantoSearchFilterChip] {
        let standard = types.sorted { $0.title < $1.title }.map {
            ElephantoSearchFilterChip(id: "type:\($0.rawValue)", title: $0.title, type: $0, customExtension: nil)
        }
        let custom = customExtensions.sorted().map {
            ElephantoSearchFilterChip(id: "extension:\($0)", title: ".\($0)", type: nil, customExtension: $0)
        }
        return standard + custom
    }

    func matches(url: URL, isDirectory: Bool, typeIdentifiers: [String]) -> Bool {
        guard !isEmpty else { return true }
        if types.contains(where: { $0.matches(url: url, isDirectory: isDirectory, typeIdentifiers: typeIdentifiers) }) {
            return true
        }
        return !isDirectory && customExtensions.contains(url.pathExtension.lowercased())
    }
}

enum ElephantoSearchSort: String, CaseIterable, Identifiable, Hashable {
    case relevance
    case name
    case dateModified
    case dateCreated
    case fileSize
    case fileType

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relevance: return "Relevance"
        case .name: return "Name"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .fileSize: return "File Size"
        case .fileType: return "File Type"
        }
    }

    var systemImage: String {
        switch self {
        case .relevance: return "sparkles"
        case .name: return "textformat"
        case .dateModified: return "clock.arrow.circlepath"
        case .dateCreated: return "calendar.badge.plus"
        case .fileSize: return "arrow.up.left.and.arrow.down.right"
        case .fileType: return "doc.on.doc"
        }
    }

    var preferredDirection: ElephantoSearchSortDirection {
        switch self {
        case .dateModified, .dateCreated, .fileSize: return .descending
        case .relevance, .name, .fileType: return .ascending
        }
    }
}

enum ElephantoSearchSortDirection: String, CaseIterable, Identifiable, Hashable {
    case ascending
    case descending

    var id: String { rawValue }
    var title: String { self == .ascending ? "Ascending" : "Descending" }
    var toggled: Self { self == .ascending ? .descending : .ascending }
}

enum ElephantoSearchRefinementLayout {
    static let fileTypeControlWidth: CGFloat = 184
    static let sortGroupWidth: CGFloat = 184
    static let sortDirectionWidth: CGFloat = 24
    static let sortControlSpacing: CGFloat = 2
}

enum ElephantoSearchResultsLayout {
    static func height(compact: Bool, filtersExpanded: Bool) -> CGFloat {
        compact ? 300 : 360
    }
    static func shouldScroll(selectedID: String?, pointerSelectionID: String?) -> Bool {
        selectedID != nil && selectedID != pointerSelectionID
    }
}

private struct ElephantoSearchViewportHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}
private struct ElephantoSearchChromeHeightKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
private extension View {
    func searchChromeHeight(_ section: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: ElephantoSearchChromeHeightKey.self,
                                   value: [section: geometry.size.height])
        })
    }
}
extension EnvironmentValues {
    var elephantoSearchViewportHeight: CGFloat? {
        get { self[ElephantoSearchViewportHeightKey.self] }
        set { self[ElephantoSearchViewportHeightKey.self] = newValue }
    }
}

/// The panel never switches to a side arrow when the available height shrinks.
enum ElephantoSearchPanelLayout {
    static func frame(anchor: NSRect, screen: NSRect, width: CGFloat, desiredHeight: CGFloat) -> NSRect {
        let inset: CGFloat = 8
        let panelWidth = min(width, max(1, screen.width - inset * 2))
        let top = anchor.minY - inset
        let height = min(desiredHeight, max(1, top - screen.minY - inset))
        let x = min(max(anchor.midX - panelWidth / 2, screen.minX + inset), screen.maxX - panelWidth - inset)
        return NSRect(x: x, y: top - height, width: panelWidth, height: height)
    }
}

struct ElephantoAnchoredSearchPanel<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let compact: Bool
    var footerHeight: CGFloat = 44
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor(); view.coordinator = context.coordinator
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.anchor = view
        coordinator.presented = isPresented
        coordinator.dismiss = { isPresented = false }
        coordinator.compact = compact
        coordinator.footerHeight = footerHeight
        let accent = context.environment.elephantoAccentTheme
        let tint = accent.controlTint(for: context.environment.colorScheme)
        coordinator.content = AnyView(content()
            .environment(\.elephantoPopupOwner, coordinator.owner)
            .onPreferenceChange(ElephantoSearchChromeHeightKey.self) { [weak coordinator] heights in
                guard let top = heights["top"], let bottom = heights["bottom"] else { return }
                DispatchQueue.main.async { [weak coordinator] in
                    coordinator?.updateChromeHeight(top + bottom + 28 + 30)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .elephantoBalancedGlass(radius: 18, surface: .popover)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .environment(\.colorScheme, context.environment.colorScheme)
            .environment(\.elephantoAccentTheme, accent)
            .environment(\.elephantoLiquidGlass, context.environment.elephantoLiquidGlass)
            .accentColor(tint)
            .tint(tint)
            .environment(\.scenePhase, context.environment.scenePhase)
            .environment(\.elephantoMotionOverride, context.environment.accessibilityReduceMotion ? false : context.environment.elephantoMotionOverride))
        coordinator.scheme = context.environment.colorScheme
        DispatchQueue.main.async { [weak coordinator] in coordinator?.update() }
    }
    static func dismantleNSView(_ view: Anchor, coordinator: Coordinator) { coordinator.close() }

    final class Anchor: NSView {
        weak var coordinator: Coordinator?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func layout() { super.layout(); coordinator?.schedulePositionUpdate() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.coordinator?.update() }
        }
    }
    final class SearchPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
    final class FirstClickHostingView: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var needsPanelToBecomeKey: Bool {
            ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] != "1"
        }
    }
    @MainActor final class Coordinator {
        weak var anchor: Anchor?
        let owner = UUID()
        var presented = false, compact = false
        var scheme: ColorScheme = .light
        var content = AnyView(EmptyView())
        var dismiss: () -> Void = {}
        private(set) var panel: NSPanel?
        private var host: NSHostingView<AnyView>?
        private var viewportHeight: CGFloat = 300
        private var overhead: CGFloat = 0
        var footerHeight: CGFloat = 44
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []
        private var lastAnchor: NSRect?
        private var positionUpdateScheduled = false
    
        func updateChromeHeight(_ height: CGFloat) {
            let measuredOverhead = ceil(height) - footerHeight
            guard height.isFinite, measuredOverhead > 0, abs(overhead - measuredOverhead) > 0.5 else { return }
            overhead = measuredOverhead
            updateContent()
        }

        // Layout and resize notifications can arrive during an AppKit layer
        // commit. Coalesce geometry changes and apply them on the next main turn.
        func schedulePositionUpdate() {
            guard !positionUpdateScheduled else { return }
            positionUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.positionUpdateScheduled = false
                guard self.presented else { return }
                if self.panel == nil { self.update() }
                else { self.updatePosition() }
            }
        }

        func update() {
            guard presented, let anchor, let parent = anchor.window else { close(); return }
            // Initial layout can mount the anchor before it has usable bounds.
            // Wait for its layout callback instead of publishing an empty child.
            guard anchor.bounds.width > 0, anchor.bounds.height > 0 else { return }
            let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
            if let panel, panel.appearance?.name != appearance {
                panel.appearance = NSAppearance(named: appearance)
            }
            if panel == nil {
                let panel = SearchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered, defer: false)
                panel.identifier = NSUserInterfaceItemIdentifier("ElephantoAnchoredSearch")
                panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = true
                panel.isFloatingPanel = false; panel.becomesKeyOnlyIfNeeded = true
                panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
                panel.animationBehavior = .none
                panel.appearance = NSAppearance(named: appearance)
                // A single clipped surface prevents AppKit material from painting
                // a rectangular backdrop outside the rounded panel corners.
                let glass = NSView()
                glass.wantsLayer = true; glass.layer?.cornerRadius = 18; glass.layer?.masksToBounds = true
                glass.layer?.borderWidth = 0.5; glass.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.12).cgColor
                let host = FirstClickHostingView(rootView: AnyView(content.environment(\.elephantoSearchViewportHeight, 0)))
                host.frame.size.width = compact ? 500 : 610
                overhead = host.fittingSize.height - footerHeight
                self.panel = panel; self.host = host
                glass.addSubview(host); panel.contentView = glass
                lastAnchor = nil
                updatePosition()
                // addChildWindow can order the child immediately. Prepare geometry,
                // appearance and native content while hidden, then publish once.
                host.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                installDismissal(parent: parent)
                parent.addChildWindow(panel, ordered: .above)
                if ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] == "1" { panel.orderBack(nil) }
                else { panel.orderFront(nil) }
            } else {
                updatePosition()
                updateContent()
            }
        }
        func updatePosition() {
            guard let anchor, let parent = anchor.window, let panel else { return }
            let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            guard rect.width > 0, rect.height > 0 else { return }
            let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent.frame
            // Store the actual anchor and recompute only for geometry changes, never filters.
            if lastAnchor == rect, panel.screen?.visibleFrame == screen { return }
            lastAnchor = rect
            let desired = ElephantoSearchResultsLayout.height(compact: compact, filtersExpanded: false)
            let frame = ElephantoSearchPanelLayout.frame(anchor: rect, screen: screen,
                width: compact ? 500 : 610, desiredHeight: min(overhead + footerHeight + desired, compact ? 600 : 660))
            viewportHeight = max(80, min(desired, frame.height - overhead - footerHeight))
            panel.setFrame(frame, display: true)
            panel.contentView?.frame.size = frame.size
            host?.frame = NSRect(origin: .zero, size: frame.size)
            updateContent()
        }
        private func updateContent() {
            guard let panel, let host else { return }
            viewportHeight = max(80, min(ElephantoSearchResultsLayout.height(compact: compact, filtersExpanded: false),
                panel.frame.height - overhead - footerHeight))
            let body = content.environment(\.elephantoSearchViewportHeight, viewportHeight)
            if panel.frame.height < overhead + footerHeight + 80 {
                host.rootView = AnyView(ElephantoVerticalScrollView { body.fixedSize(horizontal: false, vertical: true) })
            } else { host.rootView = AnyView(body) }
        }
        private func installDismissal(parent: NSWindow) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak parent] event in
                guard let self, self.presented, let panel = self.panel else { return event }
                if ElephantoPopupOwnership.owns(event.window, owner: self.owner) { return event }
                var clicked = event.window
                while let window = clicked {
                    if window === panel { return event }
                    clicked = window.parent
                }
                if event.window === parent, let anchor = self.anchor,
                   anchor.convert(anchor.bounds, to: nil).contains(event.locationInWindow) { return event }
                if ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] == "1" {
                    print("SearchPopupOutsideQA: clicked=\(event.windowNumber) panel=\(panel.windowNumber) owner=\(self.owner)")
                }
                self.dismiss()
                return event
            }
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.lastAnchor = nil
                        self?.schedulePositionUpdate()
                    }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                })
        }
        func close() {
            ElephantoPopupOwnership.retire(owner: owner)
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver); observers = []
            if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil); panel.close() }
            panel = nil; host = nil; lastAnchor = nil
        }
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

/// Extension actions share the compact input height.
private struct SearchExtensionActionStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 8).frame(minWidth: 52, minHeight: 24)
            .elephantoBalancedGlass(radius: 7, surface: .badge)
            .background(prominent ? Color.accentColor : (scheme == .dark ? Color(white: 0.16) : Color.white),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(prominent ? Color.clear : Color.primary.opacity(scheme == .dark ? 0.28 : 0.24), lineWidth: 1)
                .allowsHitTesting(false))
            .brightness(configuration.isPressed && enabled ? -0.05 : 0)
            .opacity(enabled ? 1 : 0.42)
            .elephantoClickableShape(cornerRadius: 7)
    }
}

private struct SearchRefinementInputChrome: ViewModifier {
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    private var motion = ElephantoMotion()
    func body(content: Content) -> some View {
        content
            .frame(height: height)
            .elephantoBalancedGlass(radius: 7)
            .background(Color.accentColor.opacity(hovered && enabled ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.secondary.opacity(0.17), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .elephantoClickableShape(cornerRadius: 7)
            .onHover { hovered = $0 && enabled }
            .animation(motion.feedback, value: hovered)
    }
}

struct ElephantoSearchFilterChip: Identifiable, Hashable {
    let id: String
    let title: String
    let type: ElephantoSearchFileType?
    let customExtension: String?
}

struct ElephantoSearchLocation: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case all
        case elephanto
        case mac
        case iCloud
        case external
    }

    let kind: Kind
    let id: String
    let name: String
    let url: URL?

    static let all = ElephantoSearchLocation(kind: .all, id: "all", name: "All Locations", url: nil)
    static let elephanto = ElephantoSearchLocation(kind: .elephanto, id: "elephanto", name: "Elephanto", url: nil)
    static let mac = ElephantoSearchLocation(kind: .mac, id: "mac", name: "Your Mac", url: nil)

    static func iCloud(url: URL) -> ElephantoSearchLocation {
        ElephantoSearchLocation(kind: .iCloud, id: "icloud", name: "iCloud", url: url)
    }

    static func external(name: String, url: URL) -> ElephantoSearchLocation {
        ElephantoSearchLocation(kind: .external, id: "external:\(url.standardizedFileURL.path)", name: name, url: url)
    }
}

/// Physical volume counters: Free + Used equals Total; unknown space is never zero.
struct ElephantoSearchDeviceSpace: Equatable, Sendable {
    let total: Int64
    let free: Int64
    var used: Int64 { total - free }
    var freeText: String { ByteCountFormatter.string(fromByteCount: free, countStyle: .file) }
    var usedText: String { ByteCountFormatter.string(fromByteCount: used, countStyle: .file) }

    init?(total: Int64, free: Int64) {
        guard total > 0, free >= 0 else { return nil }
        self.total = total
        self.free = min(free, total)
    }

    nonisolated static func load(_ url: URL) -> Self? {
        let current = URL(fileURLWithPath: url.path)
        guard let values = try? current.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity else { return nil }
        return Self(total: Int64(total), free: Int64(free))
    }
}

@MainActor
final class ElephantoSearchDeviceSpaceModel: ObservableObject {
    enum State: Equatable { case loading, unavailable, available(ElephantoSearchDeviceSpace) }
    @Published private(set) var state = State.loading
    private var requestID = UUID()

    func load(_ url: URL, reader: @escaping @Sendable (URL) -> ElephantoSearchDeviceSpace? = { ElephantoSearchDeviceSpace.load($0) }) async {
        let id = UUID()
        requestID = id
        state = .loading
        let worker = Task.detached(priority: .utility) { reader(url) }
        let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, requestID == id else { return }
        state = value.map(State.available) ?? .unavailable
    }
}

@MainActor
private struct SearchExternalDeviceSpaceLabel: View {
    let url: URL
    let reader: @Sendable (URL) -> ElephantoSearchDeviceSpace?
    @StateObject private var model = ElephantoSearchDeviceSpaceModel()

    init(url: URL, reader: @escaping @Sendable (URL) -> ElephantoSearchDeviceSpace?) {
        self.url = url
        self.reader = reader
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            switch model.state {
            case .loading: Text("Checking space…").foregroundStyle(ElephantoSecondaryText())
            case .unavailable: Text("Space unavailable").foregroundStyle(ElephantoSecondaryText())
            case .available(let space):
                Text("Free \(space.freeText)").fontWeight(.semibold).foregroundStyle(ElephantoReadableTint(.green))
                Text("Used \(space.usedText)").foregroundStyle(ElephantoSecondaryText())
            }
        }
        .font(.system(size: 10.5)).monospacedDigit()
        .frame(width: 138, alignment: .trailing)
        .task(id: url) { await model.load(url, reader: reader) }
    }
}

/// Single-line input for both the native field and programmatic searches.
/// Keep inline filters and the top-bar search on the same typing cadence.
enum ElephantoSearchTyping {
    static let milliseconds = 150
    static let interval = TimeInterval(milliseconds) / 1_000

    /// Highlight what actually matched; approximate results do not claim a
    /// literal hit. Keep the original spelling and its character boundaries.
    static func highlighted(_ label: String, query: String) -> Text {
        let term = ElephantoSearchInputPolicy.bounded(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Text(verbatim: label) }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let terms = label.range(of: term, options: options) != nil
            ? [term] : Array(Set(term.split(whereSeparator: \.isWhitespace).map(String.init)))
        var ranges: [Range<String.Index>] = []
        for part in terms where !part.isEmpty {
            var start = label.startIndex
            while start < label.endIndex,
                  let match = label.range(of: part, options: options, range: start..<label.endIndex),
                  !match.isEmpty {
                ranges.append(match)
                start = match.upperBound
            }
        }
        guard !ranges.isEmpty else { return Text(verbatim: label) }
        var merged: [Range<String.Index>] = []
        for match in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, match.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, match.upperBound)
            } else {
                merged.append(match)
            }
        }
        var result = AttributedString()
        var start = label.startIndex
        for match in merged {
            result += AttributedString(label[start..<match.lowerBound])
            var marked = AttributedString(label[match])
            marked.backgroundColor = Color.accentColor.opacity(0.22)
            result += marked
            start = match.upperBound
        }
        result += AttributedString(label[start...])
        return Text(result)
    }
}

struct ElephantoLocalSearchActions: View {
    let hasQuery: Bool
    let focus: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            if hasQuery {
                KeyboardButton(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12)).elephantoIconEntrance()
                        .frame(width: 19, height: 22)
                }
                .buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel("Clear this search")
                .quickHelp("Clear the query and return to the unfiltered list.")
            }
            Button(action: focus) {
                Text("⇧⌘F").font(.system(size: 10, weight: .medium)).fixedSize().elephantoHoverAdornment()
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .accessibilityLabel("Focus this search")
            .quickHelp("Search this page with Shift-Command-F. Command-F opens global search.")
        }
        .foregroundStyle(ElephantoSecondaryText())
        .fixedSize(horizontal: true, vertical: false)
    }
}

enum ElephantoSearchInputPolicy {
    static let maximumCharacters = 255
    static let maximumUTF8Bytes = 1_024

    static func binding(_ source: Binding<String>, onLimitRejected: (() -> Void)? = nil) -> Binding<String> {
        Binding(get: { bounded(source.wrappedValue) }, set: { raw in
            let edit = evaluate(raw)
            source.wrappedValue = edit.text
            if edit.clipped { onLimitRejected?() }
        })
    }

    /// Update the active native editor even when the sanitized SwiftUI binding
    /// equals its previous value (e.g. typing beyond an already full field).
    @MainActor static func correctEditor(_ editor: NSTextView, to bounded: String) {
        guard !editor.hasMarkedText(), editor.string != bounded else { return }
        let end = bounded.utf16.count
        let location = min(editor.selectedRange().location, end)
        let safe = location < end
            ? (bounded as NSString).rangeOfComposedCharacterSequence(at: location).location : end
        editor.string = bounded
        editor.setSelectedRange(NSRange(location: safe, length: 0))
    }

    static func bounded(_ input: String) -> String { evaluate(input).text }

    static func evaluate(_ input: String) -> (text: String, clipped: Bool) {
        var text = ""
        var characters = 0
        var bytes = 0
        var inspectedBytes = 0
        for character in input {
            guard characters < maximumCharacters else { return (text, true) }
            // Bound inspection too, even for a paste consisting of discarded controls.
            let inputLength = character.utf8.count
            guard inputLength <= (maximumUTF8Bytes * 4) - inspectedBytes else { return (text, true) }
            inspectedBytes += inputLength
            let scalars = character.unicodeScalars
            let allowed: Character
            if scalars.allSatisfy({ $0 == "\t" || CharacterSet.newlines.contains($0) }) {
                allowed = " "
            } else {
                guard !scalars.contains(where: {
                    $0.properties.generalCategory == .control ||
                        (0x202A...0x202E).contains($0.value) ||
                        (0x2066...0x2069).contains($0.value)
                }) else { continue }
                allowed = character
            }
            let length = allowed.utf8.count
            guard length <= maximumUTF8Bytes - bytes else { return (text, true) }
            text.append(allowed)
            characters += 1
            bytes += length
        }
        return (text, false)
    }
}

struct ElephantoSearchRequest: Hashable {
    let text: String
    let location: ElephantoSearchLocation
    let fileFilter: ElephantoSearchFileFilter
    let elephantoRoots: [URL]
    let iCloudRoot: URL?
    let externalLocations: [ElephantoSearchLocation]
    let sort: ElephantoSearchSort
    let sortDirection: ElephantoSearchSortDirection

    let allowsCloseMatches: Bool
    let managedRoots: ElephantoManagedSearchRoots?
    let managedPresentationKey: String?

    func includesMetadataURL(_ url: URL) -> Bool {
        location.kind != .elephanto || managedRoots?.includes(url) != false
    }

    /// File types and sorting refine the same filename/scope query.
    func sharesMetadataQuery(with other: Self) -> Bool {
        ElephantoFilenameSearch(text).name == ElephantoFilenameSearch(other.text).name
            && allowsCloseMatches == other.allowsCloseMatches
            && location == other.location && elephantoRoots == other.elephantoRoots
            && iCloudRoot == other.iCloudRoot && externalLocations == other.externalLocations
            && managedRoots == other.managedRoots
            && managedPresentationKey == other.managedPresentationKey
    }

    init(text: String,
         location: ElephantoSearchLocation,
         fileFilter: ElephantoSearchFileFilter,
         elephantoRoots: [URL],
         iCloudRoot: URL?,
         externalLocations: [ElephantoSearchLocation],
         sort: ElephantoSearchSort = .relevance,
         sortDirection: ElephantoSearchSortDirection = .ascending,
         allowsCloseMatches: Bool = true,
         managedRoots: ElephantoManagedSearchRoots? = nil,
         managedPresentationKey: String? = nil) {
        self.text = ElephantoSearchInputPolicy.bounded(text)
        self.allowsCloseMatches = allowsCloseMatches
        self.managedRoots = managedRoots
        self.managedPresentationKey = managedPresentationKey
        self.location = location
        self.fileFilter = fileFilter
        self.elephantoRoots = elephantoRoots
        self.iCloudRoot = iCloudRoot
        self.externalLocations = externalLocations
        self.sort = sort
        self.sortDirection = sortDirection
    }
}

enum ElephantoSearchResultCategory: String, CaseIterable, Hashable {
    case files
    case elephantos
    case history
    case quickActions
}

enum ElephantoSearchDestination: Hashable {
    case url(URL)
    case page(RemindersSidebarItem)
    case schedule(String)
    case cacheReview
}

struct ElephantoSearchResult: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let detail: String?
    let systemImage: String
    let category: ElephantoSearchResultCategory
    let destination: ElephantoSearchDestination
    let revealURL: URL?
    let modifiedAt: Date?
    let createdAt: Date?
    let fileSize: Int64?
    let fileType: String?

    init(id: String, title: String, subtitle: String?, detail: String?,
         systemImage: String, category: ElephantoSearchResultCategory,
         destination: ElephantoSearchDestination, revealURL: URL? = nil,
         modifiedAt: Date? = nil, createdAt: Date? = nil,
         fileSize: Int64? = nil, fileType: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.systemImage = systemImage
        self.category = category
        self.destination = destination
        if case let .url(url) = destination {
            self.revealURL = revealURL ?? url
        } else {
            self.revealURL = revealURL
        }
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
        self.fileSize = fileSize
        self.fileType = fileType
    }

    var fileURL: URL? {
        revealURL
    }
}

/// Small, deterministic filename grammar; quoted text remains a literal name.
struct ElephantoFilenameSearch {
    enum Kind: Equatable { case any, files, folders }
    let name: String
    let kind: Kind

    init(_ query: String) {
        let text = ElephantoSearchInputPolicy.bounded(query).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, text.first == "\"", text.last == "\"" {
            name = String(text.dropFirst().dropLast())
            kind = .any
        } else if !text.contains("\""),
                  let suffix = text.range(of: #"\s+(files?|folders?)$"#,
                                          options: [.regularExpression, .caseInsensitive]) {
            name = String(text[..<suffix.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            kind = text[suffix].trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().hasPrefix("folder") ? .folders : .files
        } else {
            name = text
            kind = .any
        }
    }

    func matches(isDirectory: Bool) -> Bool {
        switch kind {
        case .any: return true
        case .files: return !isDirectory
        case .folders: return isDirectory
        }
    }
}

/// A short, literal Spotlight shortlist followed by one-edit checks on filename
/// words. Never search file contents, rewrite the input, or enumerate a folder.
struct ElephantoCloseFilenameSearch {
    static let candidateLimit = 128
    static let timeout: TimeInterval = 0.55

    let scopes: [URL]
    private let matcher: ElephantoCloseNameMatcher
    private let blocked: [String]

    init?(_ request: ElephantoSearchRequest, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        guard request.allowsCloseMatches, !request.text.contains("\"") else { return nil }
        guard let matcher = ElephantoCloseNameMatcher(ElephantoFilenameSearch(request.text).name) else { return nil }
        let homePath = home.standardizedFileURL.path
        let components = homePath.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard home.isFileURL, components.count == 3, components[0].isEmpty,
              components[1] == "Users", !components[2].isEmpty else { return nil }
        let excluded = [homePath + "/Library/CloudStorage", homePath + "/Library/Mobile Documents"]
            + ([request.iCloudRoot].compactMap { $0 } + request.externalLocations.compactMap(\.url))
                .map { $0.standardizedFileURL.path }
        let roots: [URL]
        switch request.location.kind {
        case .mac, .all:
            // LocalComputerScope includes removable volumes and remote homes.
            // Narrow suggestions to Home, even when exact search covered more.
            roots = [home]
        case .elephanto:
            // An empty Spotlight scope means *everywhere*. Never fall back to
            // Home if no current plan root is eligible.
            roots = request.elephantoRoots.filter { root in
                let path = root.standardizedFileURL.path
                return root.isFileURL && Self.contains(homePath, path)
                    && !excluded.contains { Self.contains($0, path) }
            }
        case .iCloud, .external: return nil
        }
        guard !roots.isEmpty else { return nil }
        self.scopes = roots
        self.matcher = matcher
        self.blocked = excluded
    }

    private static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    func includes(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return url.isFileURL && !url.pathComponents.dropFirst().contains { $0.hasPrefix(".") }
            && !blocked.contains { Self.contains($0, path) }
            && scopes.contains { Self.contains($0.standardizedFileURL.path, path) }
    }

    var predicate: NSPredicate {
        let word = matcher.word
        func literal(_ letters: ArraySlice<Character>) -> NSPredicate {
            NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, String(letters))
        }
        // Removing one query character leaves two intact literals on either
        // side of a missing, extra or replaced letter. A swap can break both
        // halves, so also include the complete swapped spelling explicitly.
        var alternatives: [NSPredicate] = []
        for i in word.indices {
            let terms = [word[..<i], word[(i + 1)...]].filter { !$0.isEmpty }.map(literal)
            // Spotlight rejects a one-child AND. At either edge the surviving
            // fragment is already the entire condition; pass it directly.
            if terms.count == 1 { alternatives.append(terms[0]) }
            else { alternatives.append(NSCompoundPredicate(andPredicateWithSubpredicates: terms)) }
            if i > 0, word[i] != word[i - 1] {
                var swapped = word
                swapped.swapAt(i - 1, i)
                alternatives.append(literal(swapped[...]))
            }
        }
        return NSCompoundPredicate(orPredicateWithSubpredicates: alternatives)
    }

    func matches(_ title: String) -> Bool { matcher.matches(title) }
}

/// Local one-edit comparison reused with different candidate scopes. Only the
/// caller decides after which exact lookup to use it and what candidates to read.
struct ElephantoCloseNameMatcher: Sendable {
    fileprivate let word: [Character]

    init?(_ name: String, minimumLength: Int = 6) {
        let letters = Array(Self.fold(name.trimmingCharacters(in: .whitespacesAndNewlines)))
        // Multi-word input, quoted names, paths, extensions and numbers stay literal.
        guard (minimumLength...24).contains(letters.count), letters.allSatisfy({ $0.isLetter }),
              Set(letters).count >= 3 else { return nil }
        word = letters
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    func matches(_ title: String) -> Bool {
        guard title.utf8.count <= ElephantoSearchInputPolicy.maximumUTF8Bytes else { return false }
        return Self.fold(title).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { token in
            guard abs(token.count - word.count) <= 1 else { return false }
            let other = Array(token)
            var i = 0
            while i < min(word.count, other.count), word[i] == other[i] { i += 1 }
            if word.count != other.count {
                return word.count > other.count
                    ? word.dropFirst(i + 1).elementsEqual(other.dropFirst(i))
                    : word.dropFirst(i).elementsEqual(other.dropFirst(i + 1))
            }
            guard i < word.count else { return false } // exact matches are handled in pass one
            if word.dropFirst(i + 1).elementsEqual(other.dropFirst(i + 1)) { return true }
            return i + 1 < word.count && word[i] == other[i + 1] && word[i + 1] == other[i]
                && word.dropFirst(i + 2).elementsEqual(other.dropFirst(i + 2))
        }
    }
}

/// App-owned Spotlight scope. Ordinary This Mac/All Locations file discovery
/// does not use this policy; hiding a plan is not filesystem access protection.
struct ElephantoManagedSearchRoots: Hashable, Sendable {
    let searchURLs: [URL]
    private let visiblePaths: [String]
    private let hiddenPaths: [String]

    init(visible: [URL], hidden: [URL]) {
        searchURLs = visible
        visiblePaths = Self.paths(visible)
        hiddenPaths = Self.paths(hidden)
    }

    private static func paths(_ roots: [URL]) -> [String] {
        Array(Set(roots.flatMap { root in
            [managedPath(root), managedPath(root.resolvingSymlinksInPath())]
        })).sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
    }

    private static func managedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let dataVolume = "/System/Volumes/Data"
        // Spotlight can return the Data-volume spelling of a root mounted
        // at the normal system path. Compare both ownership sides consistently.
        if path == dataVolume { return "/" }
        return path.hasPrefix(dataVolume + "/") ? String(path.dropFirst(dataVolume.count)) : path
    }

    private static func contains(_ root: String, _ path: String) -> Bool {
        root == path || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    func includes(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let path = Self.managedPath(url)
        guard let visible = visiblePaths.first(where: { Self.contains($0, path) }) else { return false }
        // A more specific hidden subtree must not leak through a visible parent.
        // An identical or more specific explicitly visible root is shared.
        return hiddenPaths.first { Self.contains($0, path) }.map { $0.count <= visible.count } ?? true
    }
}

/// Pure search helpers keep filesystem/path matching independent from SwiftUI view state.
enum ElephantoSearchSupport {
    static let archiveRecoveryAction = ElephantoSearchResult(
        id: "action:archiveSearch", title: "Search retained archives in Restore",
        subtitle: nil, detail: nil, systemImage: "archivebox",
        category: .quickActions, destination: .page(.restore), fileType: "App Page")

    static func filenamePredicate(_ query: String) -> NSPredicate {
        NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, ElephantoFilenameSearch(query).name)
    }
    static func roots(for schedules: [InstalledSchedule],
                      fileManager: FileManager = .default) -> [URL] {
        var seen = Set<String>()
        return configuredRoots(for: schedules).filter {
            seen.insert($0.path).inserted && fileManager.fileExists(atPath: $0.path)
        }
    }

    static func managedRoots(for all: [InstalledSchedule], visibleIDs: Set<String>) -> ElephantoManagedSearchRoots {
        ElephantoManagedSearchRoots(
            visible: roots(for: all.filter { visibleIDs.contains($0.id) }),
            hidden: configuredRoots(for: all.filter { !visibleIDs.contains($0.id) })
        )
    }

    private static func configuredRoots(for schedules: [InstalledSchedule]) -> [URL] {
        schedules.flatMap { schedule in
            var paths = [schedule.config.source]
            paths.append(contentsOf: schedule.config.destinationTargets)
            paths.append(contentsOf: schedule.config.destinationTargets.flatMap {
                BackupPaths.archiveDirectories(target: $0, lineage: schedule.config.archiveDestinations?[$0], includeRetired: true).map(\.path)
            })
            return paths
        }
        .filter { !$0.isEmpty }
        .map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    static func scheduleResults(for query: String,
                                schedules: [InstalledSchedule]) -> [ElephantoSearchResult] {
        schedules.compactMap { schedule in
            let sourceURL = URL(fileURLWithPath: schedule.config.source)
            let searchable = [sourceURL.lastPathComponent, schedule.config.source]
                + schedule.config.destinationTargets
            let searchText = searchable
                .joined(separator: " ")
            guard searchText.localizedStandardContains(query) else { return nil }
            let values = try? sourceURL.resourceValues(forKeys: [
                .contentModificationDateKey, .creationDateKey, .fileSizeKey, .isDirectoryKey
            ])
            return ElephantoSearchResult(
                id: "schedule:\(schedule.id)",
                title: sourceURL.lastPathComponent.isEmpty ? "Elephanto Plan" : sourceURL.lastPathComponent,
                subtitle: schedule.config.source,
                detail: "Elephanto",
                systemImage: "externaldrive.fill",
                category: .elephantos,
                destination: .schedule(schedule.id),
                revealURL: sourceURL,
                modifiedAt: values?.contentModificationDate,
                createdAt: values?.creationDate,
                fileSize: values?.fileSize.map(Int64.init),
                fileType: values?.isDirectory == true ? "Folder" : "Elephanto"
            )
        }
    }

    static func restoreRequest(for result: ElephantoSearchResult,
                               schedules: [InstalledSchedule]) -> RestoreSearchRequest? {
        guard let url = result.fileURL?.standardizedFileURL else { return nil }
        for schedule in schedules {
            for destination in schedule.config.destinationTargets {
                let target = URL(fileURLWithPath: destination).standardizedFileURL
                let prefix = target.path.hasSuffix("/") ? target.path : target.path + "/"
                guard url.path.hasPrefix(prefix) else { continue }
                return RestoreSearchRequest(planID: schedule.id,
                                            relativePath: String(url.path.dropFirst(prefix.count)),
                                            destinationTarget: destination)
            }
        }
        return nil
    }
}

struct ElephantoSearchResultSorter {
    static func sorted(_ results: [ElephantoSearchResult],
                       by option: ElephantoSearchSort,
                       direction: ElephantoSearchSortDirection,
                       query: String) -> [ElephantoSearchResult] {
        let relevanceScores = option == .relevance
            ? Dictionary(uniqueKeysWithValues: Set(results.map(\.title)).map { ($0, relevanceScore(for: $0, query: query)) })
            : [String: Int]()
        return results.sorted { lhs, rhs in
            if lhs.category != rhs.category {
                let order = ElephantoSearchResultCategory.allCases
                return (order.firstIndex(of: lhs.category) ?? 0) < (order.firstIndex(of: rhs.category) ?? 0)
            }

            let comparison: ComparisonResult
            switch option {
            case .relevance:
                let left = relevanceScores[lhs.title] ?? 0
                let right = relevanceScores[rhs.title] ?? 0
                comparison = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            case .name:
                comparison = lhs.title.localizedStandardCompare(rhs.title)
            case .dateModified:
                return compareOptional(lhs.modifiedAt, rhs.modifiedAt,
                                       direction: direction, lhs: lhs, rhs: rhs)
            case .dateCreated:
                return compareOptional(lhs.createdAt, rhs.createdAt,
                                       direction: direction, lhs: lhs, rhs: rhs)
            case .fileSize:
                return compareOptional(lhs.fileSize, rhs.fileSize,
                                       direction: direction, lhs: lhs, rhs: rhs)
            case .fileType:
                return compareOptionalString(lhs.fileType, rhs.fileType,
                                             direction: direction, lhs: lhs, rhs: rhs)
            }

            if comparison == .orderedSame { return stableTieBreak(lhs, rhs) }
            return direction == .ascending
                ? comparison == .orderedAscending
                : comparison == .orderedDescending
        }
    }

    private static func relevanceScore(for title: String, query: String) -> Int {
        guard !query.isEmpty else { return 3 }
        if title.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 0 }
        if title.range(of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil { return 1 }
        if title.localizedStandardContains(query) { return 2 }
        return 3
    }

    private static func compareOptional<T: Comparable>(_ lhsValue: T?, _ rhsValue: T?,
                                                        direction: ElephantoSearchSortDirection,
                                                        lhs: ElephantoSearchResult,
                                                        rhs: ElephantoSearchResult) -> Bool {
        switch (lhsValue, rhsValue) {
        case (nil, nil): return stableTieBreak(lhs, rhs)
        case (nil, _): return false
        case (_, nil): return true
        case let (left?, right?):
            if left == right { return stableTieBreak(lhs, rhs) }
            return direction == .ascending ? left < right : left > right
        }
    }

    private static func compareOptionalString(_ lhsValue: String?, _ rhsValue: String?,
                                              direction: ElephantoSearchSortDirection,
                                              lhs: ElephantoSearchResult,
                                              rhs: ElephantoSearchResult) -> Bool {
        switch (lhsValue, rhsValue) {
        case (nil, nil): return stableTieBreak(lhs, rhs)
        case (nil, _): return false
        case (_, nil): return true
        case let (left?, right?):
            let comparison = left.localizedStandardCompare(right)
            if comparison == .orderedSame { return stableTieBreak(lhs, rhs) }
            return direction == .ascending
                ? comparison == .orderedAscending
                : comparison == .orderedDescending
        }
    }

    private static func stableTieBreak(_ lhs: ElephantoSearchResult,
                                       _ rhs: ElephantoSearchResult) -> Bool {
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        return titleOrder == .orderedSame ? lhs.id < rhs.id : titleOrder == .orderedAscending
    }
}

enum ElephantoSearchClipboard {
    static func text(for results: [ElephantoSearchResult]) -> String {
        results.map { result in
            let location = result.fileURL?.path ?? result.subtitle
            return [result.title, location, result.detail]
                .compactMap { value in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }
                .joined(separator: "\t")
        }
        .joined(separator: "\n")
    }
}

enum ElephantoSearchStatus: Equatable {
    case idle
    case needsMoreCharacters
    case searching
    case ready
    case fileSearchFailed
    case fileSearchIncomplete
    case noResults
    case unavailable(String)
}

enum ElephantoSearchResultWording {
    static func total(_ count: Int) -> String {
        count == 1 ? "1 result" : "\(count) results"
    }

    static func copyHelp(_ count: Int) -> String {
        count == 1 ? "Copy 1 search result" : "Copy all \(count) search results"
    }
}

enum ElephantoSearchMetadata {
    /// A populated Spotlight type tree describes both files and directories.
    /// Only missing metadata needs a filesystem fallback, off the UI thread.
    static func directoryClassification(typeIdentifiers: [String]) -> Bool? {
        guard !typeIdentifiers.isEmpty else { return nil }
        return typeIdentifiers.contains(UTType.folder.identifier)
            || typeIdentifiers.contains(UTType.directory.identifier)
    }
}

/// Only an in-memory test query can publish synthetic metadata while the
/// controller is passive. The controller never calls start() in this mode.
protocol ElephantoInMemoryMetadataQuery: AnyObject {}

@MainActor
final class ElephantoSearchController: NSObject, ObservableObject {
    static let pageSize = 250
    static let metadataBatchSize = 250

    struct MetadataCandidate {
        let result: ElephantoSearchResult
        let isDirectory: Bool
        let typeIdentifiers: [String]
    }
    private struct FileClassification: Hashable {
        let extensionName: String
        let directory: Bool
        let typeIdentifiers: [String]
    }
    private struct MetadataSnapshot {
        let request: ElephantoSearchRequest
        let candidates: [MetadataCandidate]
        let capturedAt: TimeInterval
        var closeCandidates: [MetadataCandidate]? = nil
    }
    private var activeCloseSearch: ElephantoCloseFilenameSearch?
    private var metadataSnapshot: MetadataSnapshot?
    private var refinementTask: Task<Void, Never>?
    private var scheduledRevision = UUID()

    private final class MetadataConsumption {
        let query: NSMetadataQuery
        let request: ElephantoSearchRequest
        let candidateCount: Int
        var gatheredCompletely: Bool
        var nextIndex = 0
        var found: [MetadataCandidate] = []
        var seenPaths = Set<String>()
        var task: Task<Void, Never>?

        init(query: NSMetadataQuery, request: ElephantoSearchRequest, finished: Bool, limit: Int) {
            self.query = query
            self.request = request
            let count = query.resultCount
            candidateCount = min(count, limit)
            gatheredCompletely = finished && !query.isGathering && count <= limit
        }
    }

    @Published private(set) var showingCloseMatches = false
    @Published private(set) var results: [ElephantoSearchResult] = []
    @Published private(set) var status: ElephantoSearchStatus = .idle
    @Published private(set) var totalResultCount = 0
    @Published private(set) var currentPageIndex = 0
    @Published private(set) var externalLocations: [ElephantoSearchLocation] = []
    @Published private(set) var iCloudRoot: URL?

    private struct FeedbackKey: Equatable {
        let text: String
        let location: ElephantoSearchLocation
        let filter: ElephantoSearchFileFilter
    }
    private struct EmptyFeedback {
        let key: FeedbackKey
        let token: UUID
    }
    @Published private var emptyFeedback: EmptyFeedback?

    func noResultsFeedbackToken(text: String, location: ElephantoSearchLocation,
                                filter: ElephantoSearchFileFilter) -> UUID? {
        guard status == .noResults, let emptyFeedback,
              emptyFeedback.key == FeedbackKey(text: ElephantoSearchInputPolicy.bounded(text),
                  location: location, filter: filter) else { return nil }
        return emptyFeedback.token
    }

    func repeatNoResultsFeedback(text: String, location: ElephantoSearchLocation,
                                 filter: ElephantoSearchFileFilter) -> Bool {
        guard noResultsFeedbackToken(text: text, location: location, filter: filter) != nil,
              let feedback = emptyFeedback else { return false }
        emptyFeedback = EmptyFeedback(key: feedback.key, token: UUID())
        return true
    }

    func resultsAreCurrent(text: String, location: ElephantoSearchLocation,
                           filter: ElephantoSearchFileFilter) -> Bool {
        guard let publishedRequest else { return false }
        return publishedRequest.text == ElephantoSearchInputPolicy.bounded(text)
            && publishedRequest.location == location && publishedRequest.fileFilter == filter
    }

    func canUsePublishedResults(for request: ElephantoSearchRequest) -> Bool {
        publishedRequest == request || snapshotAllowsActions
    }

    func canUseResult(_ result: ElephantoSearchResult) -> Bool {
        (publishedRequest != nil || snapshotAllowsActions) && results.contains(result)
    }

    func isWorking(on request: ElephantoSearchRequest) -> Bool {
        activeRequest == request && (metadataQuery != nil || refinementTask != nil)
    }

    private var publishedRequest: ElephantoSearchRequest?
    private var snapshotAllowsActions = false

    private let closeSearchHome: URL
    private let makeMetadataQuery: () -> NSMetadataQuery
    private let startMetadataQuery: (NSMetadataQuery) -> Bool
    private let exactSearchTimeout: TimeInterval
    private let metadataAttribute: (Any, String) -> Any?
    private var metadataQuery: NSMetadataQuery?
    private var notificationTokens: [NSObjectProtocol] = []
    let passiveFixture: Bool
    private let volumeCenter: NotificationCenter?
    private var volumeNotificationTokens: [NSObjectProtocol] = []
    private var locationRefreshTask: Task<Void, Never>?
    private var lastLocationRefresh = Date.distantPast
    // setSnapshotState owns deterministic fixture locations, including during
    // presentation refreshes and queued workspace notifications.
    private var usesSnapshotLocations = false
    private var debounceWorkItem: DispatchWorkItem?
    private var timeoutWorkItem: DispatchWorkItem?
    private var activeRequest: ElephantoSearchRequest?
    private var activeRequestID: UUID?
    private var supplementalResults: [ElephantoSearchResult] = []
    private var allResults: [ElephantoSearchResult] = []
    private var metadataConsumption: MetadataConsumption?

    var hasCompletedResults: Bool {
        status == .ready || ((status == .fileSearchFailed || status == .fileSearchIncomplete) && !results.isEmpty)
    }

    var totalPages: Int {
        guard totalResultCount > 0 else { return 0 }
        return Int(ceil(Double(totalResultCount) / Double(Self.pageSize)))
    }

    var currentPageNumber: Int { totalResultCount == 0 ? 0 : currentPageIndex + 1 }
    var hasPreviousPage: Bool { currentPageIndex > 0 }
    var hasNextPage: Bool { currentPageIndex + 1 < totalPages }

    var pageSummary: String {
        guard totalResultCount > 0, !results.isEmpty else { return ElephantoSearchResultWording.total(0) }
        let first = currentPageIndex * Self.pageSize + 1
        let last = min(first + results.count - 1, totalResultCount)
        return "\(first)–\(last) of \(totalResultCount)"
    }

    var allResultsClipboardText: String {
        guard publishedRequest != nil || snapshotAllowsActions else { return "" }
        return ElephantoSearchClipboard.text(for: allResults)
    }

    init(closeSearchHome: URL = FileManager.default.homeDirectoryForCurrentUser,
         passiveFixture: Bool = false,
         fixtureVolumeCenter: NotificationCenter? = nil,
         makeMetadataQuery: @escaping () -> NSMetadataQuery = { NSMetadataQuery() },
         startMetadataQuery: @escaping (NSMetadataQuery) -> Bool = { $0.start() },
         exactSearchTimeout: TimeInterval = 8,
         metadataAttribute: @escaping (Any, String) -> Any? = { item, key in
             (item as? NSMetadataItem)?.value(forAttribute: key)
         }) {
        self.exactSearchTimeout = exactSearchTimeout
        self.metadataAttribute = metadataAttribute
        self.closeSearchHome = closeSearchHome
        self.makeMetadataQuery = makeMetadataQuery
        self.passiveFixture = passiveFixture
        self.volumeCenter = passiveFixture ? fixtureVolumeCenter : NSWorkspace.shared.notificationCenter
        self.startMetadataQuery = passiveFixture ? { $0 is ElephantoInMemoryMetadataQuery } : startMetadataQuery
        super.init()
        // A snapshot seeded after initialization is too late to prevent live discovery.
        usesSnapshotLocations = passiveFixture
        if !passiveFixture { refreshAvailableLocationsInBackground(force: true) }
        guard let workspaceCenter = volumeCenter else { return }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            volumeNotificationTokens.append(workspaceCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshAvailableLocationsInBackground(force: true) }
            })
        }
    }

    deinit {
        refinementTask?.cancel()
        locationRefreshTask?.cancel()
        debounceWorkItem?.cancel()
        timeoutWorkItem?.cancel()
        metadataQuery?.stop()
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        if let volumeCenter { volumeNotificationTokens.forEach(volumeCenter.removeObserver) }
    }

    func refreshAvailableLocations(fileManager: FileManager = .default) {
        guard !usesSnapshotLocations else { return }
        let found = Self.discoverAvailableLocations(fileManager: fileManager)
        iCloudRoot = found.0; externalLocations = found.1
    }

    /// A disconnected/network-backed volume must never stall a click or page render.
    func refreshAvailableLocationsInBackground(force: Bool = false) {
        guard !usesSnapshotLocations, locationRefreshTask == nil,
              force || Date().timeIntervalSince(lastLocationRefresh) >= 30 else { return }
        locationRefreshTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                Self.discoverAvailableLocations(fileManager: .default)
            }.value
            guard let self else { return }
            self.locationRefreshTask = nil
            guard !Task.isCancelled, !self.usesSnapshotLocations else { return }
            self.iCloudRoot = found.0; self.externalLocations = found.1
            self.lastLocationRefresh = Date()
        }
    }

    nonisolated private static func discoverAvailableLocations(fileManager: FileManager) -> (URL?, [ElephantoSearchLocation]) {
        let cloudDrive = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDirectory: ObjCBool = false
        let iCloudRoot = fileManager.fileExists(atPath: cloudDrive.path, isDirectory: &isDirectory) && isDirectory.boolValue
            ? cloudDrive
            : nil

        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey]
        let volumes = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? []

        let externalLocations: [ElephantoSearchLocation] = volumes.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsInternal != true,
                  values.volumeIsLocal == true,
                  url.standardizedFileURL.path != "/",
                  !Self.isElephantoInstallerVolume(url, fileManager: fileManager) else { return nil }
            return .external(name: values.volumeName ?? url.lastPathComponent, url: url)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (iCloudRoot, externalLocations)
    }

    nonisolated static func isElephantoInstallerVolume(_ volumeURL: URL,
                                            fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(
            atPath: volumeURL.appendingPathComponent("Elephanto.app", isDirectory: true).path
        )
    }

    func scheduleSearch(_ request: ElephantoSearchRequest,
                        supplemental: [ElephantoSearchResult],
                        delay: TimeInterval = ElephantoSearchTyping.interval) {
        debounceWorkItem?.cancel()
        if let emptyFeedback,
           emptyFeedback.key != FeedbackKey(text: request.text, location: request.location, filter: request.fileFilter) {
            // Drop the old token during debounce, including an A → B → A edit.
            self.emptyFeedback = nil
        }
        snapshotAllowsActions = false
        if publishedRequest != request || supplementalResults != supplemental || showingCloseMatches {
            // Never leave stale names, paths, or actions live during debounce.
            replaceResults([], status: .searching)
        }
        // Debounce starting new work, but revoke the old request's right to
        // publish immediately. Preserve an in-flight equivalent Spotlight query.
        if metadataQuery != nil || refinementTask != nil, let activeRequest,
           activeRequest != request || supplementalResults != supplemental {
            if metadataQuery != nil, activeCloseSearch == nil, request.sharesMetadataQuery(with: activeRequest) {
                self.activeRequest = request
                supplementalResults = supplemental
            } else {
                refinementTask?.cancel()
                refinementTask = nil
                cancelMetadataQuery()
                self.activeRequest = nil
            }
        }
        let revision = UUID()
        scheduledRevision = revision
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.scheduledRevision == revision else { return }
                self.performSearch(request, supplemental: supplemental)
            }
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func searchImmediately(_ request: ElephantoSearchRequest,
                           supplemental: [ElephantoSearchResult]) {
        debounceWorkItem?.cancel()
        scheduledRevision = UUID()
        performSearch(request, supplemental: supplemental)
    }

    func cancel() {
        scheduledRevision = UUID()
        refinementTask?.cancel()
        refinementTask = nil
        metadataSnapshot = nil
        snapshotAllowsActions = false
        debounceWorkItem?.cancel()
        cancelMetadataQuery()
        activeRequest = nil
        activeRequestID = nil
        supplementalResults = []
        emptyFeedback = nil
        replaceResults([], status: .idle)
    }

    /// Supplies deterministic data to the visual snapshot harness without starting Spotlight.
    func setSnapshotState(results: [ElephantoSearchResult],
                          status: ElephantoSearchStatus,
                          iCloudRoot: URL?,
                          externalLocations: [ElephantoSearchLocation],
                          currentPageIndex: Int = 0,
                          metadataRequest: ElephantoSearchRequest? = nil,
                          metadataCandidates: [MetadataCandidate] = [],
                          closeCandidates: [MetadataCandidate]? = nil) {
        usesSnapshotLocations = true
        snapshotAllowsActions = status == .idle || status == .ready
            || status == .fileSearchFailed || status == .fileSearchIncomplete
        refinementTask?.cancel()
        cancelMetadataQuery()
        metadataSnapshot = metadataRequest.map {
            MetadataSnapshot(request: $0, candidates: metadataCandidates,
                capturedAt: ProcessInfo.processInfo.systemUptime, closeCandidates: closeCandidates)
        }
        emptyFeedback = nil
        replaceResults(results, status: status, pageIndex: currentPageIndex)
        self.iCloudRoot = iCloudRoot
        self.externalLocations = externalLocations
    }

    func showPreviousPage() {
        guard hasPreviousPage else { return }
        currentPageIndex -= 1
        updateVisiblePage()
    }

    func showNextPage() {
        guard hasNextPage else { return }
        currentPageIndex += 1
        updateVisiblePage()
    }

    private func performSearch(_ request: ElephantoSearchRequest,
                               supplemental: [ElephantoSearchResult]) {
        snapshotAllowsActions = false
        if publishedRequest != request || supplementalResults != supplemental || showingCloseMatches {
            replaceResults([], status: .searching)
        }
        let text = ElephantoFilenameSearch(request.text).name
        let feedbackKey = FeedbackKey(text: request.text, location: request.location, filter: request.fileFilter)
        if emptyFeedback?.key != feedbackKey { emptyFeedback = nil }
        let locationAvailable = text.count < 2 || (request.location.kind == .iCloud ? request.iCloudRoot != nil
            : request.location.kind == .external
                ? request.location.url.map { FileManager.default.fileExists(atPath: $0.path) } == true : true)
        if text.count >= 2, locationAvailable, let activeRequest, metadataQuery != nil, activeCloseSearch == nil,
           request.sharesMetadataQuery(with: activeRequest) {
            // The filename query is unchanged. Finish it using the latest filter/sort.
            self.activeRequest = request
            supplementalResults = supplemental
            return
        }
        refinementTask?.cancel()
        refinementTask = nil
        if text.count >= 2, locationAvailable, let snapshot = metadataSnapshot,
           request.sharesMetadataQuery(with: snapshot.request),
           ProcessInfo.processInfo.systemUptime - snapshot.capturedAt < 30 {
            cancelMetadataQuery()
            activeRequest = request
            supplementalResults = supplemental
            refine(snapshot.candidates, request: request, supplemental: supplemental)
            return
        }
        metadataSnapshot = nil
        cancelMetadataQuery()
        activeRequest = request
        supplementalResults = supplemental

        guard !text.isEmpty else {
            let sorted = ElephantoSearchResultSorter.sorted(
                supplemental,
                by: request.sort,
                direction: request.sortDirection,
                query: text
            )
            replaceResults(sorted, status: .idle, publishFor: request)
            return
        }
        guard text.count >= 2 else {
            replaceResults([], status: .needsMoreCharacters, publishFor: request)
            return
        }

        // A visibility/configuration change immediately invalidates the
        // previous roots. Do not use global scope or announce a false miss while
        // the replacement set is still being discovered off the main thread.
        if request.location.kind == .elephanto, request.managedPresentationKey != nil, request.managedRoots == nil {
            replaceResults([], status: .searching)
            return
        }

        let scopes = metadataScopes(for: request)
        if request.location.kind == .iCloud, request.iCloudRoot == nil {
            replaceResults([], status: .unavailable("iCloud Drive is not available on this Mac."), publishFor: request)
            return
        }
        if request.location.kind == .external,
           request.location.url.map({ FileManager.default.fileExists(atPath: $0.path) }) != true {
            replaceResults([], status: .unavailable("The selected external device is no longer connected."), publishFor: request)
            return
        }
        if scopes.isEmpty {
            let sorted = ElephantoSearchResultSorter.sorted(
                supplemental,
                by: request.sort,
                direction: request.sortDirection,
                query: text
            )
            finish(with: sorted)
            return
        }

        let pendingResults = ElephantoSearchResultSorter.sorted(
            supplemental,
            by: request.sort,
            direction: request.sortDirection,
            query: text
        )
        replaceResults(pendingResults, status: .searching)

        startLookup(request, scopes: scopes)
    }

    private func startLookup(_ request: ElephantoSearchRequest, scopes: [Any],
                             close: ElephantoCloseFilenameSearch? = nil) {
        let requestID = UUID()
        activeRequestID = requestID
        activeCloseSearch = close
        let query = makeMetadataQuery()
        query.searchScopes = scopes
        // Parse the original input once; parsing an already unquoted name would
        // mistake a literal trailing "file" for a qualifier.
        query.predicate = close?.predicate ?? ElephantoSearchSupport.filenamePredicate(request.text)
        metadataQuery = query

        let finished = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      self.activeRequestID == requestID,
                      let query = self.metadataQuery else { return }
                self.consume(query: query)
            }
        }
        notificationTokens = [finished]
        if close != nil {
            query.notificationBatchingInterval = 0.05
            let progress = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryGatheringProgress, object: query, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.activeRequestID == requestID, let query = self.metadataQuery,
                          query.resultCount > ElephantoCloseFilenameSearch.candidateLimit else { return }
                    self.consume(query: query, finished: false)
                }
            }
            notificationTokens.append(progress)
        }

        guard startMetadataQuery(query) else {
            cancelMetadataQuery()
            // An optional spelling pass failing does not mean the exact search failed.
            if close != nil { finish(with: [], gatheredCompletely: false, close: true) }
            else if let current = activeRequest {
                // Spotlight could not start, but all ranked local results remain
                // available. The visible page is only a slice of that snapshot.
                replaceResults(allResults, status: .fileSearchFailed, publishFor: current)
            }
            return
        }

        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self,
                      self.activeRequestID == requestID,
                      let query = self.metadataQuery else { return }
                self.consume(query: query, finished: false)
            }
        }
        timeoutWorkItem = timeout
        let duration = close == nil ? exactSearchTimeout : ElephantoCloseFilenameSearch.timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: timeout)
    }

    private func metadataScopes(for request: ElephantoSearchRequest) -> [Any] {
        switch request.location.kind {
        case .all:
            var scopes: [Any] = [NSMetadataQueryLocalComputerScope]
            if let iCloudRoot = request.iCloudRoot { scopes.append(iCloudRoot) }
            scopes.append(contentsOf: request.externalLocations.compactMap(\.url))
            return scopes
        case .elephanto:
            return request.elephantoRoots
        case .mac:
            return [NSMetadataQueryLocalComputerScope]
        case .iCloud, .external:
            return request.location.url.map { [$0] } ?? []
        }
    }

    private func consume(query: NSMetadataQuery, finished: Bool = true) {
        guard query === metadataQuery, let request = activeRequest else { return }
        guard metadataConsumption == nil else { return }
        query.disableUpdates()

        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens = []

        let consumption = MetadataConsumption(query: query, request: request, finished: finished,
            limit: activeCloseSearch == nil ? Int.max : ElephantoCloseFilenameSearch.candidateLimit)
        metadataConsumption = consumption
        enqueueMetadataBatch(consumption)
    }

    private func enqueueMetadataBatch(_ consumption: MetadataConsumption) {
        consumption.task = Task { [weak self, weak consumption] in
            guard let consumption else { return }
            await self?.consumeNextMetadataBatch(consumption)
        }
    }

    private func consumeNextMetadataBatch(_ consumption: MetadataConsumption) async {
        guard metadataConsumption === consumption,
              metadataQuery === consumption.query else { return }

        let batchEnd = min(
            consumption.nextIndex + Self.metadataBatchSize,
            consumption.candidateCount
        )

        for index in consumption.nextIndex..<batchEnd {
            let item = consumption.query.result(at: index)
            guard let path = metadataAttribute(item, NSMetadataItemPathKey) as? String,
                  path.hasPrefix("/") else {
                consumption.gatheredCompletely = false
                continue
            }
            let url = (activeCloseSearch == nil ? URL(fileURLWithPath: path)
                : URL(fileURLWithPath: path, isDirectory: false)).standardizedFileURL
            guard consumption.request.includesMetadataURL(url) else { continue }
            if let close = activeCloseSearch, !close.includes(url) { continue }
            guard !isHidden(url: url), consumption.seenPaths.insert(url.path).inserted else { continue }

            let typeIdentifiers = metadataAttribute(item, NSMetadataItemContentTypeTreeKey) as? [String] ?? []
            let isDirectory: Bool
            if let classified = ElephantoSearchMetadata.directoryClassification(typeIdentifiers: typeIdentifiers) {
                isDirectory = classified
            } else if activeCloseSearch != nil {
                // Keep the optional pass metadata-only, even on cloud placeholders.
                consumption.gatheredCompletely = false
                continue
            } else {
                isDirectory = await Task.detached(priority: .userInitiated) {
                    (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                }.value
                guard !Task.isCancelled, metadataConsumption === consumption,
                      metadataQuery === consumption.query else { return }
            }
            let byteCount = (metadataAttribute(item, NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value
            let modifiedAt = metadataAttribute(item, NSMetadataItemFSContentChangeDateKey) as? Date
            let createdAt = metadataAttribute(item, NSMetadataItemFSCreationDateKey) as? Date
            let fileType = isDirectory ? "Folder" : (url.pathExtension.isEmpty ? "File" : url.pathExtension.uppercased())
            let result = ElephantoSearchResult(
                id: "file:\(url.path)",
                title: url.lastPathComponent,
                subtitle: url.deletingLastPathComponent().path,
                detail: fileDetail(url: url, isDirectory: isDirectory, byteCount: byteCount),
                systemImage: isDirectory ? "folder.fill" : fileSymbol(url: url, typeIdentifiers: typeIdentifiers),
                category: .files,
                destination: .url(url),
                modifiedAt: modifiedAt,
                createdAt: createdAt,
                fileSize: byteCount,
                fileType: fileType
            )
            consumption.found.append(MetadataCandidate(result: result,
                isDirectory: isDirectory, typeIdentifiers: typeIdentifiers))
        }

        consumption.nextIndex = batchEnd
        guard batchEnd >= consumption.candidateCount else {
            DispatchQueue.main.async { [weak self, weak consumption] in
                guard let consumption else { return }
                self?.enqueueMetadataBatch(consumption)
            }
            return
        }

        guard !Task.isCancelled, metadataConsumption === consumption,
              metadataQuery === consumption.query else { return }
        let request = activeRequest ?? consumption.request
        let candidates = consumption.found
        let close = activeCloseSearch
        // Partial results never become a complete snapshot. Refinements always
        // try the original exact candidates before any spelling suggestions.
        if consumption.gatheredCompletely {
            if close != nil { metadataSnapshot?.closeCandidates = candidates }
            else {
                metadataSnapshot = MetadataSnapshot(request: request, candidates: candidates,
                    capturedAt: ProcessInfo.processInfo.systemUptime)
            }
        }
        cancelMetadataQuery()
        refine(candidates, request: request, supplemental: supplementalResults,
            gatheredCompletely: consumption.gatheredCompletely, close: close)
    }

    private func refine(_ candidates: [MetadataCandidate], request: ElephantoSearchRequest,
                        supplemental: [ElephantoSearchResult], gatheredCompletely: Bool = true,
                        close: ElephantoCloseFilenameSearch? = nil) {
        let requestID = UUID()
        activeRequestID = requestID
        status = .searching
        refinementTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                var classifications: [FileClassification: Bool] = [:]
                let filename = ElephantoFilenameSearch(request.text)
                let files = candidates.compactMap { candidate -> ElephantoSearchResult? in
                    guard !Task.isCancelled, filename.matches(isDirectory: candidate.isDirectory),
                          let url = candidate.result.fileURL, request.includesMetadataURL(url) else { return nil }
                    if let close, !close.includes(url) || !close.matches(url.lastPathComponent) { return nil }
                    let key = FileClassification(extensionName: url.pathExtension.lowercased(),
                        directory: candidate.isDirectory, typeIdentifiers: candidate.typeIdentifiers)
                    let matches = classifications[key] ?? request.fileFilter.matches(url: url,
                        isDirectory: candidate.isDirectory, typeIdentifiers: candidate.typeIdentifiers)
                    classifications[key] = matches
                    guard matches else { return nil }
                    return candidate.result
                }
                guard !Task.isCancelled else { return [ElephantoSearchResult]() }
                let combined = (files + supplemental).reduce(into: [String: ElephantoSearchResult]()) { $0[$1.id] = $1 }.values
                // Suggestions are all one edit away. Keep the selected sort and
                // the existing stable title/identity tiebreak instead of reranking exact hits.
                return ElephantoSearchResultSorter.sorted(Array(combined), by: request.sort,
                    direction: request.sortDirection, query: filename.name)
            }
            let sorted = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.activeRequestID == requestID else { return }
            self.refinementTask = nil
            if close == nil, gatheredCompletely, sorted.isEmpty,
               let spelling = ElephantoCloseFilenameSearch(request, home: self.closeSearchHome) {
                if let cached = self.metadataSnapshot?.closeCandidates {
                    self.refine(cached, request: request, supplemental: [], close: spelling)
                } else {
                    self.startLookup(request, scopes: spelling.scopes, close: spelling)
                }
                return
            }
            self.finish(with: sorted, gatheredCompletely: gatheredCompletely, close: close != nil)
        }
    }

    private func finish(with found: [ElephantoSearchResult], gatheredCompletely: Bool = true,
                        close: Bool = false) {
        if found.isEmpty, gatheredCompletely, let request = activeRequest {
            let key = FeedbackKey(text: request.text, location: request.location, filter: request.fileFilter)
            // Resorts and repaints are the same search; acknowledge it only once.
            if emptyFeedback?.key != key { emptyFeedback = EmptyFeedback(key: key, token: UUID()) }
        } else {
            emptyFeedback = nil
        }
        // An optional suggestion pass must not turn a fully completed exact
        // lookup into a file-search timeout. An incomplete exact pass must never
        // look like a confirmed miss or a complete hit count.
        let outcome: ElephantoSearchStatus = !close && !gatheredCompletely
            ? .fileSearchIncomplete : (found.isEmpty ? .noResults : .ready)
        replaceResults(found, status: outcome, close: close && !found.isEmpty, publishFor: activeRequest)
    }

    private func replaceResults(_ found: [ElephantoSearchResult],
                                status: ElephantoSearchStatus,
                                pageIndex: Int = 0, close: Bool = false,
                                publishFor request: ElephantoSearchRequest? = nil) {
        publishedRequest = request
        if showingCloseMatches != close { showingCloseMatches = close }
        allResults = found
        totalResultCount = found.count
        let lastPageIndex = max(totalPages - 1, 0)
        currentPageIndex = min(max(pageIndex, 0), lastPageIndex)
        updateVisiblePage()
        self.status = status
    }

    private func updateVisiblePage() {
        let start = currentPageIndex * Self.pageSize
        guard start < allResults.count else {
            results = []
            return
        }
        let end = min(start + Self.pageSize, allResults.count)
        results = Array(allResults[start..<end])
    }

    private func cancelMetadataQuery() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens = []
        metadataQuery?.stop()
        metadataQuery = nil
        activeCloseSearch = nil
        metadataConsumption?.task?.cancel()
        metadataConsumption = nil
        activeRequestID = nil
    }

    private func isHidden(url: URL) -> Bool {
        url.pathComponents.dropFirst().contains { $0.hasPrefix(".") }
    }

    private func fileDetail(url: URL, isDirectory: Bool, byteCount: Int64?) -> String {
        if isDirectory { return "Folder" }
        let typeName = url.pathExtension.isEmpty ? "File" : url.pathExtension.uppercased()
        guard let byteCount else { return typeName }
        return "\(typeName) · \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))"
    }

    private func fileSymbol(url: URL, typeIdentifiers: [String]) -> String {
        let types = typeIdentifiers.compactMap(UTType.init)
        if types.contains(where: { $0.conforms(to: .image) }) { return "photo.fill" }
        if types.contains(where: { $0.conforms(to: .movie) }) { return "film.fill" }
        if types.contains(where: { $0.conforms(to: .audio) }) { return "waveform" }
        if types.contains(where: { $0.conforms(to: .archive) }) { return "archivebox.fill" }
        if url.pathExtension.lowercased() == "pdf" { return "doc.richtext.fill" }
        return "doc.fill"
    }

}

extension Notification.Name {
    static let elephantoFocusSearch = Notification.Name("ElephantoFocusSearch")
    static let elephantoDismissSearchFocus = Notification.Name("ElephantoDismissSearchFocus")
}

/// A semantic native Search input. SwiftUI's generic AppKitTextField can request
/// SafariPlatformSupport AutoFill on its first editor session even when both
/// automatic completion and contentType are disabled before focus.
struct ElephantoNativeSearchInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let compact: Bool
    let dark: Bool
    let onLimitRejected: () -> Void
    var placeholder = "Search files, folders or plans"
    var accessibilityName = "Search Elephanto"
    var localWeight: NSFont.Weight = .regular
    var pointSize: CGFloat? = nil
    var usesHeaderPlaceholderStyle = false
    var onEscape: (() -> Void)? = nil
    let onSubmit: () -> Void
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField(frame: .zero)
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.maximumRecents = 0
        field.recentsAutosaveName = nil
        field.searchMenuTemplate = nil
        field.isAutomaticTextCompletionEnabled = false
        field.contentType = nil
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        if let cell = field.cell as? NSSearchFieldCell {
            cell.searchButtonCell = nil
            cell.cancelButtonCell = nil
        }
        field.setAccessibilityLabel(accessibilityName)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = enabled
        let bounded = ElephantoSearchInputPolicy.bounded(text)
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
           field.stringValue != bounded { field.stringValue = bounded }
        let font = NSFont.systemFont(ofSize: pointSize ?? (compact ? 13 : 14), weight: localWeight)
        field.font = font
        field.textColor = .labelColor
        field.setAccessibilityLabel(accessibilityName)
        if usesHeaderPlaceholderStyle {
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .font: font,
                .foregroundColor: dark ? NSColor(calibratedRed: 0.76, green: 0.79, blue: 0.83, alpha: 1)
                    : NSColor.placeholderTextColor
            ])
        } else if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        // Mouse-down already establishes the editor. Only Command-F and clicks
        // on the surrounding header need a deferred native focus request.
        if isFocused != (field.currentEditor() != nil) {
            // Resigning also invokes editing delegates. Both directions must
            // leave SwiftUI's update transaction before touching the responder.
            DispatchQueue.main.async { [weak field, weak coordinator = context.coordinator] in
                guard let field, let window = field.window, let coordinator else { return }
                if coordinator.parent.isFocused, field.isEnabled {
                    if field.currentEditor() == nil { window.makeFirstResponder(field) }
                } else if let editor = field.currentEditor(), window.firstResponder === editor {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ElephantoNativeSearchInput
        init(_ parent: ElephantoNativeSearchInput) { self.parent = parent }

        func controlTextDidBeginEditing(_ notification: Notification) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField,
                  !correctingInput else { return }
            let editor = field.currentEditor() as? NSTextView
            // Don’t split uncommitted Japanese, Chinese, or other IME composition.
            guard editor?.hasMarkedText() != true else { return }
            let raw = editor?.string ?? field.stringValue
            let edit = ElephantoSearchInputPolicy.evaluate(raw)
            let bounded = edit.text
            if raw != bounded {
                correctingInput = true
                if let editor { ElephantoSearchInputPolicy.correctEditor(editor, to: bounded) }
                field.stringValue = bounded
                correctingInput = false
            }
            if parent.text != bounded { parent.text = bounded }
            if edit.clipped { parent.onLimitRejected() }
        }

        private var correctingInput = false

        func controlTextDidEndEditing(_ notification: Notification) {
            // Search's child panel has its own keyboard scope. Its controls may
            // take focus without closing Search or reclaiming the text editor.
            if parent.isFocused { parent.isFocused = false }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), let onEscape = parent.onEscape {
                onEscape()
                return true
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }
}

/// Local filters stay live while typing. Feedback is armed only for the
/// current text, then waits for an exact, settled empty outcome and a pause.
struct ElephantoLocalSearchSubmission {
    let id: UUID
    let query: String
    let scope: String

    init?(_ text: String, scope: String) {
        id = UUID()
        query = ElephantoSearchInputPolicy.bounded(text).trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = scope
        guard !query.isEmpty else { return nil }
    }

    static func updated(_ previous: Self?, text: String, scope: String, explicit: Bool = false) -> Self? {
        guard let next = Self(text, scope: scope) else { return nil }
        // An explicit submit is a new attempt. Its token supersedes any live
        // cue still waiting for the same result, rather than playing both.
        if !explicit, let previous, previous.query == next.query, previous.scope == scope { return previous }
        return next
    }

    func updatingScope(_ scope: String) -> Self {
        Self(id: id, query: query, scope: scope)
    }

    private init(id: UUID, query: String, scope: String) {
        self.id = id
        self.query = query
        self.scope = scope
    }

    func feedbackToken(draft: String, applied: String, scope: String, settledEmpty: Bool) -> UUID? {
        guard settledEmpty, scope == self.scope,
              draft.trimmingCharacters(in: .whitespacesAndNewlines) == query,
              applied.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return nil }
        return id
    }
}

/// Animate only the search field artwork. The popover anchor stays fixed.
struct ElephantoSearchNoResultsFeedback: ViewModifier {
    let token: UUID?
    var dwellMilliseconds = 240
    var limitToken: UUID? = nil
    var feedbackQuery: String
    @State private var handled: UUID?
    @State private var handledLimit: UUID?
    @State private var lastLimitFeedback = -Double.infinity
    @State private var lastLimitFeedbackQuery: String?
    @State private var shakeStartedAt: Date?
    private var motion = ElephantoMotion()
    private static let shakeDuration: Double = 0.24

    private struct Attempt: Equatable {
        let miss: UUID?
        let limit: UUID?
        let query: String
    }

    func body(content: Content) -> some View {
        let attempt = Attempt(miss: token, limit: limitToken, query: feedbackQuery)
        // Explorer disables toolbar layout animations during retained scans.
        // Advance only the artwork on its own clock so that parent transaction
        // cannot swallow the shake or move the popover anchor.
        TimelineView(.animation(paused: shakeStartedAt == nil || !motion.enabled)) { context in
            let phase = shakeStartedAt.map {
                min(1, max(0, context.date.timeIntervalSince($0) / Self.shakeDuration))
            } ?? 0
            content.modifier(SecureInputRejectionShake(progress: phase, enabled: motion.enabled))
                .transaction { $0.animation = nil }
        }
            .task(id: shakeStartedAt) {
                guard let start = shakeStartedAt else { return }
                do { try await Task.sleep(for: .seconds(Self.shakeDuration)) } catch { return }
                if shakeStartedAt == start { shakeStartedAt = nil }
            }
            .task(id: attempt) {
                guard !Task.isCancelled else { return }
                // Handle the limit and the match result in order, using the same
                // rendered query snapshot even when both arrive in one update.
                if let limit = attempt.limit, handledLimit != limit {
                    handledLimit = limit
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastLimitFeedback >= 0.65 {
                        lastLimitFeedback = now
                        lastLimitFeedbackQuery = attempt.query
                        playFeedback()
                    }
                }
                guard let miss = attempt.miss, miss != handled else { return }
                do { try await Task.sleep(for: .milliseconds(dwellMilliseconds)) } catch { return }
                guard !Task.isCancelled, handled != miss else { return }
                handled = miss
                if lastLimitFeedbackQuery != attempt.query
                    || ProcessInfo.processInfo.systemUptime - lastLimitFeedback >= 0.65 { playFeedback() }
            }
    }

    private func playFeedback() {
        ElephantoSoundPlayer.playInputRejection()
        if motion.enabled { shakeStartedAt = Date() }
    }
}

/// Observes clicks without replacing the native text field's responder or selection behavior.
private struct SearchFieldClickObserver: NSViewRepresentable {
    var ignoredTrailingWidth: CGFloat = 0
    let onMouseDown: () -> Void

    func makeNSView(context: Context) -> SearchFieldClickObserverView {
        let view = SearchFieldClickObserverView()
        view.ignoredTrailingWidth = ignoredTrailingWidth
        view.onMouseDown = onMouseDown
        return view
    }

    func updateNSView(_ view: SearchFieldClickObserverView, context: Context) {
        view.onMouseDown = onMouseDown
        view.ignoredTrailingWidth = ignoredTrailingWidth
        view.configureLiteralSearchInput()
    }
}

final class SearchFieldClickObserverView: NSView {
    var onMouseDown: (() -> Void)?
    var ignoredTrailingWidth: CGFloat = 0
    private var mouseMonitor: Any?

    /// Native hit-testing can return a SwiftUI hosting/hover view instead of
    /// NSTextField. Every dismissal monitor must recognize the same header
    /// bounds, regardless of which local event monitor AppKit invokes first.
    static func containsHeaderClick(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.window === window, let root = window.contentView else { return false }
        func contains(_ view: NSView) -> Bool {
            guard !view.isHidden, view.alphaValue > 0 else { return false }
            if let observer = view as? SearchFieldClickObserverView,
               observer.bounds.contains(observer.convert(event.locationInWindow, from: nil)) { return true }
            return view.subviews.contains(where: contains)
        }
        return contains(root)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMouseMonitor()
        guard window != nil else { return }
        configureLiteralSearchInput()

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self,
                  event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                  self.convert(event.locationInWindow, from: nil).x < self.bounds.maxX - self.ignoredTrailingWidth else {
                return event
            }
            self.configureLiteralSearchInput()
            self.onMouseDown?()
            return event
        }
    }

    override func layout() {
        super.layout()
        configureLiteralSearchInput()
    }

    // Apply the native policy before first focus. Disabling text checking on
    // selection notifications is too late: AppKit can already have requested
    // SafariPlatformSupport's AutoFill completion window by then.
    func configureLiteralSearchInput() {
        guard bounds.width > 0, bounds.height > 0, let root = window?.contentView else { return }
        let searchBounds = convert(bounds, to: nil)
        func configure(in view: NSView) {
            if let input = view as? NSTextField,
               input.convert(input.bounds, to: nil).intersects(searchBounds) {
                input.isAutomaticTextCompletionEnabled = false
                input.contentType = nil
            }
            for child in view.subviews { configure(in: child) }
        }
        configure(in: root)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        removeMouseMonitor()
    }

    private func removeMouseMonitor() {
        guard let mouseMonitor else { return }
        NSEvent.removeMonitor(mouseMonitor)
        self.mouseMonitor = nil
    }
}

extension RemindersContentView {
    func searchHeader(compact: Bool) -> some View {
        HStack(spacing: compact ? 28 : 38) {
            Spacer(minLength: 0)
            searchField(compact: compact)
                .frame(width: compact ? 262 : 352)
            userProfileHeader(compact: compact)
                // Keep the Search reservation unchanged while aligning the
                // profile's trailing edge with the other page header controls.
                .frame(width: SidebarUserName.profileReservedWidth(compact: compact) + 10, alignment: .trailing)
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 44 : 48, alignment: .trailing)
        .background(NativeLayoutMarker("search-profile-header-layout").allowsHitTesting(false))
        .offset(y: -4)
        .onReceive(NotificationCenter.default.publisher(for: .elephantoFocusSearch)) { _ in
            if showingSyncHistory {
                return
            }
            isSearchFocused = true
            presentSearchOptions()
        }
        .onReceive(NotificationCenter.default.publisher(for: .elephantoDismissSearchFocus)) { note in
            if note.userInfo?["escape"] as? Bool == true { handleHeaderSearchEscape() }
            else { dismissSearch(clearQuery: true) }
        }
    }

    private func searchField(compact: Bool) -> some View {
        let visibleRestoreSchedules = presentationVisibleSchedules
        return HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").elephantoIconHoverFeedback()
                    .foregroundStyle(ElephantoSecondaryText())
                    .accessibilityHidden(true)
                ElephantoNativeSearchInput(text: $searchText, isFocused: $isSearchFocused,
                                  compact: compact, dark: colorScheme == .dark,
                                  onLimitRejected: { searchLimitFeedback = UUID() }, usesHeaderPlaceholderStyle: true) {
                    guard isSearchPresented else { return }
                    openSelectedSearchResult()
                }
                .literalTextInput()
                .frame(height: compact ? 18 : 20)
            }
            .quickHelp("Search files, folders, Elephanto plans, and backup history. Up to 255 characters.")
            .contentShape(Rectangle())
            Text("⌘F").font(.caption).foregroundStyle(ElephantoSecondaryText()).accessibilityHidden(true)
            if !searchText.isEmpty {
                KeyboardButton {
                    playControlSound()
                    clearSearchQuery()
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .elephantoIconEntrance()
                        .foregroundStyle(ElephantoSecondaryText())
                }
                .elephantoPlainGlassButton(radius: 10)
                .elephantoKeyboardFocusable()
                .quickHelp("Clear the search query without closing Search.")
                .keyboardControlLabel("Clear Search Query")
            }
        }
        .font(.system(size: compact ? 13 : 14))
        .padding(.horizontal, 11)
        .frame(height: compact ? 32 : 34)
        .elephantoBalancedGlass(radius: 9, surface: .control)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.82),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSearchPresented ? blue : borderColor, lineWidth: isSearchPresented ? 1.5 : 1)
                .elephantoHoverAdornment()
        }
        .modifier(ElephantoSearchNoResultsFeedback(token: isSearchPresented && !isDismissingSearch
            ? searchController.noResultsFeedbackToken(text: searchText, location: searchLocation,
                filter: searchFileFilter) : nil, limitToken: searchLimitFeedback, feedbackQuery: searchText))
        .contentShape(Rectangle())
        .background {
            // The complete Search surface opens the editor, including its
            // padding, magnifier and shortcut hint. Leave the clear button's
            // trailing 14-point glyph, 7-point spacing and 11-point inset alone.
            SearchFieldClickObserver(ignoredTrailingWidth: searchText.isEmpty ? 0 : 32) {
                playControlSound()
                isSearchFocused = true
                presentSearchOptions()
            }
        }
        // Do not present Search merely because AppKit restored this field as
        // first responder after another popover closed. Deliberate clicks,
        // typing, and Command-F already present Search through explicit paths.
        .onChange(of: searchText) { _ in
            guard isSearchPresented, !suppressSearchPresentation, !isDismissingSearch else { return }
            isSearchPresented = true
            refreshSearchResults(immediate: searchText.isEmpty)
        }
        .onChange(of: searchRootDiscoveryKey) { _ in
            guard isSearchPresented, searchLocation.kind == .elephanto || searchLocation.kind == .all else { return }
            selectedSearchResultID = nil
            searchController.cancel()
            refreshSearchResults(immediate: true)
        }
        .onChange(of: presentationHiddenPlanCount == 0) { _ in
            // Preserve the existing ordinary filename and close-match policy.
            guard isSearchPresented, searchLocation.kind == .mac else { return }
            refreshSearchResults(immediate: true)
        }
        .onChange(of: controller.selectedScheduleID) { _ in
            guard isSearchPresented, searchLocation.kind == .elephanto || searchLocation.kind == .all else { return }
            refreshSearchResults(immediate: true)
        }
        .onChange(of: searchLocation) { _ in refreshSearchResults() }
        .onChange(of: searchFileFilter) { _ in refreshSearchResults(immediate: true) }
        .onChange(of: searchSort) { _ in refreshSearchResults(immediate: true) }
        .onChange(of: searchSortDirection) { _ in refreshSearchResults(immediate: true) }
        .onChange(of: searchController.externalLocations) { locations in
            guard isSearchPresented else { return }
            if searchLocation.kind == .external,
               !locations.contains(where: { $0.id == searchLocation.id }) {
                searchLocation = .elephanto
            }
            refreshSearchResults(immediate: true)
        }
        .onChange(of: searchController.iCloudRoot) { root in
            guard isSearchPresented else { return }
            if searchLocation.kind == .iCloud {
                searchLocation = root.map { .iCloud(url: $0) } ?? .elephanto
            }
            refreshSearchResults(immediate: true)
        }
        .background(ElephantoAnchoredSearchPanel(isPresented: $isSearchPresented, compact: compact,
            footerHeight: (searchController.hasCompletedResults && searchController.totalPages > 1 ? 26 : 0)
                + ((searchLocation.kind == .mac || searchLocation.kind == .all) && !controller.fullDiskAccessGranted ? 44 : 0)) {
            ElephantoSearchPopover(
                controller: searchController,
                query: $searchText,
                location: $searchLocation,
                fileFilter: $searchFileFilter,
                sort: $searchSort,
                sortDirection: $searchSortDirection,
                selectedResultID: $selectedSearchResultID,
                searchFieldFocused: isSearchFocused,
                userName: displayedSidebarUserName,
                compact: compact,
                fullDiskAccessGranted: controller.fullDiskAccessGranted,
                onOpen: openSearchResult,
                onReveal: revealSearchResult,
                canRestore: { ElephantoSearchSupport.restoreRequest(for: $0, schedules: visibleRestoreSchedules) != nil },
                onRestore: restoreSearchResult,
                onSearchAll: {
                    searchLocation = .all
                    refreshSearchResults(immediate: true)
                },
                onOpenPrivacySettings: controller.openPrivacySettings,
                onClose: {
                    dismissSearch(clearQuery: true)
                },
                onClearQuery: clearSearchQuery,
                onRetrySearch: { refreshSearchResults(immediate: true) },
                resultContextIsCurrent: {
                    isSearchPresented && !isDismissingSearch
                        && searchController.canUsePublishedResults(for: currentElephantoSearchRequest)
                }
            )
            .transaction { transaction in
                // Search must remain stable even if a surrounding view starts
                // a repeating status animation in the same render pass.
                transaction.animation = nil
            }
        })
        .onChange(of: isSearchPresented) { presented in
            if presented {
                refreshSearchLocationsAndResults(immediate: searchText.isEmpty || searchText.count >= 2)
            } else if !isDismissingSearch {
                // Outside-click dismissal uses the same revision-bound cleanup.
                dismissSearch(clearQuery: true, fromPanel: true)
            }
        }
        .onExitCommand(perform: handleHeaderSearchEscape)
        .keyboardControlLabel("Search Elephanto, this Mac, iCloud, and external devices")
    }

    private func presentSearchOptions() {
        searchPresentationRevision += 1
        isDismissingSearch = false
        suppressSearchPresentation = false
        isSearchPresented = true
    }

    private func handleHeaderSearchEscape() {
        if !searchText.isEmpty { clearSearchQuery() }
        else { dismissSearch(clearQuery: true) }
    }

    func clearSearchQuery() {
        guard !searchText.isEmpty else { return }
        selectedSearchResultID = nil
        searchText = ""
        refreshSearchResults(immediate: true)
    }

    func dismissSearch(clearQuery: Bool, fromPanel: Bool = false) {
        guard fromPanel || isSearchPresented || isSearchFocused || searchController.status != .idle else {
            if clearQuery { searchText = "" }
            return
        }
        searchPresentationRevision += 1
        let dismissalRevision = searchPresentationRevision
        isDismissingSearch = true
        suppressSearchPresentation = true
        isSearchFocused = false
        isSearchPresented = false
        if clearQuery { searchText = "" }
        selectedSearchResultID = nil
        // Publish dismissal before stopping Spotlight. An explicit reopen wins
        // over this deferred cleanup; no fixed 250 ms dead period is needed.
        DispatchQueue.main.async {
            guard searchPresentationRevision == dismissalRevision, !isSearchPresented else { return }
            searchController.cancel()
            NSApp.keyWindow?.makeFirstResponder(nil)
            suppressSearchPresentation = false
            isDismissingSearch = false
        }
    }

    func refreshSearchLocationsAndResults(immediate: Bool = false) {
        searchController.refreshAvailableLocationsInBackground()
        if searchLocation.kind == .iCloud, searchController.iCloudRoot == nil {
            searchLocation = .elephanto
        } else if searchLocation.kind == .external,
                  !searchController.externalLocations.contains(where: { $0.id == searchLocation.id }) {
            searchLocation = .elephanto
        }
        refreshSearchResults(immediate: immediate)
    }

    private var currentElephantoSearchRequest: ElephantoSearchRequest {
        let managed = searchLocation.kind == .elephanto || searchLocation.kind == .all
        let discoveryKey = managed ? searchRootDiscoveryKey : nil
        let roots = searchLocation.kind == .elephanto && discoveredSearchRoots?.key == discoveryKey
            ? discoveredSearchRoots?.roots : nil
        return ElephantoSearchRequest(
            text: searchText,
            location: searchLocation,
            fileFilter: searchFileFilter,
            elephantoRoots: roots?.searchURLs ?? [],
            iCloudRoot: searchController.iCloudRoot,
            externalLocations: searchController.externalLocations,
            sort: searchSort,
            sortDirection: searchSortDirection,
            // A hidden plan can share a parent with a visible root. Fail closed
            // for suggestions rather than exposing names or counts by proximity.
            allowsCloseMatches: (managed || searchLocation.kind == .mac) && presentationHiddenPlanCount == 0,
            managedRoots: roots,
            managedPresentationKey: discoveryKey.map { [$0, controller.selectedScheduleID ?? ""].joined(separator: "|") }
        )
    }

    func refreshSearchResults(immediate: Bool = false) {
        let request = currentElephantoSearchRequest
        let includesElephantoContent = searchFileFilter.isEmpty
            && (searchLocation.kind == .elephanto || searchLocation.kind == .all)
        let supplemental = supplementalElephantoSearchResults(
            for: searchText,
            includeElephantoContent: includesElephantoContent
        )
        if immediate {
            searchController.searchImmediately(request, supplemental: supplemental)
        } else {
            searchController.scheduleSearch(request, supplemental: supplemental)
        }
    }

    func supplementalElephantoSearchResults(for query: String,
                                            includeElephantoContent: Bool = true) -> [ElephantoSearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let quickActions = searchQuickActionResults(for: needle)
        guard needle.count >= 2 else { return quickActions }

        var results: [ElephantoSearchResult] = []
        if includeElephantoContent {
            results.append(contentsOf: ElephantoSearchSupport.scheduleResults(
                for: needle,
                schedules: presentationVisibleSchedules
            ))

            // These arrays describe only the controller's currently selected
            // plan, not its visible subset.
            guard selectedPlanIsVisibleInPresentation else { return results + quickActions }
            let dateFormatter = DateFormatter()
            dateFormatter.dateStyle = .medium
            dateFormatter.timeStyle = .short
            for (index, run) in controller.completedRuns.enumerated() {
                let date = dateFormatter.string(from: run.date)
                if "\(run.title) \(date)".localizedStandardContains(needle) {
                    results.append(ElephantoSearchResult(
                        id: "history:\(index):\(run.date.timeIntervalSince1970)",
                        title: run.title,
                        subtitle: date,
                        detail: nil,
                        systemImage: "clock.arrow.circlepath",
                        category: .history,
                        destination: .page(.history),
                        modifiedAt: run.date,
                        createdAt: run.date,
                        fileType: "History"
                    ))
                }
            }
            for event in controller.activityEvents {
                let date = dateFormatter.string(from: event.date)
                if "\(event.title) \(event.detail) \(date)".localizedStandardContains(needle) {
                    results.append(ElephantoSearchResult(
                        id: "activity:\(event.id)",
                        title: event.title,
                        subtitle: date,
                        detail: event.detail,
                        systemImage: "list.bullet.rectangle.portrait.fill",
                        category: .history,
                        destination: .page(.history),
                        modifiedAt: event.date,
                        createdAt: event.date,
                        fileType: "Activity"
                    ))
                }
            }
        }

        results.append(contentsOf: quickActions)
        return results
    }

    func searchQuickActionResults(for query: String) -> [ElephantoSearchResult] {
        Self.searchQuickActionResults(for: query, hasInstalledSchedule: !presentationVisibleSchedules.isEmpty)
    }

    /// Pure filtering also lets regression fixtures avoid reading an unmounted StateObject.
    static func searchQuickActionResults(for query: String, hasInstalledSchedule: Bool) -> [ElephantoSearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let definitions: [(page: RemindersSidebarItem, title: String, subtitle: String, keywords: String)] = [
            (.dashboard, "Open Dashboard", "View backup status and storage", "home status next run disk space"),
            (.storageCache, "Open Elephanto Explorer", "Explore files and review cache folders", "storage explorer cache review disk space cleanup"),
            (.elephantoPlan, "Open Elephanto Plan", "View or change your backup plan", "backup plan source destination modify elephantos"),
            (.history, "View Elephanto Config History", "Review plan changes and activity", "configuration schedule folders archival retention activity timeline logs daily weekly next run pause skip stop scheduler"),
            (.restore, "Open Restore Center", "Browse and restore backed-up files", "restore recovery backed up files archives"),
            (.preferences, "Open Preferences", "Adjust app settings and behavior", "settings advanced exclusions sounds updates liquid glass"),
            (.help, "Open Help and Support", "Find answers and support options", "help support faq troubleshooting")
        ]

        let visibleDefinitions: [(page: RemindersSidebarItem, title: String, subtitle: String, keywords: String)]
        if needle.isEmpty {
            visibleDefinitions = definitions.filter {
                $0.page == .elephantoPlan || $0.page == .history || $0.page == .restore
            }
        } else if needle.count >= 2 {
            visibleDefinitions = definitions.filter {
                "\($0.title) \($0.keywords)".localizedStandardContains(needle)
            }
        } else {
            visibleDefinitions = []
        }

        var actions = visibleDefinitions.map { definition in
            ElephantoSearchResult(
                id: "page:\(definition.page.rawValue)",
                title: definition.title,
                subtitle: definition.subtitle,
                detail: nil,
                systemImage: definition.page.systemImage,
                category: .quickActions,
                destination: .page(definition.page),
                fileType: "App Page"
            )
        }
        if hasInstalledSchedule && (needle.isEmpty || (needle.count >= 2 &&
            "Clean Cache review personal cache folders storage disk space remove temporary files"
                .localizedStandardContains(needle))) {
            actions.insert(ElephantoSearchResult(
                id: "action:cacheReview",
                title: "Clean Cache",
                subtitle: "Review folders before cleaning",
                detail: nil,
                systemImage: "trash",
                category: .quickActions,
                destination: .cacheReview,
                fileType: "App Action"
            ), at: 0)
        }
        return actions
    }

    func openSelectedSearchResult() {
        if searchController.repeatNoResultsFeedback(text: searchText, location: searchLocation,
                                                      filter: searchFileFilter) { return }
        // Return during live debounce must search the new text, not open a row
        // left on-screen from the previous query.
        let request = currentElephantoSearchRequest
        guard searchController.canUsePublishedResults(for: request) else {
            if !searchController.isWorking(on: request) { refreshSearchResults(immediate: true) }
            return
        }
        let result = searchController.results.first(where: { $0.id == selectedSearchResultID })
            ?? (searchController.showingCloseMatches ? nil : searchController.results.first)
        guard let result else {
            guard !searchController.showingCloseMatches else { return }
            refreshSearchResults(immediate: true)
            return
        }
        openSearchResult(result)
    }

    private func canUseCurrentSearchResult(_ result: ElephantoSearchResult) -> Bool {
        guard isSearchPresented && !isDismissingSearch,
              searchController.canUsePublishedResults(for: currentElephantoSearchRequest),
              searchController.canUseResult(result) else { return false }
        if case let .schedule(id) = result.destination {
            return presentationVisiblePlanIDs.contains(id)
        }
        return true
    }

    func openSearchResult(_ result: ElephantoSearchResult) {
        let request = currentElephantoSearchRequest
        // This built-in recovery link is not a search result row. It may only
        // navigate to Restore from the current, confirmed empty managed search.
        let archiveRecovery = result == ElephantoSearchSupport.archiveRecoveryAction
            && isSearchPresented && !isDismissingSearch && searchController.status == .noResults
            && searchController.canUsePublishedResults(for: request)
            && (request.location.kind == .elephanto || request.location.kind == .all)
        guard archiveRecovery || canUseCurrentSearchResult(result) else { return }
        playControlSound()
        switch result.destination {
        case let .url(url):
            NSWorkspace.shared.open(url)
        case let .page(page):
            selection = page.canonicalNavigationPage
        case let .schedule(id):
            guard controller.selectSchedule(id: id) else { return }
            selection = .elephantoPlan
        case .cacheReview:
            // A result may outlive the last plan being removed.
            guard !presentationVisibleSchedules.isEmpty else {
                refreshSearchResults(immediate: true)
                return
            }
            selection = .storageCache
            storageCacheTab = .cache
            cacheReviewPending = false
            cacheReviewRequestID += 1
        }
        isSearchPresented = false
        isSearchFocused = false
    }

    func revealSearchResult(_ result: ElephantoSearchResult) {
        guard canUseCurrentSearchResult(result), let url = result.fileURL else { return }
        playControlSound()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func restoreRequest(for result: ElephantoSearchResult) -> RestoreSearchRequest? {
        guard canUseCurrentSearchResult(result) else { return nil }
        return ElephantoSearchSupport.restoreRequest(for: result, schedules: presentationVisibleSchedules)
    }

    func restoreSearchResult(_ result: ElephantoSearchResult) {
        guard let request = restoreRequest(for: result) else { return }
        playControlSound()
        restoreSearchRequest = request
        selection = .restore
        isSearchPresented = false
        isSearchFocused = false
    }
}

enum SearchPresentationDismissal {
    static func shouldClear(
        isPresented: Bool,
        currentRevision: Int,
        dismissalRevision: Int
    ) -> Bool {
        !isPresented && currentRevision == dismissalRevision
    }
}

struct ElephantoSearchPopover: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: ElephantoSearchController
    @Binding var query: String
    @Binding var location: ElephantoSearchLocation
    @Binding var fileFilter: ElephantoSearchFileFilter
    @Binding var sort: ElephantoSearchSort
    @Binding var sortDirection: ElephantoSearchSortDirection
    @Binding var selectedResultID: String?
    let searchFieldFocused: Bool
    let userName: String
    let compact: Bool
    let fullDiskAccessGranted: Bool
    let onOpen: (ElephantoSearchResult) -> Void
    let onReveal: (ElephantoSearchResult) -> Void
    let canRestore: (ElephantoSearchResult) -> Bool
    let onRestore: (ElephantoSearchResult) -> Void
    let onSearchAll: () -> Void
    let onOpenPrivacySettings: () -> Void
    let onClose: () -> Void
    var onClearQuery: (() -> Void)? = nil
    var onRetrySearch: (() -> Void)? = nil
    var resultContextIsCurrent: () -> Bool = { true }
    var writeClipboard: (String) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
    }
    var externalDeviceSpaceReader: @Sendable (URL) -> ElephantoSearchDeviceSpace? = { ElephantoSearchDeviceSpace.load($0) }
    @State private var showingCustomExtension = false
    @State private var showingFileTypePicker = false
    @State private var customExtensionDraft = ""
    @State private var copiedAllResults = false
    @State private var copiedResultID: String?
    @FocusState private var focusedResultID: String?
    @State private var keyboardScopeID = UUID()
    @State private var pointerSelectionID: String?

    @Environment(\.elephantoSearchViewportHeight) private var suppliedViewportHeight
    private var resultsViewportHeight: CGFloat {
        if let suppliedViewportHeight { return suppliedViewportHeight }
        // The anchored panel supplies its measured remainder. Standalone hosts
        // also keep the panel height steady when the results heading gives way
        // to the expanded type chooser.
        let headingSpace: CGFloat = showingFileTypePicker ? 20 + (compact ? 8 : 10) : 0
        return ElephantoSearchResultsLayout.height(compact: compact, filtersExpanded: showingFileTypePicker) + headingSpace
    }
    private var popoverWidth: CGFloat { compact ? 500 : 610 }
    private var compactQuickActions: Bool { controller.status == .idle && resultsViewportHeight < 280 }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            searchPanelHeader
            locationFilters
                .padding(compact ? 8 : 10)
                .elephantoBalancedGlass(radius: 11, surface: .band)
                .background(searchCardFill, in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).stroke(searchCardBorder, lineWidth: 1).allowsHitTesting(false) }
            searchRefinementControls
                .background(NativeLayoutMarker("search-refinement-row"))
            if !fileFilter.isEmpty {
                selectedFilterChips.frame(height: 24)
                    .background(NativeLayoutMarker("search-selected-types-row"))
            }

            if !showingFileTypePicker {
            HStack {
                searchSectionLabel(controller.status == .idle ? "Find & open"
                                   : (controller.showingCloseMatches ? "Close matches" : "Results"),
                                   symbol: controller.status == .idle ? "magnifyingglass" : "list.bullet.rectangle")
                    .font(controller.status == .idle ? .system(size: 12, weight: .semibold) : .headline)
                    .overlay(NativeLayoutMarker("search-results-heading-layout").allowsHitTesting(false))
                Spacer()
                if controller.status == .idle {
                    HStack(spacing: 4) {
                        Image(systemName: "return").elephantoIconHoverFeedback()
                            .overlay(NativeLayoutMarker("search-return-hint-icon").allowsHitTesting(false))
                            .accessibilityHidden(true)
                        Text("Open selected")
                    }
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
                }
                if showsAvailableResults {
                    Text(controller.status == .fileSearchIncomplete ? "\(controller.totalResultCount) found so far"
                         : ElephantoSearchResultWording.total(controller.totalResultCount))
                        .elephantoOdometer(Double(controller.totalResultCount))
                        .font(.caption).foregroundStyle(ElephantoSecondaryText())
                }
                if controller.status == .searching && !showsCenteredSearchProgress && !showingFileTypePicker {
                    HStack(spacing: 5) { ElephantoOperationIndicator(); Text("Searching…").font(.caption) }
                        .accessibilityElement(children: .combine)
                }
            }
            .frame(height: 20)
            }
            }
            .searchChromeHeight("top")

            VStack(alignment: .leading, spacing: 7) {
                if showingFileTypePicker {
                    ElephantoVerticalScrollView {
                        VStack(spacing: 8) {
                            fileTypePicker
                        }
                    }
                } else {
                    resultContent
                }
            }
            .frame(height: resultsViewportHeight, alignment: .top)
            .layoutPriority(1)

            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if showsAvailableResults, controller.totalPages > 1 {
                paginationControls.frame(height: 26)
            }
            if (location.kind == .mac || location.kind == .all), !fullDiskAccessGranted {
                permissionNotice.frame(height: compact ? 40 : 44)
            }

            ElephantoSectionDivider()
            HStack(spacing: 8) {
                if showsAvailableResults {
                    Text(controller.pageSummary)
                        .lineLimit(1)
                        .foregroundStyle(ElephantoSecondaryText())
                }
                Spacer()
                ElephantoDialogAction(kind: .clear) {
                    ElephantoSoundPlayer.playSelected()
                    query = ""
                    selectedResultID = nil
                }
                .disabled(query.isEmpty)
                .quickHelp(query.isEmpty ? "Enter a search to enable Clear." : "Clear the current search. Command-Delete.")
                .keyboardControlLabel("Clear Search")
                if showsAvailableResults, controller.totalResultCount > 0 {
                    KeyboardButton {
                        copyAllSearchResults()
                    } label: {
                        ElephantoCopyActionLabel(title: copiedAllResults ? "Copied"
                            : (controller.status == .fileSearchIncomplete ? "Copy Found" : "Copy All"), copied: copiedAllResults)
                    }
                    .buttonStyle(ElephantoDialogActionStyle(prominent: false))
                    .elephantoKeyboardFocusable()
                    .quickHelp(controller.status == .fileSearchIncomplete ? "Copy the results found so far."
                               : ElephantoSearchResultWording.copyHelp(controller.totalResultCount))
                    .keyboardControlLabel(controller.status == .fileSearchIncomplete ? "Copy search results found so far" : "Copy all search results")
                }
                ElephantoDialogAction(kind: .open) {
                    guard let result = selectedResult else { return }
                    openResult(result)
                }
                .disabled(selectedResult == nil || controller.status == .searching)
                .keyboardControlLabel("Open selected search result")
                .quickHelp("Open the selected result. You can also press Return on a result.")
                ElephantoDialogAction(kind: .close) { ElephantoSoundPlayer.playSelected(); onClose() }
                    .accessibilityLabel("Close Search")
                    .keyboardControlLabel("Close Search").quickHelp("Close search. You can also press Escape.")
            }
            .font(.caption)
            }
            .searchChromeHeight("bottom")
        }
        .padding(14)
        .frame(width: popoverWidth)
        .onAppear {
            // SwiftUI may reuse popover content. Every presentation needs a fresh
            // keyboard scope after the previous one retired itself on dismissal.
            keyboardScopeID = UUID()
            selectFirstResultIfNeeded()
        }
        .onChange(of: controller.results.map(\.id)) { _ in selectFirstResultIfNeeded() }
        .onChange(of: focusedResultID) { focusedID in
            if let focusedID {
                pointerSelectionID = nil
                selectedResultID = focusedID
            }
        }
        .onExitCommand(perform: handleSearchEscape)
        .background(
            KeyboardNavigationIntentMonitor(
                onTab: { _, _, _ in }, tabFocusOrigin: { (false, false) },
                onEscape: handleSearchEscape, shouldReleaseKeyboardFocus: { true },
                activateSidebarOnReturn: { false }, shouldActivateOnReturn: { true },
                handlesSearchPopover: true
            ).frame(width: 0, height: 0)
                .id(keyboardScopeID)
        )

    }

    private var selectedResult: ElephantoSearchResult? {
        guard resultContextIsCurrent() else { return nil }
        return controller.results.first { $0.id == selectedResultID && controller.canUseResult($0) }
    }

    private var showsAvailableResults: Bool {
        resultContextIsCurrent() && controller.hasCompletedResults
    }

    private var searchCardFill: Color { Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.025) }
    private var searchCardBorder: Color { Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.075) }

    private func searchSectionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).elephantoIconHoverFeedback()
                .foregroundStyle(Color.accentColor).frame(width: 14, height: 14).accessibilityHidden(true)
            Text(title)
        }
    }

    private func sectionIcon(for category: ElephantoSearchResultCategory) -> String {
        switch category {
        case .files: return "doc.on.doc"
        case .elephantos: return "externaldrive"
        case .history: return "clock.arrow.circlepath"
        case .quickActions: return "bolt.fill"
        }
    }

    private var searchPanelHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").elephantoIconHoverFeedback()
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Search Elephanto").font(.system(size: 21, weight: .semibold))
                Text("Files, folders, backups and app pages")
                    .font(.caption).foregroundStyle(ElephantoSecondaryText())
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: "checkmark.shield").elephantoIconHoverFeedback()
                    .overlay(NativeLayoutMarker("search-read-only-icon").allowsHitTesting(false))
                    .accessibilityHidden(true)
                Text("Read-only")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(ElephantoReadableTint(.green))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.green.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Capsule())
            .overlay(Capsule().stroke(Color.green.opacity(0.28), lineWidth: 1).allowsHitTesting(false))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .overlay(NativeLayoutMarker("search-read-only-badge").allowsHitTesting(false))
        }
    }

    private var searchRefinementControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                fileTypeMenu
                    .frame(width: ElephantoSearchRefinementLayout.fileTypeControlWidth, alignment: .leading)

                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    fileFilter = ElephantoSearchFileFilter()
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                }
                .elephantoPlainGlassButton()
                .elephantoKeyboardFocusable()
                .foregroundStyle(Color.accentColor)
                .quickHelp("Clear file type filters")
                .keyboardControlLabel("Clear file type filters")
                .accessibilityHidden(fileFilter.isEmpty)
                .disabled(fileFilter.isEmpty)
                .opacity(fileFilter.isEmpty ? 0 : 1)
                .frame(width: 16)

                Spacer(minLength: 0)

                HStack(spacing: 0) {
                    sortMenu
                    Rectangle().fill(searchCardBorder).frame(width: 1, height: 14).accessibilityHidden(true)
                    sortDirectionButton
                        .frame(width: ElephantoSearchRefinementLayout.sortDirectionWidth)
                }
                .frame(width: ElephantoSearchRefinementLayout.sortGroupWidth, height: 30)
                .modifier(SearchRefinementInputChrome())
                .overlay(NativeLayoutMarker("search-sort-group-layout").allowsHitTesting(false))
            }

        }
        .font(.caption)
        .padding(compact ? 8 : 10)
        .elephantoBalancedGlass(radius: 11)
        .background(searchCardFill, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(searchCardBorder, lineWidth: 1).allowsHitTesting(false) }
    }

    private var customExtensionControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                TextField("Extension, e.g. psd", text: $customExtensionDraft)
                    .literalTextInput()
                    .textFieldStyle(.plain).font(.system(size: 11.5))
                    .accessibilityLabel("Custom file extension")
                    .onSubmit(addCustomExtension)
                    .padding(.horizontal, 8).frame(minWidth: 80, minHeight: 24)
                    .modifier(SearchRefinementInputChrome(height: 24))
                    .background(NativeLayoutMarker("search-extension-input-layout"))
                KeyboardButton("Add", systemImage: "plus") {
                    ElephantoSoundPlayer.playSelected()
                    addCustomExtension()
                }
                .buttonStyle(SearchExtensionActionStyle(prominent: true))
                .elephantoKeyboardFocusable().keyboardControlLabel("Add custom extension")
                .disabled(normalizedCustomExtension == nil)
                .background(NativeLayoutMarker("search-extension-add-layout"))
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    cancelCustomExtension()
                } label: {
                    HStack(spacing: 6) {
                        Text("Cancel")
                        Text("⎋").font(.system(size: 10.5)).opacity(0.72).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Cancel")
                .buttonStyle(SearchExtensionActionStyle(prominent: false))
                .keyboardShortcut(.escape, modifiers: [])
                .elephantoKeyboardFocusable().keyboardControlLabel("Cancel custom extension")
                .background(NativeLayoutMarker("search-extension-cancel-layout"))
            }
            Text("One extension at a time · Return to add")
                .font(.system(size: 10.5)).foregroundStyle(ElephantoSecondaryText())
        }
    }

    private var locationFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { locationButtons }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    scopeButton(.all, title: "All Locations")
                    scopeButton(.elephanto, title: "Elephanto")
                    scopeButton(.mac, title: "\(userName)’s Mac")
                    if let cloud = controller.iCloudRoot {
                        scopeButton(.iCloud(url: cloud), title: "iCloud")
                    }
                }
                HStack(spacing: 7) {
                    externalDeviceControl
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private var locationButtons: some View {
        scopeButton(.all, title: "All Locations")
        scopeButton(.elephanto, title: "Elephanto")
        scopeButton(.mac, title: "\(userName)’s Mac")
        if let cloud = controller.iCloudRoot {
            scopeButton(.iCloud(url: cloud), title: "iCloud")
        }
        externalDeviceControl
    }

    private func scopeButton(_ target: ElephantoSearchLocation, title: String) -> some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            location = target
        } label: {
            HStack(spacing: 5) {
                Image(systemName: scopeIcon(target.kind)).font(.system(size: 11)).accessibilityHidden(true)
                Text(title).font(.caption.weight(.medium))
                    .foregroundStyle(ElephantoActionText(tint: scopeTint(target.kind))).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .foregroundStyle(scopeTint(target.kind))
            .elephantoBalancedGlass(tint: scopeTint(target.kind), radius: 8, surface: .control)
            .background(scopeTint(target.kind).opacity(location.id == target.id ? 0.14 : 0.04),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8)
                .stroke(scopeTint(target.kind).opacity(location.id == target.id ? 0.40 : 0.16), lineWidth: 1)
                .allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(title)
        .accessibilityAddTraits(location.id == target.id ? .isSelected : [])
        .quickHelp(target.kind == .all ? "Search all available locations." : "Search only \(title).")
    }

    private func scopeTint(_ kind: ElephantoSearchLocation.Kind) -> Color {
        switch kind {
        case .all: return .accentColor
        case .elephanto: return .purple
        case .mac: return colorScheme == .dark ? Color(red: 0.35, green: 0.80, blue: 0.72)
            : Color(red: 0.04, green: 0.43, blue: 0.37)
        case .iCloud: return colorScheme == .dark ? .cyan : Color(red: 0.12, green: 0.43, blue: 0.70)
        case .external: return colorScheme == .dark ? .orange : Color(red: 0.68, green: 0.34, blue: 0.05)
        }
    }

    private func scopeIcon(_ kind: ElephantoSearchLocation.Kind) -> String {
        switch kind {
        case .all: return "globe"
        case .elephanto: return "externaldrive"
        case .mac: return "desktopcomputer"
        case .iCloud: return "icloud"
        case .external: return "externaldrive.connected.to.line.below"
        }
    }

    @ViewBuilder
    private var externalDeviceControl: some View {
        if controller.externalLocations.count == 1, let device = controller.externalLocations.first {
            scopeButton(device, title: device.name)
        } else if !controller.externalLocations.isEmpty {
            KeyboardMenu(customLabel: true, popoverWidth: 390, choiceSpacing: 0,
                         surfaceColor: Color(nsColor: .controlBackgroundColor)) {
                Label("External Devices", systemImage: "externaldrive")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(scopeTint(.external))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                ForEach(Array(controller.externalLocations.enumerated()), id: \.element.id) { index, device in
                    KeyboardButton {
                        ElephantoSoundPlayer.playSelected()
                        location = device
                    } label: {
                        ElephantoPickerChoiceRow(selected: location.id == device.id,
                                                accentColor: scopeTint(.external)) {
                            HStack(spacing: 10) {
                                Image(systemName: scopeIcon(.external))
                                    .font(.system(size: 13)).foregroundStyle(scopeTint(.external))
                                    .frame(width: 16).elephantoIconHoverFeedback()
                                Text(device.name).font(.system(size: 11.5))
                                    .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if let url = device.url {
                                    SearchExternalDeviceSpaceLabel(url: url, reader: { @Sendable [reader = externalDeviceSpaceReader] url in reader(url) })
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .keyboardControlLabel(device.name)
                    .accessibilityValue(location.id == device.id ? "Selected" : "Not selected")
                    .quickHelp(device.url?.path ?? device.name)
                    .environment(\.elephantoControlSoundOnActivation, false)
                    if index < controller.externalLocations.count - 1 { Divider() }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "externaldrive").font(.system(size: 11))
                    Text(location.kind == .external ? location.name : "External Devices")
                        .font(.caption.weight(.medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .padding(.horizontal, 8).padding(.vertical, 7)
                .foregroundStyle(scopeTint(.external))
                .elephantoBalancedGlass(tint: scopeTint(.external), radius: 8, surface: .control)
                .background(scopeTint(.external).opacity(location.kind == .external ? 0.14 : 0.04),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8)
                    .stroke(scopeTint(.external).opacity(location.kind == .external ? 0.40 : 0.16), lineWidth: 1)
                    .allowsHitTesting(false) }
            }
            .menuStyle(.borderlessButton)
            .elephantoKeyboardFocusable()
            .fixedSize()
            .keyboardControlLabel("Choose external device")
            .quickHelp("Choose an external device to search.")
            .environment(\.elephantoControlSoundOnActivation, true)
        }
    }

    private var fileTypeMenu: some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            if showingFileTypePicker { cancelCustomExtension() }
            showingFileTypePicker.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc").font(.system(size: 11))
                    .elephantoIconHoverFeedback().accessibilityHidden(true)
                Text("File Type").font(.system(size: 10.5)).foregroundStyle(ElephantoSecondaryText())
                Text(fileFilter.isEmpty ? "All Files" : "\(fileFilter.count) selected")
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: showingFileTypePicker ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ElephantoActionText())
            .padding(.horizontal, 9)
            .frame(width: ElephantoSearchRefinementLayout.fileTypeControlWidth, height: 30)
            .contentShape(Rectangle())
            .modifier(SearchRefinementInputChrome())
        }
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .fixedSize(horizontal: true, vertical: false)
        .keyboardControlLabel("File Type: \(fileFilter.menuTitle)")
        .accessibilityValue(showingFileTypePicker ? "Options expanded" : "Options collapsed")
        .quickHelp("Filter results by one or more file types.")
    }

    private var fileTypePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ElephantoPopoverHeading(title: "File types")
                Spacer()
                ElephantoDialogAction(kind: .done) {
                    ElephantoSoundPlayer.playSelected()
                    cancelCustomExtension()
                    showingFileTypePicker = false
                }
                    .keyboardControlLabel("Done").quickHelp("Close file type options.")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    fileFilter = ElephantoSearchFileFilter()
                } label: {
                    fileTypeChoiceLabel(title: "All Files", systemImage: "doc.on.doc", selected: fileFilter.isEmpty)
                }.buttonStyle(.plain).elephantoKeyboardFocusable().keyboardControlLabel("All Files")
                    .accessibilityValue(fileFilter.isEmpty ? "Selected" : "Not selected")
                    .quickHelp("Search all file types.")
                ForEach(ElephantoSearchFileType.allCases) { type in
                    KeyboardButton {
                        ElephantoSoundPlayer.playSelected()
                        toggle(type)
                    } label: {
                        fileTypeChoiceLabel(title: type.title, systemImage: type.systemImage,
                            selected: fileFilter.types.contains(type))
                    }.buttonStyle(.plain).elephantoKeyboardFocusable().keyboardControlLabel(type.title)
                        .accessibilityValue(fileFilter.types.contains(type) ? "Selected" : "Not selected")
                        .quickHelp("Toggle the \(type.title) file type filter.")
                }
            }
            Divider()
            if showingCustomExtension {
                customExtensionControls
            } else {
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    showingCustomExtension = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").elephantoIconHoverFeedback().accessibilityHidden(true)
                        Text("Other Extension…")
                    }
                }
                .buttonStyle(ElephantoDialogActionStyle(prominent: false)).elephantoKeyboardFocusable()
                .keyboardControlLabel("Other Extension…").quickHelp("Add a custom file extension filter.")
            }
        }
        .padding(10)
        .elephantoBalancedGlass(radius: 9)
        .background(Color.accentColor.opacity(colorScheme == .dark ? 0.045 : 0.025), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(searchCardBorder, lineWidth: 1).allowsHitTesting(false) }
    }

    private func fileTypeChoiceLabel(title: String, systemImage: String, selected: Bool) -> some View {
        ElephantoPickerChoiceRow(selected: selected, minimumHeight: 30) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).foregroundStyle(Color.accentColor).frame(width: 14)
                Text(title).foregroundStyle(Color.primary).font(.system(size: 11.5)).lineLimit(1)
            }
        }
        .background(searchCardFill, in: RoundedRectangle(cornerRadius: 9))
    }

    private var selectedFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(fileFilter.chips) { chip in
                    KeyboardButton {
                        ElephantoSoundPlayer.playSelected()
                        remove(chip)
                    } label: {
                        HStack(spacing: 4) {
                            Text(chip.title).font(.system(size: 10.5, weight: .medium))
                                .background(NativeLayoutMarker("search-selected-type-label-" + chip.id))
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(ElephantoActionText())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                    }
                    .elephantoPlainGlassButton(radius: 14)
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Remove \(chip.title) filter")
                    .quickHelp("Remove \(chip.title) filter")
                }
            }
        }
    }

    private var sortMenu: some View {
        KeyboardMenu(customLabel: true, popoverWidth: 300, choiceSpacing: 0,
                     surfaceColor: Color(nsColor: .controlBackgroundColor)) {
            Text("Sort Results")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.9) : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            ForEach(Array(searchSortChoices.enumerated()), id: \.offset) { index, option in
                KeyboardButton {
                    ElephantoSoundPlayer.playSelected()
                    sort = option.sort
                    sortDirection = option.direction
                } label: {
                    ElephantoPickerChoiceRow(selected: sort == option.sort && sortDirection == option.direction,
                                            minimumHeight: 28) {
                        HStack(spacing: 10) {
                            Image(systemName: option.sort.systemImage)
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 16)
                                .elephantoIconHoverFeedback()
                            Text(option.title)
                                .font(.system(size: 11.5))
                                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.9) : Color.primary)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .keyboardControlLabel(option.title)
                if index < searchSortChoices.count - 1 { Divider() }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 11))
                    .elephantoIconHoverFeedback().accessibilityHidden(true)
                Text("Sort").font(.system(size: 10.5)).foregroundStyle(ElephantoSecondaryText())
                Text(sort.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(ElephantoActionText())
            .padding(.horizontal, 9)
            .frame(width: ElephantoSearchRefinementLayout.sortGroupWidth - ElephantoSearchRefinementLayout.sortDirectionWidth - 1, height: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .elephantoKeyboardFocusable()
        .controlSize(.mini)
        .fixedSize(horizontal: true, vertical: false)
        .keyboardControlLabel("Sort results by \(sort.title)")
        .quickHelp("Sort results by \(sort.title.lowercased()).")
    }

    private var searchSortChoices: [(title: String, sort: ElephantoSearchSort,
                                     direction: ElephantoSearchSortDirection)] {
        [
            ("Relevance", .relevance, .ascending),
            ("Name (A to Z)", .name, .ascending),
            ("Size (largest first)", .fileSize, .descending),
            ("Size (smallest first)", .fileSize, .ascending),
            ("Date modified (newest first)", .dateModified, .descending),
            ("Date modified (oldest first)", .dateModified, .ascending),
            ("Date created (newest first)", .dateCreated, .descending),
            ("Date created (oldest first)", .dateCreated, .ascending),
            ("File Type (A to Z)", .fileType, .ascending)
        ]
    }

    private var sortDirectionButton: some View {
        KeyboardButton {
            ElephantoSoundPlayer.playSelected()
            sortDirection = sortDirection.toggled
        } label: {
            Image(systemName: sortDirection == .ascending ? "arrow.up" : "arrow.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: ElephantoSearchRefinementLayout.sortDirectionWidth, height: 30)
                .contentShape(Rectangle())

        }
        .elephantoPlainGlassButton()
        .elephantoKeyboardFocusable()
        .controlSize(.mini)
        .frame(maxWidth: .infinity, alignment: .leading)
        .quickHelp("Sorting \(sortDirection.title.lowercased()). Click to sort \(sortDirection.toggled.title.lowercased()).")
        .keyboardControlLabel("Sort \(sortDirection.title.lowercased()); click to reverse")
    }

    private var permissionNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield").elephantoIconHoverFeedback()
                .foregroundStyle(Color.accentColor)
            Text("Some protected folders may not appear. Search never changes or deletes files.")
                .font(.caption)
                .foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            KeyboardButton("Open Settings", systemImage: "gearshape") {
                ElephantoSoundPlayer.playSelected()
                onOpenPrivacySettings()
            }
                .elephantoKeyboardFocusable()
                .buttonStyle(ElephantoUtilityButtonStyle(textSize: 11))
                .font(.caption)
                .fixedSize(horizontal: true, vertical: false)
                .quickHelp("Open macOS Privacy & Security settings.")
        }
        .padding(compact ? 6 : 8)
        .elephantoBalancedGlass(radius: 8)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var paginationControls: some View {
        HStack(spacing: 10) {
            Spacer()
            KeyboardButton("Previous 250", systemImage: "chevron.left") {
                guard resultContextIsCurrent() else { return }
                ElephantoSoundPlayer.playSelected()
                controller.showPreviousPage()
            }
            .elephantoNativeControlGlass()
            .disabled(!controller.hasPreviousPage)
            .elephantoKeyboardFocusable()
            .quickHelp("Show the previous 250 search results.")

            Text("Page \(controller.currentPageNumber) of \(controller.totalPages)")
                .font(.caption.weight(.medium))
                .foregroundStyle(ElephantoSecondaryText())

            KeyboardButton("Next 250", systemImage: "chevron.right") {
                guard resultContextIsCurrent() else { return }
                ElephantoSoundPlayer.playSelected()
                controller.showNextPage()
            }
            .elephantoNativeControlGlass()
            .disabled(!controller.hasNextPage)
            .elephantoKeyboardFocusable()
            .quickHelp("Show the next 250 search results.")
            Spacer()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var showsCenteredSearchProgress: Bool {
        controller.status == .searching ? controller.results.isEmpty : !resultContextIsCurrent()
    }

    @ViewBuilder
    private var resultContent: some View {
        if showsCenteredSearchProgress {
            ElephantoSearchProgress(tint: ElephantoReadableTint.color(.accentColor, for: colorScheme),
                titleColor: .primary, title: "Searching…", detail: "Looking in \(locationTitle).",
                marker: "global-search-pending", compact: true)
                .transition(.identity)
        } else {
            currentResultContent
        }
    }

    @ViewBuilder
    private var currentResultContent: some View {
        switch controller.status {
        case .idle:
            VStack(alignment: .leading, spacing: compactQuickActions ? 8 : 10) {
                searchIntroduction
                if !controller.results.isEmpty { resultsList }
                else { Spacer(minLength: 0) }
            }
        case .needsMoreCharacters:
            searchMessage(symbol: "text.magnifyingglass", title: "Keep typing",
                          detail: "Enter at least two characters to start searching.")
        case let .unavailable(message):
            searchMessage(symbol: "exclamationmark.triangle", title: "Search unavailable", detail: message, caution: true)
        case .fileSearchFailed, .fileSearchIncomplete:
            let severity: ElephantoInlineNoticeSeverity = controller.status == .fileSearchIncomplete ? .caution : .failure
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Label {
                        Text(controller.status == .fileSearchIncomplete ? "File search didn’t finish." : "File search couldn’t start.")
                    } icon: {
                        Image(systemName: severity.icon)
                            .foregroundStyle(severity.ink(for: colorScheme)).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    if controller.status == .fileSearchIncomplete {
                        Text(controller.results.isEmpty
                             ? "Spotlight timed out or couldn’t verify all results. Try again."
                             : "These are the results found so far. Retry to search again.")
                            .font(.caption).foregroundStyle(ElephantoSecondaryText())
                    }
                }
                Spacer(minLength: 0)
                if let retry = onRetrySearch {
                    searchRecoveryAction("Retry", symbol: "arrow.clockwise", controlLabel: "Retry file search",
                                         usesControlGlass: true) {
                        ElephantoSoundPlayer.playSelected()
                        retry()
                    }
                }
            }
            .padding(8)
            .elephantoInlineNoticeSurface(severity)
            .background(NativeLayoutMarker(controller.status == .fileSearchIncomplete
                ? "search-file-incomplete-layout" : "search-file-start-failure-layout"))
            if !controller.results.isEmpty { resultsList }
        case .noResults:
            noResults
        case .searching, .ready:
            resultsList
        }
    }

    private var searchIntroduction: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .elephantoIconHoverFeedback()
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: compactQuickActions ? 30 : 34, height: compactQuickActions ? 30 : 34)
                .background(Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08),
                            in: RoundedRectangle(cornerRadius: 9))
                .overlay(NativeLayoutMarker("search-introduction-icon").allowsHitTesting(false))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Find a file or open a page")
                    .font(.subheadline.weight(.semibold))
                Text("Type a name above, or choose an action below.")
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, compactQuickActions ? 4 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(radius: 9)
        .background(searchCardFill, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("search-introduction")
        .overlay(NativeLayoutMarker("search-introduction-layout").allowsHitTesting(false))
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ElephantoVerticalScrollView {
                LazyVStack(alignment: .leading, spacing: compactQuickActions ? 8 : 12) {
                    ForEach(ElephantoSearchResultCategory.allCases, id: \.self) { category in
                        let matches = controller.results.filter { $0.category == category }
                        if !matches.isEmpty {
                            searchSectionLabel(sectionTitle(for: category), symbol: sectionIcon(for: category))
                                .font(controller.status == .idle
                                      ? Font.system(size: 12, weight: .semibold)
                                      : category == .quickActions ? Font.headline : Font.caption.weight(.semibold))
                                .foregroundStyle(ElephantoSecondaryText())
                                .overlay(NativeLayoutMarker("search-category-heading-" + category.rawValue).allowsHitTesting(false))
                            // Mount visible rows as the user scrolls. An eager
                            // stack builds every native action on a 250-row page
                            // before the first results can be presented.
                            LazyVStack(spacing: 4) {
                                ForEach(matches) { result in
                                    resultRow(result)
                                        .id(result.id)
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: selectedResultID) { selectedID in
                guard let selectedID,
                      ElephantoSearchResultsLayout.shouldScroll(selectedID: selectedID,
                          pointerSelectionID: pointerSelectionID) else { return }
                // Pointer selection already refers to a visible row. Scrolling
                // it again moves hit targets under the cursor and retriggers hover.
                withAnimation(.none) {
                    proxy.scrollTo(selectedID, anchor: .center)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .layoutPriority(1)
    }

    private func resultRow(_ result: ElephantoSearchResult) -> some View {
        HStack(spacing: 8) {
            KeyboardButton {
                guard canUse(result) else { return }
                ElephantoSoundPlayer.playSelected()
                pointerSelectionID = result.id
                selectedResultID = result.id
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9).fill(result.category == .files
                                      ? Color(nsColor: .controlBackgroundColor)
                                      : Color.accentColor.opacity(0.11))
                        if result.category == .files {
                            // Search uses type artwork, avoiding stat and Finder
                            // icon lookups for every path during row rendering.
                            FileSystemIcon(name: result.title,
                                           isDirectory: result.fileType == "Folder", size: 25)
                        } else {
                            Image(systemName: result.systemImage).elephantoIconHoverFeedback()
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(width: result.category == .quickActions && compactQuickActions ? 30 : 34,
                           height: result.category == .quickActions && compactQuickActions ? 30 : 34)
                    VStack(alignment: .leading, spacing: 2) {
                        ElephantoSearchTyping.highlighted(result.title, query: query)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let subtitle = result.subtitle {
                            Group {
                                if result.fileURL != nil, subtitle.hasPrefix("/") {
                                    FolderPathBreadcrumbLabel(path: subtitle, title: "Search result location", searchQuery: query)
                                } else {
                                    ElephantoSearchTyping.highlighted(subtitle, query: query)
                                }
                            }
                                .font(.caption)
                                .foregroundStyle(ElephantoSecondaryText())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let detail = result.detail {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(ElephantoSecondaryText())
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .onKeyboardActivate { openResult(result) }
            .buttonStyle(.plain)
            .keyboardControlLabel("Open " + result.title)
            .elephantoKeyboardFocusable()
            .focused($focusedResultID, equals: result.id)
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    openResult(result)
                }
            )
            .quickHelp("Select \(result.title). Double-click or press Return to open.")

            if result.fileURL != nil {
                if canRestore(result) {
                    KeyboardButton { if canUse(result) { onRestore(result) } } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderless).elephantoBalancedGlass(radius: 7, surface: .control)
                    .elephantoKeyboardFocusable()
                    .quickHelp("Select this backed-up item in Restore Center")
                    .keyboardControlLabel("Restore \(result.title)")
                }
                KeyboardButton {
                    guard copyPath(result) else { return }
                    copiedResultID = result.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if copiedResultID == result.id { copiedResultID = nil }
                    }
                } label: {
                    Image(systemName: copiedResultID == result.id ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless).elephantoBalancedGlass(radius: 7, surface: .control)
                .elephantoKeyboardFocusable()
                .quickHelp("Copy path")
                .keyboardControlLabel("Copy path for \(result.title)")

                KeyboardButton { if canUse(result) { onReveal(result) } } label: {
                    Image(systemName: "binoculars.fill")
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.borderless).elephantoBalancedGlass(radius: 7, surface: .control)
                .elephantoKeyboardFocusable()
                .quickHelp("Show in Finder")
                .keyboardControlLabel("Show \(result.title) in Finder")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, result.category == .quickActions && compactQuickActions ? 4 : 6)
        .background(selectedResultID == result.id ? Color.accentColor.opacity(0.10) : searchCardFill,
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9)
            .stroke(selectedResultID == result.id ? Color.accentColor.opacity(0.24) : searchCardBorder, lineWidth: 1)
            .allowsHitTesting(false) }
        .onHover { hovering in
            if hovering && canUse(result) {
                pointerSelectionID = result.id
                selectedResultID = result.id
            }
        }
        .overlay(NativeLayoutMarker("search-result-layout-" + result.id).allowsHitTesting(false))
        .disabled(controller.status == .searching)
        .contextMenu {
            if canUse(result) {
                KeyboardButton("Open", systemImage: "arrow.turn.down.left") { openResult(result) }
                if canRestore(result) {
                    KeyboardButton("Restore from Elephanto", systemImage: "arrow.uturn.backward") {
                        if canUse(result) { onRestore(result) }
                    }
                }
                if result.fileURL != nil {
                    KeyboardButton("Show in Finder", systemImage: "binoculars") {
                        if canUse(result) { onReveal(result) }
                    }
                    KeyboardButton("Copy Path", systemImage: "doc.on.doc") { _ = copyPath(result) }
                }
            }
        }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchMessage(symbol: "magnifyingglass", title: "No results for “\(query)”",
                detail: "Nothing matched in \(locationTitle). Try a shorter name or another location.")
            HStack(spacing: 8) {
                if location.kind != .all {
                    searchRecoveryAction("Search All Locations", symbol: "globe", prominent: true) {
                        ElephantoSoundPlayer.playSelected()
                        onSearchAll()
                    }
                }
                searchRecoveryAction("Clear Search", symbol: "xmark.circle", controlLabel: "Clear no-results search") {
                    ElephantoSoundPlayer.playSelected()
                    query = ""
                    selectedResultID = nil
                }
                Spacer(minLength: 0)
            }
            if location.kind == .all || location.kind == .elephanto {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text("Looking in an archive?").font(.system(size: 12, weight: .semibold))
                    } icon: {
                        Image(systemName: "archivebox").foregroundStyle(Color.accentColor)
                            .elephantoIconHoverFeedback().accessibilityHidden(true)
                    }
                    Text("Choose a restore point in Restore to search its files. Unlock protected archives first.")
                        .font(.caption).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    searchRecoveryAction("Search Archives in Restore", symbol: "arrow.uturn.backward",
                                         controlLabel: "Search retained archives in Restore") {
                        guard resultContextIsCurrent(), controller.status == .noResults else { return }
                        onOpen(ElephantoSearchSupport.archiveRecoveryAction)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .elephantoBalancedGlass(radius: 11)
                .background(searchCardFill, in: RoundedRectangle(cornerRadius: 11))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func searchRecoveryAction(_ title: String, symbol: String, prominent: Bool = false,
                                      controlLabel: String? = nil, usesControlGlass: Bool = false,
                                      action: @escaping () -> Void) -> some View {
        KeyboardButton(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).elephantoIconHoverFeedback().accessibilityHidden(true)
                Text(title)
            }
        }
        .buttonStyle(ElephantoDialogActionStyle(prominent: prominent, usesAccentedGlass: usesControlGlass))
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(controlLabel ?? title)
        .accessibilityLabel(controlLabel ?? title)
    }

    private func searchMessage(symbol: String, title: String, detail: String, caution: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).elephantoIconHoverFeedback()
                .font(.system(size: 18))
                .foregroundStyle(caution ? ElephantoInlineNoticeSeverity.caution.ink(for: colorScheme) : Color.accentColor)
                .frame(width: 32, height: 32)
                .background((caution ? Color.orange : Color.accentColor).opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !caution {
                RoundedRectangle(cornerRadius: 11).fill(searchCardFill)
                    .overlay(ElephantoBalancedGlass(tint: .accentColor, radius: 11, surface: .row, drawsOutline: false))
            } else {
                Color.clear.elephantoInlineNoticeSurface(.caution, radius: 11)
            }
        }
    }

    private var locationTitle: String {
        switch location.kind {
        case .all: return "All Locations"
        case .elephanto: return "Elephanto"
        case .mac: return "\(userName)’s Mac"
        case .iCloud: return "iCloud"
        case .external: return location.name
        }
    }

    private func sectionTitle(for category: ElephantoSearchResultCategory) -> String {
        switch category {
        case .files: return "\(locationTitle) · \(fileFilter.summaryTitle)"
        case .elephantos: return "Elephantos"
        case .history: return "History"
        case .quickActions: return "Quick actions"
        }
    }

    private func toggle(_ type: ElephantoSearchFileType) {
        if fileFilter.types.contains(type) {
            fileFilter.types.remove(type)
        } else {
            fileFilter.types.insert(type)
        }
    }

    private func remove(_ chip: ElephantoSearchFilterChip) {
        if let type = chip.type { fileFilter.types.remove(type) }
        if let customExtension = chip.customExtension { fileFilter.customExtensions.remove(customExtension) }
    }

    private var normalizedCustomExtension: String? {
        BackupExclusionSettings.normalizedFileExtension(customExtensionDraft)
    }

    private func cancelCustomExtension() {
        customExtensionDraft = ""
        showingCustomExtension = false
    }

    private func handleSearchEscape() {
        if showingCustomExtension { cancelCustomExtension() }
        else if !query.isEmpty {
            if let onClearQuery { onClearQuery() }
            else { query = "" }
        } else { onClose() }
    }

    private func addCustomExtension() {
        guard let normalizedCustomExtension else { return }
        fileFilter.customExtensions.insert(normalizedCustomExtension)
        customExtensionDraft = ""
        showingCustomExtension = false
    }

    private func selectFirstResultIfNeeded() {
        guard !controller.results.isEmpty else {
            selectedResultID = nil
            focusedResultID = nil
            return
        }
        if !controller.results.contains(where: { $0.id == selectedResultID }) {
            pointerSelectionID = nil
            // Return in the field must not open an unchosen approximate hit.
            selectedResultID = controller.showingCloseMatches ? nil : controller.results.first?.id
        }
    }

    private func canUse(_ result: ElephantoSearchResult) -> Bool {
        resultContextIsCurrent() && controller.canUseResult(result)
    }

    private func openResult(_ result: ElephantoSearchResult) {
        guard canUse(result) else { return }
        selectedResultID = result.id
        onOpen(result)
    }

    @discardableResult
    private func copyPath(_ result: ElephantoSearchResult) -> Bool {
        guard canUse(result), let path = result.fileURL?.path else { return false }
        ElephantoSoundPlayer.playSelected()
        writeClipboard(path)
        return true
    }

    private func copyAllSearchResults() {
        guard resultContextIsCurrent() else { return }
        let text = controller.allResultsClipboardText
        guard !text.isEmpty else { return }
        ElephantoSoundPlayer.playSelected()
        writeClipboard(text)
        copiedAllResults = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedAllResults = false
        }
    }
}

