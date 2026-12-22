import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Folder storage marked with Elephanto's existing Archive Only symbol.
struct ArchiveFolderSymbol: View {
    var size: CGFloat = 17
    var body: some View {
        Image(systemName: "folder")
            .font(.system(size: size, weight: .medium))
            .overlay {
                Image(systemName: BackupSyncMode.archiveOnly.icon)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .offset(y: size * 0.12)
            }
    }
}

/// Shared visual identity for archive storage settings and the Restore shortcut.
struct ArchiveLocationIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 30
    private var tint: Color { ElephantoDestinationColor.secondary(for: colorScheme) }
    var body: some View {
        Image(systemName: BackupSyncMode.archiveOnly.icon)
            .elephantoIconEntrance().elephantoIconHoverFeedback()
            .font(.system(size: size * 0.5, weight: .medium))
            .elephantoIconTile(tint: tint, size: size)
            .overlay(NativeLayoutMarker("archive-location-heading-icon"))
            .accessibilityHidden(true)
    }
}

/// Read-only folder references open Finder through a caller's validated action.
/// Keep this separate from selection buttons so opening a path cannot switch plans.
struct FinderFolderLink: View {
    let path: String
    let title: String
    let tint: Color
    var alignment: Alignment = .leading
    var displayText: String? = nil
    var accessibilityLabelOverride: String? = nil
    var font: Font = ElephantoTypography.folderPath
    var normalColor: Color? = nil
    var fillsAvailableWidth = true
    var breadcrumbTint: Color? = nil
    var usesBreadcrumbs = true
    var revealsParentOnChevronHover = false
    var expandsOnPathHover = false
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        if (revealsParentOnChevronHover || expandsOnPathHover) && fillsAvailableWidth {
            RestoreArchiveBreadcrumbLineHost(alignment: alignment) { linkControl }
        } else {
            linkControl.frame(maxWidth: fillsAvailableWidth ? .infinity : nil, minHeight: 20, alignment: alignment)
        }
    }

    private var linkControl: some View {
        KeyboardButton(action: open) {
            Group {
                if usesBreadcrumbs, !path.isEmpty {
                    FolderPathBreadcrumbLabel(path: path, title: title, tint: breadcrumbTint ?? tint,
                                              revealsParentOnChevronHover: revealsParentOnChevronHover,
                                              expandsOnPathHover: expandsOnPathHover)
                } else {
                    Text(path.isEmpty ? "No folder selected" : (displayText ?? path))
                        .foregroundStyle(hovering && !path.isEmpty ? AnyShapeStyle(tint)
                            : normalColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(ElephantoSecondaryText()))
                        .underline(hovering && !path.isEmpty, color: tint)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .font(font)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .modifier(FinderPathCursor(enabled: !path.isEmpty))
        }
        // The archive breadcrumb owns one shade across the entire sliding path.
        // A second hover fill would stop at the compact Finder button's edge.
        .customHoverHighlight(when: (revealsParentOnChevronHover || expandsOnPathHover) && usesBreadcrumbs && !path.isEmpty)
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .environment(\.elephantoControlSoundOnActivation, true)
        .disabled(path.isEmpty)
        .keyboardControlLabel(accessibilityLabelOverride ?? ("Open " + title + " folder in Finder"))
        .accessibilityValue(path)
        .quickHelp(revealsParentOnChevronHover ? "" : (path.isEmpty ? "No folder selected" : "Open " + path + " in Finder"))
        .accessibilityHint(revealsParentOnChevronHover
            ? "Containing folder: " + (path as NSString).deletingLastPathComponent
            : (path.isEmpty ? "No folder selected" : "Open " + path + " in Finder"))
    }
}

private struct RestoreArchiveBreadcrumbLine {
    let coordinate: Namespace.ID
    let width: CGFloat
    let trailing: Bool
}
private struct RestoreArchiveBreadcrumbLineKey: EnvironmentKey {
    static let defaultValue: RestoreArchiveBreadcrumbLine? = nil
}
private extension EnvironmentValues {
    var restoreArchiveBreadcrumbLine: RestoreArchiveBreadcrumbLine? {
        get { self[RestoreArchiveBreadcrumbLineKey.self] }
        set { self[RestoreArchiveBreadcrumbLineKey.self] = newValue }
    }
}

/// Allocate the existing spare line space outside the Finder button. It
/// supplies paint coordinates only, not an expanded action or a size request
/// for any of the adaptive breadcrumb candidates.
// Also used by the History timeline's recorded file and destination links.
struct RestoreArchiveBreadcrumbLineHost<Content: View>: View {
    let alignment: Alignment
    @ViewBuilder let content: () -> Content
    @Namespace private var coordinate
    @State private var width: CGFloat = 0

    var body: some View {
        content()
            .environment(\.restoreArchiveBreadcrumbLine, RestoreArchiveBreadcrumbLine(coordinate: coordinate, width: width, trailing: alignment.horizontal == .trailing))
            .frame(maxWidth: .infinity, minHeight: 20, alignment: alignment)
            .coordinateSpace(name: coordinate)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Read-only hierarchy decoration. Each caller retains its existing row action.
struct FolderPathBreadcrumbLabel: View {
    let path: String
    var title = "Folder"
    var tint: Color = .accentColor
    var revealsParentOnChevronHover = false
    var expandsOnPathHover = false
    var searchQuery = ""
    private var segmentQuery: String { searchQuery.replacingOccurrences(of: "/", with: " ") }
    @Environment(\.colorScheme) private var colorScheme
    private var parentPath: String { (path as NSString).deletingLastPathComponent }
    private var offersParentReveal: Bool {
        revealsParentOnChevronHover && !parentPath.isEmpty && components.count > 1
    }

    private var components: [String] {
        let parts = (path as NSString).pathComponents.filter { $0 != "/" }
        return parts.isEmpty ? [path] : parts
    }

    var body: some View {
        let folders = components
        let parents = Array(folders.dropLast())
        ViewThatFits(in: .horizontal) {
            hierarchy(parents, current: folders.last ?? path)
            if parents.count > 4 {
                hierarchy(Array(parents.prefix(3)) + ["…", parents.last!], current: folders.last ?? path)
            }
            if parents.count > 3 {
                hierarchy(Array(parents.prefix(2)) + ["…", parents.last!], current: folders.last ?? path)
            }
            if parents.count > 2 {
                hierarchy([parents[0], "…", parents.last!], current: folders.last ?? path)
            }
            if parents.count > 1 {
                hierarchy(["…", parents.last!], current: folders.last ?? path)
            }
            if !parents.isEmpty {
                hierarchy(["…"], current: folders.last ?? path)
            }
            if offersParentReveal {
                finalArchiveSegment(folders.last ?? path)
            } else {
                currentFolder(folders.last ?? path)
            }
        }
        .modifier(HoverExpandingFolderBreadcrumb(path: path, title: title, tint: tint,
            enabled: expandsOnPathHover && !path.isEmpty && !parentPath.isEmpty && components.count > 1))
        .background(NativeLayoutMarker("folder-breadcrumb-leading-" + title))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
        .accessibilityValue(path)
        .quickHelp(offersParentReveal ? "" : path)
    }

    private func hierarchy(_ parents: [String], current: String) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(parents.enumerated()), id: \.offset) { index, folder in
                ElephantoSearchTyping.highlighted(folder, query: folder == "…" ? "" : segmentQuery)
                    .foregroundStyle(ElephantoSecondaryText())
                    .padding(.horizontal, folder == "…" ? 5 : 0)
                    .padding(.vertical, folder == "…" ? 2 : 0)
                    .background {
                        if folder == "…" {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.07))
                        }
                    }
                if !offersParentReveal || index < parents.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ElephantoSecondaryText())
                }
            }
            if offersParentReveal {
                finalArchiveSegment(current)
            } else {
                currentFolder(current)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func finalArchiveSegment(_ current: String) -> some View {
        RestoreArchiveParentBreadcrumb(parentPath: parentPath, tint: tint,
            filenameMarker: "folder-breadcrumb-current-" + title,
            filename: currentFolder(current, marksLayout: false, drawsChip: false))
            .id(path)
    }

    private func currentFolder(_ name: String, marksLayout: Bool = true, drawsChip: Bool = true) -> some View {
        ElephantoSearchTyping.highlighted(name, query: segmentQuery)
            .fontWeight(.semibold)
            .foregroundStyle(colorScheme == .dark ? ElephantoReadableTint.color(tint, for: .dark) : tint)
            .lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background {
                if drawsChip {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(tint.opacity(colorScheme == .dark ? 0.19 : 0.09))
                }
            }
            .overlay {
                if marksLayout { NativeLayoutMarker("folder-breadcrumb-current-" + title) }
            }
    }
}

