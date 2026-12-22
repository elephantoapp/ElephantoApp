import AppKit
import SwiftUI
import Combine
import QuickLook
import QuartzCore
import SystemConfiguration

/// Friendly presentation only. Scan paths and cleanup identities stay lexical.
enum StorageExplorerLocationLabel {
    static let computerName: String = {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? "This Mac"
    }()

    static func name(for url: URL, computerName: String = Self.computerName) -> String {
        if url.standardizedFileURL.path == "/" {
            let name = computerName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "This Mac" : name
        }
        return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
    }
}

enum CacheReviewBranding {
    static let assetName = "CacheReviewBroom"
    static let color = Color(red: 0.84, green: 0.62, blue: 0.20)
}

/// A long handle and flat, fanned bristles distinguish cleanup from a paintbrush.
struct CacheReviewBroomIcon: View {
    var size: CGFloat = 18
    var body: some View {
        Image(CacheReviewBranding.assetName).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
            // Asset artwork needs transform feedback; SF Symbol effects do not animate it.
            .elephantoArtworkHoverFeedback().elephantoIconEntrance()
            .background(NativeLayoutMarker("cache-review-broom-icon"))
    }
}

enum StorageCacheTab: String, CaseIterable, Identifiable {
    case explorer = "Storage Explorer"
    case cache = "Cache Review"
    var id: String { rawValue }
    var symbol: String { self == .explorer ? "chart.pie.fill" : CacheReviewBranding.assetName }
}

/// First-use introduction, before entering either workspace.
struct StorageExplorerWelcome: View {
    let scanEnabled: Bool
    let onStart: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible

    var body: some View {
        ElephantoOnboardingCard(symbol: "chart.pie", tint: .blue,
            title: "Explore storage and review cache",
            detail: "Find large files and folders with Storage Explorer. Use Cache Review to measure cache files and choose what to clear.") {
            ZStack(alignment: .bottomTrailing) {
                DashboardEmptySymbol(systemName: "folder.fill")
                    .font(.system(size: 68)).foregroundStyle(Color.blue)
                    .frame(width: 116, height: 100)
                    .background(Color.blue.opacity(scheme == .dark ? 0.13 : 0.07),
                        in: RoundedRectangle(cornerRadius: 24))
                CacheReviewBroomIcon(size: 40).padding(7)
                    .background(StorageWorkspacePalette.surface(scheme), in: Circle())
                    .offset(x: 8, y: 6)
            }
            .disabled(!scanEnabled || !workspaceIsVisible)
        } action: {
            KeyboardButton(action: onStart) {
                Label("Start Explorer", systemImage: RemindersSidebarItem.storageCache.systemImage)
                    .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8)
            }
            .buttonStyle(DashboardDetailButtonStyle(tint: ElephantoDestinationColor.primary,
                prominent: true, height: 40))
            .elephantoKeyboardFocusable()
            .modifier(StorageScanActionBorder())
            .keyboardControlLabel("Start Explorer")
            .disabled(!scanEnabled || !workspaceIsVisible)
            .background(NativeLayoutMarker("start-explorer-action"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(NativeLayoutMarker("storage-workspace-onboarding"))
    }
}

struct StorageOverviewMeasurement: Sendable {
    let root: StorageMapNode
    let complete: Bool
    var accessDeniedCount = 0
    var rootIdentity: LargeReviewTrash.Identity? = nil
}

enum StorageMapInfoSymbol {
    static func name(for node: StorageMapNode, home: URL, root: Bool = false) -> String {
        if LargestStorageFolders.lexicalRoot(URL(fileURLWithPath: node.id)).path == LargestStorageFolders.lexicalRoot(home).path { return "house.fill" }
        return root || node.isDirectory || !node.children.isEmpty ? "folder.fill" : "doc.fill"
    }
}

struct StorageOverviewInfoChip: View {
    let node: StorageMapNode
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: node.isDirectory || !node.children.isEmpty ? "folder.fill" : "doc.fill")
                .font(.system(size: 11)).foregroundStyle(tint).frame(width: 15, height: 16)
                .background(NativeLayoutMarker("storage-overview-info-icon"))
                .background(NativeLayoutMarker("storage-overview-info-symbol-" + (node.isDirectory || !node.children.isEmpty ? "folder.fill" : "doc.fill")))
            Text(node.name).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NativeLayoutMarker("storage-overview-info-name"))
            Text(ByteCountFormatter.string(fromByteCount: node.bytes, countStyle: .file))
                .font(.system(size: 9, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(tint.opacity(scheme == .dark ? 0.20 : 0.10), in: Capsule())
                .background(NativeLayoutMarker("storage-overview-info-size"))
        }.padding(.horizontal, 8).padding(.vertical, 3)
            .background(StorageWorkspacePalette.line(scheme).opacity(0.16), in: Capsule())
            .background(NativeLayoutMarker("storage-overview-info-chip"))
            .allowsHitTesting(false)
    }
}

/// The intro map is informational: hover identifies a measured sector and uses
/// preference-gated dial feedback, with no buttons, clicks, navigation or file actions.
/// A positive access probe does not prove that every subfolder was readable.
enum StorageAccessGuidance {
    static func rootFailure(fullDiskAccess: Bool?, cacheReview: Bool = false) -> String {
        if cacheReview {
            return "Access needed. Check cache folder permissions, then select Scan cache."
        }
        if fullDiskAccess == true {
            return "This folder could not be read. Check its permissions or choose another folder, then Scan."
        }
        return "Access needed. Allow folder access when macOS asks, or choose another folder. Then Scan."
    }
}

private struct StorageFullDiskAccessGrantedKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}
extension EnvironmentValues {
    var storageFullDiskAccessGranted: Bool? {
        get { self[StorageFullDiskAccessGrantedKey.self] }
        set { self[StorageFullDiskAccessGrantedKey.self] = newValue }
    }
}

struct StorageOverviewMap: View {
    let measurement: StorageOverviewMeasurement?
    let loading: Bool
    let error: String?
    let cacheReview: Bool
    var locationName = ""
    var preparationObserver: (() -> Void)? = nil
    var drawingPreparer: (@Sendable (StorageMapNode, CGSize, Double) -> StorageMapDrawing)? = nil
    var onDialFeedback: (() -> Void)? = nil
    @AppStorage(StorageMapDialSound.preferenceKey) private var mapDialSoundEnabled = true
    @AppStorage("controlSoundsEnabled") private var controlSoundsEnabled = true
    @State private var dialFeedback = StorageMapDialFeedbackState()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    @State private var drawing = StorageMapDrawing()
    @State private var pendingRoot = StorageMapNode(id: "pending", name: "", bytes: 0)
    @State private var launchFrame: StorageOverviewMeasurement?
    @State private var hovered: StorageMapNode?
    private var innerFraction: Double { cacheReview ? 0.48 : 0.42 }
    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private var suffix: String { cacheReview ? "cache" : "explorer" }
    private var currentDrawing: Bool { measurement != nil && drawing.nodeRevision == measurement?.root.revision }
    private var currentHover: StorageMapNode? { currentDrawing ? hovered : nil }
    // Keep the noninteractive partial artwork only while this same launch settles.
    private var showsLaunchTransition: Bool {
        guard !cacheReview, !loading, workspaceIsVisible, error == nil, !currentDrawing,
              let launchFrame, let identity = launchFrame.rootIdentity, let measurement else { return false }
        return drawing.nodeRevision == launchFrame.root.revision && drawing.id == measurement.root.id
            && identity == measurement.rootIdentity && launchFrame.root.mapPalette == measurement.root.mapPalette
            && drawing.totalBytes <= measurement.root.bytes
    }
    private var interactionHint: String {
        guard let measurement else { return error ?? "Reading available folders…" }
        if showsLaunchTransition { return "Partial measurement · Updating…" }
        guard currentDrawing else { return "Preparing overview…" }
        if let error { return error }
        if loading && !measurement.complete { return "Partial measurement · Updating…" }
        if loading { return "Refreshing measured overview…" }
        if measurement.root.bytes == 0 { return "No measurable contents found." }
        let prefix = measurement.complete ? "" : "Partial measurement · "
        return prefix + "Hover over a segment to see details."
    }
    private var summary: String {
        guard let measurement else { return loading ? "Loading measured overview" : error ?? "Overview not measured" }
        return "Measured overview of " + measurement.root.name + ", " + size(measurement.root.bytes)
            + (measurement.complete ? "" : ". Partial measurement")
            + (currentDrawing && error == nil && !loading && measurement.root.bytes > 0
               ? ". Hover over a segment to see details." : "")
            + (error.map { ". " + $0 } ?? "")
    }
    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                ZStack {
                    if let measurement {
                        if currentDrawing {
                            StorageMapBaseArtwork(drawing: drawing, cacheMode: cacheReview, scheme: scheme).equatable()
                                .background(NativeLayoutMarker("storage-overview-drawing-" + measurement.root.id))
                                .background(NativeLayoutMarker("storage-overview-render-revision-" + suffix + "-" + drawing.revision.uuidString))
                            if let currentHover, let path = drawing.paths[currentHover.id] {
                                StorageMapSectorHighlight(paths: [path])
                            }
                        } else if showsLaunchTransition && drawing.size == geometry.size {
                            StorageMapBaseArtwork(drawing: drawing, cacheMode: false, scheme: scheme).equatable()
                                .background(NativeLayoutMarker("storage-overview-launch-transition-" + measurement.root.id))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        } else {
                            Circle().stroke(StorageWorkspacePalette.line(scheme), lineWidth: 18).padding(28)
                                .background(NativeLayoutMarker("storage-overview-preparing-" + measurement.root.id))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        VStack(spacing: 5) {
                            Image(systemName: cacheReview ? "internaldrive" : "house").font(.system(size: 12))
                                .background(NativeLayoutMarker("storage-overview-center-symbol-" + (cacheReview ? "internaldrive" : "house")))
                            Text(cacheReview ? "Cache Review" : measurement.root.name).font(.system(size: 11, weight: .semibold))
                                .lineLimit(2).multilineTextAlignment(.center)
                        }
                        .foregroundStyle(StorageWorkspacePalette.ink(scheme))
                        .background(NativeLayoutMarker("storage-overview-center-layout-" + suffix))
                        .background(NativeLayoutMarker("storage-overview-measurement-" + measurement.root.id + "-" + String(measurement.root.bytes)))
                        .frame(width: min(geometry.size.width, geometry.size.height) * innerFraction - 8,
                            height: min(geometry.size.width, geometry.size.height) * innerFraction - 8)
                        .background(StorageWorkspacePalette.surface(scheme), in: Circle())
                        .overlay(Circle().strokeBorder(StorageWorkspacePalette.line(scheme), lineWidth: 1))
                        .allowsHitTesting(false)
                    } else {
                        if loading {
                            let diameter = min(geometry.size.width, geometry.size.height)
                            ZStack {
                                ForEach([0.97, 0.78, 0.59], id: \.self) { fraction in
                                    Circle().fill(StorageWorkspacePalette.line(scheme).opacity(0.08))
                                        .overlay(Circle().strokeBorder(StorageWorkspacePalette.line(scheme).opacity(0.55), lineWidth: 1))
                                        .frame(width: diameter * fraction, height: diameter * fraction)
                                }
                                VStack(spacing: 6) {
                                    Image(systemName: cacheReview ? "internaldrive" : "house").font(.system(size: 15))
                                    Text(cacheReview ? "Cache overview" : locationName.isEmpty ? "Folder overview" : locationName)
                                        .font(.system(size: 11, weight: .semibold)).lineLimit(2)
                                        .multilineTextAlignment(.center)
                                }
                                .foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                                .frame(width: diameter * innerFraction - 8, height: diameter * innerFraction - 8)
                                .background(StorageWorkspacePalette.surface(scheme), in: Circle())
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(NativeLayoutMarker("storage-overview-static-placeholder-" + suffix))
                            .allowsHitTesting(false).accessibilityHidden(true)
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: cacheReview ? "internaldrive" : "folder").font(.system(size: 25))
                                Text("Overview unavailable").font(.system(size: 11, weight: .medium))
                            }.foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .background { if drawing.nodeRevision == measurement?.root.revision, let measurement {
                    NativeLayoutMarker("storage-overview-ready-" + measurement.root.id)
                } }
                .background(StorageIntroHoverRegion(identifier: "storage-overview-hover-" + suffix,
                    enabled: enabled && workspaceIsVisible && currentDrawing) { point in
                    let item = point.flatMap { drawing.hit(at: $0, in: geometry.size, innerFraction: innerFraction)?.node }
                    if dialFeedback.crossed(item?.id, at: ProcessInfo.processInfo.systemUptime,
                        enabled: currentDrawing && !loading && enabled && workspaceIsVisible && mapDialSoundEnabled && controlSoundsEnabled) {
                        if let onDialFeedback { onDialFeedback() } else { StorageMapDialSound.play() }
                    }
                    if hovered?.id != item?.id { hovered = item }
                })
                .task(id: StorageMapRenderInput(node: measurement?.root ?? pendingRoot,
                    size: geometry.size, innerFraction: innerFraction)) {
                    preparationObserver?()
                    _ = dialFeedback.crossed(nil, at: ProcessInfo.processInfo.systemUptime, enabled: false)
                    hovered = nil
                    // Keep prepared paths private while access is revalidated.
                    // The body still requires an approved measurement before painting.
                    guard let measurement else { return }
                    let root = measurement.root, size = geometry.size, fraction = innerFraction
                    if drawing.nodeRevision == root.revision, drawing.size == size,
                       drawing.innerFraction == fraction { return }
                    let customPreparation = drawingPreparer
                    let prepare = Task.detached(priority: .utility) {
                        customPreparation?(root, size, fraction) ?? StorageMapDrawing(root: root, size: size, innerFraction: fraction)
                    }
                    let prepared = await withTaskCancellationHandler { await prepare.value } onCancel: { prepare.cancel() }
                    guard !Task.isCancelled else { return }
                    launchFrame = !cacheReview && loading && !measurement.complete && error == nil && workspaceIsVisible
                        ? measurement : nil
                    drawing = prepared
                }
            }.frame(height: 218)
                .background(NativeLayoutMarker("storage-overview-artwork-" + suffix))
            Group {
                if let currentHover, let segment = drawing.segments.first(where: { $0.id == currentHover.id }) {
                    StorageOverviewInfoChip(node: currentHover, tint: segment.fill(cacheMode: cacheReview, scheme: scheme))
                        .background(NativeLayoutMarker("storage-overview-highlight-" + currentHover.id))
                } else {
                    Text(interactionHint)
                        .font(.system(size: 10)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                        .lineLimit(2).multilineTextAlignment(.center)
                        .background(NativeLayoutMarker("storage-overview-interaction-hint-" + suffix))
                }
            }.frame(height: 28)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(NativeLayoutMarker("storage-overview-caption-" + suffix))

        }
        .accessibilityElement(children: .ignore).accessibilityLabel(summary)
        .accessibilityIdentifier("storage-overview-presenter-" + suffix)
        .background(NativeLayoutMarker("storage-overview-" + suffix))
        .onChange(of: workspaceIsVisible) { if !$0 { resetHover() } }
        .onChange(of: enabled) { if !$0 { resetHover() } }
        .onChange(of: loading) { if $0 { resetHover() } }
        .onChange(of: measurement == nil || error != nil || !workspaceIsVisible) { if $0 { launchFrame = nil } }
        .onDisappear { launchFrame = nil; resetHover() }
    }
    private func resetHover() {
        hovered = nil
        _ = dialFeedback.crossed(nil, at: ProcessInfo.processInfo.systemUptime, enabled: false)
    }

}

/// Resizing a tracking surface can deliver another entry at the unchanged
/// window position. A caption that just closed must wait for pointer movement.
struct CaptionHoverReentryGate {
    private var exitPoint: CGPoint?

    mutating func exited(at point: CGPoint) { exitPoint = point }
    mutating func reset() { exitPoint = nil }

    mutating func allowsEntry(at point: CGPoint) -> Bool {
        guard let exitPoint else { return true }
        guard abs(exitPoint.x - point.x) > 0.5 || abs(exitPoint.y - point.y) > 0.5 else { return false }
        reset()
        return true
    }
}

/// A tracking surface only; it cannot intercept clicks or add a keyboard stop.
struct StorageIntroHoverRegion: NSViewRepresentable {
    let identifier: String
    var enabled = true
    var slidesCaption = false
    var reportsNormalizedLocation = false
    let onMove: (CGPoint?) -> Void
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.onMove = onMove; view.slidesCaption = slidesCaption
        view.reportsNormalizedLocation = reportsNormalizedLocation; view.enabled = enabled
    }
    final class View: NSView {
        var onMove: ((CGPoint?) -> Void)?
        var slidesCaption = false
        var reportsNormalizedLocation = false
        var enabled = true { didSet {
            if oldValue != enabled { reentryGate.reset(); updateTrackingAreas() }
        } }
        private var reentryGate = CaptionHoverReentryGate()
        private var area: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard enabled, window != nil else {
                if let area { removeTrackingArea(area); self.area = nil }
                return
            }
            // inVisibleRect follows layout itself. Replacing the area during a
            // scale animation can synthesize another exit/entry under a still pointer.
            guard area == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
            addTrackingArea(area); self.area = area
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); reentryGate.reset(); updateTrackingAreas()
        }
        override func mouseMoved(with event: NSEvent) {
            guard enabled, !slidesCaption || reentryGate.allowsEntry(at: event.locationInWindow) else { return }
            let point = convert(event.locationInWindow, from: nil)
            if reportsNormalizedLocation {
                guard bounds.width > 0, bounds.height > 0 else { onMove?(nil); return }
                onMove?(CGPoint(x: (point.x - bounds.minX) / bounds.width,
                                y: (point.y - bounds.minY) / bounds.height))
            } else {
                onMove?(point)
            }
        }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) {
            if slidesCaption { reentryGate.exited(at: event.locationInWindow) }
            onMove?(nil)
        }
    }
}

