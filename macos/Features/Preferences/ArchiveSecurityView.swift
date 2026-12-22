import SwiftUI
import AppKit
import CryptoKit

enum ElephantoSecureVisibilityError: LocalizedError {
    case settingsChanged
    var errorDescription: String? { "Elephanto Secure changed. Close this window and try again." }
}

enum ElephantoSecureVisibilityPolicy {
    enum Action: Equatable { case reveal, hide, unhide }
    enum Requirement: Equatable { case apply, setup, password, unavailable }
    static func requirement(for action: Action, hasPassword: Bool, settingsUnreadable: Bool,
                            busy: Bool, revealedInSession: Bool) -> Requirement {
        guard !settingsUnreadable, !busy else { return .unavailable }
        guard hasPassword else { return .setup }
        if action == .hide || (action == .unhide && revealedInSession) { return .apply }
        return .password
    }
    static func acceptsCompletion(requestID: UUID, currentRequestID: UUID?,
                                  verifiedEnvelope: ArchiveKeyEnvelope, currentEnvelope: ArchiveKeyEnvelope?,
                                  settingsUnreadable: Bool, busy: Bool, targetStillExists: Bool) -> Bool {
        requestID == currentRequestID && verifiedEnvelope == currentEnvelope
            && !settingsUnreadable && !busy && targetStillExists
    }
}

struct ElephantoSecureVisibilityRequest: Identifiable {
    let id = UUID()
    let action: ElephantoSecureVisibilityPolicy.Action
    var planID: String? = nil
    var afterReveal: (() -> Void)? = nil
}

private struct SecureFieldHeading: View {
    let title: String
    var detail: String? = nil
    var brightInDarkAppearance = false
    var warning: String? = nil
    var warningIdentifier = "secure-password-input-error"
    var confirmation: PasswordConfirmationFeedback? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: warning == nil && confirmation == nil ? .firstTextBaseline : .center) {
            if brightInDarkAppearance && colorScheme == .dark {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white)
            } else {
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            Spacer(minLength: 8)
            if let confirmation {
                confirmation
            } else if let warning {
                SecureErrorRow(message: warning, identifier: warningIdentifier, compact: true)
            } else if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
            }
        }
    }
}

private struct SecureFieldSurface: ViewModifier {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accent
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let active = focused && enabled
        content
            .frame(height: 34)
            .elephantoBalancedGlass(tint: accent.fill(for: scheme), radius: 8)
            .background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(active ? accent.border(for: scheme) : Color.primary.opacity(0.25),
                                   lineWidth: active ? 2 : 1)
                    .elephantoHoverAdornment()
                    .allowsHitTesting(false)
            }
    }
}

/// One input value with an independent, masked-by-default visibility control.
/// The native host transfers the active editor's selection when the eye changes
/// field type; recreating a SwiftUI TextField would discard that editing state.
struct ElephantoSecureInput: View {
    let placeholder: String
    @Binding var text: String
    let label: String
    let visibilityLabel: String
    var resetKey = ""
    // An attempt counter retriggers feedback even for the same error on retry.
    var submissionRejections = 0
    var inputPolicy: SecureCredentialInputPolicy = .password
    var inputValidationChanged: (ArchiveSecurityError?) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled
    @State private var revealedForKey: String?
    @State private var editing = false
    @State private var rejectionProgress = 0.0
    @State private var submissionFeedback = 0
    @State private var lastRejectionTime = -Double.infinity
    private var motion = ElephantoMotion()
    private var revealed: Bool { isEnabled && revealedForKey == resetKey }
    private var inputID: String { visibilityLabel.replacingOccurrences(of: " ", with: "-") }
    var body: some View {
        HStack(spacing: 6) {
            ElephantoSecureNativeInput(text: $text, placeholder: placeholder, label: label,
                inputID: inputID, revealed: revealed, editingChanged: { editing = $0 },
                inputPolicy: inputPolicy,
                inputValidationChanged: { error in
                    // Keep the accepted value, selection and action state on overflow.
                    // The formatter and delegate restore the edit without a warning.
                    switch error {
                    case .longPassword, .longRecoveryKey:
                        rejectInput()
                    default:
                        inputValidationChanged(error)
                        if error != nil { rejectInput() }
                    }
                })
                .frame(height: 34).keyboardControlLabel(label)
                .background(NativeLayoutMarker("secure-input-" + inputID + "-text-content"))
            KeyboardButton(action: { revealedForKey = revealed ? nil : resetKey }) {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 30, height: 30).contentShape(Rectangle())
                    .elephantoBalancedGlass(radius: 6, surface: .badge)
            }
            .buttonStyle(.plain).elephantoKeyboardFocusable()
            .keyboardControlLabel((revealed ? "Hide " : "Show ") + visibilityLabel)
            .accessibilityValue(revealed ? "Shown" : "Hidden")
            .quickHelp((revealed ? "Hide " : "Show ") + visibilityLabel)
            .background(NativeLayoutMarker("secure-input-" + inputID + "-visibility-action"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .modifier(SecureFieldSurface(focused: editing))
        .background(NativeLayoutMarker("secure-input-" + inputID + "-border"))
        .background(NativeLayoutMarker("secure-input-" + inputID + "-row"))
        .modifier(SecureInputRejectionShake(progress: rejectionProgress, enabled: motion.enabled))
        .onChange(of: submissionRejections) { attempt in
            // Finishing verification also re-enables this input. Let that transaction
            // settle before reading the shared motion policy for the enabled row.
            DispatchQueue.main.async { submissionFeedback = attempt }
        }
        .onChange(of: submissionFeedback) { _ in signalRejection() }
        .onChange(of: isEnabled) { enabled in if !enabled { revealedForKey = nil } }
        .onChange(of: resetKey) { _ in revealedForKey = nil }
        .onDisappear { revealedForKey = nil }
    }
    private func rejectInput() {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRejectionTime >= 0.3 else { return }
        lastRejectionTime = now
        signalRejection()
    }

    private func signalRejection() {
        ElephantoSoundPlayer.playInputRejection()
        guard motion.enabled else { return }
        withAnimation(SecureInputRejectionShake.animation) { rejectionProgress += 1 }
    }
}

struct SecureInputRejectionShake: GeometryEffect {
    static let animation = Animation.linear(duration: 0.24)
    var progress: Double
    let enabled: Bool
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: enabled ? 4 * sin(progress * .pi * 4) : 0, y: 0))
    }
}

private func incorrectCredentialMessage(recovery: Bool) -> String {
    recovery ? "The recovery key is incorrect." : "The password is incorrect."
}

/// Match the selected verification method without treating formatting as key data.
private struct VerificationInputLimit {
    var error: ArchiveSecurityError?

    var message: String? {
        switch error {
        case .oversizedPasswordText: return "Password text is too large."
        default: return error?.localizedDescription
        }
    }

    // Byte-limit failures still require a fresh accepted edit.
    func canAttempt(_ text: String, recovery: Bool = false) -> Bool {
        guard !text.isEmpty, error == nil else { return false }
        return recovery ? RecoveryKeyInputPolicy.normalizedHex(text) != nil : NewPasswordPolicy.hasValidLength(text)
    }
}

enum SecureCredentialInputPolicy {
    case password, recoveryKey

    func inputLimitError(_ text: String) -> ArchiveSecurityError? {
        switch self {
        case .password: return NewPasswordPolicy.inputLimitError(text)
        case .recoveryKey: return RecoveryKeyInputPolicy.inputLimitError(text)
        }
    }
}

/// Reject the entire native edit/paste before it changes the field or binding.
/// Minimum length is checked by the form/service, allowing ordinary typing.
private final class PasswordInputFormatter: Formatter {
    var inputPolicy: SecureCredentialInputPolicy = .password
    var validationChanged: (ArchiveSecurityError?) -> Void = { _ in }
    var restoreRejectedRange: (NSRange) -> Void = { _ in }
    private(set) var rejectedSelection: NSRange?
    override func string(for obj: Any?) -> String? { obj as? String }
    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
                                 for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return inputPolicy.inputLimitError(string) == nil
    }
    override func isPartialStringValid(_ partialStringPtr: AutoreleasingUnsafeMutablePointer<NSString>,
        proposedSelectedRange proposedSelRangePtr: NSRangePointer?, originalString origString: String,
        originalSelectedRange origSelRange: NSRange,
        errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        let proposed = partialStringPtr.pointee as String
        let violation = inputPolicy.inputLimitError(proposed)
        rejectedSelection = violation == nil ? nil : origSelRange
        // A native formatting follow-up can revisit the restored original text.
        // Only a genuinely different, accepted edit clears a prior rejection.
        if violation != nil || proposed != origString {
            validationChanged(violation)
        }
        guard violation == nil else {
            partialStringPtr.pointee = origString as NSString
            proposedSelRangePtr?.pointee = origSelRange
            restoreRejectedRange(origSelRange)
            // Avoid AppKit's extra beep. The delegate also restores the live
            // field editor because it can ignore these replacement pointers.
            return true
        }
        return true
    }
}

private func secureCenteredTextRect(_ rect: NSRect, nativeHeight: CGFloat) -> NSRect {
    let height = min(rect.height, nativeHeight)
    return NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
}

private final class SecureCenteredTextFieldCell: NSTextFieldCell {
    var selectionForNativeFocus: (() -> NSRange?)?
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        secureCenteredTextRect(super.drawingRect(forBounds: rect),
                               nativeHeight: super.cellSize(forBounds: rect).height)
    }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: drawingRect(forBounds: cellFrame), in: controlView)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView,
                   editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        let range = selectionForNativeFocus?()
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate,
                     start: range?.location ?? selStart, length: range?.length ?? selLength)
    }
}

private final class SecureCenteredPasswordFieldCell: NSSecureTextFieldCell {
    var selectionForNativeFocus: (() -> NSRange?)?
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        secureCenteredTextRect(super.drawingRect(forBounds: rect),
                               nativeHeight: super.cellSize(forBounds: rect).height)
    }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: drawingRect(forBounds: cellFrame), in: controlView)
    }
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView,
                   editor: textObj, delegate: delegate, event: event)
    }
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        let range = selectionForNativeFocus?()
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate,
                     start: range?.location ?? selStart, length: range?.length ?? selLength)
    }
}