/// A history breadcrumb retains its exact compact layout, click target and
/// color. The full-path reveal is an independent clipped paint layer, so even
/// a right-aligned path can expand into existing space without moving rows.
private struct HoverExpandingFolderBreadcrumb: ViewModifier {
    let path: String
    let title: String
    let tint: Color
    let enabled: Bool
    @Environment(\.restoreArchiveBreadcrumbLine) private var line
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var controlEnabled
    @Environment(\.storageWorkspaceIsVisible) private var visible
    private var motion = ElephantoMotion()
    @State private var expanded = false
    @State private var hovered = false
    @State private var transition: Task<Void, Never>?

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                // Retain the compact layout, but do not paint its shaded chip beneath the reveal.
                .opacity(expanded ? 0 : 1)
                .overlay {
                    GeometryReader { geometry in
                        let trailing = line?.trailing == true
                        let rect = line.map { geometry.frame(in: .named($0.coordinate)) }
                        let available = line.map { lane in
                            trailing ? (rect?.maxX ?? geometry.size.width)
                                : lane.width - (rect?.minX ?? 0)
                        } ?? geometry.size.width
                        let width = max(geometry.size.width, available.isFinite ? available : geometry.size.width)
                        if expanded, width > 0, geometry.size.height > 0 {
                            Text(path)
                                .fontWeight(.semibold).foregroundStyle(ElephantoReadableTint(tint))
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 6)
                                // Shade the fitted text, not the full available lane. The compact
                                // chip and native hover wash are suppressed while this is visible.
                                .frame(height: geometry.size.height)
                                .background(tint.opacity(scheme == .dark ? 0.19 : 0.09),
                                            in: RoundedRectangle(cornerRadius: 5))
                                .background(NativeLayoutMarker("folder-breadcrumb-path-expanded-" + title).allowsHitTesting(false))
                                .frame(width: width, height: geometry.size.height,
                                    alignment: trailing ? .trailing : .leading)
                                .offset(x: trailing ? geometry.size.width - width : 0)
                                .transition(.opacity)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .background(StorageIntroHoverRegion(identifier: "folder-breadcrumb-path-hover-" + title,
                    enabled: controlEnabled && visible) { point in changeHover(point != nil) })
                .onChange(of: controlEnabled) { if !$0 { reset() } }
                .onChange(of: path) { _ in reset() }
                .onDisappear { reset() }
        } else { content }
    }