/// Keep shortcuts inside the proposed width; wrap before a new location can
/// widen the surrounding Explorer. A single row retains the existing fill behavior.
struct StorageQuickLocationsLayout: Layout {
    var spacing: CGFloat = 4
    private let rowSpacing: CGFloat = 6
    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }
    private func rows(_ sizes: [CGSize], width: CGFloat) -> [Row] {
        var rows: [Row] = [], row = Row()
        for index in sizes.indices {
            let itemWidth = min(width, sizes[index].width)
            let gap = row.indices.isEmpty ? 0 : spacing
            if !row.indices.isEmpty && row.width + gap + itemWidth > width {
                rows.append(row); row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + itemWidth
            row.height = max(row.height, sizes[index].height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
    // Intrinsic chip sizes are independent of the proposed row width.
    // Layout refreshes the cache whenever its subviews change.
    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) -> CGSize {
        let natural = sizes.reduce(CGFloat.zero) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let width = max(1, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural)
        let lines = rows(sizes, width: width)
        return CGSize(width: width, height: lines.reduce(CGFloat.zero) { $0 + $1.height }
            + rowSpacing * CGFloat(max(0, lines.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) {
        let lines = rows(sizes, width: max(1, bounds.width))
        var y = bounds.minY
        for line in lines {
            let extra = lines.count == 1 ? max(0, bounds.width - line.width) / CGFloat(max(1, line.indices.count - 1)) : 0
            var x = bounds.minX
            for index in line.indices {
                let width = min(bounds.width, sizes[index].width + (index == 0 ? 0 : extra))
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading,
                    proposal: ProposedViewSize(width: width, height: sizes[index].height))
                x += width + spacing
            }
            y += line.height + rowSpacing
        }
    }
}

/// Keep the original six home shortcuts in their current first-page slots.
/// Additional locations follow in the same physical horizontal scroll document.
struct StorageQuickLocationRailLayout: Layout {
    let viewportWidth: CGFloat
    let firstPageCount = 6 // the heading is fixed outside the scroll document

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }
    private func widths(_ sizes: [CGSize]) -> [CGFloat] {
        let first = sizes.prefix(firstPageCount)
        let extra = max(0, viewportWidth - first.reduce(0) { $0 + $1.width })
            / CGFloat(max(1, first.count))
        return sizes.enumerated().map { index, size in
            size.width + (index < firstPageCount ? extra : 0)
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) -> CGSize {
        CGSize(width: widths(sizes).reduce(0, +), height: sizes.map(\.height).max() ?? 34)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache sizes: inout [CGSize]) {
        var x = bounds.minX
        for (index, width) in widths(sizes).enumerated() {
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: sizes[index].height))
            x += width
        }
    }
}

enum StorageQuickLocationOrder {
    static let preferenceKey = "storageQuickLocationOrder"
    static var defaults: [StorageExplorerQuickLocation] {
        StorageExplorerQuickLocation.initialShortcuts + [.mailAttachments]
    }
    static func items(saved: String) -> [StorageExplorerQuickLocation] {
        var result: [StorageExplorerQuickLocation] = []
        for raw in saved.split(separator: ",") {
            guard let item = StorageExplorerQuickLocation(rawValue: String(raw)),
                  defaults.contains(item), !result.contains(item) else { continue }
            result.append(item)
        }
        result.append(contentsOf: defaults.filter { !result.contains($0) })
        return result
    }
    static func saved(_ items: [StorageExplorerQuickLocation]) -> String {
        items.map(\.rawValue).joined(separator: ",")
    }
    static func moving(_ item: StorageExplorerQuickLocation, to destination: StorageExplorerQuickLocation,
                       in items: [StorageExplorerQuickLocation]) -> [StorageExplorerQuickLocation] {
        guard item != destination, items.contains(item), let index = items.firstIndex(of: destination) else { return items }
        var result = items.filter { $0 != item }
        result.insert(item, at: index)
        return result
    }
}

/// Like sidebar arrangement, only a secondary click enters arrange mode.
/// Ordinary button clicks and horizontal trackpad scroll remain native.
private struct StorageQuickLocationArrangeClick: NSViewRepresentable {
    let title: String
    let enabled: Bool
    let arrange: () -> Void
    final class Target: NSView {
        var enabled = false
        var arrange: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard enabled, let event = NSApp.currentEvent,
                  event.type == .rightMouseDown ||
                    (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { arrange?() }
        override func mouseDown(with event: NSEvent) { arrange?() }
        override func isAccessibilityElement() -> Bool { false }
    }
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) {
        target.identifier = NSUserInterfaceItemIdentifier("storage-quick-arrange-" + title)
        target.enabled = enabled; target.arrange = arrange
    }
}

/// Scope-local dismissal: no global input monitoring, and outside clicks keep
/// their original destination. Escape finishes only this visible arrangement.
enum StorageQuickLocationDragRouting {
    static func slot(at x: CGFloat, centers: [CGFloat]) -> Int? {
        guard x.isFinite else { return nil }
        return centers.indices.min { abs(centers[$0] - x) < abs(centers[$1] - x) }
    }
    static func edgeStep(x: CGFloat, width: CGFloat) -> CGFloat {
        guard x.isFinite, width.isFinite, width > 0 else { return 0 }
        let edge = min(32, width / 3)
        let leading = max(0, min(1, (edge - x) / edge))
        let trailing = max(0, min(1, (x - (width - edge)) / edge))
        return 18 * (trailing - leading)
    }
    static func boundedCenter(_ proposed: CGFloat, viewport: CGRect, paintedWidth: CGFloat) -> CGFloat {
        let half = min(max(0, paintedWidth) / 2, viewport.width / 2)
        guard proposed.isFinite else { return viewport.midX }
        return min(viewport.maxX - half, max(viewport.minX + half, proposed))
    }
}

private struct StorageQuickLocationArrangementDismiss: NSViewRepresentable {
    let finish: () -> Void
    let select: (StorageExplorerQuickLocation) -> Void
    let move: (StorageExplorerQuickLocation, CGFloat, CGFloat, Int?) -> Void
    let drop: () -> Void
    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier("explorer-quick-locations-arranging")
        view.finish = finish; view.select = select; view.move = move; view.drop = drop
    }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.stop() }
    final class Observer: NSView {
        var finish: (() -> Void)?
        var select: ((StorageExplorerQuickLocation) -> Void)?
        var move: ((StorageExplorerQuickLocation, CGFloat, CGFloat, Int?) -> Void)?
        var drop: (() -> Void)?
        private var monitor: Any?
        private var timer: Timer?
        private weak var scroll: NSScrollView?
        private var choice: StorageExplorerQuickLocation?
        private var start: NSPoint?
        private var pointer: NSPoint?
        private var centers: [CGFloat] = []
        private var grabOffset: CGFloat = 0
        private var faceWidth: CGFloat = 0
        private var lastSlot: Int?
        private var isDragging = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        private func targets(in root: NSView) -> [StorageQuickLocationArrangeClick.Target] {
            let own = (root as? StorageQuickLocationArrangeClick.Target).map { [$0] } ?? []
            return own + root.subviews.flatMap { targets(in: $0) }
        }
        private func item(_ target: StorageQuickLocationArrangeClick.Target) -> StorageExplorerQuickLocation? {
            guard let name = target.identifier?.rawValue,
                  name.hasPrefix("storage-quick-arrange-") else { return nil }
            return StorageExplorerQuickLocation(rawValue: String(name.dropFirst("storage-quick-arrange-".count)))
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor, self.bounds.width > 0, self.bounds.height > 0
                else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return event }
                    self.endDrag(); self.finish?()
                    return nil
                }
                let inside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                    if !inside { self.endDrag(); self.finish?() }
                    return event
                }
                switch event.type {
                case .leftMouseDown:
                    guard inside else { self.endDrag(); self.finish?(); return event }
                    return self.beginDrag(event.locationInWindow) ? nil : event
                case .leftMouseDragged:
                    guard self.choice != nil else { return event }
                    self.pointer = event.locationInWindow
                    if !self.isDragging, let start = self.start,
                       hypot(start.x - event.locationInWindow.x, start.y - event.locationInWindow.y) >= 3 {
                        self.isDragging = true
                        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                            MainActor.assumeIsolated { self?.tick(allowScroll: true) }
                        }
                        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
                    }
                    if self.isDragging { self.tick(allowScroll: false) }
                    return nil
                case .leftMouseUp:
                    guard self.choice != nil else { return event }
                    self.pointer = event.locationInWindow
                    if self.isDragging { self.tick(allowScroll: false) }
                    self.endDrag(); return nil
                default: return event
                }
            }
        }
        private func beginDrag(_ point: NSPoint) -> Bool {
            guard let content = window?.contentView,
                  let target = targets(in: content).first(where: { target in
                      guard target.enabled, !target.isHiddenOrHasHiddenAncestor,
                            let clip = target.enclosingScrollView?.contentView else { return false }
                      return target.convert(target.bounds, to: nil).contains(point)
                          && clip.convert(clip.bounds, to: nil).contains(point)
                  }), let picked = item(target), let scroll = target.enclosingScrollView,
                  let document = scroll.documentView else { return false }
            let all = targets(in: document).filter { item($0) != nil }
            let initial = all.map { $0.convert($0.bounds, to: document).midX }.sorted()
            guard initial.count == StorageQuickLocationOrder.defaults.count else { return false }
            self.endDrag(); self.scroll = scroll; choice = picked
            start = point; pointer = point; centers = initial
            let pickedRect = target.convert(target.bounds, to: nil)
            grabOffset = point.x - pickedRect.midX
            // The physical slot reserves 6pt at each horizontal edge.
            // Retain the original face width throughout this held drag.
            faceWidth = max(1, pickedRect.width - 12)
            lastSlot = StorageQuickLocationDragRouting.slot(at: document.convert(point, from: nil).x, centers: centers)
            select?(picked)
            return true
        }
        private func tick(allowScroll: Bool) {
            guard isDragging, let pointer, let choice, let scroll, let document = scroll.documentView,
                  !isHiddenOrHasHiddenAncestor else { return }
            if window?.isKeyWindow == true, NSApp.isActive { NSCursor.closedHand.set() }
            let clip = scroll.contentView
            if allowScroll {
                let location = clip.convert(pointer, from: nil)
                // Scroll only the horizontal document, even when the mouse is
                // held still at the trailing or leading edge.
                let step = StorageQuickLocationDragRouting.edgeStep(x: location.x - clip.bounds.minX, width: clip.bounds.width)
                let lower = document.bounds.minX
                let upper = max(lower, document.bounds.maxX - clip.bounds.width)
                let previous = clip.bounds.origin
                let next = min(upper, max(lower, previous.x + step))
                if abs(next - previous.x) > 0.01 {
                    clip.scroll(to: NSPoint(x: next, y: previous.y))
                    scroll.reflectScrolledClipView(clip)
                }
            }
            let docX = document.convert(pointer, from: nil).x
            let slot = StorageQuickLocationDragRouting.slot(at: docX, centers: centers)
            let nextSlot = slot == lastSlot ? nil : slot
            guard targets(in: document).contains(where: { item($0) == choice }) else { return }
            // Fixed viewport coordinate, never relative to the moving slot.
            // Neither the reorder animation nor scrolling moves this face twice.
            let visibleRect = clip.convert(clip.bounds, to: nil)
            let center = StorageQuickLocationDragRouting.boundedCenter(pointer.x - grabOffset,
                viewport: visibleRect, paintedWidth: faceWidth * 1.10)
            if let slot { lastSlot = slot }
            move?(choice, center - visibleRect.minX, faceWidth, nextSlot)
        }
        private func endDrag() {
            timer?.invalidate(); timer = nil
            if isDragging, window?.isKeyWindow == true, NSApp.isActive,
               NSCursor.current === NSCursor.closedHand {
                if let pointer, let clip = scroll?.contentView,
                   clip.convert(clip.bounds, to: nil).contains(pointer) {
                    NSCursor.pointingHand.set()
                } else { NSCursor.arrow.set() }
            }
            if choice != nil { drop?() }
            scroll = nil; choice = nil; start = nil; pointer = nil
            centers = []; lastSlot = nil; grabOffset = 0; faceWidth = 0; isDragging = false
        }
        func stop() {
            endDrag()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// A dial tick belongs to a real slot transition, never to raw mouse motion.
@MainActor enum StorageQuickLocationDragDial {
    static func moved(_ feedback: StorageMapDialFeedbackState, from: Int, to: Int,
                      at time: TimeInterval, enabled: Bool) -> Bool {
        guard from != to else { return false }
        _ = feedback.crossed(String(from), at: time, enabled: false)
        return feedback.crossed(String(to), at: time, enabled: enabled)
    }
}

/// Native scrolling reveals the overflow without changing preferences. Only
/// an explicit arrangement gesture or action mutates the saved order.
struct StorageQuickLocationsRail: View {
    let selected: (StorageExplorerQuickLocation) -> Bool
    let available: (StorageExplorerQuickLocation) -> Bool
    let help: (StorageExplorerQuickLocation) -> String
    var interactionEnabled: Bool
    let activate: (StorageExplorerQuickLocation) -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage(StorageQuickLocationOrder.preferenceKey) private var savedOrder = ""
    @AppStorage(StorageMapDialSound.preferenceKey) private var mapDialSoundEnabled = true
    @AppStorage("controlSoundsEnabled") private var controlSoundsEnabled = true
    @State private var dragDialFeedback = StorageMapDialFeedbackState()
    @State private var arranging = false
    @State private var selection: StorageExplorerQuickLocation?
    @State private var draggingChoice: StorageExplorerQuickLocation?
    @State private var dragCenterX: CGFloat = 0
    @State private var dragFaceWidth: CGFloat = 0
    @State private var draftOrder: [StorageExplorerQuickLocation]?
    private var motion = ElephantoMotion()
    private var items: [StorageExplorerQuickLocation] {
        draftOrder ?? StorageQuickLocationOrder.items(saved: savedOrder)
    }

    private var heading: some View {
        Label {
            Text("Quick Locations").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StorageWorkspacePalette.ink(scheme))
        } icon: {
            Image(systemName: "location").foregroundStyle(ElephantoReadableTint(.blue))
                .background(NativeLayoutMarker("explorer-home-quick-locations-icon"))
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.trailing, 4).accessibilityHidden(true)
        .background(NativeLayoutMarker("explorer-home-quick-locations-label"))
    }

    private func begin(_ item: StorageExplorerQuickLocation) {
        guard interactionEnabled else { return }
        draftOrder = StorageQuickLocationOrder.items(saved: savedOrder)
        selection = item; arranging = true
        NotificationCenter.default.post(name: .elephantoDismissQuickHelp, object: nil)
    }
    private func persistDraft() {
        guard let draftOrder,
              draftOrder != StorageQuickLocationOrder.items(saved: savedOrder) else { return }
        savedOrder = StorageQuickLocationOrder.saved(draftOrder)
    }
    private func finishDrag() {
        persistDraft()
        // A held drag is over: the blue selected face belongs only to the
        // active drag, not the resting pill. A deliberate keyboard selection
        // can still be made and remains usable in arrangement mode.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if draggingChoice != nil { selection = nil }
            draggingChoice = nil; dragCenterX = 0; dragFaceWidth = 0
        }
    }
    private func finish() {
        finishDrag(); arranging = false; selection = nil; draftOrder = nil
    }
    private func move(_ item: StorageExplorerQuickLocation, to target: StorageExplorerQuickLocation) {
        guard arranging, interactionEnabled else { return }
        let current = items
        let updated = StorageQuickLocationOrder.moving(item, to: target, in: current)
        guard updated != current else { return }
        if draggingChoice == item, let from = current.firstIndex(of: item),
           let to = updated.firstIndex(of: item),
           StorageQuickLocationDragDial.moved(dragDialFeedback, from: from, to: to,
               at: ProcessInfo.processInfo.systemUptime,
               enabled: mapDialSoundEnabled && controlSoundsEnabled) {
            StorageMapDialSound.play()
        }
        // Only animate the discrete slot change. Pointer paint still tracks
        // every native event, and preferences are written once on drop.
        withAnimation(motion.enabled ? .easeOut(duration: 0.12) : nil) { draftOrder = updated }
        if draggingChoice == nil { persistDraft() }
    }
    private func moveSelection(_ delta: Int) {
        guard let selection, let index = items.firstIndex(of: selection),
              items.indices.contains(index + delta) else { return }
        move(selection, to: items[index + delta])
    }
    private func chip(_ choice: StorageExplorerQuickLocation) -> some View {
        StorageQuickLocationChip(title: choice.rawValue,
            selected: arranging ? selection == choice : selected(choice),
            symbol: choice.symbol, fillsAvailableWidth: true,
            arrangementPhase: arranging ? Double(StorageQuickLocationOrder.defaults.firstIndex(of: choice) ?? 0) * 0.65 : nil,
            arrangementDragging: draggingChoice == choice) {
            guard interactionEnabled else { return }
            if arranging { selection = choice }
            else if available(choice) { activate(choice) }
        }
        // Moving pills must never repeatedly open and dismiss Quick Help.
        .quickHelp(arranging ? "" : help(choice))
        .disabled(!interactionEnabled || (!arranging && !available(choice)))
        .overlay { StorageQuickLocationArrangeClick(title: choice.rawValue, enabled: interactionEnabled) {
            if arranging { finish() } else { begin(choice) }
        } }
        .accessibilityHint(arranging ? "Drag or use Left and Right to change the order. Escape finishes." : "Swipe left for more locations. Right-click to arrange.")
        .accessibilityAction(named: Text(arranging ? "Finish arranging Quick Locations" : "Arrange Quick Locations")) {
            if arranging { finish() } else { begin(choice) }
        }
        .accessibilityActions {
            if arranging {
                Button("Move Earlier") { selection = choice; moveSelection(-1) }
                Button("Move Later") { selection = choice; moveSelection(1) }
            }
        }
        .onMoveCommand { direction in
            guard arranging else { return }
            selection = choice
            if direction == .left { moveSelection(-1) }
            else if direction == .right { moveSelection(1) }
        }
        .zIndex(draggingChoice == choice ? 1 : 0)
        .transaction { if draggingChoice == choice { $0.animation = nil } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                heading.fixedSize(horizontal: true, vertical: false)
                GeometryReader { geometry in
                    ScrollView(.horizontal, showsIndicators: false) {
                        StorageQuickLocationRailLayout(viewportWidth: geometry.size.width) {
                            ForEach(items) { choice in chip(choice) }
                        }
                        .background(NativeLayoutMarker("explorer-home-quick-locations-row"))
                    }
                    .overlay(alignment: .topLeading) {
                        // Keep a real native slot in the row; paint the held
                        // pill exactly once in a separate viewport layer.
                        if let choice = draggingChoice, dragFaceWidth > 0 {
                            let scale = StorageQuickLocationDragPose.scale(dragging: true, motionEnabled: motion.enabled)
                            let lift = StorageQuickLocationDragPose.lift(dragging: true, motionEnabled: motion.enabled)
                            let paintedWidth = dragFaceWidth * scale
                            let center = StorageQuickLocationDragRouting.boundedCenter(dragCenterX,
                                viewport: CGRect(origin: .zero, size: geometry.size), paintedWidth: paintedWidth)
                            StorageQuickLocationChipFace(title: choice.rawValue, selected: true,
                                symbol: choice.symbol, fillsAvailableWidth: true, highlighted: false, showsMarkers: false)
                                .frame(width: dragFaceWidth, height: 28)
                                .scaleEffect(scale)
                                .frame(width: paintedWidth, height: 28 * scale)
                                .background(NativeLayoutMarker("storage-quick-chip-dragging-" + choice.rawValue))
                                .position(x: center, y: geometry.size.height / 2 - lift)
                                .allowsHitTesting(false).accessibilityHidden(true)
                                .transaction { $0.animation = nil }
                        }
                    }
                }
                .frame(height: 34)
                .clipped()
                .background(NativeLayoutMarker("explorer-home-quick-locations-viewport"))
            }
            .frame(height: 34)
        }
        .background {
            if arranging {
                StorageQuickLocationArrangementDismiss(finish: { finish() }, select: { selection = $0 },
                    move: { choice, center, width, slot in
                        guard arranging, interactionEnabled else { return }
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            if draggingChoice != choice { draggingChoice = choice }
                            if dragCenterX != center { dragCenterX = center }
                            if dragFaceWidth != width { dragFaceWidth = width }
                        }
                        if let slot, items.indices.contains(slot), items[slot] != choice {
                            move(choice, to: items[slot])
                        }
                    }, drop: { finishDrag() })
            }
        }
        .onExitCommand { if arranging { finish() } }
        .onChange(of: interactionEnabled) { if !$0 { finish() } }
        .onDisappear { finish() }
    }
}

/// iPhone-style arrangement cues animate only paint, with no moving hit targets.
struct StorageQuickLocationWiggle: ViewModifier {
    let active: Bool
    let phase: Double
    static func angle(elapsed: TimeInterval, phase: Double, enabled: Bool) -> Double {
        guard enabled, elapsed.isFinite, phase.isFinite else { return 0 }
        return 1.25 * sin(elapsed * 2 * .pi / 0.34 + phase)
    }
    func body(content: Content) -> some View {
        // One stable view identity even when the dragged item stops wiggling.
        // Pausing instead of swapping the content avoids a glass re-render.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { timeline in
            content.rotationEffect(.degrees(Self.angle(
                elapsed: timeline.date.timeIntervalSinceReferenceDate, phase: phase, enabled: active)))
        }
    }
}

/// The 28-point painted pill has a 34-point reserved rail. A 10% lift pose
/// fits that space without changing slot, scroll, hit or drag geometry.
enum StorageQuickLocationDragPose {
    static func scale(dragging: Bool, motionEnabled: Bool) -> CGFloat {
        dragging && motionEnabled ? 1.10 : 1
    }
    static func lift(dragging: Bool, motionEnabled: Bool) -> CGFloat {
        dragging && motionEnabled ? 1.25 : 0
    }
}

/// A single clipped highlight over a compact control. No repeating shimmer,
/// no effect on sizes or hit testing, and no native wash beneath the glow.
struct ElephantoCompactHoverGlow: ViewModifier {
    let active: Bool
    let tint: Color
    let radius: CGFloat
    let marker: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()

    func body(content: Content) -> some View {
        content.overlay {
            if active && enabled {
                Group {
                    if radius == .infinity { paint(Capsule()) }
                    else { paint(RoundedRectangle(cornerRadius: radius)) }
                }
                .background(NativeLayoutMarker(marker))
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .animation(motion.feedback, value: active && enabled)
    }

    private func paint<S: InsettableShape>(_ shape: S) -> some View {
        shape.fill(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.13 : 0.17),
            tint.opacity(0.09), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(tint, lineWidth: 1))
    }
}

/// Use the existing native hover owner for compact labels and styles.
struct ElephantoNativeCompactHoverGlow: ViewModifier {
    let tint: Color
    let radius: CGFloat
    let marker: String
    @Environment(\.elephantoControlHover) private var hover

    func body(content: Content) -> some View {
        content.modifier(ElephantoCompactHoverGlow(active: hover?.hovered == true,
            tint: tint, radius: radius, marker: marker))
    }
}

/// Shared graphic without an action, hover registration or additional native target.
private struct StorageQuickLocationChipFace: View {
    let title: String
    let selected: Bool
    let symbol: String?
    let fillsAvailableWidth: Bool
    let highlighted: Bool
    var showsMarkers = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    var body: some View {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).accessibilityHidden(true)
                        .background { if showsMarkers { NativeLayoutMarker("storage-quick-chip-icon-" + title) } }
                }
                Text(title)
            }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(accentTheme == .lime ? (selected ? accentTheme.onFill(for: scheme) : accentTheme.foreground(for: scheme)) : selected ? Color.white : highlighted
                    ? (scheme == .dark ? Color(red: 0.63, green: 0.78, blue: 1) : Color(red: 0.06, green: 0.30, blue: 0.65))
                    : StorageWorkspacePalette.ink(scheme))
                .padding(.horizontal, 8).frame(height: 28)
                .frame(maxWidth: fillsAvailableWidth ? .infinity : nil)
                .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 14)
                .background(accentTheme == .lime ? (selected ? accentTheme.fill(for: scheme) : highlighted ? accentTheme.subtleSurface(for: scheme) : Color.clear) : selected ? (highlighted ? Color(red: 0.10, green: 0.37, blue: 0.76) : Color(red: 0.06, green: 0.30, blue: 0.65))
                    : highlighted ? Color.blue.opacity(scheme == .dark ? 0.24 : 0.14) : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(StorageWorkspacePalette.line(scheme), lineWidth: 1))
                .modifier(ElephantoCompactHoverGlow(active: highlighted && showsMarkers,
                    tint: selected ? accentTheme.filledHoverBorder(for: scheme) : StorageWorkspacePalette.explorerAccent(accentTheme, scheme),
                    radius: 14,
                    marker: "storage-quick-chip-glow-" + title))
                .background { if showsMarkers { NativeLayoutMarker("storage-quick-chip-painted-" + title) } }
    }
}

/// Hover changes only the painted chip; reserved space keeps the row still.
struct StorageQuickLocationChip: View {
    let title: String
    let selected: Bool
    var symbol: String? = nil
    var fillsAvailableWidth = false
    var arrangementPhase: Double? = nil
    var arrangementDragging = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    private var motion = ElephantoMotion()
    @State private var hovered = false
    private var highlighted: Bool { hovered && enabled && workspaceIsVisible && arrangementPhase == nil }
    var body: some View {
        KeyboardButton(action: action) {
            StorageQuickLocationChipFace(title: title, selected: selected,
                symbol: symbol, fillsAvailableWidth: fillsAvailableWidth, highlighted: highlighted)
                .modifier(StorageQuickLocationWiggle(active: arrangementPhase != nil && !arrangementDragging &&
                    enabled && workspaceIsVisible && motion.enabled, phase: arrangementPhase ?? 0))
                .opacity(arrangementDragging ? 0 : 1)
                .animation(nil, value: arrangementDragging)
        }
        .customHoverMotion()
        // KeyboardButton.customHoverHighlight(true) disables the native wash.
        // Never re-enable that second paint layer in arrangement mode.
        .customHoverHighlight()
        .maintainsHandCursorOnHover()
        .buttonStyle(.plain).elephantoClickableShape(cornerRadius: 14)
        .keyboardControlLabel("Scan " + title + " in Storage Explorer")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .scaleEffect(highlighted && motion.enabled && arrangementPhase == nil ? 1.08 : 1)
        .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: highlighted)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(StorageIntroHoverRegion(identifier: "storage-quick-chip-hover-" + title,
            enabled: enabled && workspaceIsVisible && arrangementPhase == nil) { hovered = $0 != nil })
        .background(NativeLayoutMarker("storage-quick-chip-slot-" + title))
        .background { if highlighted { NativeLayoutMarker("storage-quick-chip-highlight-" + title) } }
        .background {
            if selected && arrangementPhase != nil { NativeLayoutMarker("storage-quick-chip-arranged-selected-" + title) }
        }
        .background(NativeLayoutMarker("storage-quick-chip-scale-" + title + (highlighted && motion.enabled ? "-grown" : "-rest")))
        // The disabled hover region does not deliver an exit on every
        // arrangement transition. Never resurrect a stale pre-drag hover.
        .onChange(of: arrangementPhase != nil) { _ in hovered = false }
        .onChange(of: workspaceIsVisible) { if !$0 { hovered = false } }
        .onChange(of: enabled) { if !$0 { hovered = false } }
        .onDisappear { hovered = false }
    }
}

/// Context, not an action: feedback never introduces a click or keyboard target.
private struct StorageIntroContextChip: View {
    let title: String
    let icon: String
    let description: String
    let cacheReview: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    @State private var hovered = false
    private var motion = ElephantoMotion()
    private var highlighted: Bool { hovered && enabled && visible }
    private var moves: Bool { highlighted && motion.enabled }
    private var tint: Color { cacheReview ? CacheReviewBranding.color : .blue }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .rotationEffect(.degrees(moves ? (cacheReview ? 5 : -5) : 0))
                .scaleEffect(moves ? 1.12 : 1)
                .accessibilityHidden(true)
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(ElephantoReadableTint(tint))
        .padding(.horizontal, 9).padding(.vertical, 6)
        .elephantoBalancedGlass(tint: tint, radius: 14)
        .background(tint.opacity(highlighted ? (scheme == .dark ? 0.22 : 0.13)
            : (scheme == .dark ? 0.14 : 0.08)), in: Capsule())
        .scaleEffect(moves ? 1.025 : 1)
        .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: highlighted)
        .padding(2)
        .frame(maxWidth: 180, alignment: .leading)
        .background(StorageIntroHoverRegion(identifier: "storage-context-chip-hover-" + (cacheReview ? "cache" : "explorer"),
            enabled: enabled && visible) { hovered = $0 != nil })
        .background { if highlighted { NativeLayoutMarker("storage-context-chip-highlight-" + (cacheReview ? "cache" : "explorer")) } }
        .background(NativeLayoutMarker("storage-context-chip-motion-" + (cacheReview ? "cache" : "explorer") + (moves ? "-moving" : "-rest")))
        .accessibilityElement(children: .ignore).accessibilityLabel(description)
        .quickHelp(description)
        .onChange(of: visible) { if !$0 { hovered = false } }
        .onChange(of: enabled) { if !$0 { hovered = false } }
        .onDisappear { hovered = false }
    }
}

private struct StorageIntroFeatureGlyph: View {
    let icon: String
    let visible: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @State private var trigger = 0
    private var motion = ElephantoMotion()
    private var animates: Bool { visible && motion.enabled }