private struct ElephantoSecureNativeInput: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let label: String
    let inputID: String
    let revealed: Bool
    let editingChanged: (Bool) -> Void
    let inputPolicy: SecureCredentialInputPolicy
    let inputValidationChanged: (ArchiveSecurityError?) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    final class Host: NSView {
        let masked = NSSecureTextField()
        let visible = NSTextField()
        let inputFormatter = PasswordInputFormatter()
        var revealed = false
        var active: NSTextField { revealed ? visible : masked }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 34) }
        override func layout() {
            super.layout()
            masked.frame = bounds; visible.frame = bounds
        }
        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(false)
            masked.cell = SecureCenteredPasswordFieldCell(textCell: "")
            visible.cell = SecureCenteredTextFieldCell(textCell: "")
            for field in [masked, visible] {
                field.font = .systemFont(ofSize: 13)
                field.textColor = .labelColor
                // The input and eye share one outer border. The editable frame
                // ends before the eye, so long values scroll without overlap.
                field.isBezeled = false; field.isBordered = false
                field.drawsBackground = false
                field.usesSingleLineMode = true; field.cell?.wraps = false
                field.cell?.isScrollable = true
                field.isEditable = true; field.isSelectable = true
                field.focusRingType = .none
                addSubview(field)
            }
            visible.isHidden = true; visible.setAccessibilityHidden(true)
        }
        required init?(coder: NSCoder) { return nil }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var changed: (String) -> Void
        var editingChanged: (Bool) -> Void
        weak var host: Host?
        private var acceptedText = ""
        private var restoringEdit = false
        var lastSelection = NSRange(location: NSNotFound, length: 0)
        private var selectionOnNextEdit: NSRange?
        private var selectionObserver: NSObjectProtocol?
        init(changed: @escaping (String) -> Void, editingChanged: @escaping (Bool) -> Void) {
            self.changed = changed; self.editingChanged = editingChanged
        }
        func observeSelection() {
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main) { [weak self] notification in
                    MainActor.assumeIsolated {
                        guard let self, let editor = notification.object as? NSTextView,
                              let field = self.host?.active, field.currentEditor() === editor,
                              field.window?.firstResponder === editor,
                              self.selectionOnNextEdit == nil else { return }
                        self.lastSelection = editor.selectedRange()
                    }
                }
        }
        func stop() {
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            selectionObserver = nil
            if let editor = host?.active.currentEditor() as? NSTextView { editor.string = "" }
            host?.masked.stringValue = ""; host?.visible.stringValue = ""
            acceptedText = ""
            selectionOnNextEdit = nil
            host = nil
        }
        /// Supply the range to AppKit's select operation itself, before it
        /// configures its shared field editor for a keyboard focus transition.
        func selectionForNativeFocus(_ field: NSTextField) -> NSRange? {
            guard host?.active === field, let selection = selectionOnNextEdit else { return nil }
            let length = acceptedText.utf16.count
            let location = selection.location == NSNotFound ? length : min(selection.location, length)
            return NSRange(location: location, length: min(selection.length, length - location))
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  let editor = field.currentEditor() as? NSTextView else { return }
            publishEditingAfterNativeTransition()
            configureLiteralEditing(editor)
            if let selection = selectionOnNextEdit {
                // Tab/Space may focus the eye before the field type changes.
                // Retain that editing range for the replacement field's next
                // native edit session without stealing focus from the eye.
                let length = (field.stringValue as NSString).length
                let location = selection.location == NSNotFound ? length : min(selection.location, length)
                let restored = NSRange(location: location, length: min(selection.length, length - location))
                editor.setSelectedRange(restored)
                lastSelection = restored
                // AppKit may select all after the begin callback. Only undo
                // that default, never a different range or a subsequent edit.
                DispatchQueue.main.async { [weak self, weak field, weak editor] in
                    guard let self, let field, let editor,
                          self.host?.active === field, field.currentEditor() === editor,
                          self.selectionOnNextEdit == selection else { return }
                    if field.window?.firstResponder === editor, editor.string.utf16.count == length,
                       editor.selectedRange() == NSRange(location: 0, length: length) {
                        editor.setSelectedRange(restored)
                    }
                    self.lastSelection = editor.selectedRange()
                    self.selectionOnNextEdit = nil
                }
            } else { lastSelection = editor.selectedRange() }
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            publishEditingAfterNativeTransition()
        }
        private func publishEditingAfterNativeTransition() {
            // Replacing the native field can start/end editing synchronously
            // from updateNSView. Read the final focus before touching SwiftUI.
            DispatchQueue.main.async { [weak self] in
                guard let self, let field = self.host?.active else { return }
                let editing = field.currentEditor().map { field.window?.firstResponder === $0 } ?? false
                self.editingChanged(editing)
            }
        }
        private var editVersion: UInt64 = 0
        func restoreRejectedRange(_ range: NSRange) {
            guard let field = host?.active, let editor = field.currentEditor() as? NSTextView else { return }
            let version = editVersion
            DispatchQueue.main.async { [weak self, weak field, weak editor] in
                guard let self, let field, let editor, self.editVersion == version,
                      self.host?.active === field, field.window?.firstResponder === editor,
                      field.currentEditor() === editor, editor.string == self.acceptedText else { return }
                let length = self.acceptedText.utf16.count
                let start = range.location == NSNotFound ? length : min(range.location, length)
                let retained = NSRange(location: start, length: min(range.length, length - start))
                editor.setSelectedRange(retained)
                self.lastSelection = retained
            }
        }
        func controlTextDidChange(_ notification: Notification) {
            guard !restoringEdit, let field = notification.object as? NSTextField, field === host?.active else { return }
            let editor = field.currentEditor() as? NSTextView
            let proposed = editor?.string ?? field.stringValue
            if let formatter = field.formatter as? PasswordInputFormatter,
               let violation = formatter.inputPolicy.inputLimitError(proposed) {
                // AppKit may keep the rejected text in its live editor. Restore
                // synchronously, before another keystroke or paste can extend it.
                restoringEdit = true
                defer { restoringEdit = false }
                let selection = formatter.rejectedSelection ?? lastSelection
                if formatter.rejectedSelection == nil { formatter.validationChanged(violation) }
                field.stringValue = acceptedText
                if let editor {
                    if editor.string != acceptedText { editor.string = acceptedText }
                    let length = acceptedText.utf16.count
                    let start = min(selection.location, length)
                    lastSelection = NSRange(location: start, length: min(length - start, selection.length))
                    editor.setSelectedRange(lastSelection)
                }
                return
            }
            if let editor { lastSelection = editor.selectedRange() }
            if proposed != acceptedText { editVersion &+= 1 }
            acceptedText = proposed
            changed(proposed)
        }
        func configureLiteralEditing(_ editor: NSTextView) {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }
        func update(_ view: Host, text: String, revealed: Bool, enabled: Bool,
                    label: String, inputID: String) {
            acceptedText = text
            let previous = view.active
            let editor = previous.currentEditor() as? NSTextView
            let editing = editor != nil && view.window?.firstResponder === editor
            if editing, let editor { lastSelection = editor.selectedRange() }
            let changedField = view.revealed != revealed
            if changedField, editing || selectionOnNextEdit == nil { selectionOnNextEdit = lastSelection }
            // Only update changed values: assigning on every render resets a
            // native editor's caret even when the password itself is unchanged.
            for field in [view.masked, view.visible] {
                if field.stringValue != text { field.stringValue = text }
                field.setAccessibilityLabel(label)
            }
            view.revealed = revealed
            view.masked.identifier = .init("secure-input-" + inputID + "-masked")
            view.visible.identifier = .init("secure-input-" + inputID + "-visible")
            view.identifier = .init("secure-input-" + inputID + "-host")
            view.masked.isHidden = revealed; view.visible.isHidden = !revealed
            view.masked.setAccessibilityHidden(revealed); view.visible.setAccessibilityHidden(!revealed)
            view.masked.isEnabled = enabled && !revealed; view.visible.isEnabled = enabled && revealed
            if changedField, editing, enabled, let window = view.window {
                let active = view.active
                let selection = lastSelection
                window.makeFirstResponder(active)
                if let next = active.currentEditor() as? NSTextView {
                    configureLiteralEditing(next)
                    let length = (text as NSString).length
                    let location = selection.location == NSNotFound ? length : min(selection.location, length)
                    let preserved = NSRange(location: location, length: min(selection.length, length - location))
                    next.setSelectedRange(preserved)
                    lastSelection = preserved
                    // A synchronous editing transfer already consumed the
                    // handoff. Later selection edits must become authoritative.
                    selectionOnNextEdit = nil
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator {
        Coordinator(changed: { text = $0 }, editingChanged: editingChanged)
    }
    func makeNSView(context: Context) -> Host {
        let host = Host(frame: .init(x: 0, y: 0, width: 200, height: 34))
        context.coordinator.host = host
        host.masked.delegate = context.coordinator; host.visible.delegate = context.coordinator
        host.inputFormatter.restoreRejectedRange = { [weak coordinator = context.coordinator] range in
            coordinator?.restoreRejectedRange(range)
        }
        let coordinator = context.coordinator
        (host.masked.cell as? SecureCenteredPasswordFieldCell)?.selectionForNativeFocus = { [weak coordinator, weak host] in
            guard let host else { return nil }
            return coordinator?.selectionForNativeFocus(host.masked)
        }
        (host.visible.cell as? SecureCenteredTextFieldCell)?.selectionForNativeFocus = { [weak coordinator, weak host] in
            guard let host else { return nil }
            return coordinator?.selectionForNativeFocus(host.visible)
        }
        context.coordinator.observeSelection()
        return host
    }
    func updateNSView(_ view: Host, context: Context) {
        context.coordinator.changed = { text = $0 }
        context.coordinator.editingChanged = editingChanged
        let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let appearanceChanged = view.appearance?.name != appearance
        if appearanceChanged { view.appearance = NSAppearance(named: appearance) }
        view.inputFormatter.inputPolicy = inputPolicy
        view.inputFormatter.validationChanged = inputValidationChanged
        for field in [view.masked, view.visible] {
            if field.formatter !== view.inputFormatter { field.formatter = view.inputFormatter }
            if appearanceChanged || field.placeholderAttributedString?.string != placeholder {
                // AppKit can resolve a translucent label against the system theme
                // when switching credentials. Use the sheet's actual scheme.
                field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: NSColor(white: scheme == .dark ? 0.72 : 0.38, alpha: 1)
                ])
            }
        }
        context.coordinator.update(view, text: text, revealed: revealed, enabled: isEnabled,
            label: label, inputID: inputID)
    }
    static func dismantleNSView(_ view: Host, coordinator: Coordinator) {
        view.inputFormatter.validationChanged = { _ in }
        view.inputFormatter.restoreRejectedRange = { _ in }
        view.masked.delegate = nil; view.visible.delegate = nil
        coordinator.stop()
    }
}

@MainActor
final class ManualPasswordSaveServices {
    let clipboardLifetime: TimeInterval
    let secretLifetime: TimeInterval
    private let pasteboard: NSPasteboard
    private let openPasswordsApp: () -> Bool
    private var clipboardClearTask: Task<Void, Never>?
    init(pasteboard: NSPasteboard = .general, clipboardLifetime: TimeInterval = 60,
         secretLifetime: TimeInterval = 300,
         openPasswordsApp: @escaping () -> Bool = {
             guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") else { return false }
             return NSWorkspace.shared.open(url)
         }) {
        self.pasteboard = pasteboard
        self.clipboardLifetime = clipboardLifetime
        self.secretLifetime = secretLifetime
        self.openPasswordsApp = openPasswordsApp
    }
    func openPasswords() -> Bool { openPasswordsApp() }
    func copyPassword(_ password: String) -> Bool {
        guard !password.isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.setString(password, forType: .string) else { return false }
        let copiedChangeCount = pasteboard.changeCount
        clipboardClearTask?.cancel()
        clipboardClearTask = Task { @MainActor [pasteboard, clipboardLifetime] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, clipboardLifetime) * 1_000_000_000)) }
            catch { return }
            guard pasteboard.changeCount == copiedChangeCount else { return }
            pasteboard.clearContents()
        }
        return true
    }
}