    private func changeHover(_ inside: Bool) {
        guard hovered != inside else { return }
        hovered = inside
        transition?.cancel()
        transition = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(inside ? 300 : 240)) } catch { return }
            guard !Task.isCancelled, hovered == inside else { return }
            withAnimation(motion.enabled ? .easeInOut(duration: 0.29) : nil) { expanded = inside }
            transition = nil
        }
    }

    private func reset() {
        transition?.cancel(); transition = nil
        hovered = false; expanded = false
    }
}

/// State belongs to each adaptive candidate, not to the shared breadcrumb.
/// An exit from a dropped layout never hides the selected layout's reveal.
private struct RestoreArchiveParentBreadcrumb<Filename: View>: View {
    let parentPath: String
    let tint: Color
    let filenameMarker: String
    let filename: Filename
    @Environment(\.controlActiveState) private var controlState
    @Environment(\.restoreArchiveBreadcrumbLine) private var line
    private var motion = ElephantoMotion()
    @State private var showingParent = false
    @State private var apertureWidth: CGFloat = 0
    @State private var fullParentWidth: CGFloat = 0
    @State private var hoveringChevron = false
    @State private var hoverTransition: Task<Void, Never>?

    private var animates: Bool { motion.enabled && controlState != .inactive && apertureWidth > 0 }
    private var overflowPath: String {
        fullParentWidth > 0 && fullParentWidth <= apertureWidth ? "" : parentPath
    }