    @ViewBuilder private var glyph: some View {
        if icon == "chart.bar", animates, #available(macOS 14, *) {
            Image(systemName: icon).symbolEffect(.bounce, value: trigger)
                .elephantoArtworkHoverFeedback()
        } else {
            Image(systemName: icon)
                .rotationEffect(.degrees(icon == StorageReviewKind.duplicates.systemImage && animates && hovered ? -4 : 0))
                .animation(motion.feedback, value: animates && hovered)
                .elephantoArtworkHoverFeedback()
        }
    }

    var body: some View {
        glyph
            .environment(\.elephantoParentIconHovered, hovered && visible)
            .elephantoIconEntrance()
            .disabled(!visible)
            .background(StorageIntroHoverRegion(identifier: "storage-intro-feature-hover-region-" + icon,
                enabled: enabled && visible) { point in
                let inside = point != nil && enabled && visible
                if inside && !hovered && animates { trigger &+= 1 }
                hovered = inside
            })
            .background(NativeLayoutMarker("storage-intro-feature-glyph-" + icon))
            .background(NativeLayoutMarker("storage-intro-feature-motion-" + icon + (animates ? "-enabled" : "-disabled")))
            .background { if hovered { NativeLayoutMarker("storage-intro-feature-hovered-" + icon) } }
            .onChange(of: visible) { if !$0 { hovered = false } }
            .onChange(of: enabled) { if !$0 { hovered = false } }
            .onChange(of: motion.enabled) { if !$0 { hovered = false } }
            .onDisappear { hovered = false }
    }
}

enum StorageExplorerHomeShortcut {
    case largestFiles, duplicates

    var kind: StorageReviewKind { self == .largestFiles ? .files : .duplicates }
    var minimumBytes: Int64 { self == .largestFiles ? ExplorerLargeFilePreferences.minimumBytes : 0 }
    var controlLabel: String {
        self == .largestFiles ? "Scan Home for largest files" : "Scan Home for duplicates"
    }
}

private struct OpenLargeFilesExclusionSettingsKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var openLargeFilesExclusionSettings: (@MainActor () -> Void)? {
        get { self[OpenLargeFilesExclusionSettingsKey.self] }
        set { self[OpenLargeFilesExclusionSettingsKey.self] = newValue }
    }
}

/// Intro layout stays visible while its real overview loads; Scan opens details.
struct StorageWorkspaceScanStart: View {
    let scanEnabled: Bool
    let onScan: () -> Void
    var onHomeShortcut: ((StorageExplorerHomeShortcut) -> Void)? = nil
    var onOpenApplications: (() -> Void)? = nil
    var applicationsAvailable = true
    var cacheReview = false
    var locationName = ""
    var overview: StorageOverviewMeasurement? = nil
    var overviewLoading = false
    var overviewError: String? = nil
    var largeFilesBlockingExclusion: String? = nil
    @Environment(\.openLargeFilesExclusionSettings) private var openLargeFilesExclusionSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width >= 700 && geometry.size.height < 500
            ElephantoPageScrollView {
                VStack(spacing: compact ? 8 : 16) {
                    if cacheReview { cacheHero(wide: geometry.size.width >= 700, compact: compact) }
                    else { explorerHero(wide: geometry.size.width >= 700, compact: compact) }
                    if geometry.size.width >= 700 {
                        HStack(alignment: .top, spacing: 12) { featureCards }
                    } else {
                        VStack(spacing: 12) { featureCards }
                    }
                }
                .padding(.bottom, compact ? 2 : 4)
                .frame(width: geometry.size.width, alignment: .topLeading)
                .background(NativeLayoutMarker("storage-workspace-start-content").allowsHitTesting(false))
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            // Match the measured workspace: the native scrollbar uses the
            // outer lane, while the intro cards keep the header's width.
            .modifier(StorageWorkspacePageScrollViewport())
        }
        .background(NativeLayoutMarker(cacheReview ? "cache-review-welcome-layout" : "storage-explorer-welcome-layout"))
    }

    private var pendingMap: some View {
        StorageOverviewMap(measurement: overview, loading: overviewLoading,
            error: overviewError, cacheReview: cacheReview, locationName: locationName)
    }

    private func cacheHero(wide: Bool, compact: Bool) -> some View {
        Group {
            if wide {
                HStack(alignment: .center, spacing: 24) {
                    cacheCopy(compact: compact).frame(maxWidth: .infinity, alignment: .leading)
                    pendingMap.frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    cacheCopy(compact: compact)
                    pendingMap
                }
            }
        }
        .padding(.horizontal, 28).padding(.vertical, compact ? 8 : 28)
        .frame(maxWidth: .infinity, minHeight: compact ? 0 : 300)
        .modifier(StorageWorkspacePanel(radius: 16))
        .overlay(NativeLayoutMarker("cache-scan-start-hero").allowsHitTesting(false))
    }

    private func cacheCopy(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 18) {
            Text("CACHE SCAN").font(.system(size: 10, weight: .semibold)).tracking(1)
                .foregroundStyle(ElephantoReadableTint(CacheReviewBranding.color))
            Text("Find the cache files you can clear")
                .font(.system(size: 29, weight: .bold))
                .foregroundStyle(StorageWorkspacePalette.ink(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Text("Measure cache files on your Mac, then review what you can clear. You decide what goes.")
                .font(.system(size: 13)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { scanAction; cacheScope }
                VStack(alignment: .leading, spacing: 8) { scanAction; cacheScope }
            }
            safetyNote
        }
    }

    private var cacheScope: some View {
        contextChip("All Locations", icon: "square.grid.2x2", description: "Scan scope: All Locations")
    }

    private func explorerHero(wide: Bool, compact: Bool) -> some View {
        Group {
            if wide {
                HStack(alignment: .center, spacing: 20) {
                    explorerCopy(compact: compact).frame(maxWidth: .infinity, alignment: .leading)
                    pendingMap.frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    explorerCopy(compact: compact)
                    pendingMap
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, compact ? 8 : 20)
        .frame(maxWidth: .infinity, minHeight: compact ? 0 : 240)
        .modifier(StorageWorkspacePanel(radius: 16))
        .overlay(NativeLayoutMarker("explorer-scan-start-hero").allowsHitTesting(false))
    }

    private func explorerCopy(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 14) {
            Text("STORAGE SCAN").font(.system(size: 10, weight: .semibold)).tracking(1)
                .foregroundStyle(ElephantoReadableTint(.blue))
            Text("Find out where your space went")
                .font(.system(size: 29, weight: .bold))
                .foregroundStyle(StorageWorkspacePalette.ink(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Text("See the largest files and folders on your Mac, then explore your space one folder at a time.")
                .font(.system(size: 13)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { scanAction; selectedLocation }
                VStack(alignment: .leading, spacing: 8) { scanAction; selectedLocation }
            }
            safetyNote
        }
    }

    @ViewBuilder private var selectedLocation: some View {
        if !locationName.isEmpty {
            contextChip(locationName, icon: "folder", description: "Folder to scan: " + locationName)
        }
    }

    private func contextChip(_ title: String, icon: String, description: String) -> some View {
        StorageIntroContextChip(title: title, icon: icon, description: description, cacheReview: cacheReview)
            .overlay(NativeLayoutMarker("storage-scan-context-chip-" + (cacheReview ? "cache" : "explorer")).allowsHitTesting(false))
    }

    private var scanAction: some View {
        StorageIntroScanButton(cacheReview: cacheReview, action: onScan)
            .disabled(!scanEnabled || !workspaceIsVisible)
    }

    private var safetyNote: some View {
        Label {
            Text("A scan only measures files. Nothing is moved or deleted.")
                .foregroundStyle(StorageWorkspacePalette.secondary(scheme))
        } icon: {
            Image(systemName: "checkmark.shield").foregroundStyle(ElephantoReadableTint(.mint))
                .accessibilityHidden(true)
        }
        .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var featureCards: some View {
        if cacheReview {
            StorageScanFeatureCard(title: "Ready now", icon: "checkmark.circle", tone: 2,
                detail: "Cache folders you can clear right away.", status: overview != nil ? "Scan to review folders" : "Not scanned yet")
            StorageScanFeatureCard(title: "Eligible after review", icon: "doc.text.magnifyingglass", tone: 3,
                detail: "Cache you can clear once you have looked it over.", status: overview != nil ? "Scan to review folders" : "Not scanned yet")
            StorageScanFeatureCard(title: "Protected or Blocked", icon: "lock", tone: 6,
                detail: "Cache that is kept, or could not be fully read, so it stays put.", status: overview != nil ? "Scan to review folders" : "Not scanned yet")
        } else {
            shortcutCard(.largestFiles, title: "Largest files", icon: "doc", tone: 1,
                detail: "Find files over \(ByteCountFormatter.string(fromByteCount: StorageExplorerHomeShortcut.largestFiles.minimumBytes, countStyle: .decimal)) in your Home folder, largest first.",
                blockingExclusion: largeFilesBlockingExclusion)
            shortcutCard(.duplicates, title: "Duplicates", icon: StorageReviewKind.duplicates.systemImage, tone: 0,
                detail: "Find identical files in Home. Skips your Library and Applications folders.")
            let detail = "Find installed apps and review what you can uninstall."
            let icon = StorageExplorerQuickLocation.applications.symbol
            if let onOpenApplications {
                StorageHomeShortcutCard(controlLabel: "Open App Uninstaller", title: "App Uninstaller",
                    icon: icon, tone: 5, detail: detail, status: "Scan Applications", action: onOpenApplications)
                    .disabled(!scanEnabled || !workspaceIsVisible || !applicationsAvailable)
            } else {
                StorageScanFeatureCard(title: "App Uninstaller", icon: icon, tone: 5,
                    detail: detail, status: "Scan Applications")
            }
        }
    }

    @ViewBuilder private func shortcutCard(_ shortcut: StorageExplorerHomeShortcut, title: String,
                                           icon: String, tone: Int, detail: String, blockingExclusion: String? = nil) -> some View {
        if let blockingExclusion {
            if let openLargeFilesExclusionSettings {
                StorageHomeShortcutCard(controlLabel: "Open Large Files exclusion settings", title: title,
                    icon: icon, tone: tone, detail: detail, status: "Scan Home folder",
                    blockingExclusion: blockingExclusion, opensSettings: true, action: openLargeFilesExclusionSettings)
                    .disabled(!workspaceIsVisible)
            } else {
                StorageScanFeatureCard(title: title, icon: icon, tone: tone,
                    detail: detail, status: "Scan Home folder", blockingExclusion: blockingExclusion)
            }
        } else if let onHomeShortcut {
            StorageHomeShortcutCard(controlLabel: shortcut.controlLabel, title: title, icon: icon,
                tone: tone, detail: detail, status: "Scan Home folder") { onHomeShortcut(shortcut) }
                .disabled(!scanEnabled || !workspaceIsVisible)
        } else {
            StorageScanFeatureCard(title: title, icon: icon, tone: tone, detail: detail, status: "Scan Home folder")
        }
    }
}

/// Magnetic paint uses normalized stationary tracking coordinates. The
/// existing control's click, focus, hover lift and tilt remain unchanged.
enum StorageIntroScanMagnet {
    static func offset(at normalized: CGPoint?, enabled: Bool) -> CGSize {
        guard enabled, let p = normalized, p.x.isFinite, p.y.isFinite else { return .zero }
        let x = min(1, max(-1, 2 * p.x - 1))
        let y = min(1, max(-1, 2 * p.y - 1))
        return CGSize(width: 4 * x, height: 1.5 * y)
    }
}

private struct StorageIntroScanButton: View {
    let cacheReview: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    @State private var hovered = false
    @State private var magnet = CGSize.zero
    private var motion = ElephantoMotion()
    private var highlighted: Bool { hovered && enabled && visible }
    private var grows: Bool { highlighted && motion.enabled }
    private var suffix: String { cacheReview ? "cache" : "folder" }

    var body: some View {
        KeyboardButton(action: action) {
            Label(cacheReview ? "Scan cache" : "Scan folder", systemImage: "play.fill")
                .frame(minWidth: 110, minHeight: 38)
                .modifier(StorageWorkspaceControl(primary: true, gold: cacheReview))
                .overlay {
                    if highlighted {
                        RoundedRectangle(cornerRadius: 9)
                            .fill(.white.opacity(0.16))
                            .allowsHitTesting(false)
                    }
                }
                .modifier(StorageScanActionBorder())
                // As on the cards, the button owns the full zoom footprint at rest.
                .scaleEffect(motion.enabled && !grows ? 1 / 1.08 : 1)
                .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: highlighted)
                .overlay(NativeLayoutMarker("storage-intro-scan-magnet-face-" + suffix).allowsHitTesting(false))
                .offset(motion.enabled && enabled && visible ? magnet : .zero)
                .animation(motion.enabled ? .spring(response: 0.25, dampingFraction: 1) : nil, value: magnet)
                .contentShape(Rectangle())
        }
        // This control owns its zoom/highlight; use the same hover state to
        // lift and tilt its painted face once, without moving its hit area.
        .customHoverMotion()
        .customHoverHighlight()
        .buttonStyle(StorageIntroScanHoverStyle(hovered: highlighted, suffix: suffix))
        .elephantoClickableShape(cornerRadius: 9)
        .keyboardControlLabel(cacheReview ? "Scan cache folders" : "Scan large files and folders")
        .quickHelp(cacheReview ? "Measure cache folders before choosing what to clear." : "Measure the selected folder and show its files, with a map when enabled.")
        .background(StorageIntroHoverRegion(identifier: "storage-intro-scan-hover-" + suffix,
            enabled: enabled && visible, reportsNormalizedLocation: true) { point in
                hovered = point != nil
                let next = StorageIntroScanMagnet.offset(at: point, enabled: enabled && visible && motion.enabled)
                if magnet != next { magnet = next }
            })
        .background {
            if highlighted { NativeLayoutMarker("storage-intro-scan-highlight-" + suffix) }
            if magnet != .zero && grows { NativeLayoutMarker("storage-intro-scan-magnet-moving-" + suffix) }
        }
        .background(NativeLayoutMarker("storage-intro-scan-motion-" + suffix + (grows ? "-grown" : "-rest")))
        .onChange(of: enabled) { if !$0 { hovered = false; magnet = .zero } }
        .onChange(of: visible) { if !$0 { hovered = false; magnet = .zero } }
        .onChange(of: motion.enabled) { if !$0 { magnet = .zero } }
        .onDisappear { hovered = false; magnet = .zero }
    }
}

private struct StorageIntroScanHoverStyle: ButtonStyle {
    let hovered: Bool
    let suffix: String
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()

    func makeBody(configuration: Configuration) -> some View {
        let state = ElephantoControlHover(hovered: hovered)
        let pose = state.pose(enabled: enabled, motionEnabled: motion.enabled, pressedByStyle: configuration.isPressed)
        return configuration.label
            .elephantoControlFace(pressed: configuration.isPressed)
            .environment(\.elephantoControlHover, state)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .overlay {
                if pose.lift > 0 && pose.tilt > 0 {
                    NativeLayoutMarker("storage-intro-scan-lift-tilt-" + suffix).allowsHitTesting(false)
                }
            }
    }
}

private struct StorageHomeShortcutCard: View {
    let controlLabel: String
    let title: String
    let icon: String
    let tone: Int
    let detail: String
    let status: String
    var blockingExclusion: String? = nil
    var opensSettings = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    @State private var hovered = false
    private var motion = ElephantoMotion()
    private var highlighted: Bool { hovered && enabled && visible }
    private var grows: Bool { highlighted && motion.enabled }
    private var paintScale: CGFloat { motion.enabled && !grows ? 1 / 1.04 : 1 }

    var body: some View {
        KeyboardButton(action: action) {
            StorageScanFeatureCard(title: title, icon: icon, tone: tone, detail: detail,
                status: status, staticGlyph: true, blockingExclusion: blockingExclusion, opensSettings: opensSettings)
                .overlay {
                    if highlighted {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(accentTheme == .lime ? accentTheme.subtleSurface(for: scheme)
                                : Color.blue.opacity(scheme == .dark ? 0.24 : 0.14))
                            .allowsHitTesting(false)
                            .background(NativeLayoutMarker("storage-home-card-highlight-" + title))
                    }
                }
                // Reserve the full zoom footprint in the card's existing slot so the scroll view never clips it.
                .scaleEffect(paintScale)
                .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: highlighted)
                .contentShape(Rectangle())
        }
        .customHoverMotion()
        .customHoverHighlight()
        .buttonStyle(.plain).elephantoClickableShape(cornerRadius: 14)
        .keyboardControlLabel(controlLabel)
        .accessibilityHint(Text(blockingExclusion.map { "The Home folder is excluded by \($0)." } ?? detail))
        .quickHelp(blockingExclusion.map { "Open Settings to review the rule for \($0)." } ?? detail)
        .background(StorageIntroHoverRegion(identifier: "storage-home-card-hover-" + title,
            enabled: enabled && visible) { hovered = $0 != nil })
        .background(NativeLayoutMarker("storage-home-card-motion-" + title + (grows ? "-grown" : "-rest")))
        .background(NativeLayoutMarker("storage-home-card-zoom-space-" + title + (paintScale < 1 ? "-reserved" : "-full")))
        .onChange(of: enabled) { if !$0 { hovered = false } }
        .onChange(of: visible) { if !$0 { hovered = false } }
        .onDisappear { hovered = false }
    }
}

enum StorageHomeExclusionCopy {
    // Keep the action phrase intact even when the supporting sentence wraps.
    static let guidance = "Remove this rule to scan\u{00A0}Home."
}

private struct StorageScanFeatureCard: View {
    let title: String
    let icon: String
    let tone: Int
    let detail: String
    let status: String
    var staticGlyph = false
    var blockingExclusion: String? = nil
    var opensSettings = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    private var tint: Color { StorageWorkspacePalette.color(tone, cacheMode: true, scheme: scheme) }

    private var cautionInk: Color {
        scheme == .dark ? Color(red: 1, green: 0.79, blue: 0.39)
            : Color(red: 0.46, green: 0.25, blue: 0.05)
    }

    private var cautionSurface: Color {
        scheme == .dark ? Color(red: 0.21, green: 0.17, blue: 0.10)
            : Color(red: 1, green: 0.94, blue: 0.83)
    }

    private var cautionBorder: Color {
        scheme == .dark ? Color(red: 0.37, green: 0.28, blue: 0.14)
            : Color(red: 0.91, green: 0.82, blue: 0.64)
    }

    private var settingsActionFill: Color {
        scheme == .dark ? Color(red: 0.49, green: 0.61, blue: 1)
            : Color(red: 0.16, green: 0.34, blue: 0.78)
    }

    private func exclusionNotice(_ path: String) -> some View {
        let blockedTitle: Text = Text("\(path) is excluded.").fontWeight(.semibold)
            .foregroundColor(scheme == .dark ? Color.white : Color(red: 0.10, green: 0.14, blue: 0.21))
        let warningIcon = Text(Image(systemName: "exclamationmark.triangle"))
            .foregroundColor(cautionInk)
        let message = Text("\(warningIcon)\u{00A0}\(blockedTitle)\n\(Text(verbatim: StorageHomeExclusionCopy.guidance))")
            .font(.system(size: 11))
            .accessibilityLabel(Text(verbatim: "\(path) is excluded. \(StorageHomeExclusionCopy.guidance)"))
            .foregroundStyle(scheme == .dark ? Color(red: 1, green: 0.87, blue: 0.61)
                : Color(red: 0.34, green: 0.20, blue: 0.06))
            .fixedSize(horizontal: false, vertical: true)
            .background(NativeLayoutMarker("large-files-home-exclusion-message").allowsHitTesting(false))

        return Group {
            if opensSettings {
                StorageHomeExclusionContentLayout {
                    message
                    exclusionSettingsAction
                }
            } else {
                message.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cautionSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(cautionBorder).allowsHitTesting(false))
        .accessibilityIdentifier("large-files-home-exclusion-guidance")
        .background(NativeLayoutMarker("large-files-home-exclusion-guidance").allowsHitTesting(false))
    }

    // The enclosing card owns the Settings action, including keyboard focus;
    // this label does not create a second nested button.
    private var exclusionSettingsAction: some View {
        Text("Open Settings")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color(red: 0.06, green: 0.11, blue: 0.23) : .white)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(settingsActionFill, in: RoundedRectangle(cornerRadius: 7))
            .background(NativeLayoutMarker("large-files-home-exclusion-action").allowsHitTesting(false))
            .accessibilityHidden(true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Group {
                    if staticGlyph { Image(systemName: icon) }
                    else { StorageIntroFeatureGlyph(icon: icon, visible: workspaceIsVisible) }
                }
                    .font(.system(size: 17)).foregroundStyle(ElephantoReadableTint(tint))
                    .frame(width: 30, height: 30)
                    .elephantoBalancedGlass(tint: tint, radius: 8, surface: .icon)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                    .background(NativeLayoutMarker("storage-intro-feature-tile-" + icon))
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold))
                    .background(NativeLayoutMarker("storage-intro-feature-title-" + icon))
                    .foregroundStyle(ElephantoReadableTint(tint))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(detail).font(.system(size: 12))
                .foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let blockingExclusion {
                exclusionNotice(blockingExclusion)
            } else {
                Text(status).font(.system(size: 10))
                    .foregroundStyle(StorageWorkspacePalette.secondary(scheme))
            }
        }
        .padding(18).frame(maxWidth: .infinity, minHeight: 106, maxHeight: .infinity, alignment: .topLeading)
        .modifier(StorageWorkspacePanel(tint: tint, radius: 14))
        .overlay(NativeLayoutMarker("storage-scan-feature-" + title).allowsHitTesting(false))
    }
}

/// Measure the warning text at the space left by the Settings action, not its
/// one-line ideal width. Use the stacked arrangement only when that would
/// leave too little room to read the message.
private struct StorageHomeExclusionContentLayout: Layout {
    private let gap: CGFloat = 7
    private let minimumMessageWidth: CGFloat = 72

    private func arrangement(width proposedWidth: CGFloat?, subviews: Subviews)
        -> (width: CGFloat, message: CGSize, action: CGSize, horizontal: Bool) {
        let action = subviews[1].sizeThatFits(.unspecified)
        let intrinsic = subviews[0].sizeThatFits(.unspecified)
        let width = proposedWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? intrinsic.width + gap + action.width
        let horizontal = width - action.width - gap >= minimumMessageWidth
        let messageWidth = horizontal ? width - action.width - gap : width
        let message = subviews[0].sizeThatFits(ProposedViewSize(width: messageWidth, height: nil))
        return (width, message, action, horizontal)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let plan = arrangement(width: proposal.width, subviews: subviews)
        let height = plan.horizontal ? max(plan.message.height, plan.action.height) : plan.message.height + gap + plan.action.height
        return CGSize(width: plan.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = arrangement(width: bounds.width, subviews: subviews)
        if plan.horizontal {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: plan.width - plan.action.width - gap, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        } else {
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                proposal: ProposedViewSize(width: plan.width, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + plan.message.height + gap),
                anchor: .topLeading, proposal: .unspecified)
        }
    }
}

/// Illustration weights only: never persisted, measured, selectable, or converted to file URLs.
/// Both examples use the production radial geometry, artwork and category palettes.
enum StorageScanExample: CaseIterable {
    case explorer, cache
    var root: StorageMapNode { self == .cache ? Self.cacheRoot : Self.explorerRoot }
    var innerFraction: Double { self == .cache ? 0.48 : 0.42 }

