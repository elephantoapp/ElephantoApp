import SwiftUI
import AppKit
import Foundation
import QuartzCore

// Schedule date boundaries, archival controls, and compact switches.

private enum ScheduleControlLayout {
    static let dateWidth: CGFloat = 260
    static let syncModeWidth = ElephantoChoiceMetrics.syncModeWidth
    static let syncModeHeight = ElephantoChoiceMetrics.height + 2
    static let syncModeTextSize = ElephantoChoiceMetrics.textSize + 2
    static let switchWidth: CGFloat = 46
    static let spacing: CGFloat = 8
    static let archivalInset: CGFloat = 8
    static let rowInset = ElephantoSectionMetrics.inset + archivalInset
}

enum ScheduleIconPalette {
    static func color(for symbol: String, appearance: ColorScheme) -> Color {
        switch symbol {
        case "play": return .green
        case "infinity", "archivebox", "archivebox.fill", "square.stack": return .orange
        case "powerplug", "battery.100", "repeat": return .purple
        case "clock": return ElephantoDestinationColor.secondary(for: appearance)
        default: return ElephantoDestinationColor.primary
        }
    }
}

struct ArchiveStorageFolderControls: View {
    @Environment(\.colorScheme) private var colorScheme
    let folder: String?
    var defaultLocations: [String] = []
    let choose: () -> Void
    let reset: () -> Void
    var destinationFolders: [String?] = []
    var chooseDestination: ((Int) -> Void)? = nil
    var selectionPending: Bool? = nil
    var selectionPendingChanged: (Bool) -> Void = { _ in }
    var preservePendingSelectionOnDisappear: () -> Bool = { false }
    @State private var customSelectionRequested = false

    private var usingDefault: Bool { folder == nil && destinationFolders.allSatisfy({ $0 == nil }) && !(selectionPending ?? customSelectionRequested) }

    private var heading: some View {
        HStack(spacing: 14) {
            ArchiveLocationIcon(size: 34)
            Text("Archive location").font(.system(size: 14, weight: .semibold))
        }
        .fixedSize()
    }

    private func selectDefault(_ useDefault: Bool) {
        customSelectionRequested = !useDefault
        selectionPendingChanged(!useDefault && folder == nil)
        if useDefault, folder != nil || destinationFolders.contains(where: { $0 != nil }) { reset() }
    }

    private var defaultControl: some View {
        HStack(spacing: 6) {
            ElephantoInfoHelp(text: "After Save, new archives use this location. Existing archives stay at their paths; retention applies across locations.",
                label: "About archive location")
            KeyboardToggle("Use Default", isOn: Binding(get: { usingDefault }, set: selectDefault))
                .toggleStyle(ElephantoNamedToggleStyle(accessibilityLabel: "Use Default for archive location"))
                .quickHelp("Turn off to choose a custom archive folder. Turn on to use the default location. Save the plan to apply it.")
                .fixedSize()
                .background(NativeLayoutMarker("archive-location-default-control"))
        }
        .fixedSize()
        .background(NativeLayoutMarker("archive-location-default-with-help"))
    }

    private func chooseButton(index: Int) -> some View {
        PlanChooseFolderButton { if let chooseDestination { chooseDestination(index) } else { choose() } }
            .fixedSize()
            .keyboardControlLabel(defaultLocations.count > 1
                ? "Change " + ElephantoDestinationLabel.title(index: index) + " archive location" : "Change archive location")
            .quickHelp("Choose storage for future archives. Save the plan to apply it.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { heading; Spacer(minLength: 8); defaultControl }
                    VStack(alignment: .leading, spacing: 4) {
                        heading
                        HStack { Spacer(); defaultControl }
                    }
                }
                ElephantoSectionDivider()
                VStack(alignment: .leading, spacing: 8) {
                    if !usingDefault {
                        ForEach(0..<max(1, defaultLocations.count), id: \.self) { index in
                            if index > 0 { ElephantoSectionDivider() }
                            let path = (destinationFolders.indices.contains(index) ? destinationFolders[index] : folder) ?? ""
                            let title = ElephantoDestinationLabel.title(index: index) + " Archives"
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 14) {
                                    locationPath(path, title: title, destinationIndex: index)
                                    chooseButton(index: index)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    locationPath(path, title: title, destinationIndex: index)
                                    HStack { Spacer(); chooseButton(index: index) }
                                }
                            }
                        }
                    } else if !defaultLocations.isEmpty {
                        ForEach(Array(defaultLocations.enumerated()), id: \.offset) { index, path in
                            if index > 0 { ElephantoSectionDivider() }
                            locationPath(path, title: ElephantoDestinationLabel.title(index: index) + " Archives",
                                destinationIndex: index)
                        }
                    } else {
                        Text("Choose a Primary or Secondary folder above. Its archive location will appear here.")
                            .font(ElephantoTypography.help).foregroundStyle(ElephantoSecondaryText())
                            .padding(.leading, 48)
                    }
                }
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
        }
        .remindersPanel(fill: Color(nsColor: .controlBackgroundColor), border: ElephantoCardBorder.color(for: colorScheme))
        .background(NativeLayoutMarker("archive-location-controls"))
        .onChange(of: folder) { _ in
            customSelectionRequested = false
            selectionPendingChanged(false)
        }
        .onChange(of: destinationFolders) { _ in
            if destinationFolders.contains(where: { $0 != nil }) {
                customSelectionRequested = false
                selectionPendingChanged(false)
            }
        }
        .onDisappear {
            if !preservePendingSelectionOnDisappear() { selectionPendingChanged(false) }
        }
    }

    private func locationTitle(_ title: String, destinationIndex: Int?) -> AttributedString {
        var label = AttributedString(title)
        if let destinationIndex {
            label.foregroundColor = destinationIndex == 0
                ? ElephantoDestinationColor.primaryRole(for: colorScheme)
                : ElephantoDestinationColor.secondary(for: colorScheme)
        }
        return label
    }

    private func locationPath(_ path: String, title: String, destinationIndex: Int? = nil) -> some View {
        let tint = destinationIndex == 0 ? ElephantoDestinationColor.primaryRole(for: colorScheme)
            : ElephantoDestinationColor.secondary(for: colorScheme)
        return HStack(spacing: 14) {
            ArchiveFolderSymbol(size: 17)
                .elephantoIconEntrance().elephantoFolderHoverFeedback()
                .elephantoIconTile(tint: tint, size: 34)
                .overlay(NativeLayoutMarker("archive-location-folder-icon"))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: path.isEmpty ? 4 : 0) {
                if destinationIndex != nil {
                    Text(locationTitle(title, destinationIndex: destinationIndex))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(ElephantoSecondaryText())
                        .background(NativeLayoutMarker("archive-location-path-title-" + title))
                }
                if path.isEmpty {
                    Text("Choose an archive folder").font(.system(size: 13, weight: .semibold))
                    Text("No custom folder selected").font(ElephantoTypography.help)
                        .foregroundStyle(ElephantoSecondaryText())
                } else {
                    FinderFolderLink(path: path, title: title, tint: tint, normalColor: .primary,
                                     fillsAvailableWidth: false, breadcrumbTint: tint) {
                        var url = URL(fileURLWithPath: path, isDirectory: true)
                        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .modifier(PlanFolderPathSurface(showsBackground: false, horizontalInset: 0))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}

struct ScheduleInfoIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let symbol: String
    var size: CGFloat = 30
    var horizontalOffset: CGFloat = -2

    private var color: Color { ScheduleIconPalette.color(for: symbol, appearance: colorScheme) }

    var body: some View {
        Image(systemName: symbol).elephantoIconHoverFeedback()
            .elephantoIconEntrance()
            .font(.system(size: size * 14 / 30, weight: .medium))
            .elephantoIconTile(tint: color, size: size)
            .offset(x: horizontalOffset)
            .accessibilityHidden(true)
    }
}

/// Native radio buttons retain keyboard behavior while matching Plan setup's choices.
private final class SyncModeButtonCell: NSButtonCell {
    var motionMode: BackupSyncMode = .snapshot
    var motionElapsed: TimeInterval? = nil
    var modeSelected = false
    var titleInk = NSColor.labelColor
    var detailInk = NSColor.secondaryLabelColor
    var choiceMark: NSImage?

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let card = cellFrame
        guard card.width > 0, card.height > 0 else { return }
        func fromTop(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
            NSRect(x: card.minX + x,
                y: controlView.isFlipped ? card.minY + y : card.maxY - y - height,
                width: max(0, width), height: max(0, height))
        }
        let button = controlView as? SyncModeButton
        let symbolFrame = fromTop(x: 8, y: 8, width: 16, height: 16)
        // The chosen symbol already has its own motion. Keep it independent of hover.
        if motionElapsed != nil, let image = button?.image {
            drawImage(image, withFrame: symbolFrame, in: controlView)
        }
        let ink = button?.beginHeaderDrawing()
        if motionElapsed == nil, let image = button?.image {
            drawImage(image, withFrame: symbolFrame, in: controlView)
        }
        let titleStyle = NSMutableParagraphStyle(); titleStyle.lineBreakMode = .byTruncatingTail
        (motionMode.title as NSString).draw(in: fromTop(x: 29, y: 8, width: card.width - 54, height: 18),
            withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: titleInk, .paragraphStyle: titleStyle])
        choiceMark?.draw(in: fromTop(x: card.width - 21, y: 9, width: 14, height: 14),
            from: .zero, operation: .sourceOver, fraction: 1)
        ink?.restoreGState()
        let descriptionStyle = NSMutableParagraphStyle(); descriptionStyle.lineBreakMode = .byWordWrapping
        (SyncModeSelectorView.choiceDescription(for: motionMode) as NSString).draw(
            with: fromTop(x: 6, y: 36, width: card.width - 12, height: card.height - 36),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: detailInk,
                .paragraphStyle: descriptionStyle], context: nil)
    }

    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
        guard let motionElapsed, let context = NSGraphicsContext.current?.cgContext else {
            super.drawImage(image, withFrame: frame, in: controlView)
            return
        }
        let motion = ElephantoModeMotion.frame(for: motionMode, elapsed: motionElapsed)
        context.saveGState()
        context.translateBy(x: frame.midX, y: frame.midY)
        context.rotate(by: CGFloat(motion.rotation * .pi / 180))
        context.scaleBy(x: motion.scale, y: motion.scale)
        context.translateBy(x: -frame.midX, y: -frame.midY)
        context.setAlpha(CGFloat(motion.opacity))
        super.drawImage(image, withFrame: frame, in: controlView)
        context.restoreGState()
    }
}