    private func availableFromChip(_ geometry: GeometryProxy) -> CGFloat {
        guard let line, line.width.isFinite, line.width > 0 else { return geometry.size.width }
        let origin = geometry.frame(in: .named(line.coordinate)).minX
        guard origin.isFinite, origin >= 0, origin < line.width else { return geometry.size.width }
        return line.width - origin
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(ElephantoSecondaryText())
                .frame(width: 12, height: 17)
                .overlay {
                    StorageIntroHoverRegion(identifier: "restore-breadcrumb-parent-chevron") { point in
                        setHover(point.map { $0.x >= 0 && $0.x < 12 && $0.y >= 0 && $0.y < 17 } ?? false)
                    }
                }
                // Reading the exact path is part of this control, not a
                // general action tip. A wide, already complete path has no tip.
                .quickHelp(overflowPath, delay: 0.38)
                .environment(\.elephantoQuickHelpEnabled, true)

            // The text proposing this chip's width never changes. The reveal
            // does not move or resize the chevron, click target, or row.
            filename.hidden().accessibilityHidden(true)
                .overlay {
                    GeometryReader { geometry in
                        let size = CGSize(width: availableFromChip(geometry), height: geometry.size.height)
                        if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
                            RestoreArchiveParentTrack(
                                progress: showingParent ? 1 : 0,
                                snapProgress: animates ? nil : (showingParent ? 1 : 0),
                                size: size,
                                compactFilenameWidth: min(size.width, geometry.size.width),
                                filename: filename,
                                parentPath: parentPath,
                                tint: tint)
                                .overlay(NativeLayoutMarker("restore-breadcrumb-motion-viewport").allowsHitTesting(false))
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { apertureWidth = $0 }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay(NativeLayoutMarker(filenameMarker).allowsHitTesting(false))
                // Preserve the settled diagnostic contract. Neither moving
                // label is conditionally created or removed by this marker.
                .overlay {
                    if showingParent {
                        NativeLayoutMarker("restore-breadcrumb-parent-reveal").allowsHitTesting(false)
                    }
                }
                .background(alignment: .leading) {
                    Text(parentPath)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullParentWidth = $0 }
                }
        }
        .onDisappear {
            hoverTransition?.cancel()
            hoverTransition = nil
            hoveringChevron = false
            showingParent = false
        }
    }

    private func setHover(_ inside: Bool) {
        guard hoveringChevron != inside else { return }
        hoveringChevron = inside
        hoverTransition?.cancel()
        hoverTransition = nil
        guard showingParent != inside else { return }

        // Passing over the chevron should not start the slide. Keep the
        // existing shorter grace period once the path is already visible.
        hoverTransition = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(inside ? 300 : 240)) } catch { return }
            guard !Task.isCancelled, hoveringChevron == inside else { return }
            hoverTransition = nil
            setParentVisible(inside)
        }
    }

    private func setParentVisible(_ inside: Bool) {
        guard inside != showingParent else { return }
        if animates {
            withAnimation(.easeInOut(duration: 0.29)) { showingParent = inside }
        } else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { showingParent = inside }
        }
    }
}

/// A persistent two-label track clipped to a fixed aperture. Opening moves
/// both labels to the right; leaving reverses the same track from its current
/// presentation value. No guessing at a caption width or crossfading titles.
private struct RestoreArchiveParentTrack<Filename: View>: View, Animatable {
    var progress: CGFloat
    let snapProgress: CGFloat?
    let size: CGSize
    let compactFilenameWidth: CGFloat
    let filename: Filename
    let parentPath: String
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let amount = min(1, max(0, snapProgress ?? progress))
        let x = amount * size.width
        let backgroundWidth = min(size.width, compactFilenameWidth + x)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(.regularMaterial)
                .opacity(amount)
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(tint.opacity(colorScheme == .dark ? 0.19 : 0.09))
                }
                .frame(width: backgroundWidth, height: size.height)
                .overlay(NativeLayoutMarker("restore-breadcrumb-hover-surface"))
                .allowsHitTesting(false)
            Text(parentPath)
                .fontWeight(.semibold)
                .foregroundStyle(ElephantoSecondaryText())
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(width: size.width, height: size.height, alignment: .leading)
                .overlay(NativeLayoutMarker("restore-breadcrumb-motion-parent").allowsHitTesting(false))
                .position(x: x - size.width / 2, y: size.height / 2)
            filename
                .frame(width: compactFilenameWidth, height: size.height)
                .frame(width: size.width, height: size.height, alignment: .leading)
                .overlay(NativeLayoutMarker("restore-breadcrumb-motion-filename").allowsHitTesting(false))
                .position(x: x + size.width / 2, y: size.height / 2)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .transaction { $0.animation = nil }
    }
}