    private static func branch(_ name: String, weights: [Int64], tone: Int = 0) -> StorageMapNode {
        StorageMapNode(id: "example-" + name, name: name, bytes: StorageMapNode.total(weights), tone: tone,
            children: weights.enumerated().map { index, weight in
                StorageMapNode(id: "example-" + name + "-" + String(index), name: "Example folder",
                    bytes: weight, tone: tone, isDirectory: true)
            }, isDirectory: true)
    }
    private static let explorerRoot: StorageMapNode = {
        let sample = StorageMapNode(id: "example-explorer", name: "Folder map", bytes: 100, children: [
            branch("Library", weights: [12, 8, 10]), branch("Movies", weights: [14, 11]),
            branch("Documents", weights: [9, 9]), branch("Downloads", weights: [7, 8]),
            branch("Applications", weights: [7, 5])], isDirectory: true)
        // Example leaves have no filesystem target. Give them real sector colors,
        // rather than the gray reserved for unrepresented measured contents.
        func colorLeaves(_ node: StorageMapNode) -> StorageMapNode {
            var copy = node
            if node.children.isEmpty, let start = node.mapStart, let end = node.mapEnd {
                copy.mapColor = StorageMapColor.sector(start: start, end: end, depth: node.mapDepth, hidden: false)
            }
            copy.children = node.children.map(colorLeaves)
            return copy
        }
        return colorLeaves(StorageMapColor.assigning(sample))
    }()
    private static let cacheRoot = StorageMapNode(id: "example-cache", name: "Cache Review", bytes: 100,
        children: [branch("Ready now", weights: [7, 7], tone: 2),
            branch("Eligible after review", weights: [20, 18, 20, 14], tone: 3),
            branch("Protected or Blocked", weights: [8, 6], tone: 6)], isDirectory: true)
}

enum StorageExplorerQuickLocation: String, CaseIterable, Identifiable {
    case home = "Home", desktop = "Desktop", documents = "Documents", downloads = "Downloads"
    case library = "Library", applications = "Applications", mailAttachments = "Mail Attachments", aiModels = "AI Models"
    static var initialShortcuts: [Self] { allCases.filter { $0 != .home && $0 != .mailAttachments } }
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "house"
        case .desktop: "desktopcomputer"
        case .documents: "doc.text"
        case .downloads: "arrow.down.circle"
        case .library: "books.vertical"
        case .applications: "app.dashed"
        case .mailAttachments: "paperclip"
        case .aiModels: "brain"
        }
    }
    func url(relativeTo home: URL) -> URL {
        guard self != .home && self != .aiModels else { return home }
        if self == .mailAttachments { return home.appendingPathComponent("Library", isDirectory: true) }
        // Match Cache Review's isolation boundary: custom roots never escape to the real Mac.
        if self == .applications, home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            return URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        return home.appendingPathComponent(rawValue, isDirectory: true)
    }
}

/// A composited light trail follows the control edge without publishing frames
/// through SwiftUI or changing the button's label, layout or hit target.
struct StorageScanActionBorder: ViewModifier {
    var active = true
    private var motion = ElephantoMotion()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    func body(content: Content) -> some View {
        content.overlay {
            StorageScanBorderLight(emphasized: active && enabled && visible,
                animated: active && enabled && visible && motion.enabled)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct StorageScanBorderLight: NSViewRepresentable {
    let emphasized: Bool
    let animated: Bool
    func makeNSView(context: Context) -> BorderView { BorderView() }
    func updateNSView(_ view: BorderView, context: Context) {
        view.emphasized = emphasized; view.animated = animated; view.configure()
    }
    static func dismantleNSView(_ view: BorderView, coordinator: ()) { view.stop() }
    final class BorderView: NSView {
        let edge = CALayer(), gradient = CAGradientLayer(), mask = CAShapeLayer()
        var emphasized = false
        var animated = false
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame); wantsLayer = true
            identifier = NSUserInterfaceItemIdentifier("storage-scan-action-border")
            gradient.name = "storage-scan-action-border-gradient"
            gradient.type = .conic; gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            let cyan = NSColor(red: 0, green: 0.9, blue: 1, alpha: 1).cgColor
            let red = NSColor(red: 1, green: 0.19, blue: 0.31, alpha: 1).cgColor
            let violet = NSColor(red: 0.72, green: 0.30, blue: 1, alpha: 1).cgColor
            let clear = NSColor.clear.cgColor
            // One short three-color glint lights the edge; the ordinary button border
            // remains visible through the rest of the transparent overlay.
            gradient.colors = [clear, clear, cyan, NSColor.white.cgColor, red, violet, clear, clear]
            gradient.locations = [0, 0.04, 0.055, 0.07, 0.085, 0.10, 0.125, 1]
            mask.fillColor = nil; mask.strokeColor = NSColor.white.cgColor; mask.lineWidth = 2.3
            edge.addSublayer(gradient); edge.mask = mask
            edge.shadowColor = NSColor.systemCyan.cgColor; edge.shadowOpacity = 0.65
            edge.shadowRadius = 3; edge.shadowOffset = .zero
            layer?.addSublayer(edge)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            edge.frame = bounds; mask.frame = bounds
            let side = max(bounds.width, bounds.height) * 2
            gradient.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            mask.path = CGPath(roundedRect: bounds.insetBy(dx: 1.2, dy: 1.2), cornerWidth: 8, cornerHeight: 8, transform: nil)
            CATransaction.commit()
        }
        func configure() {
            if isHidden == emphasized { isHidden = !emphasized }
            guard emphasized, animated, window != nil, !isHiddenOrHasHiddenAncestor else { stop(); return }
            if gradient.animation(forKey: "storage-scan-action-border-rotation") == nil {
                // Restore the original 1× pace for every shared scan control.
                let loopDuration: CFTimeInterval = 2.8
                let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
                rotation.fromValue = 0; rotation.toValue = 2 * Double.pi
                rotation.duration = loopDuration; rotation.repeatCount = .infinity
                rotation.timingFunction = CAMediaTimingFunction(name: .linear)
                gradient.add(rotation, forKey: "storage-scan-action-border-rotation")
                let glow = CABasicAnimation(keyPath: "shadowOpacity")
                glow.fromValue = 0.35; glow.toValue = 0.85; glow.duration = loopDuration / 2
                glow.autoreverses = true; glow.repeatCount = .infinity
                edge.add(glow, forKey: "storage-scan-action-border-glow")
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.4; pulse.toValue = 1; pulse.duration = loopDuration / 4
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pulse.autoreverses = true; pulse.repeatCount = .infinity
                gradient.add(pulse, forKey: "storage-scan-action-border-glint")
            }
        }
        func stop() { gradient.removeAllAnimations(); edge.removeAllAnimations() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configure() }
        override func viewDidHide() { super.viewDidHide(); stop() }
        override func viewDidUnhide() { super.viewDidUnhide(); configure() }
    }
}

/// The two workspaces retain their measured results, filters and selections while
/// switching tabs and sidebar pages. Hidden workspaces pause presentation and input.
struct StorageCachePage: View {
    let cacheRoot: URL
    let projectRoots: [URL]
    @Binding var tab: StorageCacheTab
    var scanner: (@Sendable (URL) throws -> LargestStorageFolders.Result)? = nil
    var cacheMemory: DashboardCacheRefreshMemory? = nil
    var session: StorageExplorerSession? = nil
    var progressScanner: LargeStorageProgressScanner? = nil
    var dashboardCacheReviewRequestID = 0
    var initialExplorerKind: StorageReviewKind = .defaultKind
    var cleanupSavingsURL: URL? = nil
    var onboardingEligible = true
    var applicationDirectories = StorageExplorerApplicationRemoval.applicationDirectories
    var modelScanner: AIModelInventory.Scanner? = nil
    var folderChooser: ((URL) -> URL?)? = nil
    var onWorkspaceStarted: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var workspaceAccentTheme
    @Environment(\.elephantoQuickHelpEnabled) private var parentHelpEnabled
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    @Environment(\.storageExplorerProgressScanner) private var configuredProgressScanner
    @Environment(\.storageCacheRefreshMemory) private var configuredCacheMemory
    @Environment(\.storageCleanupReceipt) private var configuredCleanupReceipt
    @State private var visited: Set<StorageCacheTab> = []
    @State private var refreshing = false
    @State private var refreshID = UUID()
    @State private var operationBlocksNavigation = false
    @State private var enteredWorkspace = false
    @State private var explorerHomeAvailable = false
    @State private var explorerHomeRequest = 0
    @State private var cacheHomeAvailable = false
    @State private var cacheHomeRequest = 0

    private var showsOnboarding: Bool {
        onboardingEligible && !enteredWorkspace && session?.hasOpenedWorkspace != true && dashboardCacheReviewRequestID == 0
    }

    var body: some View {
        Group {
            if showsOnboarding {
                StorageExplorerWelcome(scanEnabled: workspaceIsVisible, onStart: {
                    tab = .explorer
                    session?.hasOpenedWorkspace = true
                    enteredWorkspace = true
                    onWorkspaceStarted()
                })
            } else {
                workspace
            }
        }
        .environment(\.elephantoQuickHelpEnabled, parentHelpEnabled && workspaceIsVisible)
        .onReceive(session?.$hasOpenedWorkspace.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher()) { opened in
            if opened { enteredWorkspace = true }
        }
        .accessibilityIdentifier("storage-cache-workspace")
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(StorageCacheTab.allCases) { choice in
                    KeyboardButton { tab = choice } label: {
                        HStack(spacing: 7) {
                            if choice == .cache { CacheReviewBroomIcon() }
                            else { Image(systemName: choice.symbol) }
                            Text(choice.rawValue)
                        }
                            .frame(minWidth: 154)
                            .modifier(StorageWorkspaceControl(primary: tab == choice))
                            .background(NativeLayoutMarker("workspace-tab-face-" + choice.rawValue))
                            .modifier(ElephantoNativeCompactHoverGlow(
                                tint: tab == choice ? workspaceAccentTheme.filledHoverBorder(for: scheme)
                                    : StorageWorkspacePalette.explorerAccent(workspaceAccentTheme, scheme),
                                radius: 9, marker: "workspace-tab-glow-" + choice.rawValue))
                    }
                    .customHoverHighlight()
                    .onHorizontalMove { direction in tab = direction > 0 ? .cache : .explorer }
                    .buttonStyle(.plain).elephantoClickableShape(cornerRadius: 9)
                    .keyboardControlLabel("Open " + choice.rawValue + " tab")
                    .accessibilityValue(tab == choice ? "Selected" : "Not selected")
                    .disabled(operationBlocksNavigation)
                }
                Spacer(minLength: 0)
                if workspaceIsVisible {
                    if tab == .explorer && explorerHomeAvailable {
                        ExplorerHeaderBackButton { explorerHomeRequest &+= 1 }
                    } else if tab == .cache && cacheHomeAvailable {
                        ExplorerHeaderBackButton { cacheHomeRequest &+= 1 }
                    }
                }
            }
            .zIndex(1)
            .background(NativeLayoutMarker("explorer-workspace-tab-header").allowsHitTesting(false))
            ZStack(alignment: .topLeading) {
                if visited.contains(.explorer) || tab == .explorer {
                    LargestStorageFoldersView(root: PersonalReviewLocation.home(relativeTo: cacheRoot),
                        refreshID: refreshID, refreshing: $refreshing, scanner: scanner, progressScanner: progressScanner ?? configuredProgressScanner,
                        modelScanner: modelScanner, embedsReview: true, fullPage: true, loadOverviewOnEntry: true,
                        initialKind: initialExplorerKind, cleanupReceipt: configuredCleanupReceipt, folderChooser: folderChooser,
                        session: session, explorerHomeRequest: explorerHomeRequest,
                        applicationDirectories: applicationDirectories)
                        .environment(\.storageWorkspaceIsVisible, workspaceIsVisible && tab == .explorer)
                        .environment(\.elephantoQuickHelpEnabled, parentHelpEnabled && workspaceIsVisible && tab == .explorer)
                        .opacity(tab == .explorer ? 1 : 0)
                        .allowsHitTesting(tab == .explorer).accessibilityHidden(tab != .explorer)
                        .disabled(tab != .explorer)
                }
                if visited.contains(.cache) || tab == .cache {
                    StorageReviewView(cacheRoot: cacheRoot, userName: "",
                        reviewOnly: true, fullPage: true, reviewInitiallyExpanded: false,
                        projectRoots: projectRoots, cacheRefreshMemory: cacheMemory ?? configuredCacheMemory,
                        loadOverviewOnEntry: true,
                        cleanupReceipt: configuredCleanupReceipt, cleanupSavingsURL: cleanupSavingsURL,
                        cacheHomeRequest: cacheHomeRequest)
                        .environment(\.storageWorkspaceIsVisible, workspaceIsVisible && tab == .cache)
                        .environment(\.elephantoQuickHelpEnabled, parentHelpEnabled && workspaceIsVisible && tab == .cache)
                        .opacity(tab == .cache ? 1 : 0)
                        .allowsHitTesting(tab == .cache).accessibilityHidden(tab != .cache)
                        .disabled(tab != .cache)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(StorageWorkspaceOperationKey.self) { operationBlocksNavigation = $0 }
            .onPreferenceChange(ExplorerHeaderHomeKey.self) { explorerHomeAvailable = $0 }
            .onPreferenceChange(CacheHeaderHomeKey.self) { cacheHomeAvailable = $0 }
        }
        .foregroundStyle(StorageWorkspacePalette.ink(scheme))
        .onAppear { visited.insert(tab) }
        .onChange(of: tab) { visited.insert($0) }
        .accessibilityIdentifier("storage-cache-workspace")
    }
}

struct ExplorerHeaderHomeKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct CacheHeaderHomeKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct ExplorerHeaderBackButton: View {
    private static let expandedWidth: CGFloat = 120
    private static let collapsedWidth: CGFloat = 34
    private let label = "Back to Home"
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    private var motion = ElephantoMotion()

    var body: some View {
        let expanded = hovered && enabled
        ExplorerCaptionSlideProgress(animatableData: expanded ? 1 : 0) { progress in
            let reveal = (Self.expandedWidth - Self.collapsedWidth) * progress
            return KeyboardButton(action: action) {
                ExplorerIconSlideLabel(symbol: "house", caption: label,
                    captionWidth: reveal, height: 31, iconWidth: 22, iconSize: 14,
                    glyphMarker: "explorer-header-home-glyph", captionMarker: "explorer-header-back-caption",
                    highlighted: expanded)
                    .overlay(NativeLayoutMarker("explorer-header-back-icon").allowsHitTesting(false))
            }
            // Use the same stable hover owner for the explicit fill and the shared
            // control pose. Do not depend on the separately resized keyboard anchor.
            .customHoverHighlight()
            .customHoverMotion()
            .maintainsHandCursorOnHover()
            .buttonStyle(ExplorerHeaderBackHoverStyle(hovered: expanded))
            .elephantoClickableShape(cornerRadius: 8)
            .keyboardControlLabel(label)
            .frame(width: Self.collapsedWidth + reveal)
            .background(StorageIntroHoverRegion(identifier: "explorer-header-back-hover", enabled: enabled, slidesCaption: true) {
                hovered = $0 != nil
            })
            .frame(width: Self.expandedWidth, alignment: .trailing)
        }
        .animation(motion.captionSlide, value: expanded)
        .onChange(of: enabled) { if !$0 { hovered = false } }
        .onDisappear { hovered = false }
    }
}

/// Apply the common 5-degree tilt and 1.5-point lift to the painted button
/// while keeping its native hit area, highlight and caption layout independent.
private struct ExplorerHeaderBackHoverStyle: ButtonStyle {
    let hovered: Bool
    @Environment(\.isEnabled) private var enabled
    private var motion = ElephantoMotion()

    func makeBody(configuration: Configuration) -> some View {
        let state = ElephantoControlHover(hovered: hovered)
        let pose = state.pose(enabled: enabled, motionEnabled: motion.enabled, pressedByStyle: configuration.isPressed)
        return configuration.label
            .elephantoControlFace(pressed: configuration.isPressed)
            .environment(\.elephantoControlHover, state)
            .overlay {
                if pose.lift > 0 && pose.tilt > 0 {
                    NativeLayoutMarker("explorer-header-back-lift-tilt").allowsHitTesting(false)
                }
            }
    }
}

private struct StorageCacheRefreshMemoryKey: EnvironmentKey {
    static let defaultValue: DashboardCacheRefreshMemory? = nil
}
extension EnvironmentValues {
    var storageCacheRefreshMemory: DashboardCacheRefreshMemory? {
        get { self[StorageCacheRefreshMemoryKey.self] }
        set { self[StorageCacheRefreshMemoryKey.self] = newValue }
    }
}

private struct StorageOverviewAccessCheckKey: EnvironmentKey {
    static let defaultValue: (@Sendable (URL) throws -> Void)? = nil
}
extension EnvironmentValues {
    var storageOverviewAccessCheck: (@Sendable (URL) throws -> Void)? {
        get { self[StorageOverviewAccessCheckKey.self] }
        set { self[StorageOverviewAccessCheckKey.self] = newValue }
    }
}

private struct StorageWorkspaceVisibilityKey: EnvironmentKey { static let defaultValue = true }
private struct StorageCleanupReceiptKey: EnvironmentKey {
    static let defaultValue: StorageCleanupReceiptPresentation? = nil
}
private struct StorageExplorerProgressScannerKey: EnvironmentKey { static let defaultValue: LargeStorageProgressScanner? = nil }
extension EnvironmentValues {
    var storageCleanupReceipt: StorageCleanupReceiptPresentation? {
        get { self[StorageCleanupReceiptKey.self] }
        set { self[StorageCleanupReceiptKey.self] = newValue }
    }
    var storageWorkspaceIsVisible: Bool {
        get { self[StorageWorkspaceVisibilityKey.self] }
        set { self[StorageWorkspaceVisibilityKey.self] = newValue }
    }
    var storageExplorerProgressScanner: LargeStorageProgressScanner? {
        get { self[StorageExplorerProgressScannerKey.self] }
        set { self[StorageExplorerProgressScannerKey.self] = newValue }
    }
}
struct StorageWorkspaceVisibilityInput<Request: Equatable>: Equatable {
    let request: Request
    let visible: Bool
}

struct StorageWorkspaceOperationKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

enum StorageMapPalette: String, CaseIterable, Identifiable, Sendable {
    case `default` = "Default", pastels = "Pastels"
    static let preferenceKey = "storageMapPalette"
    var id: String { rawValue }
    var summary: String {
        switch self {
        case .default: "A full spectrum keeps folders easy to distinguish."
        case .pastels: "A softer spectrum, with pastel blue for the largest folder."
        }
    }
}

/// Unknown or retired palette names use the default spectrum.
struct StorageMapColorSettings: Equatable, Sendable {
    let palette: StorageMapPalette
    init(name: String) {
        palette = StorageMapPalette(rawValue: name) ?? .default
    }
    static func saved(in defaults: UserDefaults = .standard) -> Self {
        Self(name: defaults.string(forKey: StorageMapPalette.preferenceKey) ?? "Default")
    }
    var cacheKey: String { palette.rawValue }
    var swatch: Color {
        switch palette {
        case .pastels: StorageMapColor.hsv(hue: 0.61, saturation: 0.40, brightness: 0.94).color
        case .default: Color(red: 0.16, green: 0.55, blue: 0.94)
        }
    }
    var preferredHue: Double? { palette == .pastels ? 0.61 : nil }

}

/// Measured nodes only. Parent bytes include their children; unrepresented bytes
/// remain an explicit remainder, never invented subfolders or estimated free space.
struct StorageMapNode: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let bytes: Int64
    var target: String? = nil
    var tone: Int = 0
    var children: [StorageMapNode] = []
    var modifiedAt: Date? = nil
    var hidden = false
    var isDirectory = false
    var revision = UUID()
    var measurementID: UUID?
    var mapPalette = StorageMapPalette.default
    var mapHueOffset: Double = 0
    var mapColor: StorageMapColor?
    var modelColorKey: String?
    var mapStart: Double?
    var mapEnd: Double?
    var mapDepth = -1
    /// Presentation-only provenance from a measured app bundle or recognized
    /// model owner; never inferred from an unmeasured/synthetic map label.
    var appIconIdentity: LargeReviewTrash.Identity? = nil
    var modelIconStore: String? = nil

    /// A chart aggregate can reveal a real measured row without creating a
    /// synthetic selectable folder for its display-only hierarchy.
    var firstMeasuredTarget: String? { target ?? children.lazy.compactMap(\.firstMeasuredTarget).first }

    static func total(_ values: [Int64]) -> Int64 { PersonalCacheReviewAccounting.total(values) }