struct ManualPasswordSaveHelper: View {
    @Binding var password: String
    let services: ManualPasswordSaveServices
    let onDone: () -> Void
    @State private var status: String?
    @State private var readyCheck = ElephantoCheckmarkCue(expiresAfter: nil)
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ElephantoInlineAlertWindowControls(close: finish)
                .frame(width: 58, height: 14)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            HStack(spacing: 14) {
                Image(nsImage: AppUpdateChecker.applicationIcon())
                    .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 56, height: 56)
                    .overlay(alignment: .bottomTrailing) {
                        ElephantoDrawnCheckmark(size: 24, ink: .white,
                            fill: Color(nsColor: ElephantoAlertBadge.success.color), cue: readyCheck)
                    }
                    .accessibilityLabel("Elephanto Secure ready")
                Text("Elephanto Secure is ready").font(.title2.weight(.semibold))
            }
            Text("Optionally add your password to Apple Passwords. Open Passwords, create a new item, then paste the password.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text("Name").fontWeight(.semibold); Spacer(); Text("Elephanto Secure") }
                HStack { Text("Username label").fontWeight(.semibold); Spacer(); Text("Local vault") }
            }.font(.callout)
            Text("Local vault is only an item label; it does not create an account. Nothing is saved to Passwords automatically.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .topLeading) {
                Text("Clipboard copies clear after 60 seconds unless you copy something else.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true)
            }.overlay(alignment: .topLeading) {
                ElephantoVerticalScrollView {
                    Text(status ?? "Clipboard copies clear after 60 seconds unless you copy something else.")
                        .font(.callout).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                KeyboardButton("Open Passwords", systemImage: "key") {
                    if !services.openPasswords() {
                        status = "Passwords is not available on this Mac. Add the password manually in your password manager."
                    }
                }.elephantoKeyboardFocusable()
                KeyboardButton("Copy Password", systemImage: "doc.on.doc") {
                    status = services.copyPassword(password)
                        ? "Password copied. Paste it into Passwords within 60 seconds."
                        : "The password could not be copied. Enter it manually in your password manager."
                }.elephantoKeyboardFocusable().disabled(password.isEmpty)
                Spacer()
                KeyboardButton("Done", systemImage: "checkmark", action: finish)
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 480)
        .background(NativeLayoutMarker("secure-manual-password-save-helper"))
        .keyboardNavigationScope(onEscape: finish)
        .task {
            guard !password.isEmpty else {
                status = "The password is no longer available to copy. Add it manually in your password manager."
                return
            }
            do { try await Task.sleep(nanoseconds: UInt64(max(0, services.secretLifetime) * 1_000_000_000)) }
            catch { return }
            password = ""
            status = "Password copy expired. You can still add it manually in your password manager."
        }
        .onDisappear { password = "" }
    }
    private func finish() { password = ""; onDone() }
}

@MainActor
final class ArchiveSecurityModel: ObservableObject {
    @Published private(set) var settings = ArchiveSecuritySettings()
    @Published var failure: String?
    @Published var isBusy = false
    private(set) var settingsUnreadable = false
    var manualPasswordSaveServices = ManualPasswordSaveServices()
    let url: URL
    let namespace: String
    var currentEnvelope: ArchiveKeyEnvelope? {
        settings.envelopes.first { $0.id == settings.currentKeyID }
    }
    /// Only a ready, readable password setup can protect a new plan unattended.
    var defaultNewPlanKeyID: String? {
        guard !settingsUnreadable, let envelope = currentEnvelope,
              envelope.encryptionPublicKey != nil else { return nil }
        return envelope.id
    }
    var envelopeNeedingPreparation: ArchiveKeyEnvelope? {
        if let currentEnvelope, currentEnvelope.encryptionPublicKey == nil { return currentEnvelope }
        return settings.envelopes.first { $0.encryptionPublicKey == nil }
    }
    /// Visibility always verifies a freshly entered password. Archive session and
    /// legacy Keychain keys deliberately do not authorize revealing hidden plans.
    func verifyHiddenElephantosPassword(_ password: String, expected: ArchiveKeyEnvelope) async throws {
        guard !settingsUnreadable, !isBusy, currentEnvelope == expected else {
            throw ElephantoSecureVisibilityError.settingsChanged
        }
        let location = url
        try await Task.detached(priority: .userInitiated) {
            let before = try ArchiveSecuritySettings.read(at: location)
            guard before.currentKeyID == expected.id,
                  before.envelopes.first(where: { $0.id == expected.id }) == expected else {
                throw ElephantoSecureVisibilityError.settingsChanged
            }
            _ = try expected.unlock(password, recovery: false)
            let after = try ArchiveSecuritySettings.read(at: location)
            guard after.currentKeyID == expected.id,
                  after.envelopes.first(where: { $0.id == expected.id }) == expected else {
                throw ElephantoSecureVisibilityError.settingsChanged
            }
        }.value
        guard !Task.isCancelled, !settingsUnreadable, !isBusy, currentEnvelope == expected else {
            throw ElephantoSecureVisibilityError.settingsChanged
        }
    }
    init(support: URL) {
        url = support.appendingPathComponent("archive-security.json")
        namespace = ArchiveKeychain.namespace(support: support)
        do { settings = try ArchiveSecuritySettings.read(at: url) }
        catch { settingsUnreadable = true; failure = "Archive Protection settings could not be read. Protected archives cannot be created until these settings are restored." }
    }
    var trustedPaths: [String] {
        [Bundle.main.executableURL?.path,
         Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/ElephantoWorker.app/Contents/MacOS/ElephantoWorker").path]
            .compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0) }
    }
    /// Re-read repaired settings without resetting or overwriting an unreadable file.
    func reloadSettings() async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        let location = url
        do {
            settings = try await Task.detached(priority: .userInitiated) {
                try ArchiveSecuritySettings.read(at: location)
            }.value
            settingsUnreadable = false; failure = nil
        } catch {
            settingsUnreadable = true
            failure = "Archive Protection settings could not be read. Restore the settings file or its folder permissions, then choose Reload settings."
        }
    }
    func activate(_ envelope: ArchiveKeyEnvelope, key: Data) async throws {
        // Keep old envelopes and Keychain entries: older archives retain their original credentials.
        guard !settingsUnreadable, !isBusy else { throw ArchiveSecurityError.invalidArchive }
        isBusy = true
        defer { isBusy = false }
        try envelope.validateKey(key)
        var next = settings
        next.envelopes.append(envelope)
        next.currentKeyID = envelope.id
        let savedSettings = next, settingsURL = url
        // Persist public encryption material and password-wrapped private material;
        // unattended creation never needs a saved decryption key.
        try await Task.detached(priority: .userInitiated) {
            try savedSettings.save(at: settingsURL)
        }.value
        settings = next
        failure = nil
    }
    func replacePassword(_ replacement: ArchiveKeyEnvelope, key: Data,
                         expected: ArchiveKeyEnvelope) async throws {
        guard !settingsUnreadable, !isBusy,
              settings.currentKeyID == expected.id,
              let index = settings.envelopes.firstIndex(where: { $0 == expected }),
              replacement.id == expected.id, replacement.recoveryKey == expected.recoveryKey,
              replacement.additionalRecoveryKeys == expected.additionalRecoveryKeys,
              replacement.keyCheck == expected.keyCheck else {
            throw NSError(domain: "ArchiveSecurity", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Elephanto Secure changed. Close this window and try again."])
        }
        isBusy = true
        defer { isBusy = false }
        try replacement.validateKey(key)
        // Credentials were verified before this call. Keep the existing key ID
        // and recovery material; neither installed plans nor archives are rewritten.
        var next = settings
        next.envelopes[index] = replacement
        let savedSettings = next, settingsURL = url
        try await Task.detached(priority: .userInitiated) {
            try savedSettings.save(at: settingsURL)
        }.value
        settings = next
        failure = nil
    }

    func prepareAutomaticProtection(key: Data, expected: ArchiveKeyEnvelope) async throws {
        guard !settingsUnreadable, !isBusy,
              let index = settings.envelopes.firstIndex(of: expected) else { throw ArchiveSecurityError.invalidArchive }
        isBusy = true; defer { isBusy = false }
        var next = settings
        next.envelopes[index] = try expected.enablingAutomaticProtection(key: key)
        let saved = next, location = url
        try await Task.detached(priority: .userInitiated) { try saved.save(at: location) }.value
        settings = next
        failure = nil
    }

    /// Upgrade retained envelopes when a legacy Keychain key is already readable.
    /// Otherwise ask for credentials once; creation then uses only the public key.
    func prepareLegacyProtection() async {
        guard !isBusy, !settingsUnreadable else { return }
        let previous = settings, keyNamespace = namespace, location = url
        guard previous.envelopes.contains(where: { $0.encryptionPublicKey == nil }) else { return }
        isBusy = true; defer { isBusy = false }
        let result = await Task.detached(priority: .utility) {
            Result<ArchiveSecuritySettings, Error> {
                var next = previous
                for index in next.envelopes.indices where next.envelopes[index].encryptionPublicKey == nil {
                    let envelope = next.envelopes[index]
                    guard let key = try? ArchiveKeychain.load(id: envelope.id, namespace: keyNamespace, session: false) else { continue }
                    next.envelopes[index] = try envelope.enablingAutomaticProtection(key: key)
                }
                if next.envelopes != previous.envelopes { try next.save(at: location) }
                return next
            }
        }.value
        do { settings = try result.get(); failure = nil }
        catch { failure = "Archive Protection could not be updated. " + error.localizedDescription }
    }

}