private final class SyncModeButton: NSButton {
    var keyboardNavigationActive = false
    private let pointerFeedback = KeyboardOutlineView()
    let hoverMotion = ElephantoNativeHoverMotion()
    // NSButton can be flipped even though the selector drawing the track is not.
    private var pointerRow: NSRect {
        SyncModeSelectorView.choiceRowRect(in: bounds, flipped: isFlipped)
    }

    func beginHeaderDrawing() -> CGContext? {
        hoverMotion.beginDrawing(self, in: pointerRow)
    }

    /// Match the shared control hover/cursor treatment without intercepting the
    /// native radio button's mouse, keyboard, accessibility or Quick Help input.
    func installPointerFeedback() {
        guard pointerFeedback.superview == nil else { return }
        updatePointerFeedbackFrame()
        // Keep visibleRect-based tracking and cursor registration inside the row.
        pointerFeedback.clipsToBounds = true
        pointerFeedback.drawsKeyboardFocus = false
        pointerFeedback.pointerCornerRadius = ElephantoChoiceMetrics.cornerRadius
        pointerFeedback.pointerFeedbackEnabled = isEnabled
        pointerFeedback.onPointerMotion = { [weak self] inside, pressed in
            guard let self else { return }
            self.hoverMotion.update(self, hovered: inside, pressed: pressed)
        }
        addSubview(pointerFeedback)
    }
    func updatePointerFeedbackFrame() {
        pointerFeedback.frame = pointerRow
        window?.invalidateCursorRects(for: self)
    }
    override var isEnabled: Bool {
        didSet {
            pointerFeedback.pointerFeedbackEnabled = isEnabled
            if !isEnabled { hoverMotion.reset(self) }
            window?.invalidateCursorRects(for: self)
        }
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        let target = pointerRow.intersection(visibleRect)
        if isEnabled, window != nil, !isHiddenOrHasHiddenAncestor, !target.isEmpty {
            addCursorRect(target, cursor: .pointingHand)
        }
    }
    override func cursorUpdate(with event: NSEvent) {
        // The real button also owns cursor precedence; the transparent hover
        // surface must never depend on winning NSButton's cursor rectangles.
        if isEnabled, NSApp.isActive, let window, event.window === window,
           window.isVisible, !window.isMiniaturized, !isHiddenOrHasHiddenAncestor,
           pointerRow.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.pointingHand.set()
        } else { super.cursorUpdate(with: event) }
    }

    // AppKit's default cell mask follows its title geometry, not the option
    // row this custom cell draws. Keep native focus but align its ring with
    // the visible choice, excluding the description in both layouts.
    override var focusRingMaskBounds: NSRect { pointerRow.insetBy(dx: 3, dy: 3) }

    override func drawFocusRingMask() {
        let row = focusRingMaskBounds
        guard row.width > 0, row.height > 0 else { return }
        NSColor.black.setFill()
        NSBezierPath(roundedRect: row, xRadius: 6, yRadius: 6).fill()
    }

    override var acceptsFirstResponder: Bool { keyboardNavigationActive && isEnabled }

    override func keyDown(with event: NSEvent) {
        guard keyboardNavigationActive && isEnabled else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123, 126: (superview as? SyncModeSelectorView)?.moveSelection(from: tag, by: -1)
        case 124, 125: (superview as? SyncModeSelectorView)?.moveSelection(from: tag, by: 1)
        case 36, 49, 76: performClick(nil)
        default: super.keyDown(with: event)
        }
    }
    // Display spacing must not become part of the keyboard navigation label.
    override var title: String {
        get { super.title.trimmingCharacters(in: .whitespaces) }
        set { super.title = newValue }
    }
}