    static func explorer(items: [LargestStorageFolders.Folder], root: String, totalBytes: Int64) -> Self {
        final class Branch {
            var measured: Int64 = 0
            var target: String?
            var modifiedAt: Date?
            var isDirectory = false
            var appIconIdentity: LargeReviewTrash.Identity?
            var children: [String: Branch] = [:]
        }
        let tree = Branch()
        // The full scan stays in the existing disk-backed index. A bounded map
        // supplements its searchable list without materializing millions of paths.
        for item in items.prefix(8_000) where item.bytes > 0 {
            let prefix = root == "/" ? "/" : root + "/"
            guard item.id.hasPrefix(prefix) else { continue }
            let components = item.id.dropFirst(prefix.count).split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }
            var branch = tree
            for component in components {
                if branch.children[component] == nil { branch.children[component] = Branch() }
                branch = branch.children[component]!
            }
            branch.measured = max(branch.measured, item.bytes)
            branch.target = item.id
            branch.modifiedAt = item.modifiedAt
            branch.isDirectory = item.isDirectory
            branch.appIconIdentity = item.mapAppIconIdentity
        }
        func node(_ branch: Branch, path: String, name: String, depth: Int, tone: Int) -> Self {
            let sorted = branch.children.sorted { $0.key < $1.key }
            var children: [StorageMapNode] = []
            for (index, child) in sorted.enumerated() {
                let childTone = depth == 0 ? index % 6 : tone
                children.append(node(child.value, path: path + (path == "/" ? "" : "/") + child.key,
                    name: child.key, depth: depth + 1, tone: childTone))
            }
            children.sort { left, right in left.bytes == right.bytes ? left.id < right.id : left.bytes > right.bytes }
            let childBytes = total(children.map(\.bytes))
            let bytes = max(branch.measured, childBytes)
            if bytes > childBytes && (depth == 0 || !children.isEmpty) {
                children.append(Self(id: path + "#unexpanded", name: "Other measured contents",
                                     bytes: bytes - childBytes, tone: tone))
            }
            // A chosen scan root starts its own palette, even when it is Library or a dot folder.
            let hiddenBranch = depth > 0 && (name.hasPrefix(".") || name == "Library")
            return Self(id: path, name: name, bytes: bytes, target: branch.target, tone: tone,
                        children: children, modifiedAt: branch.modifiedAt, hidden: hiddenBranch,
                        isDirectory: branch.isDirectory || !children.isEmpty, appIconIdentity: branch.appIconIdentity)
        }
        tree.measured = max(0, totalBytes)
        func colored(_ node: Self, tone: Int, hidden: Bool = false) -> Self {
            var result = node
            result.tone = tone
            result.hidden = hidden || node.hidden
            result.children = node.children.map { colored($0, tone: tone, hidden: result.hidden) }
            return result
        }
        var result = node(tree, path: root, name: StorageExplorerLocationLabel.name(for: URL(fileURLWithPath: root)),
                    depth: 0, tone: 0)
        result.children = result.children.enumerated().map { index, child in
            colored(child, tone: child.target == nil && child.children.isEmpty ? 6 : index % 6, hidden: result.hidden)
        }
        return StorageMapColor.assigning(result)
    }

    /// Reuse measured metadata; exploring a branch never scans the filesystem.
    /// Keep directory summaries and the largest files, with bounded transient memory.
    static func explorer(snapshot: LargestStorageFolders.Result, path: String, scanRoot: String, additionally: [LargestStorageFolders.Folder] = [], selectionIndex: LargeStorageSelectionIndex? = nil) throws -> Self {
        if let models = snapshot.modelInventory {
            let grouped = Dictionary(grouping: models.models, by: \.store)
            var children = grouped.keys.sorted().map { store in
                let owningStore = AIModelInventory.owningApplicationName(for: store) == nil ? nil : store
                var leaves = grouped[store, default: []].map { model in
                    StorageMapNode(id: model.id, name: model.name,
                        bytes: models.exclusiveStoreBytes == nil ? (model.exclusiveBytes ?? model.bytes) : models.exclusiveModelBytes[model.id, default: 0],
                        target: model.id, modelColorKey: model.id, modelIconStore: owningStore)
                }
                if models.sharedModelBytesByStore[store, default: 0] > 0 {
                    leaves.append(StorageMapNode(id: path + "/.ai-shared-models/" + store,
                        name: "Shared by models in " + store, bytes: models.sharedModelBytesByStore[store, default: 0]))
                }
                let storeID = path + "/.ai-store/" + store
                return StorageMapNode(id: storeID, name: store,
                    bytes: (models.exclusiveStoreBytes ?? models.storeBytes)[store, default: 0], children: leaves,
                    modelColorKey: storeID, modelIconStore: owningStore)
            }
            if models.sharedStoreBytes > 0 {
                children.append(StorageMapNode(id: path + "/.ai-shared-stores", name: "Shared across model stores",
                    bytes: models.sharedStoreBytes))
            }
            return StorageMapNode(id: path, name: "AI Models",
                bytes: models.measuredBytes, children: children,
                measurementID: snapshot.measurementID)
        }
        let prefix = path == "/" ? "/" : path + "/"
        let folders = Array(snapshot.folders.lazy.filter { $0.id.hasPrefix(prefix) }.prefix(6_000))
        var files: [LargestStorageFolders.Folder] = []
        func worse(_ a: LargestStorageFolders.Folder, _ b: LargestStorageFolders.Folder) -> Bool {
            a.bytes == b.bytes ? a.id > b.id : a.bytes < b.bytes
        }
        func retain(_ item: LargestStorageFolders.Folder) {
            guard item.bytes > 0 else { return }
            if files.count < 2_000 {
                files.append(item); var i = files.count - 1
                while i > 0 {
                    let parent = (i - 1) / 2
                    guard worse(files[i], files[parent]) else { break }
                    files.swapAt(i, parent); i = parent
                }
            } else if worse(files[0], item) {
                files[0] = item; var i = 0
                while i * 2 + 1 < files.count {
                    var child = i * 2 + 1
                    if child + 1 < files.count && worse(files[child + 1], files[child]) { child += 1 }
                    guard worse(files[child], files[i]) else { break }
                    files.swapAt(child, i); i = child
                }
            }
        }
        if path != scanRoot, let index = snapshot.searchFiles {
            let usedSubtree = try selectionIndex?.forEachFile(under: path) { retain($0.folder) } ?? false
            if !usedSubtree {
                for file in index {
                    try Task.checkCancellation()
                    if file.path.hasPrefix(prefix) { retain(file.folder) }
                }
            }
        } else {
            for file in snapshot.files where file.id.hasPrefix(prefix) { try Task.checkCancellation(); retain(file) }
        }
        let bytes = path == scanRoot ? snapshot.measuredBytes
            : snapshot.folders.first(where: { $0.id == path })?.bytes ?? total(files.map(\.bytes))
        var map = explorer(items: additionally + folders + files, root: path, totalBytes: bytes)
        map.measurementID = snapshot.measurementID
        if path == scanRoot && snapshot.mailAttachmentsOnly {
            map = StorageMapNode(id: map.id, name: "Mail Attachments", bytes: map.bytes,
                target: map.target, children: map.children, modifiedAt: map.modifiedAt,
                isDirectory: map.isDirectory, measurementID: snapshot.measurementID)
        }
        if path != scanRoot, snapshot.folders.contains(where: { $0.id == path }) { map.target = path }
        return map
    }

    func route(to path: String) -> [Self]? {
        if id == path { return [self] }
        for child in children {
            if let rest = child.route(to: path) { return [self] + rest }
        }
        return nil
    }

    static func cache(_ folders: [PersonalCacheFolder]) -> Self {
        cache(folders, leafLimit: 128, retainRemainder: true)
    }

    /// A bounded read-only overview keeps category/location bytes, not every folder or recipe.
    static func cacheOverview(_ folders: [PersonalCacheFolder]) -> Self {
        cache(folders, leafLimit: 12, retainRemainder: false)
    }

    private static func cache(_ folders: [PersonalCacheFolder], leafLimit: Int, retainRemainder: Bool) -> Self {
        let titles = ["Ready now", "Eligible after review", "Protected or Blocked"]
        let unique = Dictionary(folders.filter { !$0.isLocationStatus }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
        let groups = Dictionary(grouping: unique.filter { $0.bytes > 0 }) {
            $0.canClean ? 0 : $0.canReviewForCleanup ? 1 : 2
        }
        let children = titles.indices.compactMap { index -> Self? in
            let items = groups[index] ?? []
            guard !items.isEmpty else { return nil }
            let tone = [2, 3, 6][index]
            let locations = Dictionary(grouping: items) { $0.location?.rawValue ?? "Measured folders" }
            var branches: [StorageMapNode] = []
            for location in locations.keys.sorted() {
                var leaves: [StorageMapNode] = []
                for folder in locations[location, default: []] {
                    leaves.append(Self(id: folder.id, name: folder.displayName ?? folder.name,
                        bytes: folder.bytes, target: folder.id, tone: tone, isDirectory: !folder.isLooseFile))
                }
                leaves.sort { left, right in left.bytes == right.bytes ? left.id < right.id : left.bytes > right.bytes }
                let measuredBytes = total(leaves.map { $0.bytes })
                if leaves.count > leafLimit {
                    let remainder = total(leaves.dropFirst(leafLimit - 1).map(\.bytes))
                    leaves = Array(leaves.prefix(leafLimit - 1)) + [Self(id: "cache-other-\(index)-\(location)",
                        name: "Other measured folders", bytes: remainder, tone: tone,
                        children: retainRemainder ? Array(leaves.dropFirst(leafLimit - 1)) : [], isDirectory: true)]
                }
                branches.append(Self(id: "cache-location-\(index)-\(location)", name: PersonalReviewLocation(rawValue: location)?.displayTitle ?? location,
                            bytes: measuredBytes, tone: tone, children: leaves, isDirectory: true))
            }
            return Self(id: "cache-group-\(index)", name: titles[index], bytes: total(branches.map(\.bytes)),
                        tone: tone, children: branches, isDirectory: true)
        }
        return Self(id: "cache-root", name: "Measured cache", bytes: total(children.map(\.bytes)), children: children, isDirectory: true)
    }
}

struct StorageMapSegment: Identifiable {
    let node: StorageMapNode
    let start: Double
    let end: Double
    let depth: Int
    var extendsToEdge = false
    var id: String { node.id }

    func fill(cacheMode: Bool, scheme: ColorScheme) -> Color {
        if cacheMode { return StorageWorkspacePalette.color(node.tone, depth: depth, cacheMode: true, scheme: scheme) }
        return (node.mapColor ?? (node.target == nil && node.children.isEmpty ? .remainder
            : StorageMapColor.sector(start: start, end: end, depth: depth, hidden: node.hidden))).color
    }

    static func hit(at point: CGPoint, in size: CGSize, root: StorageMapNode, innerFraction: Double = 0.32) -> Self? {
        let segments = layout(root)
        return hit(at: point, in: size, segments: segments, levels: (segments.map(\.depth).max() ?? 0) + 1, innerFraction: innerFraction)
    }

    static func hit(at point: CGPoint, in size: CGSize, segments: [Self], levels: Int, innerFraction: Double) -> Self? {
        let radius = min(size.width, size.height) / 2
        guard radius > 0 else { return nil }
        let x = point.x - size.width / 2, y = point.y - size.height / 2
        let distance = hypot(x, y) / radius
        guard distance >= innerFraction, distance < 0.97 else { return nil }
        let thickness = (0.97 - innerFraction) / Double(max(1, levels))
        let depth = Int((distance - innerFraction) / thickness)
        guard distance < innerFraction + Double(depth + 1) * thickness - 0.0015 else { return nil }
        var angle = atan2(y, x)
        if angle < -.pi / 2 { angle += 2 * .pi }
        return segments.first {
            let gap = min(0.0008, ($0.end - $0.start) / 12)
            return $0.depth == depth && angle >= $0.start + gap && angle <= $0.end - gap
        }
    }

    static let segmentLimit = 600
    static let depthLimit = 8

    static func layout(_ root: StorageMapNode) -> [Self] {
        guard root.bytes > 0 else { return [] }
        var result: [Self] = []
        func append(_ parent: StorageMapNode, start: Double, end: Double, depth: Int) -> Bool {
            guard depth < depthLimit, parent.bytes > 0, !parent.children.isEmpty,
                  !(parent.id != root.id && parent.id.contains("#small-map-items")) else { return false }
            var children = parent.children.filter { $0.bytes > 0 }
            let budget = min(256, segmentLimit - result.count)
            guard budget >= 2 || children.count == 1 && budget == 1 else { return false }
            // Small inventories stay individual, even when some files are tiny.
            // Large inventories combine only detail that cannot fit this drawing.
            if children.count > min(128, budget) {
                var shown: [StorageMapNode] = [], remainder: [StorageMapNode] = []
                for child in children {
                    if shown.count < budget - 1 && (end - start) * Double(child.bytes) / Double(parent.bytes) >= 0.004 {
                        shown.append(child)
                    } else { remainder.append(child) }
                }
                if remainder.count == 1 { shown.append(remainder[0]) }
                else if !remainder.isEmpty {
                    let slots = max(1, budget - shown.count)
                    let groupSize = max(128, (remainder.count + slots - 1) / slots)
                    for offset in stride(from: 0, to: remainder.count, by: groupSize) {
                        let endIndex = min(remainder.count, offset + groupSize)
                        let members = Array(remainder[offset..<endIndex])
                        let name = remainder.count <= groupSize ? "Other measured items"
                            : "Other measured items · \(offset + 1)–\(endIndex)"
                        shown.append(StorageMapNode(id: parent.id + "#small-map-items-\(offset)", name: name,
                            bytes: StorageMapNode.total(members.map(\.bytes)), tone: 6, children: members))
                    }
                }
                children = shown
            }
            guard !children.isEmpty, result.count + children.count <= segmentLimit else { return false }
            var angle = start
            for child in children {
                let next = min(end, angle + (end - start) * Double(child.bytes) / Double(parent.bytes))
                result.append(Self(node: child, start: angle, end: next, depth: depth))
                angle = next
            }
            return true
        }
        _ = append(root, start: -.pi / 2, end: 1.5 * .pi, depth: 0)
        var index = 0
        while index < result.count {
            let segment = result[index]
            _ = append(segment.node, start: segment.start, end: segment.end, depth: segment.depth + 1)
            index += 1
        }
        return result
    }
}

private struct StorageMapWedge: Shape {
    let start: Double
    let end: Double
    let depth: Int
    let levels: Int
    var innerFraction: Double = 0.32
    var extendsToEdge = false
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let thickness = (0.97 - innerFraction) / Double(max(1, levels))
        let inner = radius * (innerFraction + Double(depth) * thickness)
        let outer = inner + radius * (thickness - 0.0015)
        let gap = min(0.0008, (end - start) / 12)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: .radians(start + gap), endAngle: .radians(end - gap), clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: .radians(end - gap), endAngle: .radians(start + gap), clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// A measured item's color is assigned once, using its angle in the scan root.
/// The map, file list and composition strip share this exact RGB value.
struct StorageMapColor: Sendable, Equatable {
    let red: Double
    let green: Double
    let blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
    static let remainder = Self(red: 0.64, green: 0.72, blue: 0.82)
    static func sector(start: Double, end: Double, depth: Int, hidden: Bool) -> Self {
        let hue = (0.91 + ((start + end) / 2 + .pi / 2) / (2 * .pi)).truncatingRemainder(dividingBy: 1)
        let h = (hue + 1).truncatingRemainder(dividingBy: 1) * 6
        let x = 0.864 * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = 0.096
        let values: (Double, Double, Double)
        switch Int(h) {
        case 0: values = (0.864, x, 0)
        case 1: values = (x, 0.864, 0)
        case 2: values = (0, 0.864, x)
        case 3: values = (0, x, 0.864)
        case 4: values = (x, 0, 0.864)
        default: values = (0.864, 0, x)
        }
        let color = Self(red: values.0 + m, green: values.1 + m, blue: values.2 + m)
        guard hidden else { return color }
        // Hidden branches keep a lighter tone without losing their sector identity.
        let tint = min(0.50, 0.22 + Double(max(0, depth)) * 0.035)
        return Self(red: color.red + (1 - color.red) * tint,
                    green: color.green + (1 - color.green) * tint,
                    blue: color.blue + (1 - color.blue) * tint)
    }
    static func hsv(hue: Double, saturation: Double, brightness: Double) -> Self {
        let hue = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = brightness * saturation, x = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = brightness - c
        let rgb: (Double, Double, Double)
        switch Int(hue) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        return Self(red: rgb.0 + m, green: rgb.1 + m, blue: rgb.2 + m)
    }
    /// Model colors identify the file, not its angle or rank in the current scan.
    static func model(_ id: String, palette: StorageMapPalette) -> Self {
        let hash = id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let first = (hash ^ (hash >> 30)) &* 0xbf58476d1ce4e5b9
        let second = (first ^ (first >> 27)) &* 0x94d049bb133111eb
        let hue = Double((second ^ (second >> 31)) % 10_000) / 10_000
        return hsv(hue: hue, saturation: palette == .pastels ? 0.40 : 0.87, brightness: 0.95)
    }

    static func assigning(_ root: StorageMapNode, start: Double = -.pi / 2, end: Double = 1.5 * .pi,
                          depth: Int = -1, hidden: Bool = false, palette: StorageMapPalette = .default,
                          hueOffset: Double? = nil) -> StorageMapNode {
        let settings = StorageMapColorSettings(name: palette.rawValue)
        let anchor: StorageMapNode? = {
            guard hueOffset == nil && palette == .pastels else { return nil }
            let real = root.children.filter { !$0.id.contains("#") }
            let folders = real.filter(\.isDirectory)
            return (folders.isEmpty ? real : folders).sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }.first
        }()
        let offset: Double
        if let hueOffset { offset = hueOffset }
        else if let preferred = settings.preferredHue {
            var cursor = start, middle = (start + end) / 2
            for child in root.children {
                let next = min(end, cursor + (end - start) * Double(child.bytes) / Double(max(1, root.bytes)))
                if child.id == anchor?.id { middle = (cursor + next) / 2; break }
                cursor = next
            }
            offset = preferred - (0.91 + (middle + .pi / 2) / (2 * .pi))
        } else { offset = 0 }
        var copy = root
        copy.hidden = hidden || root.hidden
        copy.mapStart = start; copy.mapEnd = end; copy.mapDepth = depth
        copy.mapPalette = palette; copy.mapHueOffset = offset
        copy.revision = UUID()
        if let key = root.modelColorKey { copy.mapColor = model(key, palette: palette) }
        else if root.target == nil && root.children.isEmpty { copy.mapColor = .remainder }
        else if palette == .default { copy.mapColor = sector(start: start, end: end, depth: max(0, depth), hidden: copy.hidden) }
        else {
            let hue = 0.91 + ((start + end) / 2 + .pi / 2) / (2 * .pi) + offset
            copy.mapColor = hsv(hue: hue, saturation: max(0.28, 0.40 - Double(max(0, depth)) * 0.035), brightness: 0.94)
        }
        var angle = start
        copy.children = root.children.map { child in
            let next = min(end, angle + (end - start) * Double(child.bytes) / Double(max(1, root.bytes)))
            defer { angle = next }
            return assigning(child, start: angle, end: next, depth: depth + 1, hidden: copy.hidden, palette: palette, hueOffset: offset)
        }
        return copy
    }
    static func index(_ root: StorageMapNode) -> [String: Self] {
        var values: [String: Self] = [:]
        func visit(_ node: StorageMapNode) {
            if let color = node.mapColor { values[node.id] = color }
            node.children.forEach(visit)
        }
        visit(root); return values
    }
    static func lookup(_ path: String, in colors: [String: Self]) -> Self {
        guard !colors.isEmpty else { return .remainder }
        var path = path
        while true {
            if let color = colors[path] { return color }
            guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return .remainder }
            path = String(path[..<slash])
        }
    }
}

/// Cached geometry changes only with a measured branch or viewport size.
/// Mouse movement performs a polar hit test without rebuilding paths or the trie.
struct StorageMapDrawing {
    let revision = UUID()
    var id = ""
    var totalBytes: Int64 = 0
    var nodeRevision: UUID?
    var size: CGSize = .zero
    var innerFraction: Double = 0
    var segments: [StorageMapSegment] = []
    var paths: [String: Path] = [:]
    var nodes: [String: StorageMapNode] = [:]
    var levels = 1
    init() {}
    init(root: StorageMapNode, size: CGSize, innerFraction: Double) {
        id = root.id; totalBytes = root.bytes
        nodeRevision = root.revision; self.size = size; self.innerFraction = innerFraction
        segments = StorageMapSegment.layout(root)
        levels = (segments.map(\.depth).max() ?? 0) + 1
        for segment in segments {
            paths[segment.id] = StorageMapWedge(start: segment.start, end: segment.end, depth: segment.depth,
                levels: levels, innerFraction: innerFraction).path(in: CGRect(origin: .zero, size: size))
            nodes[segment.id] = segment.node
        }
    }
    func hit(at point: CGPoint, in size: CGSize, innerFraction: Double) -> StorageMapSegment? {
        StorageMapSegment.hit(at: point, in: size, segments: segments, levels: levels, innerFraction: innerFraction)
    }
}

enum StorageMapFileAction: String, CaseIterable {
    case open = "Open File", quickLook = "Quick Look", copy = "Copy File", reveal = "Show in Finder"
    var symbol: String {
        switch self { case .open: "arrow.right.square"; case .quickLook: "eye"; case .copy: "doc.on.doc"; case .reveal: "folder" }
    }
}

private struct StorageExplorerFinderActionKey: EnvironmentKey {
    static let defaultValue: ((URL) -> Void)? = nil
}
extension EnvironmentValues {
    var storageExplorerRevealInFinder: ((URL) -> Void)? {
        get { self[StorageExplorerFinderActionKey.self] }
        set { self[StorageExplorerFinderActionKey.self] = newValue }
    }
}

private struct StorageWorkspacePageScrollInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
extension EnvironmentValues {
    var storageWorkspacePageScrollInset: CGFloat {
        get { self[StorageWorkspacePageScrollInsetKey.self] }
        set { self[StorageWorkspacePageScrollInsetKey.self] = newValue }
    }
}

/// Page scrolling extends into the outer margin; cards keep the footer width.
struct StorageWorkspacePageScrollViewport: ViewModifier {
    @Environment(\.storageWorkspacePageScrollInset) private var trailingInset
    func body(content: Content) -> some View {
        content.padding(.trailing, -max(0, trailingInset))
    }
}

/// Reserve the native scrollbar lane so overlay and legacy scrollers cannot
/// cover cards or row actions. The containing panel keeps its complete border.
struct StorageWorkspaceScrollGutter: ViewModifier {
    static let overlayLane: CGFloat = 14
    private let duplicates: Bool
    private let balancesThumbnailInsets: Bool
    @State private var style = NSScroller.preferredScrollerStyle

    init(duplicates: Bool = false, balancesThumbnailInsets: Bool = false) {
        self.duplicates = duplicates
        self.balancesThumbnailInsets = balancesThumbnailInsets
    }

    static func trailingInset(duplicates: Bool, style: NSScroller.Style,
                              balancesThumbnailInsets: Bool = false) -> CGFloat {
        // A legacy scroller already reduces the available clip-view width.
        if balancesThumbnailInsets, style == .legacy {
            return max(0, overlayLane - NSScroller.scrollerWidth(for: .small, scrollerStyle: .legacy))
        }
        return duplicates && style == .legacy ? 6 : overlayLane
    }

    func body(content: Content) -> some View {
        let inset = Self.trailingInset(duplicates: duplicates, style: style,
                                       balancesThumbnailInsets: balancesThumbnailInsets)
        Group {
            if #available(macOS 14.0, *) {
                content.contentMargins(.trailing, inset, for: .scrollContent)
                    .contentMargins(.vertical, 4, for: .scrollIndicators)
            } else {
                content.safeAreaInset(edge: .trailing, spacing: 0) { Color.clear.frame(width: inset) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            style = NSScroller.preferredScrollerStyle
        }
    }
}

/// Search changes emphasis, never the measured sector geometry. Sorted paths let
/// bounded drawings find matching descendants without scanning the full inventory per sector.
struct StorageMapSearchResults: Sendable {
    let revision = UUID()
    let query: String
    private let paths: [String]
    var count: Int { paths.count }
    init(query: String, paths: [String]) {
        self.query = query
        self.paths = Set(paths).sorted()
    }
    private func lowerBound(_ key: String) -> Int {
        var low = 0, high = paths.count
        while low < high {
            let middle = (low + high) / 2
            if paths[middle] < key { low = middle + 1 } else { high = middle }
        }
        return low
    }
    private func contains(_ path: String) -> Bool {
        let index = lowerBound(path)
        return index < paths.count && paths[index] == path
    }
    private func descendantCount(_ path: String) -> Int {
        let prefix = path == "/" ? "/" : path + "/"
        let start = lowerBound(prefix)
        var low = start, high = paths.count
        // All descendants are contiguous in the sorted path index. Two binary
        // bounds keep hover counts independent of the number of search results.
        while low < high {
            let middle = (low + high) / 2
            if paths[middle].hasPrefix(prefix) { low = middle + 1 } else { high = middle }
        }
        return low - start - (path == "/" && contains(path) ? 1 : 0)
    }
    func matchCount(for node: StorageMapNode, in root: StorageMapNode) -> Int {
        if node.id.contains("#small-map-items") {
            return node.children.reduce(0) { $0 + matchCount(for: $1, in: root) }
        }
        if node.id.hasSuffix("#unexpanded") {
            let parentPath = String(node.id.dropLast("#unexpanded".count))
            let total = descendantCount(parentPath)
            guard let parent = root.route(to: parentPath)?.last else { return total }
            let covered = parent.children.filter { !$0.id.hasSuffix("#unexpanded") }
            // Real sibling sectors already account for their disjoint subtrees.
            return max(0, total - covered.reduce(0) { $0 + matchCount(for: $1, in: root) })
        }
        return (contains(node.id) ? 1 : 0) + descendantCount(node.id)
    }
    func matches(_ node: StorageMapNode, in root: StorageMapNode) -> Bool {
        if node.id.contains("#small-map-items") {
            return node.children.contains { matches($0, in: root) }
        }
        if node.id.hasSuffix("#unexpanded") { return matchCount(for: node, in: root) > 0 }
        return contains(node.id) || descendantCount(node.id) > 0
    }
}

private struct StorageMapRenderInput: Equatable {
    let node: StorageMapNode
    let size: CGSize
    let innerFraction: Double
    var rootRevision: UUID? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.node.revision == rhs.node.revision && lhs.size == rhs.size && lhs.innerFraction == rhs.innerFraction
            && lhs.rootRevision == rhs.rootRevision
    }
}

/// Expand the visible border without changing hit testing. The compact
/// Dashboard ring has only 12 pt per band, so scale its strokes and glow.
struct StorageMapSectorHighlight: View {
    let paths: [Path]
    var strokeScale: CGFloat = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: 14, y: 14)
            var outline = Path()
            for path in paths { outline.addPath(path) }
            var glow = context
            glow.addFilter(.shadow(color: scheme == .dark ? .cyan.opacity(0.75) : .blue.opacity(0.55), radius: 6 * strokeScale))
            glow.stroke(outline, with: .color(.blue.opacity(scheme == .dark ? 0.45 : 0.30)), style: StrokeStyle(lineWidth: 13 * strokeScale, lineCap: .round, lineJoin: .round))
            context.stroke(outline, with: .color(.cyan.opacity(0.9)), style: StrokeStyle(lineWidth: 6 * strokeScale, lineCap: .round, lineJoin: .round))
            context.stroke(outline, with: .color(.white), style: StrokeStyle(lineWidth: 3 * strokeScale, lineCap: .round, lineJoin: .round))
        }
        .padding(-14)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Hover updates the small highlight/details layers. The measured artwork and