extension RemindersContentView {
    var showHiddenElephantosBinding: Binding<Bool> {
        Binding(get: { dashboardShowHiddenElephantos }, set: { requested in
            if requested { requestShowingHiddenElephantos() }
            else { requestHidingShownElephantos() }
        })
    }
    private func requestHidingShownElephantos() {
        guard dashboardShowHiddenElephantos else { return }
        let confirmed = UpdateActionDialog.present(
            title: "Turn off Show hidden Elephantos?",
            detail: "Turning this back on will require your Elephanto Secure password.",
            primaryButtonTitle: "Turn Off", secondaryButtonTitle: "Cancel",
            details: .init(badge: .information), defaultPrimary: false,
            icon: NSApp.applicationIconImage)
        guard confirmed else { return }
        elephantoSecureVisibilityRequest = nil
        dashboardShowHiddenElephantos = false
    }
    func requestShowingHiddenElephantos(afterReveal: (() -> Void)? = nil) {
        guard !dashboardShowHiddenElephantos else { afterReveal?(); return }
        requestSecureVisibility(ElephantoSecureVisibilityRequest(action: .reveal, afterReveal: afterReveal))
    }
    func requestPlanHidden(_ hidden: Bool, id: String) {
        guard controller.installedSchedules.contains(where: { $0.id == id }) else { return }
        requestSecureVisibility(ElephantoSecureVisibilityRequest(action: hidden ? .hide : .unhide, planID: id))
    }
    private func requestSecureVisibility(_ request: ElephantoSecureVisibilityRequest) {
        guard elephantoSecureVisibilityRequest == nil else { return }
        let model = controller.archiveSecurity
        let requirement = ElephantoSecureVisibilityPolicy.requirement(for: request.action,
            hasPassword: model.currentEnvelope != nil, settingsUnreadable: model.settingsUnreadable,
            busy: model.isBusy, revealedInSession: dashboardShowHiddenElephantos)
        if requirement == .apply { applySecureVisibility(request) }
        else { elephantoSecureVisibilityRequest = request }
    }
    func finishSecureVisibility(_ request: ElephantoSecureVisibilityRequest, envelope: ArchiveKeyEnvelope) {
        let model = controller.archiveSecurity
        guard ElephantoSecureVisibilityPolicy.acceptsCompletion(requestID: request.id,
            currentRequestID: elephantoSecureVisibilityRequest?.id, verifiedEnvelope: envelope,
            currentEnvelope: model.currentEnvelope, settingsUnreadable: model.settingsUnreadable,
            busy: model.isBusy, targetStillExists: request.planID.map { id in
                controller.installedSchedules.contains(where: { $0.id == id })
            } ?? true) else { return }
        applySecureVisibility(request)
        elephantoSecureVisibilityRequest = nil
    }
    private func applySecureVisibility(_ request: ElephantoSecureVisibilityRequest) {
        switch request.action {
        case .reveal:
            dashboardShowHiddenElephantos = true
            request.afterReveal?()
        case .hide, .unhide:
            guard let id = request.planID, controller.installedSchedules.contains(where: { $0.id == id }) else { return }
            dashboardHiddenPlanIDs = DashboardPlanVisibility.settingHidden(request.action == .hide,
                id: id, in: dashboardHiddenPlanIDs)
        }
    }
    var archivalSecurityPreferences: some View {
        ArchiveSecurityPreferences(model: controller.archiveSecurity)
            .id("archival-security")
    }
    var archiveProtectionGroup: some View {
        ArchiveProtectionSettings(controller: controller, model: controller.archiveSecurity, embedded: true) {
            playControlSound()
            selection = .preferences
        }
        .background(NativeLayoutMarker("plan-archive-protection-layout"))
    }
}

/// The only interactive authorization route for hidden-plan visibility. It does
/// not cache an archive key or accept an already-unlocked archive session.
struct ElephantoSecureVisibilitySheet: View {
    @ObservedObject var model: ArchiveSecurityModel
    let request: ElephantoSecureVisibilityRequest
    let isCurrent: () -> Bool
    let onAuthorize: (ArchiveKeyEnvelope) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var credentialRejections = 0
    @State private var inputLimit = VerificationInputLimit()
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    @State private var requiresSetup: Bool
    @MainActor init(model: ArchiveSecurityModel, request: ElephantoSecureVisibilityRequest,
         isCurrent: @escaping () -> Bool, onAuthorize: @escaping (ArchiveKeyEnvelope) -> Void) {
        self.model = model; self.request = request
        self.isCurrent = isCurrent; self.onAuthorize = onAuthorize
        _requiresSetup = State(initialValue: model.currentEnvelope == nil && !model.settingsUnreadable)
    }
    private var canAuthorize: Bool {
        !busy && !model.settingsUnreadable && !model.isBusy && inputLimit.canAttempt(password)
    }
    var body: some View {
        Group {
            if requiresSetup {
                ArchivePasswordSetup(model: model, protectingHiddenElephantos: true) { envelope in
                    if isCurrent() { onAuthorize(envelope) }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                        .frame(width: 58, height: 14).disabled(busy)
                        .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
                    Label("Show hidden Elephantos", systemImage: "lock.shield")
                        .font(.title2.weight(.semibold))
                    Text("Use the same password as for protected archives. Backups and schedules stay unchanged.")
                        .font(.callout).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 6) {
                        SecureFieldHeading(title: "Elephanto Secure password", detail: NewPasswordPolicy.lengthDescription)
                        ElephantoSecureInput(placeholder: "Enter your password", text: $password,
                            label: "Elephanto Secure password", visibilityLabel: "password",
                            submissionRejections: credentialRejections,
                            inputPolicy: .password,
                            inputValidationChanged: { inputLimit.error = $0 })
                            .disabled(busy || model.settingsUnreadable || model.isBusy)
                            .onChange(of: password) { value in
                                if !value.isEmpty { failure = nil }
                            }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Forgot your password? In Elephanto Secure, choose Change Password and use a saved recovery key. Enter the new password here.")
                            .font(.callout).foregroundStyle(ElephantoSecondaryText())
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeLayoutMarker("secure-password-guidance"))
                        // Reference messages reserve the same feedback geometry before,
                        // during and after verification. Only the actual error is exposed
                        // to accessibility; unexpected longer errors remain scrollable.
                        ZStack(alignment: .topLeading) {
                            ForEach(Array([
                                "Elephanto Secure settings could not be read. Restore them in Preferences before showing hidden Elephantos.",
                                ArchiveSecurityError.invalidArchive.localizedDescription,
                                incorrectCredentialMessage(recovery: false),
                                ElephantoSecureVisibilityError.settingsChanged.localizedDescription
                            ].enumerated()), id: \.offset) { _, reference in
                                Text(reference).font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden().accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .overlay(alignment: .topLeading) {
                            ElephantoVerticalScrollView {
                                if let message = model.settingsUnreadable
                                    ? "Elephanto Secure settings could not be read. Restore them in Preferences before showing hidden Elephantos."
                                    : inputLimit.message ?? failure {
                                    SecureErrorRow(message: message, identifier: "secure-password-error")
                                }
                            }
                        }
                        .background(NativeLayoutMarker("secure-password-feedback"))
                        HStack {
                            Spacer()
                            ElephantoDialogAction(kind: .cancel) { dismiss() }
                                .elephantoKeyboardFocusable().disabled(busy)
                            KeyboardButton("Show Hidden", systemImage: "eye", action: authorize)
                                .environment(\.elephantoControlSoundOnActivation, false)
                                .buttonStyle(ElephantoAccentProminentButtonStyle(minimumWidth: 133))
                                .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
                                .disabled(!canAuthorize)
                        }
                        .background(NativeLayoutMarker("secure-password-footer"))
                    }
                }
                .padding(24).frame(width: 460)
                .background(NativeLayoutMarker("secure-password-sheet-card"))
                .environment(\.elephantoNativeModalHoverScope, true)
                .interactiveDismissDisabled(busy)
                .keyboardNavigationScope { if !busy { dismiss() } }
                .onDisappear { password = "" }
            }
        }
    }
    private func authorize() {
        guard canAuthorize, isCurrent(), let expected = model.currentEnvelope else { return }
        let entered = password
        // The disabled input masks the entry until rejection or sheet dismissal.
        busy = true; failure = nil
        Task {
            do {
                try await model.verifyHiddenElephantosPassword(entered, expected: expected)
                // Keep the controls locked until the native sheet detaches.
                guard isCurrent() else { return }
                if soundOnActivation { ElephantoSoundPlayer.playSelected() }
                onAuthorize(expected)
                dismiss()
            } catch {
                guard isCurrent() else { return }
                password = ""
                busy = false
                if case ArchiveSecurityError.wrongCredential = error {
                    failure = incorrectCredentialMessage(recovery: false)
                    credentialRejections += 1
                } else { failure = error.localizedDescription }
            }
        }
    }
}

/// Uses the app's existing card geometry while giving security its own clear hierarchy.
private struct ArchiveSecurityCard<Content: View>: View {
    let status: String
    let statusSymbol: String
    let statusColor: Color
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill").elephantoIconHoverFeedback()
                    .font(.callout.weight(.semibold))
                    .elephantoSectionIcon(tint: .indigo)
                Text("Elephanto Secure")
                    .font(ElephantoTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Label(status, systemImage: statusSymbol).elephantoIconHoverFeedback()
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(statusColor.opacity(scheme == .dark ? 0.16 : 0.08), in: Capsule())
                    .fixedSize()
            }
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .frame(minHeight: ElephantoSectionMetrics.headerHeight)
            .elephantoSectionHeaderBackground()
            ElephantoSectionDivider()
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(.horizontal, ElephantoSectionMetrics.inset)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(ElephantoControlMetrics.standardControlSize)
        .remindersPanel(fill: scheme == .dark
            ? Color(red: 0.13, green: 0.18, blue: 0.24).opacity(0.66) : .white,
            border: ElephantoSectionBorder.color(for: scheme))
    }
}

/// Keep actions beside wrapping descriptions at normal page widths, and below
/// them when narrow. Measuring a fixed text column avoids premature stacking.
private struct ArchiveSecurityActionRow: Layout {
    private func sizes(width: CGFloat, subviews: Subviews) -> (text: CGSize, action: CGSize, stacked: Bool) {
        guard subviews.count > 1 else {
            return (subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)), .zero, false)
        }
        let action = subviews[1].sizeThatFits(.unspecified)
        let stacked = width - action.width - 16 < 230
        let text = subviews[0].sizeThatFits(ProposedViewSize(
            width: stacked ? width : width - action.width - 16, height: nil))
        return (text, action, stacked)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let measured = sizes(width: width, subviews: subviews)
        return CGSize(width: width, height: measured.stacked
            ? measured.text.height + 12 + measured.action.height
            : max(measured.text.height, measured.action.height))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = sizes(width: bounds.width, subviews: subviews)
        guard subviews.count > 1 else {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: measured.text.height))
            return
        }
        if measured.stacked {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: measured.text.height))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + measured.text.height + 12),
                proposal: ProposedViewSize(measured.action))
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: bounds.width - measured.action.width - 16, height: measured.text.height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                proposal: ProposedViewSize(measured.action))
        }
    }
}