final class SyncModeSelectorView: NSView {
    private var buttons: [SyncModeButton] = []
    private let selectionSurface = CALayer()
    private let selectionInset: CGFloat = 3
    private var modeHelpViews: [BackupSyncMode: QuickHelpTrackingNSView] = [:]
    private var helpEnabled = true
    private var keyboardNavigationActive = false
    private var accentTheme = ElephantoAccentTheme.blue
    func setAccentTheme(_ theme: ElephantoAccentTheme) {
        guard accentTheme != theme else { return }
        accentTheme = theme
        updateSelectionPresentation()
    }
    private var inputEnabled = true
    private var motionAllowed = true
    private var motionTimer: Timer?
    private var motionStartedAt = ProcessInfo.processInfo.systemUptime
    private var motionTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private(set) var selection: BackupSyncMode? = .snapshot
    var selectionChanged: (BackupSyncMode) -> Void = { _ in }
    static let wideChoiceMinimumWidth: CGFloat = 420
    static func preferredHeight(for width: CGFloat) -> CGFloat {
        width >= wideChoiceMinimumWidth ? 64 : 208
    }
    var usesStackedChoices: Bool { bounds.width < Self.wideChoiceMinimumWidth }

    static func choiceDescription(for mode: BackupSyncMode) -> String {
        switch mode {
        case .live: "Keep a copy up to date as files change."
        case .snapshot: "Run scheduled backups with history to restore."
        case .archiveOnly: "Create dated archives on a schedule."
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Keep native keyboard focus rings visible around each rounded choice.
        layer?.masksToBounds = false
        layer?.cornerRadius = ElephantoChoiceMetrics.cornerRadius
        selectionSurface.cornerRadius = 8
        selectionSurface.shadowOffset = CGSize(width: 0, height: -1)
        selectionSurface.shadowRadius = 2
        layer?.insertSublayer(selectionSurface, at: 0)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Daily Sync Mode")

        buttons = BackupSyncMode.allCases.enumerated().map { index, mode in
            let button = SyncModeButton(title: mode.title, target: self, action: #selector(selectMode(_:)))
            let cell = SyncModeButtonCell(textCell: mode.title)
            cell.motionMode = mode
            cell.highlightsBy = []
            button.cell = cell
            button.target = self
            button.action = #selector(selectMode(_:))
            button.tag = index
            button.identifier = .init("plan-sync-mode-choice-" + mode.rawValue)
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = ElephantoChoiceMetrics.cornerRadius
            button.layer?.borderWidth = 0
            button.focusRingType = .default
            button.image = NSImage(systemSymbolName: mode.icon, accessibilityDescription: mode.title)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.imageHugsTitle = true
            button.alignment = .center
            button.font = .systemFont(ofSize: ScheduleControlLayout.syncModeTextSize, weight: .semibold)
            button.toolTip = nil
            button.setAccessibilityHelp(Self.choiceDescription(for: mode))
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(mode.title)
            button.installPointerFeedback()
            addSubview(button)
            return button
        }
        updateAppearance()
        updateSelectionPresentation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit { motionTimer?.invalidate() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMotionTimer()
        updateModeHelpTracking()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { removeModeHelpTracking() }
    }

    func setHelpEnabled(_ enabled: Bool) {
        helpEnabled = enabled
        updateModeHelpTracking()
    }

    private func removeModeHelpTracking() {
        for help in modeHelpViews.values {
            help.dismissHelp()
            help.removeFromSuperview()
        }
        modeHelpViews.removeAll()
    }

    private func updateModeHelpTracking() {
        guard helpEnabled, window != nil, !isHiddenOrHasHiddenAncestor else {
            removeModeHelpTracking()
            return
        }
        for (index, mode) in BackupSyncMode.allCases.enumerated() where buttons.indices.contains(index) {
            guard modeHelpViews[mode] == nil else { continue }
            let button = buttons[index]
            let help = QuickHelpTrackingNSView(text: "Use Elephanto \(mode.title). \(mode.description)")
            help.setAccessibilityElement(false)
            help.frame = button.bounds
            help.autoresizingMask = [.width, .height]
            // QuickHelpTrackingNSView.hitTest returns nil: native mode actions,
            // keyboard selection and focus remain owned by the radio button.
            button.addSubview(help)
            modeHelpViews[mode] = help
        }
    }

    func setMotionAllowed(_ allowed: Bool, runningTests: Bool? = nil) {
        motionAllowed = allowed
        if let runningTests { motionTestHost = runningTests }
        updateMotionTimer()
    }

    private func updateMotionTimer() {
        let allowed = window != nil && motionAllowed &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
            !motionTestHost
        for button in buttons { button.hoverMotion.motionAllowed = allowed }
        guard allowed else {
            motionTimer?.invalidate()
            motionTimer = nil
            for button in buttons {
                (button.cell as? SyncModeButtonCell)?.motionElapsed = nil
                button.hoverMotion.reset(button)
            }
            return
        }
        guard motionTimer == nil else { return }
        motionStartedAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
            self.renderMotionFrame(at: ProcessInfo.processInfo.systemUptime - self.motionStartedAt)
        }
        motionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Deterministic frames also let UI tests verify the actual native drawing.
    func renderMotionFrame(at elapsed: TimeInterval) {
        for button in buttons {
            guard let cell = button.cell as? SyncModeButtonCell else { continue }
            cell.motionElapsed = cell.motionMode == selection ? elapsed : nil
            button.needsDisplay = true
        }
    }

    var isModeMotionRunning: Bool { motionTimer != nil }

    /// Shared bordered option row; descriptions keep their original hit target
    /// but never receive the row's hover wash or pointing-hand cursor.
    static func choiceRowRect(in rect: NSRect, flipped: Bool = false) -> NSRect {
        let height = min(32, rect.height)
        return NSRect(x: rect.minX, y: flipped ? rect.minY : rect.maxY - height, width: rect.width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let tracks = usesStackedChoices ? buttons.map { Self.choiceRowRect(in: $0.frame) } : [Self.choiceRowRect(in: bounds)]
        for track in tracks where track.width > 0 && track.height > 0 {
            NSColor.controlBackgroundColor.setFill()
            let shape = NSBezierPath(roundedRect: track.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            shape.fill()
            NSColor.separatorColor.withAlphaComponent(0.55).setStroke()
            shape.lineWidth = 1; shape.stroke()
        }
    }

    override func layout() {
        super.layout()
        let count = CGFloat(max(buttons.count, 1)), gap: CGFloat = usesStackedChoices ? 8 : 0
        if usesStackedChoices {
            let height = max(0, (bounds.height - gap * (count - 1)) / count)
            for (index, button) in buttons.enumerated() {
                button.frame = NSRect(x: 0, y: bounds.height - CGFloat(index + 1) * height - CGFloat(index) * gap,
                    width: bounds.width, height: height)
            }
        } else {
            let width = max(0, (bounds.width - gap * (count - 1)) / count)
            for (index, button) in buttons.enumerated() {
                button.frame = NSRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: bounds.height)
            }
        }
        for button in buttons { button.updatePointerFeedbackFrame() }
        updateSelectionSurfaceFrame()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionPresentation()
        updateSelectionPresentation()
    }

    func setSelection(_ mode: BackupSyncMode?) {
        guard selection != mode else { return }
        selection = mode
        motionStartedAt = ProcessInfo.processInfo.systemUptime
        updateSelectionPresentation()
        if motionTimer != nil {
            renderMotionFrame(at: 0)
        } else {
            for button in buttons {
                (button.cell as? SyncModeButtonCell)?.motionElapsed = nil
                button.needsDisplay = true
            }
        }
        needsLayout = true
    }

    var selectedFillFrame: CGRect { selectionSurface.frame }

    func button(for mode: BackupSyncMode) -> NSButton? {
        guard let index = BackupSyncMode.allCases.firstIndex(of: mode), buttons.indices.contains(index) else {
            return nil
        }
        return buttons[index]
    }

    func setKeyboardNavigationActive(_ active: Bool) {
        guard keyboardNavigationActive != active else { return }
        keyboardNavigationActive = active
        for button in buttons { button.keyboardNavigationActive = active }
        // The key-view loop is cached. Rebuild it when Tab navigation makes
        // these native segment buttons eligible for keyboard focus.
        DispatchQueue.main.async { [weak self] in self?.window?.recalculateKeyViewLoop() }
    }

    func setInputEnabled(_ enabled: Bool) {
        guard inputEnabled != enabled else { return }
        inputEnabled = enabled
        for button in buttons { button.isEnabled = enabled }
        updateSelectionPresentation()
        DispatchQueue.main.async { [weak self] in self?.window?.recalculateKeyViewLoop() }
    }

    fileprivate func moveSelection(from index: Int, by step: Int) {
        guard inputEnabled else { return }
        let next = min(max(index + step, 0), buttons.count - 1)
        guard buttons.indices.contains(next) else { return }
        window?.makeFirstResponder(buttons[next])
        buttons[next].performClick(nil)
    }

    @objc private func selectMode(_ sender: NSButton) {
        let modes = BackupSyncMode.allCases
        guard inputEnabled, sender.isEnabled, modes.indices.contains(sender.tag) else { return }
        let mode = modes[sender.tag]
        guard selection != mode else { return }
        ElephantoSoundPlayer.performControlActivation(afterAction: true) {
            setSelection(mode)
            selectionChanged(mode)
        }
    }

    private func updateSelectionSurfaceFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let selection, let button = button(for: selection),
              button.frame.width > selectionInset * 2, button.frame.height > selectionInset * 2 else {
            selectionSurface.frame = .zero
            return
        }
        selectionSurface.frame = Self.choiceRowRect(in: button.frame).insetBy(dx: selectionInset, dy: selectionInset)
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.backgroundColor = NSColor.clear.cgColor
        selectionSurface.backgroundColor = NSColor(accentTheme.fill(for: isDark ? .dark : .light)).cgColor
        selectionSurface.shadowColor = NSColor.black.cgColor
        selectionSurface.shadowOpacity = inputEnabled ? (isDark ? 0.24 : 0.14) : 0.04
        selectionSurface.opacity = inputEnabled ? 1 : 0.65
        for button in buttons {
            button.layer?.backgroundColor = NSColor.clear.cgColor
            button.layer?.borderWidth = 0
        }
        updateSelectionSurfaceFrame()
    }

    private func updateSelectionPresentation() {
        setAccessibilityValue(selection?.title ?? "Choose a sync mode")
        let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let selectedColor = NSColor(accentTheme.onFill(for: scheme))
        for (index, mode) in BackupSyncMode.allCases.enumerated() where buttons.indices.contains(index) {
            let isSelected = mode == selection
            let color = inputEnabled ? (isSelected ? selectedColor : NSColor.labelColor) : NSColor.disabledControlTextColor
            buttons[index].contentTintColor = color
            buttons[index].attributedTitle = NSAttributedString(
                string: " \(mode.title)",
                attributes: [
                    .font: NSFont.systemFont(ofSize: ScheduleControlLayout.syncModeTextSize, weight: .semibold),
                    .foregroundColor: color
                ]
            )
            buttons[index].setAccessibilityValue(isSelected ? "Selected" : "Not selected")
            if let cell = buttons[index].cell as? SyncModeButtonCell {
                cell.modeSelected = isSelected
                cell.titleInk = color
                cell.detailInk = !inputEnabled ? .disabledControlTextColor : NSColor(ElephantoSecondaryText.color(for: scheme))
                cell.choiceMark = NSImage(systemSymbolName: isSelected ? "checkmark.circle.fill" : "circle", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)
                        .applying(.init(paletteColors: [isSelected ? color : NSColor.secondaryLabelColor])))
            }
            buttons[index].needsDisplay = true
        }
        updateAppearance()
    }
}

struct SyncModeSegmentedControl: NSViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.elephantoQuickHelpEnabled) private var helpEnabled
    @Environment(\.elephantoKeyboardNavigationActive) private var keyboardNavigationActive
    var motion = ElephantoMotion()
    let selection: BackupSyncMode?
    let selectionChanged: (BackupSyncMode) -> Void