/// keyboard/context controls keep a stable identity while the pointer moves.
private struct StorageMapBaseArtwork: View, Equatable {
    let drawing: StorageMapDrawing
    let cacheMode: Bool
    let scheme: ColorScheme
    var searchResults: StorageMapSearchResults? = nil
    var searchRoot: StorageMapNode? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.searchResults?.revision == rhs.searchResults?.revision && lhs.drawing.revision == rhs.drawing.revision && lhs.cacheMode == rhs.cacheMode && lhs.scheme == rhs.scheme
    }
    var body: some View {
        Canvas { context, _ in
            for segment in drawing.segments {
                guard let path = drawing.paths[segment.id] else { continue }
                let matches = searchResults?.matches(segment.node, in: searchRoot ?? segment.node) ?? true
                let fill = segment.fill(cacheMode: cacheMode, scheme: scheme)
                context.fill(path, with: .color(fill.opacity(matches ? 1 : 0.16)))
                if searchResults != nil && matches {
                    var emphasis = context; emphasis.clip(to: path)
                    emphasis.stroke(path, with: .color(scheme == .dark ? .white.opacity(0.85) : .blue.opacity(0.85)), lineWidth: 2)
                }
                var border = context; border.clip(to: path)
                border.stroke(path, with: .color(StorageWorkspacePalette.surface(scheme).opacity(0.4)), lineWidth: 0.45)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct StorageMapSectorControls: Equatable {
    let drawing: StorageMapDrawing
    let totalBytes: Int64
    let cacheMode: Bool
    let selectedPaths: Set<String>
    let onHighlight: (StorageMapNode) -> Void
    let onExplore: (StorageMapNode) -> Void
    let onFocus: (StorageMapNode) -> Void
    let onSelect: ((String) -> Void)?
    let onFileAction: (StorageMapFileAction, URL) -> Void
    var pointerActivation: StorageMapPointerActivation? = nil
    var onAddToSearch: ((URL) -> Void)? = nil
    var searchResults: StorageMapSearchResults? = nil
    var searchRoot: StorageMapNode? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.searchResults?.revision == rhs.searchResults?.revision && lhs.drawing.revision == rhs.drawing.revision && lhs.totalBytes == rhs.totalBytes
            && lhs.cacheMode == rhs.cacheMode && lhs.selectedPaths == rhs.selectedPaths
            && (lhs.onAddToSearch != nil) == (rhs.onAddToSearch != nil)
            && lhs.pointerActivation === rhs.pointerActivation
    }
}

/// The artwork has one SwiftUI graph. Sector hit targets reuse the existing native
/// keyboard anchors directly, avoiding hundreds of Button/menu/preference graphs
/// whenever an unprepared measured parent replaces its shallow preview.
private struct StorageMapControlLayer: NSViewRepresentable {
    let controls: StorageMapSectorControls
    let active: Bool
    @Environment(\.elephantoQuickHelpEnabled) private var helpEnabled
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var workspaceVisible
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation

    final class Host: NSView, KeyboardInteractionBoundary {
        var keyboardInteractionEnabled = true
        let artwork = NSHostingView(rootView: AnyView(EmptyView()))
        var sectors: [String: SectorView] = [:]
        var input: StorageMapSectorControls?
        var scheme: ColorScheme?
        var soundOnActivation = true
        var glass = ElephantoLiquidGlass.defaultChoice
        var popover: NSPopover?
        private var helpPresentationEnabled = true
        func setHelpPresentationEnabled(_ enabled: Bool) {
            if !enabled { popover?.close(); popover = nil }
            // Native tooltip registration is per sector. A parent update that
            // leaves the help state unchanged must not re-register every target.
            guard helpPresentationEnabled != enabled else { return }
            helpPresentationEnabled = enabled
            for sector in sectors.values { sector.toolTip = enabled ? SectorView.navigationHelp : nil }
        }
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            artwork.sizingOptions = []
            artwork.autoresizingMask = [.width, .height]
            addSubview(artwork)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            if artwork.frame != bounds { artwork.frame = bounds }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { popover?.close(); popover = nil }
        }
        var acceptsActions: Bool { keyboardInteractionEnabled && window != nil && !isHiddenOrHasHiddenAncestor }
        func update(_ controls: StorageMapSectorControls, scheme: ColorScheme) {
            let redraw = input?.drawing.revision != controls.drawing.revision || self.scheme != scheme
                || input?.searchResults?.revision != controls.searchResults?.revision
            input = controls; self.scheme = scheme
            if redraw {
                artwork.rootView = AnyView(StorageMapBaseArtwork(drawing: controls.drawing,
                    cacheMode: controls.cacheMode, scheme: scheme, searchResults: controls.searchResults, searchRoot: controls.searchRoot).equatable().environment(\.colorScheme, scheme))
            }
            let kept = Set(controls.drawing.segments.map(\.id))
            for id in Array(sectors.keys) where !kept.contains(id) { sectors.removeValue(forKey: id)?.removeFromSuperview() }
            for segment in controls.drawing.segments {
                guard let path = controls.drawing.paths[segment.id] else { continue }
                let view = sectors[segment.id] ?? SectorView(frame: .zero)
                if view.superview == nil {
                    sectors[segment.id] = view
                    addSubview(view)
                    if helpPresentationEnabled { view.toolTip = SectorView.navigationHelp }
                }
                view.owner = self; view.nodeID = segment.id
                let rect = path.boundingRect
                view.frame = CGRect(x: rect.minX, y: rect.minY, width: max(6, rect.width), height: max(6, rect.height))
                view.hitPath = path.offsetBy(dx: -rect.minX, dy: -rect.minY).cgPath
                let explains = segment.node.children.isEmpty && segment.node.target == nil
                view.name = explains ? "Explain " + segment.node.name : "Explore " + segment.node.name + ", "
                    + (segment.node.bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: segment.node.bytes, countStyle: .file))
                view.identifier = NSUserInterfaceItemIdentifier("elephanto-clickable-" + view.name)
                view.onFocus = { [weak self, weak view] in
                    guard let self, self.acceptsActions, let id = view?.nodeID,
                          let node = self.input?.drawing.nodes[id] else { return }
                    self.input?.onFocus(node)
                }
                view.action = { [weak view] in view?.activate(clicks: nil) }
                let selected = LargeFolderSelection.isSelected(segment.id, in: controls.selectedPaths)
                if selected {
                    if view.selectedMarker.superview == nil { view.addSubview(view.selectedMarker) }
                    view.selectedMarker.identifier = NSUserInterfaceItemIdentifier("storage-map-selected-" + segment.id)
                    view.selectedMarker.frame = view.bounds
                } else { view.selectedMarker.removeFromSuperview() }
            }
        }
        func explain(_ node: StorageMapNode, from view: NSView) {
            guard let input else { return }
            let popup = NSPopover()
            popup.behavior = .transient
            popup.contentViewController = NSHostingController(rootView: VStack(alignment: .leading, spacing: 10) {
                StorageMapAggregateExplanation(name: node.name, bytes: node.bytes, total: input.totalBytes)
                ElephantoDialogAction(kind: .done) { [weak popup] in popup?.close() }
                    .keyboardControlLabel("Close measured contents details")
            }.padding(14).frame(width: 320)
                .environment(\.elephantoLiquidGlass, glass)
                .keyboardNavigationScope { [weak popup] in popup?.close() })
            popover?.close(); popover = popup
            popup.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        }
    }

    final class SectorView: KeyboardControlAnchor.View {
        static let navigationHelp = "Click to highlight or clear a highlight. Double-click or press Return to explore a folder. Right-click for actions."
        weak var owner: Host?
        var nodeID = ""
        var hitPath = CGPath(rect: .zero, transform: nil)
        let selectedMarker = NSView()
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            preservesDistinctFocus = true; drawsKeyboardFocus = false; pointerFeedbackEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let owner, owner.acceptsActions, enabled,
                  hitPath.contains(convert(point, from: superview)) else { return nil }
            return self
        }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            guard hitPath.contains(convert(event.locationInWindow, from: nil)) else { return }
            let count = owner?.input?.pointerActivation?.consume(for: nodeID, at: ProcessInfo.processInfo.systemUptime) ?? event.clickCount
            activate(clicks: count)
        }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { name }
        override func accessibilityHelp() -> String? { Self.navigationHelp }
        override func accessibilityPerformPress() -> Bool { activate(clicks: nil); return true }
        func activate(clicks: Int?) {
            guard let owner, owner.acceptsActions, let input = owner.input,
                  let node = input.drawing.nodes[nodeID] else { return }
            ElephantoSoundPlayer.performControlActivation(automaticSound: owner.soundOnActivation) {
                if node.children.isEmpty && node.target == nil { owner.explain(node, from: self) }
                else if let clicks {
                    if clicks >= 2 { input.onExplore(node) } else { input.onHighlight(node) }
                } else if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.keyCode == 49,
                          let target = node.target, let select = input.onSelect { select(target) }
                else { input.onExplore(node) }
            }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let owner, owner.acceptsActions, let input = owner.input,
                  let node = input.drawing.nodes[nodeID], let path = node.target
                    ?? (node.isDirectory && node.id.hasPrefix("/") ? node.id : nil) else { return nil }
            let menu = NSMenu()
            func add(_ title: String, symbol: String, command: String) {
                let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = command
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }
            if !input.cacheMode, input.onSelect != nil, node.target != nil {
                let selected = LargeFolderSelection.isSelected(node.id, in: input.selectedPaths)
                add((selected ? "Deselect " : "Select ") + (node.isDirectory ? "Folder" : "File"),
                    symbol: selected ? "checkmark.square.fill" : "square", command: "select")
                menu.addItem(.separator())
            }
            if input.onAddToSearch != nil {
                add("Add to Search", symbol: "magnifyingglass", command: "search")
                if !input.cacheMode { menu.addItem(.separator()) }
            }
            if !input.cacheMode {
                for action in StorageMapFileAction.allCases where !node.isDirectory || action != .open {
                    add(action.rawValue, symbol: action.symbol, command: action.rawValue)
                }
            }
            _ = path // Eligibility is checked before exposing any action.
            return menu.items.isEmpty ? nil : menu
        }
        @objc private func menuAction(_ sender: NSMenuItem) {
            guard let owner, owner.acceptsActions, let input = owner.input,
                  let node = input.drawing.nodes[nodeID], let command = sender.representedObject as? String,
                  let path = node.target ?? (node.isDirectory && node.id.hasPrefix("/") ? node.id : nil) else { return }
            ElephantoSoundPlayer.performControlActivation(automaticSound: owner.soundOnActivation) {
                if command == "select", let target = node.target { input.onSelect?(target) }
                else if command == "search" { input.onAddToSearch?(URL(fileURLWithPath: path)) }
                else if let action = StorageMapFileAction(rawValue: command) { input.onFileAction(action, URL(fileURLWithPath: path)) }
            }
        }
    }

    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ view: Host, context: Context) {
        view.keyboardInteractionEnabled = enabled; view.soundOnActivation = soundOnActivation
        view.glass = context.environment.elephantoLiquidGlass
        let hidden = !active || !workspaceVisible
        view.setHelpPresentationEnabled(helpEnabled && !hidden)
        if view.input != controls || view.scheme != scheme { view.update(controls, scheme: scheme) }
        if view.isHidden != hidden { view.isHidden = hidden }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? { controls.drawing.size }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.setHelpPresentationEnabled(false); view.input = nil }
}

private struct StorageMapFocusedBranchInput: Equatable {
    let path: String?
    let rootRevision: UUID
}

private struct StorageMapPreparedBranch: Sendable {
    let node: StorageMapNode
    let colors: [String: StorageMapColor]
}

/// Invalidating queued navigation is bookkeeping, not a rendered state change.
/// Keep it outside SwiftUI publication until the native action has returned.
private final class StorageMapNavigationOwner {
    var generation = UUID()
}

/// Mouse bookkeeping does not publish or redraw the measured map. The snapshot
/// belongs to one sector and one activation, including deferred SwiftUI actions.
final class StorageMapPointerActivation {
    private var pending: (path: String, count: Int, time: TimeInterval)?
    func record(path: String?, count: Int, at time: TimeInterval) {
        pending = path.map { ($0, count, time) }
    }
    func consume(for path: String, at time: TimeInterval) -> Int? {
        defer { self.pending = nil }
        guard let pending, pending.path == path, time >= pending.time,
              time - pending.time < 2 else { return nil }
        return pending.count
    }
}

/// Interpolate only one bounded scalar, not the intrinsic label width and
/// trailing alignment independently. Lay out all child geometry at that sample.
/// Nested control-specific feedback still owns its own lift/tilt animation.
struct ExplorerCaptionSlideProgress<Content: View>: View, Animatable {
    var animatableData: CGFloat
    let content: (CGFloat) -> Content

    var body: some View {
        content(min(1, max(0, animatableData))).transaction { $0.animation = nil }
    }
}

/// A fixed trailing edge lets the glyph travel left with the opening caption.
/// Keep the same label mounted through entry, reversal and exit.
struct ExplorerSlideCaption: View {
    let text: String
    let width: CGFloat
    let height: CGFloat
    let marker: String

    var body: some View {
        Color.clear.frame(width: width, height: height)
            .overlay(alignment: .leading) {
                Text(text)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1).fixedSize()
                    .padding(.leading, 3)
            }
            .clipped()
            .background(NativeLayoutMarker(marker).allowsHitTesting(false))
            .accessibilityHidden(true)
    }
}

/// A single trailing-anchored surface: the leading glyph moves as the caption opens behind it.
private struct ExplorerIconSlideLabel: View {
    let symbol: String
    let caption: String
    let captionWidth: CGFloat
    let height: CGFloat
    let iconWidth: CGFloat
    let iconSize: CGFloat
    let glyphMarker: String
    let captionMarker: String
    var highlighted = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme

    var body: some View {
        let accent = StorageWorkspacePalette.explorerAccent(theme, scheme)
        let shape = RoundedRectangle(cornerRadius: 8)
        HStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .frame(width: iconWidth)
                .overlay(NativeLayoutMarker(glyphMarker).allowsHitTesting(false))
            ExplorerSlideCaption(text: caption, width: captionWidth, height: height, marker: captionMarker)
        }
        .padding(.horizontal, 6)
        .foregroundStyle(accent)
        .frame(height: height)
        .fixedSize(horizontal: true, vertical: false)
        .clipped()
        .elephantoBalancedGlass(tint: accent, radius: 8, surface: .control)
        .background {
            shape.fill(accent.opacity(highlighted ? 0.13 : 0.07))
        }
        .overlay(shape.strokeBorder(highlighted ? accent : StorageWorkspacePalette.explorerEdge(scheme))
            .allowsHitTesting(false))
        .overlay {
            if highlighted {
                NativeLayoutMarker("explorer-header-back-hover-fill").allowsHitTesting(false)
            }
        }
        .contentShape(shape)
    }
}

struct ExplorerMapResetButton: View {
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    @State private var hovered = false
    private var motion = ElephantoMotion()

    var body: some View {
        let expanded = hovered && enabled && visible
        ExplorerCaptionSlideProgress(animatableData: expanded ? 1 : 0) { progress in
            let reveal = 68 * progress
            return KeyboardButton(action: action) {
                ExplorerIconSlideLabel(symbol: "scope", caption: "Reset map", captionWidth: reveal,
                    height: 26, iconWidth: 14, iconSize: 12,
                    glyphMarker: "storage-map-reset-glyph-scope", captionMarker: "storage-map-reset-label")
                    .overlay(NativeLayoutMarker("storage-map-home-icon").allowsHitTesting(false))
            }
            .buttonStyle(.plain).elephantoClickableShape(cornerRadius: 8)
            .keyboardControlLabel("Return to scanned folder map")
            .quickHelp("Return to scanned folder")
            .frame(width: 26 + reveal)
            .background(StorageIntroHoverRegion(identifier: "storage-map-reset-hover", enabled: enabled && visible, slidesCaption: true) {
                hovered = $0 != nil
            })
            .frame(width: 94, alignment: .trailing)
        }
        .animation(motion.captionSlide, value: expanded)
        .onChange(of: enabled && visible) { if !$0 { hovered = false } }
        .onDisappear { hovered = false }
    }
}