private struct ArchiveSecurityInset: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .elephantoBalancedGlass(radius: 11, surface: .badge)
            .background(Color.primary.opacity(scheme == .dark ? 0.045 : 0.025),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

struct ArchiveProtectionSettings: View {
    @ObservedObject var controller: BackupController
    @ObservedObject var model: ArchiveSecurityModel
    var embedded = false
    let openPreferences: () -> Void
    private var protectionEnabled: Bool {
        controller.refreshEnabled && controller.archiveSecurityKeyID != nil
    }
    private var needsSecurityAction: Bool {
        model.settingsUnreadable || model.currentEnvelope == nil || model.envelopeNeedingPreparation != nil
    }
    @ViewBuilder var body: some View {
        if embedded {
            settingsContent
        } else {
            ArchiveSecurityCard(status: !controller.refreshEnabled ? "Archival Refresh off"
            : protectionEnabled ? "Protection on" : "Protection off",
            statusSymbol: protectionEnabled ? "lock.shield" : "lock.open",
            statusColor: protectionEnabled ? .teal : .secondary) {
                settingsContent
            }
        }
    }
    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                if embedded {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .elephantoIconTile(tint: .indigo, size: 34)
                        .accessibilityHidden(true)
                        .background(NativeLayoutMarker("plan-archive-protection-icon"))
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text("Archive Protection").font(ElephantoTypography.rowTitle)
                        if embedded {
                            Label(protectionEnabled ? "Protection on" : "Protection off",
                                  systemImage: protectionEnabled ? "lock.shield" : "lock.open")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(protectionEnabled ? AnyShapeStyle(ElephantoReadableTint(.teal)) : AnyShapeStyle(Color.secondary))
                        }
                    }
                    Text(controller.refreshEnabled
                         ? "Encrypt future archives for both Primary and Secondary Elephanto."
                         : "Enable Archival Refresh to use Archive Protection.")
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                KeyboardToggle("Archive Protection", isOn: Binding(
                    get: { protectionEnabled },
                    set: { enabled in
                        let nextKeyID = enabled ? model.settings.currentKeyID : nil
                        let changed = controller.archiveSecurityKeyID != nextKeyID
                        controller.archiveSecurityKeyID = nextKeyID
                        if changed { controller.recordPlanSetupReview(step: 3) }
                    }))
                    .labelsHidden()
                    .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Archive Protection"))
                    .disabled(!controller.refreshEnabled || model.currentEnvelope == nil || controller.isWorking)
                    .quickHelp("Available only when Archival Refresh is enabled. Save the plan to apply your choice.")
            }
            .modifier(ArchiveSecurityInset())
            if controller.refreshEnabled && needsSecurityAction {
                ArchiveSecurityActionRow {
                    protectionExplanation
                    preferencesButton.fixedSize()
                }
            }
        }
    }
    private var protectionExplanation: some View {
        ElephantoTip(model.settingsUnreadable
            ? "Review Elephanto Secure in Preferences. The saved protection settings could not be read."
            : model.currentEnvelope == nil
            ? "Set up a password in Preferences to protect future archives. Live and Snapshot backup folders remain readable."
            : "Update Archive Protection in Preferences once to enable automatic encrypted archives with your existing password.")
    }
    private var preferencesButton: some View {
        KeyboardButton(action: openPreferences) {
            Label("Open Elephanto Secure", systemImage: "chevron.right")
        }
        .buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
        .keyboardControlLabel("Open Elephanto Secure")
    }
}

/// Align each icon to its heading rather than the top of the multiline row.
private struct SecurePreferenceHeadingAlignment: AlignmentID {
    static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
        dimensions[VerticalAlignment.center]
    }
}
private extension VerticalAlignment {
    static let securePreferenceHeading = VerticalAlignment(SecurePreferenceHeadingAlignment.self)
}

/// The ordinary Secure preparation action; changing a password keeps its separate style.
struct ArchiveSecurityPreparationAction: View {
    let needsSetup: Bool
    let unavailable: Bool
    let action: () -> Void
    private var title: String { needsSetup ? "Set Up Password" : "Update Protection" }

    var body: some View {
        KeyboardButton(action: action) {
            Label(title, systemImage: "key.fill").preferenceNeutralControlLabel()
        }
        .preferenceMatchedActionChrome()
        .elephantoKeyboardFocusable()
        .keyboardControlLabel(title)
        .disabled(unavailable)
        .quickHelp("One password protects archives and hidden Elephantos.")
        .fixedSize()
        .background(NativeLayoutMarker(needsSetup ? "preferences-matched-setup-password"
            : "preferences-matched-update-protection").allowsHitTesting(false))
    }
}

struct ArchiveSecurityPreferences: View {
    @ObservedObject var model: ArchiveSecurityModel
    @State private var showSetup = false
    @State private var showMigration = false
    @State private var showPasswordChange = false
    private var ready: Bool { model.currentEnvelope != nil && model.envelopeNeedingPreparation == nil }
    var body: some View {
        ArchiveSecurityCard(status: model.isBusy ? "Updating…" : model.settingsUnreadable ? "Needs attention"
            : model.currentEnvelope == nil ? "Not set up" : ready ? "Ready" : "Update required",
            statusSymbol: model.isBusy ? "hourglass" : "lock.shield", statusColor: ready ? .teal : .secondary) {
            if model.isBusy {
                HStack(spacing: 6) {
                    ElephantoOperationIndicator()
                    Text("Updating Archive Protection…")
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("archive-security-working-status")
            }
            ArchiveSecurityActionRow {
                HStack(alignment: .securePreferenceHeading, spacing: 10) {
                    Image(systemName: "key.horizontal").elephantoIconHoverFeedback()
                        .font(ElephantoTypography.rowTitle).foregroundStyle(.indigo)
                        .background(NativeLayoutMarker("secure-preferences-archives-icon"))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Archives").font(ElephantoTypography.rowTitle)
                            .alignmentGuide(.securePreferenceHeading) { $0[VerticalAlignment.center] }
                            .background(NativeLayoutMarker("secure-preferences-archives-title"))
                        Text(model.currentEnvelope == nil
                            ? "Set a password to enable encrypted archives."
                            : ready
                                ? "With Archive Protection enabled, new archives are encrypted automatically. Open with a password or recovery key."
                                : "Update protection once to enable automatic encrypted archives.")
                            .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .trailing, spacing: 8) {
                    if !ready {
                        ArchiveSecurityPreparationAction(needsSetup: model.currentEnvelope == nil,
                            unavailable: model.isBusy || model.settingsUnreadable) {
                            if model.currentEnvelope == nil { showSetup = true } else { showMigration = true }
                        }
                    }
                    if model.currentEnvelope != nil {
                        KeyboardButton { showPasswordChange = true } label: {
                            Label {
                                Text("Change Password").preferenceBlueActionTitle()
                            } icon: {
                                Image(systemName: "key.fill")
                            }
                        }
                            .customHoverHighlight()
                            .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "preferences-password-glow")).elephantoKeyboardFocusable()
                            .keyboardControlLabel("Change Password")
                            .disabled(model.isBusy || model.settingsUnreadable)
                            .quickHelp("Existing archives keep their original password; recovery keys stay valid.")
                            .fixedSize()
                    }
                }
            }.modifier(ArchiveSecurityInset())
            HStack(alignment: .securePreferenceHeading, spacing: 10) {
                Image(systemName: "eye.slash").elephantoIconHoverFeedback()
                    .font(ElephantoTypography.rowTitle).foregroundStyle(.indigo)
                    .background(NativeLayoutMarker("secure-preferences-hidden-icon"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Hidden Elephantos").font(ElephantoTypography.rowTitle)
                        .alignmentGuide(.securePreferenceHeading) { $0[VerticalAlignment.center] }
                        .background(NativeLayoutMarker("secure-preferences-hidden-title"))
                    Text(model.currentEnvelope == nil
                        ? "App visibility only. Set up a password before hiding; backups continue."
                        : "App visibility only. Show with your password for this session; backups continue.")
                        .font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.modifier(ArchiveSecurityInset())
            ArchiveRecoveryNotice()
            if let failure = model.failure {
                ElephantoInlineNoticeMessage(message: failure, severity: .failure, font: .caption)
                    .accessibilityIdentifier("secure-settings-notice")
                if model.settingsUnreadable {
                    HStack {
                        KeyboardButton("Reload settings", systemImage: "arrow.clockwise") {
                            Task { await model.reloadSettings() }
                        }.elephantoKeyboardFocusable().disabled(model.isBusy)
                        KeyboardButton("Show settings folder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.url])
                        }.elephantoKeyboardFocusable()
                    }
                }
            }
        }
        .task { await model.prepareLegacyProtection() }
        .sheet(isPresented: $showSetup) { ArchivePasswordSetup(model: model) }
        .sheet(isPresented: $showMigration) {
            if let envelope = model.envelopeNeedingPreparation {
                ArchiveUnlockSheet(envelope: envelope, namespace: model.namespace, trustedPaths: model.trustedPaths,
                    scheduled: true, setupModel: model) {}
            }
        }
        .sheet(isPresented: $showPasswordChange) {
            if let envelope = model.currentEnvelope { ArchivePasswordChange(model: model, envelope: envelope) }
        }
    }
}

struct ArchiveRecoveryNotice: View {
    @Environment(\.colorScheme) private var scheme
    var emphasized = false

    var body: some View {
        let lead = "Keep your password and recovery keys safe."
        let details = "Elephanto does not upload them or offer account recovery. If you lose your password and all recovery keys, encrypted archives cannot be recovered."
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: emphasized ? "exclamationmark.triangle" : "exclamationmark.shield")
                .elephantoIconHoverFeedback().padding(.top, 1)
            (emphasized ? Text("\(Text(lead).bold()) \(details)") : Text(lead + " " + details))
                .font(ElephantoTypography.supporting)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(scheme == .dark ? Color(red: 1, green: 0.78, blue: 0.43)
                         : Color(red: 0.48, green: 0.29, blue: 0.06))
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution, radius: emphasized ? 10 : 11)
    }
}

