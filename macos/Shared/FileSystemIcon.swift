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
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        KeyboardButton(action: open) {
            Group {
                if usesBreadcrumbs, !path.isEmpty {
                    FolderPathBreadcrumbLabel(path: path, title: title, tint: breadcrumbTint ?? tint)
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
        .buttonStyle(.plain)
        .elephantoKeyboardFocusable()
        .environment(\.elephantoControlSoundOnActivation, true)
        .disabled(path.isEmpty)
        .keyboardControlLabel(accessibilityLabelOverride ?? ("Open " + title + " folder in Finder"))
        .accessibilityValue(path)
        .quickHelp(path.isEmpty ? "No folder selected" : "Open " + path + " in Finder")
        // Extra row space belongs to layout, not the mouse/keyboard/help target.
        .frame(maxWidth: fillsAvailableWidth ? .infinity : nil, minHeight: 20, alignment: alignment)
    }
}

/// Read-only hierarchy decoration. Each caller retains its existing row action.
struct FolderPathBreadcrumbLabel: View {
    let path: String
    var title = "Folder"
    var tint: Color = .accentColor
    @Environment(\.colorScheme) private var colorScheme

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
            currentFolder(folders.last ?? path)
        }
        .background(NativeLayoutMarker("folder-breadcrumb-leading-" + title))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
        .accessibilityValue(path)
        .quickHelp(path)
    }

    private func hierarchy(_ parents: [String], current: String) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(parents.enumerated()), id: \.offset) { _, folder in
                Text(folder)
                    .foregroundStyle(ElephantoSecondaryText())
                    .padding(.horizontal, folder == "…" ? 5 : 0)
                    .padding(.vertical, folder == "…" ? 2 : 0)
                    .background {
                        if folder == "…" {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.07))
                        }
                    }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            currentFolder(current)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func currentFolder(_ name: String) -> some View {
        Text(name)
            .fontWeight(.semibold)
            .foregroundStyle(colorScheme == .dark ? ElephantoReadableTint.color(tint, for: .dark) : tint)
            .lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tint.opacity(colorScheme == .dark ? 0.19 : 0.09))
            }
            .overlay(NativeLayoutMarker("folder-breadcrumb-current-" + title))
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