/// An inset path surface for Plan folders. The link retains its own input target.
struct PlanFolderPathSurface: ViewModifier {
    var showsBackground = true
    var horizontalInset: CGFloat = 8
    var backgroundMarker: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 4)
            .background {
                if showsBackground {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colorScheme == .dark
                            ? Color(red: 0.04, green: 0.055, blue: 0.08)
                            : Color(red: 0.96, green: 0.975, blue: 1))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(ElephantoCardBorder.color(for: colorScheme), lineWidth: 1)
                        }
                        .background {
                            if let backgroundMarker { NativeLayoutMarker(backgroundMarker) }
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Shows the icon macOS associates with a file, extension, folder, or app cache.
struct FileSystemIcon: View {
    let name: String
    var fileURL: URL? = nil
    var isDirectory = false
    var appBundleIdentifier: String? = nil
    var size: CGFloat = 18
    var directoryTint: Color? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if isDirectory && appBundleIdentifier == nil {
                Image(systemName: "folder.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(directoryTint ?? ElephantoDestinationColor.source(for: colorScheme))
                    .elephantoFolderHoverFeedback()
            } else {
                Image(nsImage: Self.image(name: name, fileURL: fileURL,
                                         isDirectory: isDirectory,
                                         appBundleIdentifier: appBundleIdentifier))
                    .resizable().interpolation(.high).scaledToFit()
                    .elephantoArtworkHoverFeedback()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @MainActor private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        return cache
    }()

    @MainActor
    static func image(name: String, fileURL: URL?, isDirectory: Bool,
                      appBundleIdentifier: String? = nil) -> NSImage {
        // Cache the complete request, including unsuccessful app lookups. A
        // checkbox redraw must not query Launch Services for every cache row.
        let requestKey = ["request", name, fileURL?.standardizedFileURL.path ?? "",
                          isDirectory ? "folder" : "file", appBundleIdentifier ?? ""]
            .joined(separator: "\u{1F}") as NSString
        if let image = iconCache.object(forKey: requestKey) { return image }
        let image = resolveImage(name: name, fileURL: fileURL, isDirectory: isDirectory,
                                 appBundleIdentifier: appBundleIdentifier)
        iconCache.setObject(image, forKey: requestKey)
        return image
    }

    @MainActor
    private static func resolveImage(name: String, fileURL: URL?, isDirectory: Bool,
                                     appBundleIdentifier: String?) -> NSImage {
        if let appBundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleIdentifier) {
            return cached("app:\(appBundleIdentifier)") {
                NSWorkspace.shared.icon(forFile: appURL.path)
            }
        }
        if let fileURL, fileURL.isFileURL,
           FileManager.default.fileExists(atPath: fileURL.path) {
            return cached("file:\(fileURL.standardizedFileURL.path)") {
                NSWorkspace.shared.icon(forFile: fileURL.path)
            }
        }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        let type = isDirectory ? UTType.folder
            : ext.isEmpty ? UTType.data : UTType(filenameExtension: ext) ?? .data
        return cached("type:\(type.identifier)") { NSWorkspace.shared.icon(for: type) }
    }

    @MainActor
    private static func cached(_ key: String, make: () -> NSImage) -> NSImage {
        let cacheKey = key as NSString
        if let cached = iconCache.object(forKey: cacheKey) { return cached }
        let icon = make()
        iconCache.setObject(icon, forKey: cacheKey)
        return icon
    }
}

struct FinderPathCursor: ViewModifier {
    let enabled: Bool
    @Environment(\.isEnabled) private var controlEnabled

    func body(content: Content) -> some View {
        content.overlay {
            FinderPathCursorRegion(enabled: enabled && controlEnabled)
                .allowsHitTesting(false)
        }
    }
}

private struct FinderPathCursorRegion: NSViewRepresentable {
    let enabled: Bool
    func makeNSView(context: Context) -> FinderPathCursorTrackingView { FinderPathCursorTrackingView() }
    func updateNSView(_ view: FinderPathCursorTrackingView, context: Context) {
        view.pointerOwner = context.environment.elephantoPointerHoverOwner
        view.available = enabled
    }
    static func dismantleNSView(_ view: FinderPathCursorTrackingView, coordinator: ()) { view.stop() }
}

/// Owns cursor feedback only; the existing SwiftUI button retains every action.
/// Recheck after event dispatch and on return from Finder without pushing a cursor
/// or taking mouse, keyboard or accessibility ownership from the underlying control.
class FinderPathCursorTrackingView: NSView {
    var available = false {
        didSet {
            guard available != oldValue else { return }
            cancelPendingUpdate()
            updateTrackingAreas()
            discardCursorRects()
            window?.invalidateCursorRects(for: self)
            if available { schedulePointerUpdate() }
        }
    }
    private var cursorArea: NSTrackingArea?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    var pointerOwner: UUID?
    private lazy var registration = ElephantoPointerHoverRegistration(view: self, clear: {})
    private(set) var pendingUpdate: DispatchWorkItem?
    private(set) var pendingRecovery: DispatchWorkItem?
    private var generation: UInt64 = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self, weak window] note in
                guard let self, let window, self.window === window,
                      name == NSApplication.didBecomeActiveNotification || (note.object as? NSWindow) === window else { return }
                // AppKit restores the active window's cursor rectangles on
                // return, even when the pointer has not moved over the path.
                window.invalidateCursorRects(for: self)
                self.schedulePointerUpdate()
                self.scheduleFocusRecovery()
            })
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self, weak window] note in
                guard let self, let window,
                      name == NSApplication.didResignActiveNotification || (note.object as? NSWindow) === window else { return }
                self.cancelPendingUpdate()
                window.invalidateCursorRects(for: self)
            })
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp, .rightMouseUp, .cursorUpdate]) { [weak self] event in
            self?.trackPointer(event)
            return event
        }
        updateTrackingAreas()
        window.invalidateCursorRects(for: self)
        schedulePointerUpdate()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea); self.cursorArea = nil }
        guard available, monitor != nil, window != nil, !isHiddenOrHasHiddenAncestor,
              !bounds.intersection(visibleRect).isEmpty else { return }
        let area = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let clipped = bounds.intersection(visibleRect)
        if available, monitor != nil, window != nil, !isHiddenOrHasHiddenAncestor, !clipped.isEmpty {
            addCursorRect(clipped, cursor: .pointingHand)
            // A layout or focus reset can occur with the mouse stationary.
            schedulePointerUpdate()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard event.window === window, reconcilePointer() else { super.cursorUpdate(with: event); return }
        schedulePointerUpdate()
    }
    override func mouseEntered(with event: NSEvent) { trackPointer(event) }
    override func mouseMoved(with event: NSEvent) { trackPointer(event) }
    override func mouseExited(with event: NSEvent) {
        cancelPendingUpdate()
        window?.invalidateCursorRects(for: self)
    }

    func pointerCursor(at windowPoint: NSPoint) -> NSCursor? {
        guard available, monitor != nil, window != nil, !isHiddenOrHasHiddenAncestor,
              bounds.intersection(visibleRect).contains(convert(windowPoint, from: nil)),
              registration.acceptsPointer(at: windowPoint, owner: pointerOwner) else { return nil }
        return .pointingHand
    }

    private func trackPointer(_ event: NSEvent) {
        guard event.window === window, pointerCursor(at: event.locationInWindow) != nil else { return }
        schedulePointerUpdate()
    }

    @discardableResult
    private func reconcilePointer() -> Bool {
        guard available, NSApp.isActive, let window, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized, !isHiddenOrHasHiddenAncestor,
              NSEvent.pressedMouseButtons == 0 else { return false }
        let screenPoint = NSEvent.mouseLocation
        guard let cursor = pointerCursor(at: window.convertPoint(fromScreen: screenPoint)),
              NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        cursor.set()
        return true
    }

    private func schedulePointerUpdate() {
        // Coalesce movement. The work reads the live pointer, never an old event.
        guard available, monitor != nil, window != nil, pendingUpdate == nil else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.pendingUpdate = nil
            self.reconcilePointer()
        }
        pendingUpdate = work
        DispatchQueue.main.async(execute: work)
    }

    private func scheduleFocusRecovery() {
        // AppKit can reset the cursor again after the activation turn. Retry once
        // with fresh eligibility, including the current frontmost window.
        guard available, monitor != nil, pendingRecovery == nil else { return }
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            self.pendingRecovery = nil
            self.reconcilePointer()
        }
        pendingRecovery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(75), execute: work)
    }

    private func cancelPendingUpdate() {
        generation &+= 1
        pendingRecovery?.cancel()
        pendingRecovery = nil
        pendingUpdate?.cancel()
        pendingUpdate = nil
    }

    func stop() {
        cancelPendingUpdate()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let cursorArea { removeTrackingArea(cursorArea); self.cursorArea = nil }
        discardCursorRects()
        window?.invalidateCursorRects(for: self)
    }

    deinit {
        pendingRecovery?.cancel()
        pendingUpdate?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