struct StorageSunburstView: View {
    let root: StorageMapNode
    let measured: Bool
    var cacheMode = false
    var liveRootBytes: Int64? = nil
    var explorerRescanBytes: Int64? = nil
    var homeRoot = FileManager.default.homeDirectoryForCurrentUser
    var horizontalInset: CGFloat = 8
    var scanStatus: String? = nil
    var accessDeniedCount = 0
    var scanEnabled = true
    var onScan: (() -> Void)? = nil
    var onCancelScan: (() -> Void)? = nil
    var selectedPaths: Set<String> = []
    var searchResults: StorageMapSearchResults? = nil
    var searchPending = false
    var closeSearchHint: String? = nil
    var focusedPath: String? = nil
    var followsFocusedPath = true
    var focusFeedbackTrigger: UInt64 = 0
    var resetToken: UUID? = nil
    var resetEnabled = true
    var onReset: (() -> Void)? = nil
    var usesExplorerNavigationControls = false
    var onBack: ((String) -> Void)? = nil
    var focusBinding: Binding<String?>? = nil
    var onAddToSearch: ((URL) -> Void)? = nil
    var loadChildren: ((String) async -> StorageMapNode?)? = nil
    var onColorsChanged: (([String: StorageMapColor]) -> Void)? = nil
    var onFileAction: ((StorageMapFileAction, URL) -> Void)? = nil
    var onDialFeedback: (() -> Void)? = nil
    @Environment(\.storageFullDiskAccessGranted) private var fullDiskAccess
    var onSelect: ((String) -> Void)? = nil
    let onReveal: (String) -> Void
    @State private var trail: [StorageMapNode] = []
    @State private var navigationOwner = StorageMapNavigationOwner()
    @State private var pointerActivation = StorageMapPointerActivation()
    private var navigationGeneration: UUID {
        get { navigationOwner.generation }
        nonmutating set { navigationOwner.generation = newValue }
    }
    @State private var loadedBranch: StorageMapNode?
    @State private var hovered: StorageMapNode?
    @State private var identifiedPath: String?
    @State private var suppressedHoverID: String?
    // Retained native sector controls must read the current owner value rather
    // than toggle a map-local copy that a drawing refresh can clear separately.
    private var externalFocus: String? {
        if let focusBinding { return focusBinding.wrappedValue }
        return focusedPath
    }
    private var highlightedPath: String? {
        if let focusBinding { return focusBinding.wrappedValue }
        return identifiedPath
    }
    private func setHighlightedPath(_ path: String?) {
        identifiedPath = path
        if let focusBinding { focusBinding.wrappedValue = path }
    }
    @State private var drawing = StorageMapDrawing()
    // Keep the root and two recent control layers mounted. Returning to a large
    // parent must not destroy and recreate hundreds of native keyboard anchors.
    @State private var controlDrawings: [StorageMapDrawing] = []
    @State private var drawingRootRevision: UUID?
    @State private var preparedBranches: [String: StorageMapPreparedBranch] = [:]
    @State private var preparedBranchOrder: [String] = []
    @State private var previewURL: URL?
    @Environment(\.isEnabled) private var inputEnabled
    @Environment(\.storageWorkspaceIsVisible) private var workspaceIsVisible
    @State private var dialFeedback = StorageMapDialFeedbackState()
    @AppStorage(StorageMapDialSound.preferenceKey) private var mapDialSoundEnabled = true
    @AppStorage("controlSoundsEnabled") private var controlSoundsEnabled = true
    @Environment(\.colorScheme) private var scheme
    private var motion = ElephantoMotion()
    private var current: StorageMapNode {
        let node = trail.last ?? root
        return loadedBranch?.id == node.id ? loadedBranch! : preparedBranches[node.id]?.node ?? node
    }
    private var innerFraction: Double { cacheMode ? (measured ? 0.48 : 0.60) : 0.42 }
    // Only the drawing borrows the narrower gutter. Text and controls keep 8 pt.
    private var labelInset: CGFloat { cacheMode ? 0 : max(0, 8 - horizontalInset) }
    private func size(_ bytes: Int64) -> String { bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    private func selected(_ node: StorageMapNode) -> Bool {
        LargeFolderSelection.isSelected(node.id, in: selectedPaths)
    }
    private var centerLocation: some View {
        VStack(spacing: 6) {
            Image(systemName: trail.isEmpty ? "house.fill" : "arrow.left")
                .font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
                .background(NativeLayoutMarker(trail.isEmpty ? "storage-map-center-home-icon" : "storage-map-center-back-icon"))
            Text(cacheMode && trail.isEmpty ? "Cache Review" : current.id == "/" ? StorageExplorerLocationLabel.computerName
                : current.name.isEmpty ? "Storage" : current.name)
                .font(.system(size: cacheMode ? 14 : 15, weight: .semibold))
                .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.65)
                .accessibilityIdentifier("storage-map-location-name")
            if measured {
                RollingStorageSizeText(text: size(trail.isEmpty ? liveRootBytes ?? current.bytes : current.bytes),
                    bytes: trail.isEmpty ? liveRootBytes ?? current.bytes : current.bytes)
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white.opacity(0.9))
                    .background(NativeLayoutMarker("storage-map-center-size"))
                    .background(NativeLayoutMarker("storage-map-measurement-" + current.id + "-" + String(current.bytes)))
            }
        }
    }
    private func rescanCenter(bytes: Int64, diameter: CGFloat) -> some View {
        let compact = diameter < 96
        let amount = bytes > 0 ? size(bytes) : "Starting…"
        let scope = trail.isEmpty ? "so far" : "at scan root"
        return VStack(spacing: compact ? 1 : 3) {
            Text("Rescan in Progress")
                .font(.system(size: compact ? 10 : 12, weight: .semibold))
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.72)
                .frame(maxWidth: diameter * 0.70)
                .overlay(NativeLayoutMarker("explorer-map-rescan-status"))
            Text(amount)
                .font(.system(size: compact ? 12 : 16, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
                .overlay(NativeLayoutMarker("explorer-map-rescan-value"))
            if bytes > 0 && (!compact || !trail.isEmpty) {
                Text(scope)
                    .font(.system(size: compact ? 9 : 11, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rescan in Progress")
        .accessibilityValue(bytes > 0 ? amount + " measured so far" + (trail.isEmpty ? "" : " at scan root") : amount)
        .accessibilityIdentifier("explorer-map-rescan-progress")
        .overlay(NativeLayoutMarker("explorer-map-rescan-progress"))
    }
    private func centerLabel(diameter: CGFloat) -> some View {
        Group {
            if let explorerRescanBytes {
                rescanCenter(bytes: explorerRescanBytes, diameter: diameter)
            } else {
                centerLocation
            }
        }
        .overlay(NativeLayoutMarker("storage-map-center-text-layout").allowsHitTesting(false))
        .overlay(NativeLayoutMarker("storage-map-current-branch-" + current.id).allowsHitTesting(false))
        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(RadialGradient(colors: [Color(red: 0.26, green: 0.30, blue: 0.34), Color(red: 0.13, green: 0.16, blue: 0.20)], center: .center, startRadius: 0, endRadius: 110), in: Circle())
        .overlay(Circle().strokeBorder(hovered?.id == current.id ? Color.white : Color(red: 0.68, green: 0.74, blue: 0.78), lineWidth: 2.5).allowsHitTesting(false))
        .overlay {
            StorageMapScanActivity(scanning: scanStatus != nil)
                .allowsHitTesting(false).accessibilityHidden(true)
                .overlay(NativeLayoutMarker("storage-map-scan-indicator").allowsHitTesting(false))
        }
        .overlay(NativeLayoutMarker("storage-map-center-layout").allowsHitTesting(false))
    }
    @Environment(\.elephantoAccentTheme) private var navigationTheme
    private var navigationTint: Color { StorageWorkspacePalette.explorerAccent(navigationTheme, scheme) }

    private var heading: some View {
        HStack(spacing: usesExplorerNavigationControls ? 4 : 8) {
            if trail.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "chart.pie.fill").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(usesExplorerNavigationControls ? navigationTint : Color.blue)
                        .frame(width: 22, height: 22)
                        .background((usesExplorerNavigationControls ? navigationTint : Color.blue).opacity(0.13),
                            in: RoundedRectangle(cornerRadius: 5))
                        .overlay(NativeLayoutMarker("storage-map-title-icon").allowsHitTesting(false))
                        .accessibilityHidden(true)
                    Text("Elephanto View").font(ElephantoTypography.sectionTitle).fixedSize()
                        .overlay(NativeLayoutMarker("storage-map-heading-title").allowsHitTesting(false))
                }
            } else if let branchID = trail.last?.id {
                KeyboardButton { showParent(from: branchID) } label: {
                    Label("Back", systemImage: "chevron.left").font(.system(size: 12, weight: .semibold))
                        .padding(.vertical, 4).padding(.horizontal, 5)
                }.elephantoPlainGlassButton().elephantoClickableShape(cornerRadius: 6)
                    .keyboardControlLabel("Show parent folder in storage map")
            }
            Spacer(minLength: 0)
            Group {
                if usesExplorerNavigationControls {
                    ExplorerMapResetButton { showInitialMap() }
                        .environment(\.keyboardOutlineTint, navigationTint)
                } else {
                    KeyboardButton { showInitialMap() } label: {
                        Image(systemName: "house").font(.system(size: 12, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .overlay(NativeLayoutMarker("storage-map-home-icon").allowsHitTesting(false))
                    }
                    .elephantoPlainGlassButton().elephantoClickableShape(cornerRadius: 6)
                    .environment(\.keyboardOutlineTint, nil)
                    .keyboardControlLabel("Return to scanned folder map")
                    .quickHelp("Return to the initial map for " + root.id)
                }
            }
            .disabled(onReset == nil ? trail.isEmpty : !resetEnabled)
            Group {
                if onReset != nil && trail.isEmpty {
                    KeyboardButton { showInitialMap() } label: { mapLocationLabel }
                        .elephantoPlainGlassButton().disabled(!resetEnabled)
                        .keyboardControlLabel("Reset Explorer from map root name")
                } else { mapLocationLabel }
            }
            .layoutPriority(!cacheMode && onReset != nil ? -1 : 0)
        }
        .font(.system(size: 12)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
        .frame(height: 24)
        .overlay(NativeLayoutMarker("folder-map-heading").allowsHitTesting(false))
    }
    private var mapLocationLabel: some View {
        let folder = Image(systemName: "folder")
            .foregroundStyle(trail.isEmpty ? StorageWorkspacePalette.secondary(scheme) : itemColor(current))
            .accessibilityHidden(true)
            .overlay(NativeLayoutMarker("storage-map-location-icon").allowsHitTesting(false))
            .padding(.trailing, 6)
        return HStack(spacing: 0) {
            if usesExplorerNavigationControls {
                // Spend scarce header space on the folder name before its decorative icon.
                ViewThatFits(in: .horizontal) {
                    folder.fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            } else {
                folder
            }
            Text(current.id == "/" ? StorageExplorerLocationLabel.computerName : current.name)
                .layoutPriority(usesExplorerNavigationControls ? 1 : 0)
                .overlay(NativeLayoutMarker("storage-map-location-name-text").allowsHitTesting(false))
        }.lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 4).padding(.vertical, 3).quickHelp(current.id)
            .overlay(NativeLayoutMarker("storage-map-location-layout").allowsHitTesting(false))
    }
    private func itemColor(_ node: StorageMapNode) -> Color {
        if let segment = drawing.segments.first(where: { $0.id == node.id }) {
            return segment.fill(cacheMode: cacheMode, scheme: scheme)
        }
        // A drilled folder is now the center, outside the sector drawing. Keep
        // its assigned scan-root color rather than adopting a child's color.
        if cacheMode { return StorageWorkspacePalette.color(node.tone, cacheMode: true, scheme: scheme) }
        return (node.mapColor ?? .remainder).color
    }
    private func afterNativeActivation(_ change: @escaping () -> Void) {
        guard inputEnabled, workspaceIsVisible else { return }
        let generation = UUID(); navigationGeneration = generation
        DispatchQueue.main.async {
            guard inputEnabled, workspaceIsVisible, navigationGeneration == generation else { return }
            change()
        }
    }
    private func showParent(from branchID: String) {
        // A no-op activation can invalidate queued work without redrawing this
        // button. Validate the live branch, not a token captured at render time.
        guard inputEnabled, workspaceIsVisible, trail.last?.id == branchID else { return }
        afterNativeActivation {
            guard trail.last?.id == branchID else { return }
            _ = trail.popLast()
            loadedBranch = nil; hovered = nil; suppressedHoverID = nil
            setHighlightedPath(nil)
            onBack?(branchID)
        }
    }
    private func showInitialMap() {
        guard onReset == nil || resetEnabled else { return }
        afterNativeActivation {
            restoreInitialMapState()
            onReset?()
        }
    }
    private func restoreInitialMapState() {
        navigationGeneration = UUID()
        trail.removeAll(keepingCapacity: true)
        loadedBranch = nil; hovered = nil; suppressedHoverID = nil
        setHighlightedPath(nil)
    }
    private func highlight(_ node: StorageMapNode) {
        afterNativeActivation {
            hovered = nil
            if highlightedPath == node.id {
                setHighlightedPath(nil)
                suppressedHoverID = node.id
            } else {
                suppressedHoverID = nil
                setHighlightedPath(node.id)
                if let target = node.target { onReveal(target) }
            }
        }
    }
    private func updateHover(_ node: StorageMapNode?) {
        if suppressedHoverID != node?.id { suppressedHoverID = nil }
        let next = node?.id == suppressedHoverID ? nil : node
        if hovered?.id != next?.id { hovered = next }
    }
    private func explore(_ node: StorageMapNode) {
        afterNativeActivation {
            let ancestors = current.route(to: node.id).map { Array($0.dropFirst()) } ?? [node]
            hovered = nil
            suppressedHoverID = nil
            setHighlightedPath(node.id)
            if let target = node.target { onReveal(target) }
            if !node.children.isEmpty || node.isDirectory {
                loadedBranch = nil
                trail.append(contentsOf: ancestors)
            }
        }
    }
    private func refreshedCacheTrail(in map: StorageMapNode) -> [StorageMapNode] {
        guard cacheMode else { return [] }
        for ancestor in trail.reversed() {
            if let route = map.route(to: ancestor.id) { return Array(route.dropFirst()) }
        }
        return []
    }
    private func perform(_ action: StorageMapFileAction, url: URL) {
        guard !cacheMode else { return }
        if let onFileAction { onFileAction(action, url); return }
        switch action {
        case .open: NSWorkspace.shared.open(url)
        case .quickLook: previewURL = url
        case .copy: NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([url as NSURL])
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    /// Resolve only against this bounded drawing. A list selection must never
    /// load a branch or search the full measured inventory to find its sector.
    private var focusedSectorID: String? {
        guard let path = highlightedPath else { return nil }
        if drawing.nodes[path] != nil { return path }
        guard !followsFocusedPath else { return nil }
        func score(_ node: StorageMapNode) -> Int? {
            if node.id == path { return node.id.utf8.count + 1 }
            if node.id.contains("#small-map-items") { return node.children.compactMap(score).max() }
            let parent = node.id.hasSuffix("#unexpanded") ? String(node.id.dropLast("#unexpanded".count)) : node.id
            let prefix = parent == "/" ? "/" : parent + "/"
            if (node.isDirectory || !node.children.isEmpty || node.id.hasSuffix("#unexpanded")), path.hasPrefix(prefix) {
                return parent.utf8.count + (node.id.hasSuffix("#unexpanded") ? 1 : 0)
            }
            return nil
        }
        return drawing.segments.compactMap { segment -> (String, Int)? in
            score(segment.node).map { (segment.id, $0) }
        }.max { $0.1 < $1.1 }?.0
    }
    private var sectorArtwork: some View {
        let focus = focusedSectorID
        var emphasizedIDs = Set<String>()
        let emphasizedPaths: [Path] = [hovered?.id, focus, highlightedPath].compactMap { id in
            guard let id, emphasizedIDs.insert(id).inserted else { return nil }
            return drawing.paths[id]
        }
        return ZStack {
            Canvas { context, _ in
                guard !selectedPaths.isEmpty else { return }
                var selectedOutline = Path()
                for segment in drawing.segments {
                    if cacheMode {
                        guard selected(segment.node), let path = drawing.paths[segment.id] else { continue }
                        var border = context; border.clip(to: path)
                        border.stroke(path, with: .color(.blue.opacity(0.8)), lineWidth: 4.5)
                        border.stroke(path, with: .color(.white), lineWidth: 2.5)
                    } else if selected(segment.node), let path = drawing.paths[segment.id] {
                        selectedOutline.addPath(path)
                    }
                }
                // Persist for every checked sector, independently of the one
                // transient focus pulse. One combined path keeps drawing bounded.
                if !selectedOutline.isEmpty {
                    var glow = context
                    glow.addFilter(.shadow(color: .cyan.opacity(0.85), radius: 4))
                    glow.stroke(selectedOutline, with: .color(.blue), lineWidth: 7)
                    context.stroke(selectedOutline, with: .color(.cyan), lineWidth: 4)
                    context.stroke(selectedOutline, with: .color(.white), lineWidth: 2)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            if !emphasizedPaths.isEmpty {
                StorageMapSectorHighlight(paths: emphasizedPaths)
            }
            if let focus, let path = drawing.paths[focus] {
                if !followsFocusedPath {
                    StorageMapFocusFeedback(path: path.cgPath,
                        token: "\(focus)-\(focusFeedbackTrigger)-\(drawing.revision)",
                        animated: motion.enabled && inputEnabled && workspaceIsVisible)
                        .frame(width: drawing.size.width, height: drawing.size.height)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                let bounds = path.boundingRect
                NativeLayoutMarker("storage-map-focused-sector-" + focus)
                    .frame(width: bounds.width, height: bounds.height)
                    .position(x: bounds.midX, y: bounds.midY).allowsHitTesting(false)
            }
        }
    }
    private func updateDrawing(_ input: StorageMapRenderInput) {
        // onChange supplies the new value; captured view properties can still
        // refer to the previous scan during the same SwiftUI update transaction.
        let node = input.node, size = input.size, fraction = input.innerFraction
        let revision = input.rootRevision ?? node.revision
        var retained = drawingRootRevision == revision ? controlDrawings : []
        drawingRootRevision = revision
        if let cached = retained.first(where: {
            $0.id == node.id && $0.nodeRevision == node.revision && $0.size == size && $0.innerFraction == fraction
        }) {
            drawing = cached; return
        }
        let next = StorageMapDrawing(root: node, size: size, innerFraction: fraction)
        retained.removeAll { $0.id == next.id }
        retained.append(next)
        while retained.count > 3 {
            let victim = retained.firstIndex { $0.id != root.id && $0.id != next.id } ?? 0
            retained.remove(at: victim)
        }
        controlDrawings = retained
        drawing = next
    }
    private func rememberBranch(_ prepared: StorageMapPreparedBranch) {
        let id = prepared.node.id
        preparedBranches[id] = prepared
        preparedBranchOrder.removeAll { $0 == id }; preparedBranchOrder.append(id)
        while preparedBranchOrder.count > 4 { preparedBranches.removeValue(forKey: preparedBranchOrder.removeFirst()) }
    }
    private func prepareBranch(_ loaded: StorageMapNode, ancestor: StorageMapNode?) async -> StorageMapPreparedBranch? {
        let ancestor = ancestor ?? root
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let node = StorageMapColor.assigning(loaded, start: ancestor.mapStart ?? -.pi / 2,
                end: ancestor.mapEnd ?? 1.5 * .pi, depth: ancestor.mapDepth, hidden: ancestor.hidden,
                palette: ancestor.mapPalette, hueOffset: ancestor.mapHueOffset)
            try Task.checkCancellation()
            return StorageMapPreparedBranch(node: node, colors: StorageMapColor.index(node))
        }
        return try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    private var chart: some View {
        GeometryReader { geometry in
            ZStack {
                if measured && current.bytes > 0 {
                    ForEach(controlDrawings, id: \.id) { controls in
                        let active = controls.id == current.id
                        StorageMapControlLayer(controls: StorageMapSectorControls(drawing: controls,
                            totalBytes: controls.totalBytes,
                            cacheMode: cacheMode, selectedPaths: selectedPaths,
                            onHighlight: highlight, onExplore: explore, onFocus: { updateHover($0) },
                            onSelect: onSelect, onFileAction: perform, pointerActivation: pointerActivation,
                            onAddToSearch: onAddToSearch, searchResults: searchResults, searchRoot: current), active: active)

                    }
                    sectorArtwork
                } else { Circle().stroke(Color.secondary.opacity(0.12), lineWidth: 26).padding(30) }
                let diameter = min(geometry.size.width, geometry.size.height) * (innerFraction - 0.012)
                let center = centerLabel(diameter: diameter).frame(width: diameter, height: diameter)
                if explorerRescanBytes != nil {
                    // Keep the readout bright and passive while reset is disabled.
                    // Back in the heading still navigates a drilled-in chart.
                    center.allowsHitTesting(false)
                } else if onReset != nil && !cacheMode && trail.isEmpty {
                    KeyboardButton { showInitialMap() } label: {
                        center.contentShape(Circle())
                    }.customPointerFeedback().buttonStyle(.plain).disabled(!resetEnabled)
                        .keyboardControlLabel("Reset Explorer to initial scan view")
                        .quickHelp("Clear selections, search, filters and expanded folders without rescanning.")
                } else if cacheMode && trail.isEmpty {
                    KeyboardButton { showInitialMap() } label: {
                        center.contentShape(Circle())
                    }.customPointerFeedback().buttonStyle(.plain).disabled(!resetEnabled)
                        .keyboardControlLabel("Return to Cache Review home")
                        .quickHelp("Return to the full measured cache map without rescanning.")
                } else if trail.isEmpty { center }
                else if let branchID = trail.last?.id {
                    KeyboardButton { showParent(from: branchID) } label: {
                        center.contentShape(Circle())
                    }.customPointerFeedback(onKeyboardFocus: { hovered = current }).buttonStyle(.plain)
                        .keyboardControlLabel("Back to parent storage map")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
            .overlay(alignment: .topTrailing) {
                if cacheMode && !trail.isEmpty {
                    KeyboardButton { showInitialMap() } label: {
                        Image(systemName: "house.fill").font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .foregroundStyle(StorageWorkspacePalette.ink(scheme))
                            .elephantoBalancedGlass(radius: 7, surface: .control)
                            .background(StorageWorkspacePalette.surface(scheme), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).elephantoClickableShape(cornerRadius: 7).disabled(!resetEnabled)
                        .keyboardControlLabel("Return to Cache Review home")
                        .quickHelp("Return to the full measured cache map without rescanning.")
                        .padding(2)
                }
            }
            .onAppear { updateDrawing(StorageMapRenderInput(node: current, size: geometry.size,
                innerFraction: innerFraction, rootRevision: root.revision)) }
            .onChange(of: StorageMapRenderInput(node: current, size: geometry.size, innerFraction: innerFraction, rootRevision: root.revision)) { input in
                updateDrawing(input)
            }
            .background(StorageMapPointerEvents(enabled: inputEnabled && workspaceIsVisible, click: { point, count in
                let node = point.flatMap { drawing.hit(at: $0, in: geometry.size, innerFraction: innerFraction)?.node }
                pointerActivation.record(path: node?.id, count: count, at: ProcessInfo.processInfo.systemUptime)
            }) { point, time in
                let node = point.flatMap { drawing.hit(at: $0, in: geometry.size, innerFraction: innerFraction)?.node }
                if dialFeedback.crossed(node?.id, at: time,
                    enabled: inputEnabled && workspaceIsVisible && mapDialSoundEnabled && controlSoundsEnabled) {
                    if let onDialFeedback { onDialFeedback() } else { StorageMapDialSound.play() }
                }
                updateHover(node)
                let insideBack = point.map { point in
                    (cacheMode ? resetEnabled : onReset == nil ? !trail.isEmpty : resetEnabled) && hypot(point.x - geometry.size.width / 2, point.y - geometry.size.height / 2)
                        < min(geometry.size.width, geometry.size.height) * innerFraction / 2
                } ?? false
                if node != nil || insideBack { NSCursor.pointingHand.set() }
                else if NSCursor.current === NSCursor.pointingHand { NSCursor.arrow.set() }
            })
            .onChange(of: workspaceIsVisible) { visible in
                if !visible {
                    navigationGeneration = UUID()
                    hovered = nil
                    _ = dialFeedback.crossed(nil, at: ProcessInfo.processInfo.systemUptime, enabled: false)
                }
            }
        }.overlay(NativeLayoutMarker("storage-map-canvas-layout").allowsHitTesting(false))
    }
    private func detailSymbol(for node: StorageMapNode) -> some View {
        let symbol = StorageMapInfoSymbol.name(for: node, home: homeRoot)
        return Image(systemName: symbol)
            .font(.system(size: 12)).foregroundStyle(itemColor(node)).frame(width: 16, height: 16)
            .background(NativeLayoutMarker("storage-map-footer-symbol-" + symbol))
    }

    @ViewBuilder private func detailArtwork(for node: StorageMapNode) -> some View {
        if !cacheMode, let store = node.modelIconStore {
            AIModelStoreRowIcon(store: store, modelID: node.id, tint: itemColor(node),
                width: 16, height: 16, markerPrefix: "storage-map-model")
        } else if !cacheMode, let identity = node.appIconIdentity,
                  node.isDirectory, node.target == node.id, node.id.hasPrefix("/") {
            ExplorerNativeItemIcon(url: URL(fileURLWithPath: node.id, isDirectory: true),
                identity: identity, kind: .appBundle, marker: "storage-map-app-artwork-",
                width: 16, height: 16) {
                detailSymbol(for: node)
            }
        } else {
            detailSymbol(for: node)
        }
    }

    private var details: some View {
        let node = hovered ?? highlightedPath.flatMap { $0 == current.id ? current : drawing.nodes[$0] }
        return VStack(alignment: .leading, spacing: 4) {
            if searchPending {
                Text("Full map")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(StorageWorkspacePalette.ink(scheme))
                Text("Matching files are highlighted when ready.")
                    .font(.system(size: 11)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                    .lineLimit(1)
            } else if let closeSearchHint {
                Text("Close matches")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(StorageWorkspacePalette.ink(scheme))
                    .background(NativeLayoutMarker(closeSearchHint).allowsHitTesting(false))
                Text("Choose a suggestion in the results to search for it.")
                    .font(.system(size: 11)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                    .lineLimit(2)
            } else if let searchResults {
                let total = searchResults.matchCount(for: root, in: root)
                let count = node.map { searchResults.matchCount(for: $0, in: root) } ?? total
                let scope = node.map { $0.isDirectory ? "folder" : ($0.target != nil && $0.children.isEmpty ? "file" : "sector") } ?? "map"
                Text(node != nil
                     ? (count == 0 ? "Not found" : "\(count) of \(total) search \(total == 1 ? "match" : "matches") in this \(scope)")
                     : (count == 0 ? "No search matches · Full map" : "\(count) search \(count == 1 ? "match" : "matches") · Full map"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(StorageWorkspacePalette.ink(scheme))
                Text(node.map { "\($0.name) · \(size($0.bytes))" } ?? "Matches highlighted; other sectors dimmed.")
                    .font(.system(size: 11)).foregroundStyle(StorageWorkspacePalette.secondary(scheme)).lineLimit(1)
                    .background(NativeLayoutMarker("storage-map-search-matches-\(count)"))
                if node?.isDirectory == true {
                    Text("Includes subfolders; parent and child counts overlap.")
                        .font(.system(size: 10)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let node {
                HStack(spacing: 6) {
                    detailArtwork(for: node)
                        .frame(width: 16, height: 16)
                        .overlay(NativeLayoutMarker("storage-map-detail-icon").allowsHitTesting(false))
                        .allowsHitTesting(false).accessibilityHidden(true)
                    Text(node.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 8) {
                    Text(size(node.bytes)).fontWeight(.semibold)
                    Text(StorageWorkspaceShare.label(bytes: node.bytes, total: current.bytes))
                    if let date = node.modifiedAt { Text(date, style: .date).lineLimit(1) }
                }.font(.system(size: 11)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
            } else {
                HStack(spacing: 5) {
                    Image(systemName: StorageMapInfoSymbol.name(for: current, home: homeRoot, root: true))
                        .foregroundStyle(itemColor(current)).font(.system(size: 11))
                        .background(NativeLayoutMarker("storage-map-footer-symbol-" + StorageMapInfoSymbol.name(for: current, home: homeRoot, root: true)))
                    Group {
                        if current.id == "/" {
                            Text(StorageExplorerLocationLabel.computerName)
                        } else if current.id.contains("#small-map-items") || current.id.hasPrefix("cache-") {
                            Text(current.name)
                        } else if current.id.hasPrefix("/") {
                            FolderPathBreadcrumbLabel(path: current.id, title: "Explorer folder", tint: itemColor(current))
                        } else {
                            Text(current.name)
                        }
                    }.font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                }
                Text(scanStatus != nil && !measured ? "Measuring folder contents." : measured ? (current.bytes == 0 ? "No measurable contents found." : "Select a segment to see details.") : "Scan the selected folder to build the map.")
                    .font(.system(size: 11)).foregroundStyle(StorageWorkspacePalette.secondary(scheme))
                    .background(NativeLayoutMarker("storage-map-interaction-hint"))
            }
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(StorageWorkspacePalette.line(scheme).opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            .allowsHitTesting(false)
            .overlay(NativeLayoutMarker("storage-map-details-layout").allowsHitTesting(false))
    }
    private func revealFocusedSelection(_ focusedPath: String?, in map: StorageMapNode? = nil) {
        guard followsFocusedPath, let focusedPath else { return }
        let root = map ?? self.root
        if StorageMapSegment.layout(current).contains(where: { $0.id == focusedPath }) { return }
        var branch = root
        var route: [StorageMapNode] = []
        // Generated drawing groups are not filesystem folders. Enter the group
        // containing the selected real item before falling back to its ancestors.
        for _ in 0..<16 {
            let drawing = StorageMapSegment.layout(branch)
            if drawing.contains(where: { $0.id == focusedPath }) {
                trail = route; loadedBranch = nil; return
            }
            if let group = drawing.first(where: {
                $0.id.contains("#small-map-items") && $0.node.route(to: focusedPath) != nil
            }), let marker = group.id.range(of: "#small-map-items", options: .backwards) {
                let parent = String(group.id[..<marker.lowerBound])
                if let ancestors = branch.route(to: parent) { route += ancestors.dropFirst() }
                route.append(group.node); branch = group.node
            } else if let ancestors = branch.route(to: focusedPath), ancestors.count > 2 {
                let parents = Array(ancestors.dropFirst().dropLast())
                route += parents; branch = parents.last!
            } else { return }
        }
    }
    private func inheritingVisibility(_ node: StorageMapNode, hidden: Bool) -> StorageMapNode {
        var copy = node
        let inherited = hidden || node.hidden
        copy.hidden = inherited
        copy.children = node.children.map { inheritingVisibility($0, hidden: inherited) }
        return copy
    }
    var body: some View {
        VStack(spacing: 4) {
            if !cacheMode { heading.padding(.horizontal, labelInset).zIndex(1) }
            if cacheMode { chart.aspectRatio(1, contentMode: .fit) }
            else { chart.frame(minHeight: 140, maxHeight: .infinity) }
            details.padding(.horizontal, labelInset)
        }
        .padding(.vertical, cacheMode ? 0 : 8)
        .padding(.horizontal, cacheMode ? 0 : horizontalInset)
        .frame(maxWidth: .infinity, maxHeight: cacheMode ? nil : .infinity)
        .overlay(NativeLayoutMarker("storage-map-layout").allowsHitTesting(false))
        .accessibilityIdentifier("storage-radial-map")
        .quickLookPreview($previewURL)
        .onAppear { identifiedPath = externalFocus; revealFocusedSelection(externalFocus) }
        .onChange(of: resetToken) { _ in restoreInitialMapState() }
        .onChange(of: externalFocus) { path in
            hovered = nil
            identifiedPath = path
            revealFocusedSelection(path)
        }
        .onChange(of: focusFeedbackTrigger) { _ in
            if externalFocus == nil { hovered = nil; identifiedPath = nil }
        }
        .onChange(of: StorageMapRenderInput(node: root, size: .zero, innerFraction: 0)) { input in
            let retainedTrail = refreshedCacheTrail(in: input.node)
            navigationGeneration = UUID()
            preparedBranches = [:]; preparedBranchOrder = []
            trail = retainedTrail; loadedBranch = nil; hovered = nil; identifiedPath = externalFocus
            revealFocusedSelection(externalFocus, in: input.node)
        }
        .task(id: StorageMapFocusedBranchInput(path: externalFocus, rootRevision: root.revision)) {
            guard followsFocusedPath, let path = externalFocus, root.route(to: path) == nil, let loadChildren else { return }
            let generation = navigationGeneration
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
            guard let loaded = await loadChildren(parent), !Task.isCancelled, externalFocus == path,
                  navigationGeneration == generation else { return }
            let ancestor = root.route(to: parent)?.last
            guard let prepared = await prepareBranch(loaded, ancestor: ancestor), !Task.isCancelled, externalFocus == path,
                  navigationGeneration == generation else { return }
            rememberBranch(prepared)
            trail = Array(root.route(to: parent)?.dropFirst() ?? [])
            if parent != root.id && trail.isEmpty { trail = [prepared.node] }
            loadedBranch = prepared.node
            onColorsChanged?(prepared.colors)
        }
        .task(id: trail.last?.id) {
            let generation = navigationGeneration
            guard let node = trail.last, !node.id.contains("#small-map-items"), !node.id.hasSuffix("#unexpanded"), let loadChildren else { return }
            if let prepared = preparedBranches[node.id] {
                loadedBranch = prepared.node; onColorsChanged?(prepared.colors); return
            }
            guard let loaded = await loadChildren(node.id), !Task.isCancelled, trail.last?.id == node.id,
                  navigationGeneration == generation,
                  let prepared = await prepareBranch(loaded, ancestor: node), !Task.isCancelled, trail.last?.id == node.id,
                  navigationGeneration == generation else { return }
            rememberBranch(prepared)
            loadedBranch = prepared.node
            onColorsChanged?(prepared.colors)
        }
    }
}

/// A finite layer animation emphasizes the existing sector without changing
/// its geometry or scheduling per-frame SwiftUI map/list updates.
private struct StorageMapFocusFeedback: NSViewRepresentable {
    let path: CGPath
    let token: String
    let animated: Bool
    func makeNSView(context: Context) -> FocusView { FocusView() }
    func updateNSView(_ view: FocusView, context: Context) { view.configure(path: path, token: token, animated: animated) }
    static func dismantleNSView(_ view: FocusView, coordinator: ()) { view.stop() }
    final class FocusView: NSView {
        let edge = CAShapeLayer(), halo = CAShapeLayer(), inset = CAShapeLayer()
        private var token: String?
        private var pendingPulse = false
        private var animated = false
        private var pulseRetirement: DispatchWorkItem?
        private var pulseGeneration = UUID()
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            identifier = NSUserInterfaceItemIdentifier("storage-map-focus-feedback")
            wantsLayer = true; layer?.isGeometryFlipped = true
            for shape in [edge, halo, inset] {
                shape.fillColor = nil; shape.lineJoin = .round; shape.lineCap = .round
                layer?.addSublayer(shape)
            }
            edge.strokeColor = NSColor.black.withAlphaComponent(0.65).cgColor; edge.lineWidth = 8
            halo.name = "storage-map-focus-halo"
            halo.strokeColor = NSColor.systemCyan.cgColor; halo.lineWidth = 5
            halo.shadowColor = NSColor.systemCyan.cgColor; halo.shadowOpacity = 0.85; halo.shadowRadius = 5
            halo.shadowOffset = .zero
            inset.strokeColor = NSColor.white.cgColor; inset.lineWidth = 2
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for shape in [edge, halo, inset] { shape.frame = bounds }
            CATransaction.commit()
        }
        func configure(path: CGPath, token: String, animated: Bool) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for shape in [edge, halo, inset] { shape.path = path }
            CATransaction.commit()
            if self.token != token { pendingPulse = true; self.token = token }
            self.animated = animated
            if !animated { stop() } else { playIfNeeded() }
        }
        private func playIfNeeded() {
            guard animated, pendingPulse, window != nil, !isHiddenOrHasHiddenAncestor else { return }
            pendingPulse = false
            let pulse = CAKeyframeAnimation(keyPath: "lineWidth")
            pulse.values = [5, 13, 5]; pulse.keyTimes = [0, 0.3, 1]
            pulse.duration = 0.8; pulse.repeatCount = 0
            pulse.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
            halo.add(pulse, forKey: "storage-map-focus-pulse")
            // A background or occluded window can pause its layer clock.
            // Retire this one-shot feedback on wall time as well.
            pulseRetirement?.cancel()
            let generation = UUID(); pulseGeneration = generation
            let retirement = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pulseGeneration == generation else { return }
                    self.halo.removeAnimation(forKey: "storage-map-focus-pulse")
                    self.pulseRetirement = nil
                }
            }
            pulseRetirement = retirement
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: retirement)
        }
        func stop() {
            pendingPulse = false; pulseGeneration = UUID()
            pulseRetirement?.cancel(); pulseRetirement = nil
            halo.removeAllAnimations()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() } else { playIfNeeded() }
        }
    }
}

struct StorageMapAggregateExplanation: View {
    let name: String
    let bytes: Int64
    let total: Int64
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " · " + StorageWorkspaceShare.label(bytes: bytes, total: total) + " of measured contents")
                .font(.subheadline.weight(.semibold))
            Text("These contents are included in the scan total. The map combines smaller items and contents beyond its display limit. Use the file list or search to inspect individual files and folders.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }.padding(8)
    }
}

/// Storage visualizations use page-local colors with the shared app typography.
/// Existing Dashboard sheets retain their established sizing.
enum StorageWorkspacePalette {
    static func explorerAccent(_ theme: ElephantoAccentTheme, _ scheme: ColorScheme) -> Color {
        if theme == .lime && scheme == .light { return Color(red: 0.31, green: 0.42, blue: 0.03) }
        return theme.foreground(for: scheme)
    }
    static func explorerEdge(_ scheme: ColorScheme) -> Color {
        line(scheme).opacity(0.56)
    }
    static func disabledAction(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.62, green: 0.68, blue: 0.76)
            : Color(red: 0.34, green: 0.43, blue: 0.54)
    }
    static func ink(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.95, green: 0.97, blue: 1) : Color(red: 0.09, green: 0.17, blue: 0.29) }
    static func secondary(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.69, green: 0.78, blue: 0.91) : Color(red: 0.30, green: 0.40, blue: 0.55) }
    static func line(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.25, green: 0.35, blue: 0.47) : Color(red: 0.66, green: 0.75, blue: 0.86) }
    static func surface(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.09, green: 0.11, blue: 0.15) : .white }
    static func raised(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.09, green: 0.11, blue: 0.15) : .white }
    static func protected(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 181 / 255, green: 174 / 255, blue: 204 / 255)
            : Color(red: 105 / 255, green: 96 / 255, blue: 125 / 255)
    }
    static func color(_ tone: Int, depth: Int = 0, cacheMode: Bool = false, scheme: ColorScheme = .light) -> Color {
        let colors = [NSColor(red: 0.66, green: 0.27, blue: 0.96, alpha: 1),
            NSColor(red: 0.14, green: 0.54, blue: 0.98, alpha: 1),
            NSColor(red: 0.24, green: 0.88, blue: 0.52, alpha: 1),
            NSColor(red: 1, green: 0.79, blue: 0.25, alpha: 1),
            NSColor(red: 1, green: 0.48, blue: 0.27, alpha: 1),
            NSColor(red: 0.27, green: 0.82, blue: 0.91, alpha: 1),
            NSColor(red: 0.48, green: 0.57, blue: 0.69, alpha: 1)]
        let folderColors = [NSColor(red: 0.46, green: 0.28, blue: 0.80, alpha: 1),
            NSColor(red: 0.29, green: 0.47, blue: 0.91, alpha: 1),
            NSColor(red: 0.28, green: 0.60, blue: 0.43, alpha: 1),
            NSColor(red: 0.86, green: 0.62, blue: 0.20, alpha: 1),
            NSColor(red: 0.83, green: 0.46, blue: 0.31, alpha: 1),
            NSColor(red: 0.27, green: 0.65, blue: 0.73, alpha: 1),
            NSColor(red: 0.70, green: 0.72, blue: 0.77, alpha: 1)]
        let palette = cacheMode ? colors : folderColors
        let index = abs(tone) % palette.count
        let color = cacheMode && index == 6 ? NSColor(protected(scheme)) : palette[index]
        return Color(nsColor: color.blended(withFraction: min(0.62, CGFloat(depth) * 0.18), of: .white) ?? color)
    }
}

struct StorageWorkspaceBackground: View {
    var body: some View { ElephantoAmbientCanvas() }
}

struct StorageWorkspacePanel: ViewModifier {
    static let cornerRadius: CGFloat = 12
    static let borderWidth: CGFloat = 1
    @Environment(\.colorScheme) private var scheme
    var tint: Color? = nil
    var radius: CGFloat = StorageWorkspacePanel.cornerRadius
    var explorer = false
    func body(content: Content) -> some View {
        content
            .elephantoBalancedGlass(tint: tint ?? .accentColor, radius: radius)
            .background {
                StorageWorkspacePalette.surface(scheme)
                    .overlay(tint?.opacity(scheme == .dark ? 0.08 : 0.035) ?? .clear)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(tint?.opacity(0.35) ?? (explorer ? StorageWorkspacePalette.explorerEdge(scheme) : StorageWorkspacePalette.line(scheme)), lineWidth: Self.borderWidth)
                .allowsHitTesting(false))
    }
}

/// The workspace label already supplies its disabled colors. Keep the
/// native plain style from dimming an unavailable scan cancellation twice.
struct StorageScanCancelButtonStyle: PrimitiveButtonStyle {
    let cancelling: Bool
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if cancelling && !enabled {
            Button(configuration).buttonStyle(Inactive())
        } else {
            Button(configuration).buttonStyle(.plain)
        }
    }

    private struct Inactive: ButtonStyle {
        func makeBody(configuration: ButtonStyleConfiguration) -> some View { configuration.label }
    }
}

/// Scoped to Explorer actions. Keep the app's keyboard routing and cursor,
/// but supply the accent-aware hover and disabled paint on the label itself.
struct ExplorerActionStyle: ButtonStyle {
    var primary = false
    var quiet = false
    var destructiveTint: Color? = nil
    var minimumWidth: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minWidth: minimumWidth)
            .modifier(StorageWorkspaceControl(primary: primary || destructiveTint != nil,
                primaryTint: destructiveTint,
                horizontalPadding: quiet ? 8 : 12, explorerAction: true, quiet: quiet))
            .elephantoControlFace(pressed: configuration.isPressed)
            .brightness(configuration.isPressed ? -0.08 : 0)
    }
}

struct ExplorerActionFocus: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var theme

    func body(content: Content) -> some View {
        content.elephantoClickableShape(cornerRadius: 8)
            .environment(\.keyboardOutlineTint, StorageWorkspacePalette.explorerAccent(theme, scheme))
    }
}

struct StorageWorkspaceControl: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.isEnabled) private var enabled
    var primary = false
    var cancelling = false
    var expanded = false
    var gold = false
    var primaryTint: Color? = nil
    var horizontalPadding: CGFloat = 12
    var explorerAction = false
    var quiet = false
    @State private var hovered = false

    @Environment(\.elephantoControlHover) private var controlHover
    private var motion = ElephantoMotion()
    private var highlighted: Bool { explorerAction && enabled && (controlHover?.hovered ?? hovered) }
    private var accent: Color { StorageWorkspacePalette.explorerAccent(accentTheme, scheme) }
    private var usesLime: Bool { accentTheme == .lime && primaryTint == nil }
    private var labelColor: Color {
        guard enabled else {
            if explorerAction { return StorageWorkspacePalette.disabledAction(scheme) }
            return cancelling ? ElephantoSecondaryText.color(for: scheme) : StorageWorkspacePalette.secondary(scheme).opacity(0.6)
        }
        if explorerAction && !primary { return highlighted ? accent : StorageWorkspacePalette.ink(scheme) }
        if usesLime { return primary ? accentTheme.onFill(for: scheme) : accentTheme.foreground(for: scheme) }
        guard primary else { return StorageWorkspacePalette.ink(scheme) }
        return gold ? Color(red: 0.10, green: 0.08, blue: 0.04) : .white
    }
    private var borderColor: Color {
        if explorerAction {
            if !enabled { return StorageWorkspacePalette.explorerEdge(scheme) }
            if highlighted { return primaryTint ?? accent }
            if quiet { return .clear }
            if !primary { return StorageWorkspacePalette.line(scheme) }
        }
        if usesLime && enabled { return accentTheme.border(for: scheme).opacity(primary ? 0.8 : 0.35) }
        guard primary && enabled else { return StorageWorkspacePalette.line(scheme) }
        return primaryTint ?? (gold ? CacheReviewBranding.color : Color.blue.opacity(0.8))
    }
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: explorerAction ? 8 : 9)
        let label = content.font(quiet ? .system(size: 12, weight: .medium) : ElephantoTypography.rowTitle)
            .foregroundStyle(labelColor)
            .padding(.horizontal, horizontalPadding).frame(minHeight: 32)
            .frame(maxWidth: expanded ? .infinity : nil)
            .elephantoBalancedGlass(tint: primaryTint ?? accent, radius: explorerAction ? 8 : 9, surface: primary ? .badge : .control)
            .background {
                if explorerAction && !enabled {
                    StorageWorkspacePalette.line(scheme).opacity(scheme == .dark ? 0.19 : 0.12)
                } else if explorerAction && !primary {
                    if highlighted { accent.opacity(0.13) }
                    else if quiet { accentTheme.subtleSurface(for: scheme) }
                    else { StorageWorkspacePalette.raised(scheme) }
                } else if usesLime && enabled {
                    if primary { accentTheme.fill(for: scheme) }
                    else { accentTheme.subtleSurface(for: scheme) }
                } else if primary && enabled, let primaryTint {
                    primaryTint
                } else if primary && enabled && gold {
                    Color(red: 0.92, green: 0.71, blue: 0.35)
                } else if primary && enabled {
                    LinearGradient(colors: [Color(red: 0.06, green: 0.30, blue: 0.65), Color(red: 0.05, green: 0.22, blue: 0.48)], startPoint: .topLeading, endPoint: .bottomTrailing)
                } else { StorageWorkspacePalette.raised(scheme).opacity(0.75) }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: 1).allowsHitTesting(false))
            .contentShape(shape)
        if explorerAction {
            label.overlay(shape.fill(.white.opacity(primary && highlighted ? 0.13 : 0)).allowsHitTesting(false))
                .animation(motion.feedback, value: highlighted)
                .onHover { if controlHover == nil { hovered = $0 && enabled } }
        } else {
            label
        }
    }
}