private struct PasswordChangeDetails: View {
    @Environment(\.elephantoAccentTheme) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("WHAT CHANGES").font(.system(size: 11, weight: .bold)).tracking(0.6)
                .foregroundStyle(ElephantoSecondaryText())
                .background(NativeLayoutMarker("secure-change-details-title"))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .accessibilityAddTraits(.isHeader)
            Divider()
            row("lock", "Hidden Elephantos and future archives", "Use the new password.")
            Divider()
            row("archivebox", "Existing archives", "Keep their original password.")
            Divider()
            row("shield", "Recovery keys and Archive Protection", "Recovery keys still work. Archive Protection stays on.")
        }
        .elephantoBalancedGlass(radius: 10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
        .background(NativeLayoutMarker("secure-change-details"))
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).frame(width: 16)
                .foregroundStyle(ElephantoReadableTint(accent.fill)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .bold))
                Text(detail).font(ElephantoTypography.supporting).foregroundStyle(ElephantoSecondaryText())
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct NewPasswordGuidance: View {
    @Environment(\.colorScheme) private var scheme
    private let level: Int
    private enum RuleState: String { case pending, met, unmet }
    private let length: RuleState
    private let special: RuleState
    private let compactRules: Bool

    init(password: String, passwordRejected: Bool, compactRules: Bool = false) {
        self.compactRules = compactRules
        let untouched = password.isEmpty && !passwordRejected
        let validLength = !passwordRejected && NewPasswordPolicy.hasValidLength(password)
        let hasSpecial = !passwordRejected && NewPasswordPolicy.hasSpecialCharacter(password)
        length = untouched ? .pending : validLength ? .met : .unmet
        special = untouched ? .pending : hasSpecial ? .met : .unmet
        level = passwordRejected || password.isEmpty ? 0 : validLength ? Self.estimate(password) : 1
    }

    // Advisory only. Never use a strength estimate to authorize a password.
    private static func estimate(_ password: String) -> Int {
        let characters = Array(password)
        let unique = Set(characters).count
        guard unique >= 5 else { return 1 }
        for period in 1...(characters.count / 2) {
            if characters.indices.allSatisfy({ characters[$0] == characters[$0 % period] }) { return 1 }
        }
        let sequences = ["abcdefghijklmnopqrstuvwxyz", "01234567890123456789", "qwertyuiopasdfghjklzxcvbnm"]
        let run = 8
        for end in characters.indices where end >= run - 1 {
            let part = String(characters[(end + 1 - run)...end]).lowercased()
            let reverse = String(part.reversed())
            if sequences.contains(where: { $0.contains(part) || $0.contains(reverse) }) { return 1 }
        }
        if characters.count >= 16 && unique >= 10 { return 4 }
        if characters.count >= 12 && unique >= 8 { return 3 }
        return 2
    }

    var body: some View {
        let label = ["Strength", "Weak", "Fair", "Good", "Strong"][level]
        let muted = ElephantoSecondaryText.color(for: scheme)
        let tint = ElephantoReadableTint.color([muted, .red, .orange, .teal, .green][level], for: scheme)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { index in
                        Capsule().fill(index < level ? tint : Color.primary.opacity(0.14))
                            .frame(maxWidth: .infinity).frame(height: 4)
                    }
                }
                .background(NativeLayoutMarker("secure-password-strength-bars-\(level)"))
                Text(label).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint).frame(width: 52, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Password strength")
            .accessibilityValue(level == 0 ? "Not assessed" : label)
            HStack(spacing: 12) {
                rule(length == .unmet ? "Use " + NewPasswordPolicy.lengthDescription : NewPasswordPolicy.lengthDescription,
                     state: length, id: "length")
                rule(special == .unmet ? "Add a symbol, e.g. ! or @" : "Special character", state: special, id: "special")
                    .quickHelp(NewPasswordPolicy.specialCharacterGuidance)
                    .accessibilityHint(NewPasswordPolicy.specialCharacterGuidance)
            }
        }
        .background(NativeLayoutMarker("secure-password-strength"))
    }

    private func rule(_ title: String, state: RuleState, id: String) -> some View {
        let presentation: (symbol: String, color: Color, value: String)
        switch state {
        case .pending:
            presentation = ("circle", ElephantoSecondaryText.color(for: scheme), "Not entered")
        case .met:
            presentation = ("checkmark.circle.fill", scheme == .dark ? .green : Color(red: 0.21, green: 0.54, blue: 0.30), "Met")
        case .unmet:
            presentation = ("xmark.circle.fill", scheme == .dark ? .red : Color(red: 0.78, green: 0.28, blue: 0.26), "Not met")
        }
        return HStack(spacing: 6) {
            Image(systemName: presentation.symbol)
                .font(.system(size: compactRules ? 11 : 13))
                .foregroundStyle(presentation.color).frame(width: compactRules ? 13 : 15)
            Text(title).font(.system(size: compactRules ? 10 : 12, weight: .semibold)).foregroundStyle(.primary)
        }
        .background(NativeLayoutMarker("secure-password-rule-\(id)-\(state.rawValue)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(presentation.value)
    }
}

/// Keep the match check next to the confirmation field. Store only presentation
/// state, never either password or the length of a matching prefix.
private struct PasswordConfirmationFeedback: View {
    private enum RuleState: String { case pending, met, unmet }
    private let state: RuleState
    private let warning: String?
    @Environment(\.colorScheme) private var scheme

    init(password: String, confirmation: String, passwordRejected: Bool, confirmationFailure: String?) {
        if let confirmationFailure {
            state = .unmet
            warning = confirmationFailure
        } else if confirmation.isEmpty {
            state = .pending
            warning = nil
        } else if passwordRejected || password.isEmpty {
            state = .unmet
            warning = nil
        } else if password != confirmation {
            state = .unmet
            warning = "Passwords don’t match."
        } else {
            state = .met
            warning = nil
        }
    }

    var body: some View {
        Group {
            if let warning {
                SecureErrorRow(message: warning, identifier: "secure-password-confirmation-error", compact: true)
            } else {
                let matches = state == .met
                HStack(spacing: 5) {
                    Image(systemName: matches ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(matches ? (scheme == .dark ? Color.green : Color(red: 0.21, green: 0.54, blue: 0.30))
                                                 : ElephantoSecondaryText.color(for: scheme))
                    Text(matches ? "Passwords match" : state == .pending ? "Re-enter password" : "Check password above")
                        .foregroundStyle(ElephantoSecondaryText())
                }
                .font(.system(size: 11, weight: .semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Passwords match")
                .accessibilityValue(matches ? "Met" : state == .pending ? "Not entered" : "Not met")
            }
        }
        .background(NativeLayoutMarker("secure-password-rule-match-\(state.rawValue)"))
    }
}

private struct SecureErrorRow: View {
    let message: String
    let identifier: String
    var compact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let lightAmber = Color(red: 0.60, green: 0.36, blue: 0.04)
        HStack(alignment: compact ? .center : .top, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Color(red: 1, green: 0.76, blue: 0.28) : lightAmber)
                .frame(width: 14, height: 15)
                .background(NativeLayoutMarker("secure-error-icon").allowsHitTesting(false))
                .accessibilityHidden(true)
            // Keep narrow setup headings on one line without shortening VoiceOver's explanation.
            let caption = compact && message == ArchiveSecurityError.oversizedPasswordText.localizedDescription
                ? "Password text is too large." : message
            Text(caption).font(compact ? .system(size: 11, weight: .medium) : .callout)
                .foregroundStyle(scheme == .dark ? Color.orange : lightAmber)
                .fixedSize(horizontal: false, vertical: true)
                .background(NativeLayoutMarker("secure-error-text").allowsHitTesting(false))
        }
        .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
        .elephantoInlineNoticeSurface(.caution, radius: 4, horizontalPaintOutset: 2)
        .background(NativeLayoutMarker("secure-error-row").allowsHitTesting(false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
        .accessibilityIdentifier(identifier)
    }
}

private struct ArchivePasswordFormFeedback: View {
    let message: String?
    var guidance: String? = nil
    var reservedHeight: CGFloat = 48
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let guidance {
                Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true)
            } else {
                // Reserve the full width even when there is no guidance text.
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(height: guidance == nil ? reservedHeight : nil)
        .overlay(alignment: .topLeading) {
            ElephantoVerticalScrollView {
                if let message {
                    SecureErrorRow(message: message, identifier: "secure-new-password-error")
                } else if let guidance {
                    Text(guidance).font(.callout).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(NativeLayoutMarker("secure-new-password-feedback"))
    }
}

enum PasswordChangeSubmission: Equatable {
    case incomplete, mismatch, ready

    init(password: String, confirmation: String) {
        guard NewPasswordPolicy.isValid(password), !confirmation.isEmpty,
              NewPasswordPolicy.inputLimitError(confirmation) == nil else {
            self = .incomplete
            return
        }
        self = password == confirmation ? .ready : .mismatch
    }
}

struct ArchivePasswordChange: View {
    @ObservedObject var model: ArchiveSecurityModel
    let envelope: ArchiveKeyEnvelope
    @State private var useRecovery = false
    @Environment(\.dismiss) private var dismiss
    @State private var credential = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var hint = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var credentialRejections = 0
    @State private var inputLimit = VerificationInputLimit()
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    @State private var passwordInputFailure: String?
    @State private var confirmationInputFailure: String?
    @State private var manualSavePassword = ""
    @State private var showManualSave = false
    @State private var confirmationRejections = 0
    @State private var wrongCredential = false

    private var credentialWarning: String? {
        if let message = inputLimit.message { return message }
        if wrongCredential { return incorrectCredentialMessage(recovery: useRecovery) }
        guard !credential.isEmpty, !inputLimit.canAttempt(credential, recovery: useRecovery) else { return nil }
        return useRecovery ? "Enter \(RecoveryKeyInputPolicy.lengthDescription)." : "Use \(NewPasswordPolicy.lengthDescription)."
    }

    private var submission: PasswordChangeSubmission {
        guard !busy, inputLimit.canAttempt(credential, recovery: useRecovery), passwordInputFailure == nil, confirmationInputFailure == nil else {
            return .incomplete
        }
        return PasswordChangeSubmission(password: password, confirmation: confirmation)
    }

    var body: some View {
        Group {
            if showManualSave {
                ManualPasswordSaveHelper(password: $manualSavePassword,
                    services: model.manualPasswordSaveServices) { dismiss() }
            } else { form }
        }
        .environment(\.elephantoNativeModalHoverScope, true)
        .interactiveDismissDisabled(busy || showManualSave)
        .onDisappear { credential = ""; password = ""; confirmation = ""; manualSavePassword = "" }
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label("Change Elephanto Secure Password", systemImage: "lock.rotation")
                .elephantoIconHoverFeedback()
                .font(.title2.weight(.semibold))
                .background(NativeLayoutMarker("secure-change-title"))
                .padding(.top, 8)
            Picker("Verify with", selection: $useRecovery.withControlSound(deferred: true)) {
                Text("Current password").tag(false)
                Text("Recovery key").tag(true)
            }
            .pickerStyle(.segmented).elephantoKeyboardFocusable()
            .elephantoInputGlass()
            .keyboardControlLabel("Password verification method").disabled(busy)
            .onChange(of: useRecovery) { _ in
                credential = ""; wrongCredential = false; failure = nil; inputLimit = VerificationInputLimit()
            }
            .background(NativeLayoutMarker("secure-change-mode-guidance"))
            VStack(alignment: .leading, spacing: 6) {
                SecureFieldHeading(title: useRecovery ? "Recovery key" : "Current password",
                    detail: useRecovery ? RecoveryKeyInputPolicy.lengthDescription : nil, brightInDarkAppearance: true,
                    warning: credentialWarning,
                    warningIdentifier: useRecovery ? "secure-recovery-key-error" : "secure-current-password-error")
                    .background(NativeLayoutMarker("secure-change-credential-label"))
                ElephantoSecureInput(placeholder: useRecovery ? "Enter your saved recovery key" : "Enter your current password",
                    text: $credential, label: useRecovery ? "Recovery key for password change" : "Current archive password",
                    visibilityLabel: useRecovery ? "recovery key" : "current password", resetKey: useRecovery ? "recovery" : "password",
                    submissionRejections: credentialRejections, inputPolicy: useRecovery ? .recoveryKey : .password,
                    inputValidationChanged: { inputLimit.error = $0 })
                    .disabled(busy)
            }
            VStack(alignment: .leading, spacing: 6) {
                SecureFieldHeading(title: "New password", brightInDarkAppearance: true, warning: passwordInputFailure)
                    .background(NativeLayoutMarker("secure-change-password-label"))
                ElephantoSecureInput(placeholder: "Create a new password", text: $password,
                    label: "New archive password", visibilityLabel: "new password", resetKey: useRecovery ? "recovery" : "password",
                    inputPolicy: .password, inputValidationChanged: { passwordInputFailure = $0?.localizedDescription }).disabled(busy)
                NewPasswordGuidance(password: password, passwordRejected: passwordInputFailure != nil, compactRules: true)
                    .padding(.bottom, 2)
            }
            VStack(alignment: .leading, spacing: 6) {
                SecureFieldHeading(title: "Confirm new password", brightInDarkAppearance: true,
                    confirmation: PasswordConfirmationFeedback(password: password, confirmation: confirmation,
                        passwordRejected: passwordInputFailure != nil, confirmationFailure: confirmationInputFailure))
                    .background(NativeLayoutMarker("secure-change-confirmation-label"))
                ElephantoSecureInput(placeholder: "Re-enter your new password", text: $confirmation,
                    label: "Confirm new archive password", visibilityLabel: "password confirmation", resetKey: useRecovery ? "recovery" : "password",
                    submissionRejections: confirmationRejections, inputPolicy: .password,
                    inputValidationChanged: { confirmationInputFailure = $0?.localizedDescription }).disabled(busy)
            }
            VStack(alignment: .leading, spacing: 4) {
                ArchivePasswordHintField(hint: $hint, brightTitleInDarkAppearance: true).disabled(busy)
                ArchivePasswordFormFeedback(message: failure, reservedHeight: 18)
            }
            PasswordChangeDetails()
            ArchiveRecoveryNotice(emphasized: true).background(NativeLayoutMarker("secure-change-warning"))
                .padding(.bottom, 8)
            HStack {
                Spacer()
                ElephantoDialogAction(kind: .cancel) { dismiss() }
                    .elephantoKeyboardFocusable().disabled(busy)
                KeyboardButton("Change Password", systemImage: "key.fill", action: save)
                    .environment(\.elephantoControlSoundOnActivation, false)
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
                    .disabled(submission == .incomplete)
            }.background(NativeLayoutMarker("secure-change-footer"))
        }
        .padding(.horizontal, 24).padding(.vertical, 16).frame(width: 520)
        .onChange(of: credential) { _ in wrongCredential = false; failure = nil }
        .onChange(of: password) { _ in failure = nil }
        .onChange(of: confirmation) { _ in failure = nil }
        .interactiveDismissDisabled(busy)
        .keyboardNavigationScope { if !busy { dismiss() } }
    }
    private func save() {
        switch submission {
        case .incomplete: return
        case .mismatch:
            // The live confirmation row already explains the mismatch.
            failure = nil
            confirmationRejections += 1
            return
        case .ready: break
        }
        busy = true; wrongCredential = false; failure = nil
        let proof = credential, nextPassword = password, recoveryProof = useRecovery, nextHint = hint
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let key = try envelope.unlock(proof, recovery: recoveryProof)
                    return (try envelope.replacingPassword(with: nextPassword, key: key, hint: nextHint), key)
                }
            }.value
            do {
                let (replacement, key) = try result.get()
                try await model.replacePassword(replacement, key: key, expected: envelope)
                if soundOnActivation { ElephantoSoundPlayer.playSelected() }
                manualSavePassword = nextPassword
                credential = ""; password = ""; confirmation = ""
                showManualSave = true; busy = false
            } catch {
                busy = false
                if case ArchiveSecurityError.wrongCredential = error {
                    wrongCredential = true
                    credentialRejections += 1
                } else { failure = error.localizedDescription }
            }
        }
    }
}

/// A receipt for the exact private file saved by this setup, not a new copy of the keys.
struct RecoveryKeyMailExport {
    static let subject = "Elephanto recovery keys"
    static let body = """
    CONFIDENTIAL

    The attached file contains my Elephanto recovery keys. Keep it private and separate from backup drives. Do not forward.
    """
    static let recipients: [String] = []

    private let url: URL
    private let device: dev_t
    private let inode: ino_t
    private let length: Int
    private let digest: SHA256.Digest
    private enum ValidationFailure: Error { case unverifiedFile }

    static func capture(_ url: URL, expected: Data) throws -> Self {
        guard !expected.isEmpty, expected.count <= 16_384 else { throw ValidationFailure.unverifiedFile }
        let (file, bytes) = try readPrivateExport(url, length: expected.count)
        guard bytes == expected else { throw ValidationFailure.unverifiedFile }
        return Self(url: url, device: file.st_dev, inode: file.st_ino,
                    length: expected.count, digest: SHA256.hash(data: bytes))
    }

    func attachmentURL() throws -> URL {
        let (file, bytes) = try Self.readPrivateExport(url, length: length)
        guard file.st_dev == device, file.st_ino == inode, SHA256.hash(data: bytes) == digest
        else { throw ValidationFailure.unverifiedFile }
        return url
    }

    private static func readPrivateExport(_ url: URL, length: Int) throws -> (stat, Data) {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost"
        else { throw ValidationFailure.unverifiedFile }
        let handle = try ArchiveCrypto.openRegularFile(url)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(handle.fileDescriptor, &before) == 0, before.st_uid == getuid(),
              before.st_mode & 0o077 == 0, before.st_size == Int64(length),
              let bytes = try handle.read(upToCount: length + 1), bytes.count == length
        else { throw ValidationFailure.unverifiedFile }
        var current = stat()
        guard lstat(url.path, &current) == 0, (current.st_mode & S_IFMT) == S_IFREG,
              current.st_uid == getuid(), current.st_mode & 0o077 == 0,
              current.st_dev == before.st_dev, current.st_ino == before.st_ino, current.st_size == before.st_size
        else { throw ValidationFailure.unverifiedFile }
        return (before, bytes)
    }
}

@MainActor
final class RecoveryKeyMailComposer: NSObject, ObservableObject, NSSharingServiceDelegate {
    static let warning = "Mail may sync unsent drafts and attachments to your email provider and other devices. Anyone with a recovery key may be able to unlock your archives or reset your password. Set High priority in Mail if needed. Cancel to keep your keys local."
    static let unavailable = "Couldn’t open a Mail draft. Check Mail setup, or finish with your saved recovery keys."
    @Published private(set) var failure: String?
    @Published private(set) var opening = false
    private var active: NSSharingService?

    func clearFailure() { failure = nil }

    func open(_ receipt: RecoveryKeyMailExport) {
        guard !opening else { return }
        failure = nil
        guard let url = try? receipt.attachmentURL() else {
            failure = "The saved recovery-key file changed or isn’t accessible. Save a new copy to create a Mail draft."
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else { failure = Self.unavailable; return }
        let items: [Any] = [RecoveryKeyMailExport.body, url]
        service.subject = RecoveryKeyMailExport.subject
        service.recipients = RecoveryKeyMailExport.recipients
        guard service.canPerform(withItems: items) else { failure = Self.unavailable; return }
        service.delegate = self
        active = service
        opening = true
        service.perform(withItems: items)
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        guard active === sharingService else { return }
        active = nil; opening = false
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        guard active === sharingService else { return }
        active = nil; opening = false
        let issue = error as NSError
        if issue.domain != NSCocoaErrorDomain || issue.code != NSUserCancelledError {
            // Never show underlying provider errors, paths or attachment contents.
            failure = Self.unavailable
        }
    }
}

struct RecoveryKeySetupActions: View {
    let busy: Bool
    let mailEnabled: Bool
    let save: () -> Void
    let requestMail: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            KeyboardButton("Save Recovery Keys…", systemImage: "square.and.arrow.down", action: save)
                .buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
                .disabled(busy)
            KeyboardButton("Create Mail Draft…", systemImage: "envelope", action: requestMail)
                .buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
                .accessibilityHint("Optional. Save your recovery keys locally first.")
                .disabled(busy || !mailEnabled)
            Text("(Optional)").font(.caption.weight(.semibold))
                .foregroundStyle(ElephantoSecondaryText()).fixedSize()
                .accessibilityHidden(true)
        }
    }
}

/// An optional Mail failure cannot replace password validation or block setup.
struct RecoveryKeyMailFailureNotice: View {
    let message: String

    var body: some View {
        ElephantoInlineNoticeMessage(message: message, severity: .caution, usesSeverityInk: true)
            .accessibilityIdentifier("secure-recovery-mail-failure")
            .background(NativeLayoutMarker("secure-recovery-mail-failure-layout").allowsHitTesting(false))
    }
}

struct ArchivePasswordSetup: View {
    @ObservedObject var model: ArchiveSecurityModel
    var protectingHiddenElephantos = false
    var onSetup: ((ArchiveKeyEnvelope) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var hint = ""
    @State private var pending: ArchiveKeyEnvelope?
    @State private var key: Data?
    @State private var recoveries: [String] = []
    @State private var exported = false
    @State private var savedRecoveryMailExport: RecoveryKeyMailExport?
    @State private var showMailWarning = false
    @StateObject private var mailComposer = RecoveryKeyMailComposer()
    @State private var acknowledged = false
    @State private var busy = false
    @State private var failure: String?
    @State private var passwordInputFailure: String?
    @State private var confirmationInputFailure: String?
    @State private var manualSavePassword = ""
    @State private var showManualSave = false
    @State private var completedEnvelope: ArchiveKeyEnvelope?
    @State private var completionHandled = false
    @State private var pendingSecretExpiryTask: Task<Void, Never>?
    var body: some View {
        Group {
            if showManualSave {
                ManualPasswordSaveHelper(password: $manualSavePassword,
                    services: model.manualPasswordSaveServices, onDone: finishSetup)
            } else { form }
        }
        .environment(\.elephantoNativeModalHoverScope, true)
        .interactiveDismissDisabled(busy || showManualSave)
        .alert("Attach your recovery keys?", isPresented: $showMailWarning) {
            Button("Cancel", role: .cancel) {}
            Button("Open Mail Draft") {
                guard !busy, !showManualSave, pending != nil, recoveries.count == 5,
                      exported, let savedRecoveryMailExport else { return }
                mailComposer.open(savedRecoveryMailExport)
            }
        } message: { Text(RecoveryKeyMailComposer.warning) }
        .onDisappear {
            pendingSecretExpiryTask?.cancel()
            password = ""; confirmation = ""; recoveries = []; key = nil; manualSavePassword = ""; savedRecoveryMailExport = nil
        }
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label(pending == nil ? "Set up Elephanto Secure" : "Save your five recovery keys", systemImage: "lock.shield").elephantoIconHoverFeedback()
                .font(.title2.weight(.semibold))
            Text(protectingHiddenElephantos
                 ? "Use one password for hidden Elephantos and future protected archives. Cancel to leave visibility unchanged."
                 : "Use one password for hidden Elephantos and future archives. Plans with Archive Protection encrypt archives automatically.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
            if pending == nil {
                ArchiveRecoveryNotice()
                VStack(alignment: .leading, spacing: 6) {
                    SecureFieldHeading(title: "Elephanto Secure password", brightInDarkAppearance: true,
                        warning: passwordInputFailure)
                        .background(NativeLayoutMarker("secure-setup-password-heading"))
                    ElephantoSecureInput(placeholder: "Create a password", text: $password,
                        label: "Elephanto Secure password", visibilityLabel: "password", inputPolicy: .password,
                        inputValidationChanged: { passwordInputFailure = $0?.localizedDescription }).disabled(busy)
                    NewPasswordGuidance(password: password, passwordRejected: passwordInputFailure != nil)
                }
                VStack(alignment: .leading, spacing: 6) {
                    SecureFieldHeading(title: "Confirm password", brightInDarkAppearance: true,
                        confirmation: PasswordConfirmationFeedback(password: password, confirmation: confirmation,
                            passwordRejected: passwordInputFailure != nil, confirmationFailure: confirmationInputFailure))
                        .background(NativeLayoutMarker("secure-setup-confirm-heading"))
                    ElephantoSecureInput(placeholder: "Re-enter your password", text: $confirmation,
                        label: "Confirm archive password", visibilityLabel: "password confirmation", inputPolicy: .password,
                        inputValidationChanged: { confirmationInputFailure = $0?.localizedDescription }).disabled(busy)
                }
                ArchivePasswordHintField(hint: $hint, brightTitleInDarkAppearance: true).disabled(busy)
                Text("Protection on existing archives and backup folders stays unchanged.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
            } else {
                ElephantoVerticalScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(recoveries.enumerated()), id: \.offset) { index, value in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Recovery key \(index + 1)").font(.caption.weight(.semibold))
                                Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 260)
                .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                Text("Any one key can unlock your archives or reset your password. These keys can be reused and remain valid after password changes.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                RecoveryKeySetupActions(busy: busy, mailEnabled: exported && savedRecoveryMailExport != nil &&
                    recoveries.count == 5 && !mailComposer.opening, save: exportRecovery) {
                    mailComposer.clearFailure()
                    showMailWarning = true
                }
                if let mailFailure = mailComposer.failure {
                    RecoveryKeyMailFailureNotice(message: mailFailure)
                }
                Text("Keep them separate from your backup drives. If the password, all recovery keys and saved Mac key are lost, those archives cannot be recovered.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                KeyboardToggle("I saved all five recovery keys in a safe place.", isOn: $acknowledged).elephantoInputGlass()
                    .disabled(!exported || busy)
            }
            ArchivePasswordFormFeedback(message: failure)
            HStack {
                Spacer()
                ElephantoDialogAction(kind: .cancel) { dismiss() }.elephantoKeyboardFocusable().disabled(busy)
                KeyboardButton(pending == nil ? "Continue" : "Finish Setup", systemImage: pending == nil ? "chevron.right" : "checkmark") { advance() }
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
                    .disabled(busy || (pending == nil ? passwordInputFailure != nil || confirmationInputFailure != nil || !NewPasswordPolicy.isValid(password)
                        || !NewPasswordPolicy.isValid(confirmation) || password != confirmation : !exported || !acknowledged))
            }
        }
        .padding(24).frame(width: 480)
        .interactiveDismissDisabled(busy)
        .keyboardNavigationScope { if !busy { dismiss() } }
    }
    private func advance() {
        failure = nil
        guard !busy else { return }
        if let pending, let key {
            guard exported && acknowledged else { return }
            busy = true
            Task {
                do {
                    try await model.activate(pending, key: key)
                    completedEnvelope = pending
                    self.key = nil; recoveries = []; savedRecoveryMailExport = nil
                    pendingSecretExpiryTask?.cancel()
                    showManualSave = true; busy = false
                } catch { manualSavePassword = ""; failure = error.localizedDescription; busy = false }
            }
        } else {
            guard passwordInputFailure == nil, confirmationInputFailure == nil, NewPasswordPolicy.isValid(password),
                  NewPasswordPolicy.isValid(confirmation), password == confirmation else { return }
            busy = true
            let credential = password, passwordHint = hint
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try ArchiveKeyEnvelope.create(password: credential, hint: passwordHint) }
                }.value
                busy = false
                switch result {
                case .success(let created):
                    pending = created.envelope; key = created.key; recoveries = created.recoveries
                    manualSavePassword = credential
                    pendingSecretExpiryTask?.cancel()
                    let lifetime = model.manualPasswordSaveServices.secretLifetime
                    pendingSecretExpiryTask = Task { @MainActor in
                        do { try await Task.sleep(nanoseconds: UInt64(max(0, lifetime) * 1_000_000_000)) }
                        catch { return }
                        manualSavePassword = ""
                    }
                    password = ""; confirmation = ""
                case .failure(let error): manualSavePassword = ""; failure = error.localizedDescription
                }
            }
        }
    }
    private func finishSetup() {
        guard !completionHandled, let completedEnvelope else { return }
        completionHandled = true; manualSavePassword = ""
        onSetup?(completedEnvelope)
        dismiss()
    }
    private func exportRecovery() {
        guard let pending else { return }
        let panel = NSSavePanel()
        panel.title = "Save Elephanto recovery keys"
        panel.nameFieldStringValue = "Elephanto-Recovery-\(pending.id.prefix(8)).txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw NSError(domain: "ArchiveSecurity", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Choose a new file so existing recovery keys are not overwritten."])
            }
            let listed = recoveries.enumerated().map { "Recovery key \($0.offset + 1): \($0.element)" }.joined(separator: "\n")
            let data = Data("Elephanto Archive Recovery Keys\nKey ID: \(pending.id)\n\(listed)\nAny one key unlocks archives or resets the password. All five remain valid after password changes.\nKeep this file safe and separate from your backups. Elephanto cannot recover lost credentials.\n".utf8)
            try ArchiveCrypto.exportRecovery(data, to: url)
            savedRecoveryMailExport = try? RecoveryKeyMailExport.capture(url, expected: data)
            mailComposer.clearFailure()
            exported = true; failure = nil
        } catch {
            savedRecoveryMailExport = nil
            manualSavePassword = ""; failure = error.localizedDescription; exported = false
        }
    }
}