    func makeNSView(context: Context) -> SyncModeSelectorView {
        let control = SyncModeSelectorView(frame: .zero)
        control.setAccentTheme(context.environment.elephantoAccentTheme)
        control.setHelpEnabled(helpEnabled)
        control.setKeyboardNavigationActive(keyboardNavigationActive)
        control.setInputEnabled(enabled)
        control.setMotionAllowed(motion.enabled)
        control.selectionChanged = { mode in if enabled { selectionChanged(mode) } }
        control.setSelection(selection)
        return control
    }

    func updateNSView(_ control: SyncModeSelectorView, context: Context) {
        control.setAccentTheme(context.environment.elephantoAccentTheme)
        control.setHelpEnabled(helpEnabled)
        control.setKeyboardNavigationActive(keyboardNavigationActive)
        control.setInputEnabled(enabled)
        control.setMotionAllowed(motion.enabled)
        control.selectionChanged = { mode in if enabled { selectionChanged(mode) } }
        control.setSelection(selection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SyncModeSelectorView, context: Context) -> CGSize? {
        let width = max(0, proposal.width ?? SyncModeSelectorView.wideChoiceMinimumWidth)
        // One native selector adapts in place. Its natural height follows the
        // actual width instead of replacing the radio buttons during a reflow.
        return CGSize(width: width, height: SyncModeSelectorView.preferredHeight(for: width))
    }

    static func dismantleNSView(_ control: SyncModeSelectorView, coordinator: ()) {
        control.setHelpEnabled(false)
        control.setMotionAllowed(false)
    }
}

/// Both the header switch and Step 3 must use the current folder and schedule checks.
/// A stopped saved plan can still be inspected without editing it.
@MainActor
struct PlanArchivalRefresh {
    let controller: BackupController

    var canToggle: Bool {
        controller.syncMode != .archiveOnly && controller.canEditPlanArchivalRefresh
            && (controller.isNewElephantoPlan || !controller.selectedScheduleIsStopped)
    }

    var canExpand: Bool { controller.refreshEnabled && controller.canEditPlanArchivalRefresh }