struct StorageWorkspaceTitle: View {
    var body: some View {
        ElephantoPageHeading(title: "Elephanto Explorer",
            subtitle: "Find large files, review caches and free up space on your Mac.")
    }
}

struct StorageWorkspaceFileIcon: View {
    let url: URL
    let isDirectory: Bool
    let tint: Color
    private var badge: String? {
        if isDirectory { return nil }
        switch url.pathExtension.lowercased() {
        case "mov", "mp4", "m4v": return "play.fill"
        case "zip", "gz", "tar", "elephanto": return "archivebox.fill"
        case "png", "jpg", "jpeg", "heic", "dng": return "photo.fill"
        default: return nil
        }
    }
    var body: some View {
        Image(systemName: isDirectory ? (url.pathExtension.caseInsensitiveCompare("app") == .orderedSame ? "app.fill" : "folder.fill") : "doc.fill")
            .font(.system(size: 23)).foregroundStyle(tint)
            .overlay(alignment: .bottom) {
                if let badge {
                    Image(systemName: badge).font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.9)).offset(y: -4)
                }
            }
            .frame(width: 25, height: 30).accessibilityHidden(true)
    }
}

enum StorageWorkspaceShare {
    static func label(bytes: Int64, total: Int64) -> String {
        guard bytes > 0, total > 0 else { return "0%" }
        let percent = min(100, Double(bytes) / Double(total) * 100)
        return percent < 1 ? "<1%" : "\(Int(percent.rounded()))%"
    }
}

/// Activity follows the center rim without shifting labels or measured sectors.
private struct StorageMapScanActivity: View {
    let scanning: Bool
    private var motion = ElephantoMotion()
    @Environment(\.storageWorkspaceIsVisible) private var visible
    var body: some View {
        StorageMapActivityOrbit(scanning: scanning, animated: scanning && motion.enabled && visible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One composited sweep has no timer or per-frame SwiftUI publication. Reduced
/// motion retains a stationary arc; completed scans remove all activity.
private struct StorageMapActivityOrbit: NSViewRepresentable {
    let scanning: Bool
    let animated: Bool
    func makeNSView(context: Context) -> ActivityView { ActivityView() }
    func updateNSView(_ view: ActivityView, context: Context) {
        view.scanning = scanning; view.animated = animated; view.configure()
    }
    static func dismantleNSView(_ view: ActivityView, coordinator: ()) { view.stop() }
    final class ActivityView: NSView {
        let track = CAShapeLayer(), orbit = CALayer(), tail = CAGradientLayer(), mask = CAShapeLayer(), tip = CALayer()
        var scanning = false
        var animated = false
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame); wantsLayer = true
            identifier = NSUserInterfaceItemIdentifier("storage-map-scan-orbit")
            track.name = "storage-map-scan-track"; orbit.name = "storage-map-scan-sweep"
            track.fillColor = nil; track.strokeColor = NSColor.systemCyan.withAlphaComponent(0.18).cgColor; track.lineWidth = 3
            mask.fillColor = nil; mask.strokeColor = NSColor.white.cgColor; mask.lineWidth = 3
            tail.type = .conic; tail.startPoint = CGPoint(x: 0.5, y: 0.5); tail.endPoint = CGPoint(x: 1, y: 0.5)
            tail.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor,
                           NSColor.systemBlue.withAlphaComponent(0.32).cgColor,
                           NSColor.systemCyan.cgColor, NSColor.white.cgColor]
            tail.locations = [0, 0.64, 0.82, 0.96, 1]; tail.mask = mask
            tip.backgroundColor = NSColor.white.cgColor; tip.cornerRadius = 1.5
            tip.shadowColor = NSColor.systemCyan.cgColor; tip.shadowOpacity = 0.65
            tip.shadowRadius = 2; tip.shadowOffset = .zero
            layer?.addSublayer(track); layer?.addSublayer(orbit)
            orbit.addSublayer(tail); orbit.addSublayer(tip)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            track.frame = bounds; orbit.frame = bounds; tail.frame = bounds; mask.frame = bounds
            let diameter = max(0, min(bounds.width, bounds.height) - 12)
            let rect = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
            let path = CGPath(ellipseIn: rect, transform: nil)
            track.path = path; mask.path = path
            tip.frame = CGRect(x: rect.maxX - 1.5, y: rect.midY - 1.5, width: 3, height: 3)
            CATransaction.commit()
        }
        func configure() {
            if isHidden == scanning { isHidden = !scanning }
            guard scanning, animated, window != nil, !isHiddenOrHasHiddenAncestor else { stop(); return }
            if orbit.animation(forKey: "storage-map-scan-rotation") == nil {
                let sweep = CABasicAnimation(keyPath: "transform.rotation.z")
                sweep.fromValue = 0; sweep.toValue = 2 * Double.pi
                sweep.duration = 2.2; sweep.repeatCount = .infinity
                sweep.timingFunction = CAMediaTimingFunction(name: .linear)
                orbit.add(sweep, forKey: "storage-map-scan-rotation")
            }
        }
        func stop() { orbit.removeAllAnimations() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configure() }
        override func viewDidHide() { super.viewDidHide(); stop() }
        override func viewDidUnhide() { super.viewDidUnhide(); configure() }
    }
}

/// The same actions are used by every real sector's native right-click menu.
/// Transparent app-local pointer stream, independent of SwiftUI child tracking areas.
struct StorageMapPointerEvents: NSViewRepresentable {
    let enabled: Bool
    var click: ((CGPoint?, Int) -> Void)? = nil
    let move: (CGPoint?, TimeInterval) -> Void
    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) {
        view.move = move; view.click = click; view.enabled = enabled; view.configure()
    }
    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.stop() }
    final class PointerView: NSView {
        var enabled = true
        var move: ((CGPoint?, TimeInterval) -> Void)?
        var click: ((CGPoint?, Int) -> Void)?
        private var monitor: Any?
        private var observer: NSObjectProtocol?
        private var wasInside = false
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); stop(); configure() }
        func configure() {
            guard enabled, let window else { stop(); return }
            window.acceptsMouseMovedEvents = true
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] event in
                guard let self, let window = self.window, self.enabled else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                let inside = event.window === window && !self.isHiddenOrHasHiddenAncestor && self.visibleRect.contains(point)
                if event.type == .leftMouseDown { self.click?(nil, 0); return event }
                if event.type == .leftMouseUp {
                    self.click?(inside ? point : nil, inside ? event.clickCount : 0)
                    return event
                }
                if inside || self.wasInside {
                    self.move?(inside ? point : nil, ProcessInfo.processInfo.systemUptime)
                }
                self.wasInside = inside
                return event
            }
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.wasInside else { return }
                        self.wasInside = false; self.move?(nil, ProcessInfo.processInfo.systemUptime)
                    }
                }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
            wasInside = false
        }
        deinit { stop() }
    }
}

struct StorageMapContextActions: View {
    let node: StorageMapNode
    let isSelected: Bool
    let onSelect: ((String) -> Void)?
    let perform: (StorageMapFileAction, URL) -> Void
    var onAddToSearch: ((URL) -> Void)? = nil
    var searchOnly = false
    private var url: URL? {
        guard let path = node.target ?? (node.isDirectory && node.id.hasPrefix("/") ? node.id : nil) else { return nil }
        return URL(fileURLWithPath: path)
    }
    var body: some View {
        Group {
            if !searchOnly, let target = node.target, let onSelect {
                let title = (isSelected ? "Deselect " : "Select ") + (node.isDirectory ? "Folder" : "File")
                KeyboardButton(title, systemImage: isSelected ? "checkmark.square.fill" : "square") { onSelect(target) }
                    .keyboardControlLabel(title + " · " + node.name)
                Divider()
            }
            if let onAddToSearch, let url {
                KeyboardButton("Add to Search", systemImage: "magnifyingglass") { onAddToSearch(url) }
                    .keyboardControlLabel("Add to Search · " + node.name)
                if !searchOnly { Divider() }
            }
            if !searchOnly {
                ForEach(StorageMapFileAction.allCases.filter { !node.isDirectory || $0 != .open }, id: \.self) { action in
                    KeyboardButton(action.rawValue, systemImage: action.symbol) { if let url { perform(action, url) } }
                        .keyboardControlLabel(action.rawValue + " · " + node.name)
                }
            }
        }.buttonStyle(.plain)
    }
}