struct ArchiveUnlockSheet: View {
    let envelope: ArchiveKeyEnvelope
    let namespace: String
    let trustedPaths: [String]
    var scheduled = false
    var setupModel: ArchiveSecurityModel?
    let onUnlock: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recovery = false
    @State private var credential = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var credentialRejections = 0
    @State private var inputLimit = VerificationInputLimit()
    @Environment(\.elephantoControlSoundOnActivation) private var soundOnActivation
    private var canUnlock: Bool {
        !busy && inputLimit.canAttempt(credential, recovery: recovery)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label(scheduled ? "Update Archive Protection" : "Unlock Archive", systemImage: "lock").elephantoIconHoverFeedback().font(.title2.weight(.semibold))
            Picker("Unlock with", selection: $recovery.withControlSound(deferred: true)) {
                Text("Password").tag(false); Text("Recovery key").tag(true)
            }.pickerStyle(.segmented).elephantoKeyboardFocusable()
                .elephantoInputGlass()
                .elephantoClickableShape(cornerRadius: 6)
                .keyboardControlLabel("Archive unlock method").disabled(busy)
                .onChange(of: recovery) { _ in credential = ""; failure = nil; inputLimit = VerificationInputLimit() }
            VStack(alignment: .leading, spacing: 6) {
                SecureFieldHeading(title: recovery ? "Recovery key" : "Archive password",
                    detail: recovery ? RecoveryKeyInputPolicy.lengthDescription : NewPasswordPolicy.lengthDescription)
                ElephantoSecureInput(placeholder: recovery ? "Enter your saved recovery key" : "Enter your archive password", text: $credential,
                    label: recovery ? "Recovery key" : "Archive password", visibilityLabel: recovery ? "recovery key" : "archive password",
                    resetKey: recovery ? "recovery" : "password", submissionRejections: credentialRejections,
                    inputPolicy: recovery ? .recoveryKey : .password,
                    inputValidationChanged: { inputLimit.error = $0 })
                    .disabled(busy)
                    .onChange(of: credential) { _ in failure = nil }
            }
            if let hint = envelope.passwordHint, !hint.isEmpty {
                Text("Password hint: \(hint)")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(recovery ? 0 : 1)
                    .accessibilityHidden(recovery)
            }
            // The existing guidance sets the feedback height, including on retry.
            ArchivePasswordFormFeedback(message: inputLimit.message ?? failure,
                guidance: scheduled
                ? "Verify once to create protected archives automatically."
                : "Browse this archive for this session. Unlocking does not restore files.")
            if !scheduled {
                Text("Older passwords must also be \(NewPasswordPolicy.lengthDescription). For a longer password, use a matching recovery key.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(scheduled ? "Enable Archive Protection in each plan you want to protect."
                 : "Previews and restores create readable files. The backup archive stays encrypted.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
            HStack {
                Spacer()
                ElephantoDialogAction(kind: .cancel) { dismiss() }.elephantoKeyboardFocusable().disabled(busy)
                KeyboardButton(scheduled ? "Update Protection" : "Unlock", systemImage: scheduled ? "lock.shield" : "lock.open") { unlock() }
                    .environment(\.elephantoControlSoundOnActivation, false)
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction).disabled(!canUnlock)
            }.background(NativeLayoutMarker("secure-unlock-footer"))
        }
        .padding(24).frame(width: 440)
        .environment(\.elephantoNativeModalHoverScope, true)
        .interactiveDismissDisabled(busy)
        .keyboardNavigationScope { if !busy { dismiss() } }
        .onDisappear { credential = "" }
    }
    private func unlock() {
        guard canUnlock else { return }
        busy = true; failure = nil
        let value = credential, useRecovery = recovery
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try envelope.unlock(value, recovery: useRecovery) }
            }.value
            do {
                let key = try result.get()
                if scheduled {
                    guard let setupModel else { throw ArchiveSecurityError.protectionSetupRequired }
                    try await setupModel.prepareAutomaticProtection(key: key, expected: envelope)
                } else { ArchiveKeychain.rememberSession(key, id: envelope.id, namespace: namespace) }
                if soundOnActivation { ElephantoSoundPlayer.playSelected() }
                credential = ""; busy = false; onUnlock(); dismiss()
            } catch {
                busy = false
                if case ArchiveSecurityError.wrongCredential = error {
                    failure = incorrectCredentialMessage(recovery: useRecovery)
                    credentialRejections += 1
                } else {
                    let prefix = scheduled ? "Archive Protection could not be updated. " : "This archive could not be unlocked. "
                    failure = prefix + error.localizedDescription
                }
            }
        }
    }
}

struct ArchivePasswordHintField: View {
    @Binding var hint: String
    var brightTitleInDarkAppearance = false
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SecureFieldHeading(title: "Password hint", detail: "Optional",
                brightInDarkAppearance: brightTitleInDarkAppearance)
                .background(NativeLayoutMarker("secure-password-hint-heading"))
            TextField("A reminder only you understand", text: $hint)
                .literalTextInput()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .padding(.horizontal, 10)
                .modifier(SecureFieldSurface(focused: focused))
                .keyboardControlLabel("Archive password hint")
                .onChange(of: hint) { value in
                    if value.count > 160 { hint = String(value.prefix(160)) }
                }
            Text("Visible before unlock and saved in future archives. Never include your password.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