    var prerequisiteHint: String? {
        guard !controller.canEditPlanArchivalRefresh else { return nil }
        return controller.canEditPlanScheduleInfo
            ? "Complete Schedule Info in step 2 to enable Archival Refresh."
            : "Choose valid source and destination folders in step 1 to enable Archival Refresh."
    }

    func selection(expanded: Binding<Bool>) -> Binding<Bool> {
        let planID = controller.selectedScheduleID
        let draft = controller.isNewElephantoPlan
        let request = draft ? controller.newPlanExternalRequest : nil
        return Binding(get: { controller.refreshEnabled }, set: { enabled in
            // A delivered action can outlive its draft or the validation that enabled it.
            guard controller.selectedScheduleID == planID, controller.isNewElephantoPlan == draft,
                  !draft || controller.newPlanExternalRequest == request,
                  canToggle, controller.refreshEnabled != enabled else { return }
            controller.refreshEnabled = enabled
            expanded.wrappedValue = enabled
            controller.recordPlanSetupReview(step: 3)
        })
    }
}

extension RemindersContentView {
    var planArchivalRefresh: PlanArchivalRefresh { PlanArchivalRefresh(controller: controller) }

    @ViewBuilder
    func whereAndWhenGroup(collapsible: Bool, includesBackupRetention: Bool = false) -> some View {
        if let saved = controller.backupConfiguration(useSavedSchedule: true) {
            listGroup(title: "Where and When", systemImage: "calendar",
                      color: RemindersSidebarItem.schedule.color,
                      headerDisclosure: collapsible ? .init(
                        label: isHistoryScheduleExpanded ? "Minimize Where and When" : "Expand Where and When",
                        value: isHistoryScheduleExpanded ? "Expanded" : "Collapsed",
                        help: "Show or hide the selected Elephanto's saved folders and schedule.",
                        action: { playControlSound(); isHistoryScheduleExpanded.toggle() }, shinyAccessory: true) : nil,
                      headerAccessory: {
                if collapsible {
                    HStack(spacing: 6) {
                        Text(isHistoryScheduleExpanded ? "Minimize" : "Expand")
                        Image(systemName: isHistoryScheduleExpanded ? "chevron.up" : "chevron.down")
                    }
                    .modifier(ElephantoUtilityActionAppearance(tint: blue, shinyHoverMarker: "history-where-when-disclosure-hover"))
                    .allowsHitTesting(false).accessibilityHidden(true)
                    .background(NativeLayoutMarker("history-where-when-disclosure-layout"))
                }
            }) {
                if !collapsible || isHistoryScheduleExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    scheduleOverviewSection(saved)
                    ElephantoSectionDivider()
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    scheduleTimingRows(saved)
                    if includesBackupRetention {
                        ElephantoSectionDivider().padding(.top, 10)
                        historyBackupRetentionRows
                    }
                }
                .padding(.horizontal, ElephantoSectionMetrics.inset)
                .padding(.top, ElephantoSectionMetrics.inset - 6)
                .padding(.bottom, ElephantoSectionMetrics.inset)
                .overlay(NativeLayoutMarker("where-and-when-details").allowsHitTesting(false))
                }
            }
        }
    }

    private func scheduleOverviewSection(_ saved: BackupConfig) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            scheduleOverviewRow("Mode", value: saved.isArchiveOnly ? "Archive Only · Scheduled source archives" : saved.isLive ? "Elephanto Live"
                                : "Elephanto Snapshot · Every day at \(scheduleTime(hour: saved.dailyHour, minute: saved.dailyMinute))",
                                icon: "bolt.fill", roleColor: RemindersSidebarItem.schedule.color,
                                valueColor: blue,
                                valueMode: saved.resolvedSyncMode)
            ElephantoSectionDivider()
            scheduleOverviewRow(ElephantoDestinationLabel.title(index: 0), value: saved.target,
                                icon: "server.rack", roleColor: primaryRoleColor, isPath: true, destinationIndex: 0)
            if let secondary = saved.secondaryTarget {
                ElephantoSectionDivider()
                scheduleOverviewRow(ElephantoDestinationLabel.title(index: 1), value: secondary,
                                    icon: "server.rack", roleColor: teal, isPath: true, destinationIndex: 1)
            }
        }
    }

    private func scheduleOverviewRow(_ label: String, value: String, icon: String,
                                     roleColor: Color? = nil, isPath: Bool = false, destinationIndex: Int? = nil,
                                     valueColor: Color = .primary, valueMode: BackupSyncMode? = nil) -> some View {
        HStack(spacing: 10) {
            if let destinationIndex {
                ElephantoDestinationIcon(color: roleColor ?? blue, secondary: destinationIndex > 0)
            } else {
            Image(systemName: icon).elephantoIconHoverFeedback()
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(roleColor ?? RemindersSidebarItem.schedule.color)
                .frame(width: 20)
                .accessibilityHidden(true)
            }
            if let roleColor {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ElephantoReadableTint(roleColor))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            Spacer(minLength: 8)
            if isPath {
                FinderFolderLink(path: value, title: label, tint: roleColor ?? blue, alignment: .trailing,
                                 expandsOnPathHover: true) {
                    controller.openReferencedFolder(path: value, role: label)
                }
            } else {
                HStack(spacing: 6) {
                    if let valueMode {
                        ElephantoModeMotionIcon(mode: valueMode)
                            .font(.system(size: 13, weight: .medium))
                    }
                    Text(value)
                        .background(NativeLayoutMarker("contrast-schedule-value-" + label))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
                .foregroundStyle(ElephantoReadableTint(valueColor))
            }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .accessibilityElement(children: isPath ? .contain : .combine)
    }

    private func scheduleTimingRows(_ saved: BackupConfig) -> some View {
        let archivalEnabled = saved.archivesEnabled
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                scheduleTimingTile("Starts", value: BackupTimeDisplay.scheduleStart(saved, format: hourFormat), icon: "play")
                scheduleTimingTile("Stops", value: saved.dailyStopDate.map {
                    BackupTimeDisplay.dateTime($0, format: hourFormat)
                } ?? (saved.isLive ? "Never — keeps going" : "No stop date"), icon: "infinity")
            }

            HStack(alignment: .top, spacing: 6) {
                scheduleTimingTile("Power preference", value: (saved.requiresACPower ?? false)
                                   ? "Waits for power adapter" : "Battery or plugged in", icon: "battery.100")
                scheduleTimingTile("Archival refresh", value: controller.archivalStatus(for: controller.selectedDestinationBackupStates.first).title,
                                   icon: archivalEnabled ? "archivebox.fill" : "archivebox",
                                   archiveProtection: ArchiveRefreshProtectionStatus(configuration: saved))
            }

            if archivalEnabled {
                let monthly = saved.archiveFrequency == "monthly"
                let days = saved.archiveFrequency == "days"
                HStack(alignment: .top, spacing: 6) {
                    scheduleTimingTile("Cycle", value: days ? "Days" : monthly ? "Monthly" : "Weekly", icon: "repeat")
                    scheduleTimingTile(days ? "Every" : "Day", value: days ? BackupTimeDisplay.archiveDayInterval(saved.archiveEveryDays ?? 1) : monthly
                                       ? "Day \(saved.monthlyDay ?? 1)"
                                       : Calendar.current.weekdaySymbols[min(max(saved.weeklyWeekday, 1), 7) - 1],
                                       icon: "calendar")
                }
                HStack(alignment: .top, spacing: 6) {
                    scheduleTimingTile("Time", value: scheduleTime(hour: saved.weeklyHour, minute: saved.weeklyMinute),
                                       icon: "clock")
                    scheduleTimingTile("Retention", value: days ? "Keep \(saved.archiveRetention) archive\(saved.archiveRetention == 1 ? "" : "s")" : "Keep \(saved.archiveRetention) \(monthly ? "month" : "week")\(saved.archiveRetention == 1 ? "" : "s")",
                                       icon: "square.stack")
                }
            }
        }
    }

    private func scheduleTimingTile(_ label: String, value: String, icon: String,
                                    archiveProtection: ArchiveRefreshProtectionStatus? = nil) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon).elephantoIconHoverFeedback()
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ScheduleIconPalette.color(for: icon, appearance: colorScheme))
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(label)
                    if let archiveProtection {
                        ArchiveRefreshProtectionIcon(status: archiveProtection)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(ElephantoSecondaryText())
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .elephantoBalancedGlass(radius: 12)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.025),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func scheduleTime(hour: Int, minute: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = hourFormat == "12" ? "h:mm a" : "HH:mm"
        return formatter.string(from: date)
    }

    /// The optional stop date must remain in the future and later than the start date.
    var earliestDailyStopDate: Date {
        max(Date().addingTimeInterval(60), controller.dailyStartDate.addingTimeInterval(60))
    }

    var latestDailyStopDate: Date {
        Calendar.current.date(byAdding: .year, value: 20, to: Date()) ?? Date().addingTimeInterval(630_720_000)
    }

    var dailyStopEnabledBinding: Binding<Bool> {
        Binding(
            get: { controller.dailyStopDate != nil },
            set: { enabled in
                controller.dailyStopDate = enabled
                    ? Calendar.current.date(byAdding: .day, value: 1, to: earliestDailyStopDate)
                    : nil
                controller.recordPlanSetupReview(step: 2)
                controlChanged()
            }
        )
    }

    var dailyStopDateBinding: Binding<Date> {
        Binding(
            get: { max(controller.dailyStopDate ?? earliestDailyStopDate, earliestDailyStopDate) },
            set: {
                controller.dailyStopDate = max($0, earliestDailyStopDate)
                controller.recordPlanSetupReview(step: 2)
                playControlSound()
            }
        )
    }

    private var syncModeHeading: some View {
        HStack(spacing: 12) {
            ScheduleInfoIcon(symbol: "waveform.path")
            Text("Sync mode").font(.body).foregroundStyle(Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            ElephantoInfoHelp(text: controller.presentedSyncMode?.description
                ?? "Choose Live for mirroring, Snapshot for scheduled copies, or Archive Only for scheduled source archives.", label: "About Sync mode")
        }
    }

    private var syncModeControl: some View {
        // ViewThatFits created two native radio groups; a layout change could
        // discard the focused AppKit button or expose a measuring duplicate.
        // Let the native selector respond to width without changing identity.
        syncModeSelector.frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityValue(controller.presentedSyncMode?.title ?? "Choose a sync mode")
    }

    private var syncModeSelector: some View {
        SyncModeSegmentedControl(selection: controller.presentedSyncMode, selectionChanged: { mode in
            let changed = controller.syncMode != mode
            controller.setSyncMode(mode)
            if changed { controller.recordPlanSetupReview(step: 2) }
            controlChanged()
        }).elephantoNativeControlGlass()
    }

    var scheduleGroup: some View {
        planSettingsGroup(title: "Schedule Info", symbol: "calendar.badge.clock",
            tint: RemindersSidebarItem.elephantoPlan.color, summary: planScheduleSummary,
            expanded: planSectionDisclosure($planScheduleExpanded, step: 2),
            disclosureEnabled: controller.canEditPlanScheduleInfo) {
            scheduleGroupRows.disabled(!controller.canEditPlanScheduleInfo
                || (controller.selectedScheduleIsStopped && !controller.isNewElephantoPlan))
        }
    }

    private var planScheduleSummary: String {
        guard controller.presentedSyncMode != nil else { return "Choose a sync mode" }
        if let stop = controller.dailyStopDate {
            return controller.syncMode.title + " · Until " + BackupTimeDisplay.dateTime(stop, format: hourFormat)
        }
        switch controller.syncMode {
        case .live: return "Live · Continuous"
        case .snapshot: return "Snapshot · Daily at " + BackupTimeDisplay.time(controller.dailyStartDate, format: hourFormat)
        case .archiveOnly: return "Archive Only · Scheduled"
        }
    }

    private var scheduleGroupRows: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                syncModeHeading
                syncModeControl
            }
            .padding(.horizontal, ScheduleControlLayout.rowInset)
            .padding(.vertical, 10)
            listDivider
            scheduleInfoSettingRow("Starts", icon: "play") {
                GlassyDateTimePicker(
                    selection: reviewedPlanSetting(Binding(
                        get: { controller.dailyStartDate },
                        set: { controller.setDailyStartDate($0) }
                    ), step: 2).withControlSound(),
                    title: controller.syncMode == .archiveOnly ? "Archive Start Date" : "Daily Sync Start Date",
                    controlWidth: ScheduleControlLayout.dateWidth
                )
                .onChange(of: controller.dailyStartDate) { newStart in
                    // Keep an enabled stop date later than a newly changed start date.
                    if let stop = controller.dailyStopDate, stop <= newStart {
                        controller.dailyStopDate = Calendar.current.date(byAdding: .day, value: 1, to: newStart)
                    }
                }
            }
            listDivider
            scheduleInfoSettingRow("Stops", icon: "infinity") {
                HStack(spacing: ScheduleControlLayout.spacing) {
                    KeyboardToggle("", isOn: dailyStopEnabledBinding)
                        .labelsHidden()
                        .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: controller.syncMode == .archiveOnly ? "Archive Stop Date" : "Daily Sync Stop Date"))
                        .frame(width: ScheduleControlLayout.switchWidth, alignment: .trailing)
                        .quickHelp(controller.syncMode == .archiveOnly ? "Enable an optional Archive Stop Date" : "Enable an optional Daily Sync Stop Date")
                    Group {
                        if controller.dailyStopDate == nil {
                            HStack(spacing: 8) {
                                Image(systemName: "infinity").elephantoIconHoverFeedback()
                                    .foregroundStyle(.orange)
                                    .accessibilityHidden(true)
                                Text("Continuous")
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 11)
                            .frame(width: ScheduleControlLayout.dateWidth, height: 28)
                            .elephantoBalancedGlass(radius: 9)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                            .consistentControlBorder(cornerRadius: 9)
                            .quickHelp("No stop date. Enable the switch to choose one.")
                        } else {
                            GlassyDateTimePicker(
                                selection: dailyStopDateBinding,
                                title: controller.syncMode == .archiveOnly ? "Archive Stop Date" : "Daily Sync Stop Date",
                                minimumDate: earliestDailyStopDate,
                                maximumDate: latestDailyStopDate,
                                controlWidth: ScheduleControlLayout.dateWidth
                            )
                        }
                    }
                    .frame(width: ScheduleControlLayout.dateWidth, alignment: .trailing)
                }
            }
            listDivider
            scheduleInfoSettingRow("Require power adapter", icon: "powerplug") {
                booleanToggle(label: "Wait for a power adapter before scheduled operations", selection: reviewedPlanSetting($controller.requiresACPower, step: 2))
                    .quickHelp("Elephanto always runs in the background. Turn this on only to delay scheduled work until the Mac is connected to power.")
        }
        }
    }

    var archivalGroup: some View {
        planSettingsGroup(title: "Archival Refresh", symbol: "archivebox.fill", tint: .orange,
            summary: planArchiveSummary, expanded: planSectionDisclosure($planArchivalExpanded, step: 3),
            disclosureEnabled: planArchivalRefresh.canExpand, archive: true,
            headingHelp: "Create dated archives on your chosen schedule. Retention controls how many are kept; older archives are removed only after a new archive succeeds.",
            headerAccessory: AnyView(archivalHeaderControls)) { archivalGroupRows }
        .background(NativeLayoutMarker("plan-archival-section"))
    }

    private var planArchiveSummary: String {
        if controller.newPlanArchiveSettingsRequired && !controller.hasConfirmedNewPlanArchiveSettings {
            return "Required · Configure archives"
        }
        guard controller.refreshEnabled else { return "Off" }
        let cycle: String
        switch controller.archiveFrequency {
        case "days": cycle = controller.archiveEveryDays == 1 ? "Daily" : "Every \(controller.archiveEveryDays) days"
        case "weekly": cycle = "Weekly"
        case "monthly": cycle = "Monthly"
        default: cycle = "Scheduled"
        }
        let unit = controller.archiveFrequency == "weekly" ? "week" : controller.archiveFrequency == "monthly" ? "month" : "archive"
        return cycle + " · Keep \(controller.retention) " + unit + (controller.retention == 1 ? "" : "s")
    }

    private var archivalHeaderControls: some View {
        HStack(spacing: 10) {
            ArchiveRefreshProtectionIcon(status: ArchiveRefreshProtectionStatus(
                refreshEnabled: controller.refreshEnabled, keyID: controller.archiveSecurityKeyID))
                .background(NativeLayoutMarker("plan-archival-header-lock"))
            if controller.syncMode != .archiveOnly {
                if controller.refreshEnabled {
                    Rectangle().fill(ElephantoCardBorder.color(for: colorScheme))
                        .frame(width: 1, height: 18)
                        .accessibilityHidden(true).allowsHitTesting(false)
                        .background(NativeLayoutMarker("plan-archival-header-divider"))
                }
                let control = planArchivalRefresh
                booleanToggle(label: "Backup Refresh/Archival",
                              selection: control.selection(expanded: $planArchivalExpanded))
                    .disabled(!control.canToggle)
                    .saturation(controller.canEditPlanArchivalRefresh ? 1 : 0)
                    .accessibilityHint(control.prerequisiteHint ?? "")
                    .background(NativeLayoutMarker("plan-archival-header-toggle"))
            }
        }
        .disabled(controller.selectedScheduleIsStopped && !controller.isNewElephantoPlan)
        .background(NativeLayoutMarker("plan-archival-header-controls"))
    }

    private var archivalGroupRows: some View {
        VStack(alignment: controller.newPlanArchiveSettingsRequired ? .trailing : .leading, spacing: 12) {
            if controller.refreshEnabled {
                scheduleArchivalSettings
                    .disabled(controller.selectedScheduleIsStopped && !controller.isNewElephantoPlan)
                ElephantoSectionDivider()
                archiveProtectionGroup
                if controller.newPlanArchiveSettingsRequired {
                    KeyboardButton {
                        if controller.confirmNewPlanArchiveSettings() { controlChanged() }
                    } label: {
                        Label(controller.hasConfirmedNewPlanArchiveSettings ? "Archive settings confirmed" : "Confirm archive settings",
                            systemImage: controller.hasConfirmedNewPlanArchiveSettings ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(ElephantoUtilityButtonStyle(textSize: 13))
                    .disabled(!controller.canConfirmNewPlanArchiveSettings)
                    .keyboardControlLabel("Confirm archive settings")
                    .background(NativeLayoutMarker("plan-confirm-archive-settings"))
                }
            } else {
                ElephantoTip("Turn on archival refresh to keep dated archives alongside your backups.")
                    .background(NativeLayoutMarker("plan-archival-off-guidance"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .padding(ElephantoSectionMetrics.inset)
    }

    private var scheduleArchivalSettings: some View {
        // Read live bindings when a child disappears; retain only an explicit collapse in this editor context.
        let currentExpansion = planSectionDisclosure($planArchivalExpanded, step: 3)
        let currentPage = $selection
        let activeController = controller
        let mountedPlanID = controller.selectedScheduleID
        let mountedNewMode = controller.isNewElephantoPlan
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    scheduleArchiveField(controller.archiveFrequency == "days" ? "Every" : "Day", icon: "calendar") { scheduleArchiveDayPicker }
                    scheduleArchiveField("Time", icon: "clock") { scheduleArchiveTimePicker }
                    scheduleArchiveField("Cycle", icon: "repeat") { scheduleArchiveCyclePicker }
                    scheduleArchiveField("Retention", icon: "square.stack") { scheduleArchiveRetentionPicker }
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        scheduleArchiveField(controller.archiveFrequency == "days" ? "Every" : "Day", icon: "calendar", inline: !controller.isNewElephantoPlan) { scheduleArchiveDayPicker }
                        scheduleArchiveField("Time", icon: "clock", inline: !controller.isNewElephantoPlan) { scheduleArchiveTimePicker }
                    }
                    HStack(spacing: 8) {
                        scheduleArchiveField("Cycle", icon: "repeat", inline: !controller.isNewElephantoPlan) { scheduleArchiveCyclePicker }
                        scheduleArchiveField("Retention", icon: "square.stack", inline: !controller.isNewElephantoPlan) { scheduleArchiveRetentionPicker }
                    }
                }
                VStack(spacing: 8) {
                    scheduleArchiveField(controller.archiveFrequency == "days" ? "Every" : "Day", icon: "calendar", inline: !controller.isNewElephantoPlan) { scheduleArchiveDayPicker }
                    scheduleArchiveField("Time", icon: "clock", inline: !controller.isNewElephantoPlan) { scheduleArchiveTimePicker }
                    scheduleArchiveField("Cycle", icon: "repeat", inline: !controller.isNewElephantoPlan) { scheduleArchiveCyclePicker }
                    scheduleArchiveField("Retention", icon: "square.stack", inline: !controller.isNewElephantoPlan) { scheduleArchiveRetentionPicker }
                }
            }
            .background(NativeLayoutMarker("plan-archival-fields"))
            ArchiveStorageFolderControls(folder: controller.archiveStorageFolder,
                defaultLocations: controller.defaultArchiveStorageLocations,
                choose: { controller.chooseArchiveStorageFolder() },
                reset: { controller.resetArchiveStorageFolders(); controller.recordPlanSetupReview(step: 3); controlChanged() },
                destinationFolders: controller.customArchiveStorageLocations,
                chooseDestination: { controller.chooseArchiveStorageFolder(destinationIndex: $0) },
                selectionPending: controller.archiveStorageSelectionPending,
                selectionPendingChanged: { pending in
                    if controller.archiveStorageSelectionPending != pending {
                        controller.archiveStorageSelectionPending = pending
                    }
                }, preservePendingSelectionOnDisappear: {
                    activeController.refreshEnabled && !currentExpansion.wrappedValue
                        && currentPage.wrappedValue == .elephantoPlan
                        && activeController.selectedScheduleID == mountedPlanID
                        && activeController.isNewElephantoPlan == mountedNewMode
                })
                .id(controller.isNewElephantoPlan ? "archive-new" : "archive-" + (controller.selectedScheduleID ?? "existing"))
                .disabled(controller.isWorking)
        }
    }

    private func scheduleInfoSettingRow<Control: View>(_ title: String, icon: String,
                                                      @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            ScheduleInfoIcon(symbol: icon)
            Text(title)
                .font(.body)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Spacer(minLength: 12)
            control()
                .offset(x: 1)
        }
        .padding(.horizontal, ScheduleControlLayout.rowInset)
        .frame(minHeight: 40)
    }

    private var scheduleArchiveValueWidth: CGFloat { 156 }

    private func scheduleArchiveField<Control: View>(_ title: String, icon: String, inline: Bool = false,
                                                    @ViewBuilder control: () -> Control) -> some View {
        let heading = HStack(spacing: 8) {
            ScheduleInfoIcon(symbol: icon, size: 26, horizontalOffset: 0)
                .background(NativeLayoutMarker("plan-archive-glyph-" + icon))
            Text(title).font(.body)
                .foregroundStyle(.primary)
            if title == "Retention" && controller.archiveFrequency == "days" {
                ElephantoInfoHelp(text: ArchiveStorageBudget(mode: controller.syncMode, retention: controller.retention).summary,
                    label: "About archive storage")
                    .accessibilityIdentifier("archive-days-storage-guidance")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        let value = control()
            .frame(height: 30, alignment: .leading)
            .background(NativeLayoutMarker("plan-archive-value-" + icon))
        return Group {
            if inline {
                HStack(spacing: 8) {
                    heading
                    Spacer(minLength: 6)
                    value
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    value
                }
            }
        }
        // Fixed value width keeps 12/24-hour changes from changing the reflow threshold.
        .frame(minWidth: inline ? 260 : scheduleArchiveValueWidth,
               maxWidth: .infinity, minHeight: inline ? 32 : 64, alignment: .leading)
        .padding(.horizontal, controller.isNewElephantoPlan ? 4 : 10)
        .padding(.vertical, 10)
        .elephantoBalancedGlass(radius: 10, surface: .badge)
        .background(Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.secondary.opacity(0.14), lineWidth: 1))
        .background(NativeLayoutMarker("plan-archive-field-" + icon))
    }

    private var scheduleArchiveCyclePicker: some View {
        scheduleArchiveValue {
            KeyboardValuePicker("Archive frequency", selection: reviewedPlanSetting($controller.archiveFrequency, step: 3),
                                values: ["days", "weekly", "monthly"], labels: ["Days", "Weekly", "Monthly"], isBordered: false)
        }
            .keyboardControlLabel("Archive frequency")
            .quickHelp("Choose Days for every N days, or choose Weekly or Monthly.")
            .onChange(of: controller.archiveFrequency) { _ in controller.clampRetention(); controlChanged() }
    }

    @ViewBuilder
    private var scheduleArchiveDayPicker: some View {
        if controller.archiveFrequency == "days" {
            scheduleArchiveValue {
                KeyboardValuePicker("Archive interval days", selection: reviewedPlanSetting($controller.archiveEveryDays, step: 3),
                    values: Array(1...365), labels: (1...365).map { "\($0) day\($0 == 1 ? "" : "s")" }, isBordered: false)
            }
            .keyboardControlLabel("Archive interval days")
            .quickHelp("Archive every 1 to 365 calendar days, starting from the plan's start date, at the selected time.")
            .onChange(of: controller.archiveEveryDays) { _ in controlChanged() }
        } else if controller.archiveFrequency == "weekly" {
            scheduleArchiveValue {
                KeyboardValuePicker("Weekly refresh day", selection: reviewedPlanSetting($controller.weeklyWeekday, step: 3),
                                    values: Array(1...7), labels: Calendar.current.weekdaySymbols, isBordered: false)
            }
                .keyboardControlLabel("Weekly refresh day")
                .quickHelp("Choose the weekday for archival refresh.")
                .onChange(of: controller.weeklyWeekday) { _ in controlChanged() }
        } else {
            scheduleArchiveValue {
                KeyboardValuePicker("Monthly refresh day", selection: reviewedPlanSetting($controller.monthlyDay, step: 3),
                                    values: Array(1...31), labels: (1...31).map { "Day \($0)" }, isBordered: false)
            }
                .keyboardControlLabel("Monthly refresh day")
                .quickHelp("Choose a day from 1 to 31. Shorter months use their last day.")
                .onChange(of: controller.monthlyDay) { _ in controlChanged() }
        }
    }

    private var scheduleArchiveTimePicker: some View {
        BackupTimePicker(selection: reviewedPlanSetting($controller.refreshTime, step: 3), controlWidth: scheduleArchiveValueWidth,
                         contentInset: 4, compactUnits: true, backgroundColor: Color(nsColor: .controlBackgroundColor))
            .labelsHidden().fixedSize().consistentControlBorder(cornerRadius: 7)
            .quickHelp("Choose the time for archival refresh.")
            .onChange(of: controller.refreshTime) { _ in controlChanged() }
    }

    private var scheduleArchiveRetentionPicker: some View {
        scheduleArchiveValue {
            KeyboardValuePicker("Archive retention", selection: reviewedPlanSetting($controller.retention, step: 3),
                                values: Array(1...controller.retentionLimit),
                                labels: (1...controller.retentionLimit).map { value in
                controller.archiveFrequency == "days" ? "Keep \(value) archive\(value == 1 ? "" : "s")"
                    : "Keep \(value) \(controller.archiveFrequency == "weekly" ? "week" : "month")\(value == 1 ? "" : "s")"
            }, isBordered: false)
        }
        .keyboardControlLabel("Archive retention")
        .quickHelp("Choose how many archives to keep per destination. All archive cycles share this limit. Existing archives are kept when saving; older archives are removed only after a new archive succeeds.")
        .onChange(of: controller.retention) { _ in controlChanged() }
    }

    private func scheduleArchiveValue<Control: View>(@ViewBuilder control: () -> Control) -> some View {
        control()
            .labelsHidden()
            .padding(.horizontal, 8)
            .frame(width: scheduleArchiveValueWidth, height: 30)
            .background(Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .consistentControlBorder(cornerRadius: 7)
    }

}
