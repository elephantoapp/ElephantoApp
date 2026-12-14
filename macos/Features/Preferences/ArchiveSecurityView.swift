import SwiftUI
import AppKit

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

/// One input value with an independent, masked-by-default visibility control.
/// The native host transfers the active editor's selection when the eye changes
/// field type; recreating a SwiftUI TextField would discard that editing state.
struct ElephantoSecureInput: View {
    let placeholder: String
    @Binding var text: String
    let label: String
    let visibilityLabel: String
    var resetKey = ""
    var enforcesNewPasswordLimits = false
    var inputValidationChanged: (String?) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled
    @State private var revealedForKey: String?
    @State private var editing = false
    @State private var rejectionProgress = 0.0
    @State private var lastRejectionTime = -Double.infinity
    private var motion = ElephantoMotion()
    private var revealed: Bool { isEnabled && revealedForKey == resetKey }
    private var inputID: String { visibilityLabel.replacingOccurrences(of: " ", with: "-") }
    var body: some View {
        HStack(spacing: 4) {
            ElephantoSecureNativeInput(text: $text, placeholder: placeholder, label: label,
                inputID: inputID, revealed: revealed, editingChanged: { editing = $0 },
                enforcesNewPasswordLimits: enforcesNewPasswordLimits,
                inputValidationChanged: { message in
                    inputValidationChanged(message)
                    if message != nil { rejectInput() }
                })
                .frame(height: 22).keyboardControlLabel(label)
                .background(NativeLayoutMarker("secure-input-" + inputID + "-text-content"))
            KeyboardButton(action: { revealedForKey = revealed ? nil : resetKey }) {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain).elephantoKeyboardFocusable()
            .keyboardControlLabel((revealed ? "Hide " : "Show ") + visibilityLabel)
            .accessibilityValue(revealed ? "Shown" : "Hidden")
            .quickHelp((revealed ? "Hide " : "Show ") + visibilityLabel)
            .background(NativeLayoutMarker("secure-input-" + inputID + "-visibility-action"))
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 5)
            .fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 5)
            .strokeBorder(editing && isEnabled ? Color.accentColor : Color(nsColor: .separatorColor),
                          lineWidth: editing && isEnabled ? 2 : 1))
        .background(NativeLayoutMarker("secure-input-" + inputID + "-border"))
        .background(NativeLayoutMarker("secure-input-" + inputID + "-row"))
        .modifier(SecureInputRejectionShake(progress: rejectionProgress, enabled: motion.enabled))
        .onChange(of: isEnabled) { enabled in if !enabled { revealedForKey = nil } }
        .onChange(of: resetKey) { _ in revealedForKey = nil }
        .onDisappear { revealedForKey = nil }
    }
    private func rejectInput() {
        guard enforcesNewPasswordLimits, isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRejectionTime >= 0.3 else { return }
        lastRejectionTime = now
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

/// Reject the entire native edit/paste before it changes the field or binding.
/// Minimum length is checked by the form/service, allowing ordinary typing.
private final class NewPasswordInputFormatter: Formatter {
    var validationChanged: (String?) -> Void = { _ in }
    override func string(for obj: Any?) -> String? { obj as? String }
    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
                                 for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return NewPasswordPolicy.inputLimitError(string) == nil
    }
    override func isPartialStringValid(_ partialStringPtr: AutoreleasingUnsafeMutablePointer<NSString>,
        proposedSelectedRange proposedSelRangePtr: NSRangePointer?, originalString origString: String,
        originalSelectedRange origSelRange: NSRange,
        errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        let proposed = partialStringPtr.pointee as String
        let violation = NewPasswordPolicy.inputLimitError(proposed)
        // A native formatting follow-up can revisit the restored original text.
        // Only a genuinely different, accepted edit clears a prior rejection.
        if violation != nil || proposed != origString {
            validationChanged(violation?.localizedDescription)
        }
        guard violation == nil else {
            partialStringPtr.pointee = origString as NSString
            proposedSelRangePtr?.pointee = origSelRange
            // Accept only the unchanged original value as a formatter replacement.
            // Returning failure would add AppKit's automatic beep, bypassing mute
            // and duplicating the explicit, rate-limited rejection cue.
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
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

private final class SecureCenteredPasswordFieldCell: NSSecureTextFieldCell {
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
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView,
                     editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

private struct ElephantoSecureNativeInput: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let label: String
    let inputID: String
    let revealed: Bool
    let editingChanged: (Bool) -> Void
    let enforcesNewPasswordLimits: Bool
    let inputValidationChanged: (String?) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    final class Host: NSView {
        let masked = NSSecureTextField()
        let visible = NSTextField()
        let inputFormatter = NewPasswordInputFormatter()
        var revealed = false
        var active: NSTextField { revealed ? visible : masked }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 22) }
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
                field.font = .systemFont(ofSize: NSFont.systemFontSize)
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
                              self.host?.active.currentEditor() === editor else { return }
                        self.lastSelection = editor.selectedRange()
                    }
                }
        }
        func stop() {
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            selectionObserver = nil
            if let editor = host?.active.currentEditor() as? NSTextView { editor.string = "" }
            host?.masked.stringValue = ""; host?.visible.stringValue = ""
            selectionOnNextEdit = nil
            host = nil
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  let editor = field.currentEditor() as? NSTextView else { return }
            editingChanged(true)
            configureLiteralEditing(editor)
            if let selection = selectionOnNextEdit {
                // Tab/Space may focus the eye before the field type changes.
                // Retain that editing range for the replacement field's next
                // native edit session without stealing focus from the eye.
                let length = (field.stringValue as NSString).length
                let location = selection.location == NSNotFound ? length : min(selection.location, length)
                let restored = NSRange(location: location, length: min(selection.length, length - location))
                editor.setSelectedRange(restored)
                lastSelection = restored; selectionOnNextEdit = nil
            } else { lastSelection = editor.selectedRange() }
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            editingChanged(false)
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, field === host?.active else { return }
            if let editor = field.currentEditor() as? NSTextView { lastSelection = editor.selectedRange() }
            changed(field.stringValue)
        }
        func configureLiteralEditing(_ editor: NSTextView) {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }
        func update(_ view: Host, text: String, revealed: Bool, enabled: Bool,
                    placeholder: String, label: String, inputID: String) {
            let previous = view.active
            let editor = previous.currentEditor() as? NSTextView
            let editing = editor != nil && view.window?.firstResponder === editor
            if let editor { lastSelection = editor.selectedRange() }
            let changedField = view.revealed != revealed
            if changedField { selectionOnNextEdit = lastSelection }
            // Only update changed values: assigning on every render resets a
            // native editor's caret even when the password itself is unchanged.
            for field in [view.masked, view.visible] {
                if field.stringValue != text { field.stringValue = text }
                field.placeholderString = placeholder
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
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator {
        Coordinator(changed: { text = $0 }, editingChanged: editingChanged)
    }
    func makeNSView(context: Context) -> Host {
        let host = Host(frame: .init(x: 0, y: 0, width: 200, height: 22))
        context.coordinator.host = host
        host.masked.delegate = context.coordinator; host.visible.delegate = context.coordinator
        context.coordinator.observeSelection()
        return host
    }
    func updateNSView(_ view: Host, context: Context) {
        context.coordinator.changed = { text = $0 }
        context.coordinator.editingChanged = editingChanged
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        view.inputFormatter.validationChanged = inputValidationChanged
        for field in [view.masked, view.visible] {
            field.formatter = enforcesNewPasswordLimits ? view.inputFormatter : nil
        }
        context.coordinator.update(view, text: text, revealed: revealed, enabled: isEnabled,
            placeholder: placeholder, label: label, inputID: inputID)
    }
    static func dismantleNSView(_ view: Host, coordinator: Coordinator) {
        view.inputFormatter.validationChanged = { _ in }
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
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(nsColor: ElephantoAlertBadge.success.color))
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
                ScrollView {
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
    @State private var requiresSetup: Bool
    @MainActor init(model: ArchiveSecurityModel, request: ElephantoSecureVisibilityRequest,
         isCurrent: @escaping () -> Bool, onAuthorize: @escaping (ArchiveKeyEnvelope) -> Void) {
        self.model = model; self.request = request
        self.isCurrent = isCurrent; self.onAuthorize = onAuthorize
        _requiresSetup = State(initialValue: model.currentEnvelope == nil && !model.settingsUnreadable)
    }
    var body: some View {
        Group {
            if requiresSetup {
                ArchivePasswordSetup(model: model, protectingHiddenElephantos: true) { envelope in
                    if isCurrent() { onAuthorize(envelope) }
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                        .frame(width: 58, height: 14).disabled(busy)
                        .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
                    Label("Show hidden Elephantos", systemImage: "lock.shield")
                        .font(.title2.weight(.semibold))
                    Text("Enter your Elephanto Secure password. This is the same password used for protected archives. Backups and schedules stay unchanged.")
                        .font(.callout).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    ElephantoSecureInput(placeholder: "Elephanto Secure password", text: $password,
                        label: "Elephanto Secure password", visibilityLabel: "password")
                        .disabled(busy || model.settingsUnreadable || model.isBusy)
                    Text("Forgot your password? Use Change Password in Elephanto Secure with a saved recovery key, then enter the new password here.")
                        .font(.callout).foregroundStyle(ElephantoSecondaryText())
                        .fixedSize(horizontal: false, vertical: true)
                    // Reference messages reserve the same feedback geometry before,
                    // during and after verification. Only the actual error is exposed
                    // to accessibility; unexpected longer errors remain scrollable.
                    ZStack(alignment: .topLeading) {
                        ForEach(Array([
                            "Elephanto Secure settings could not be read. Restore them in Preferences before showing hidden Elephantos.",
                            ArchiveSecurityError.invalidArchive.localizedDescription,
                            ArchiveSecurityError.wrongCredential.localizedDescription,
                            ElephantoSecureVisibilityError.settingsChanged.localizedDescription
                        ].enumerated()), id: \.offset) { _, reference in
                            Text(reference).font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden().accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .overlay(alignment: .topLeading) {
                        ScrollView(.vertical) {
                            if let message = model.settingsUnreadable
                                ? "Elephanto Secure settings could not be read. Restore them in Preferences before showing hidden Elephantos."
                                : failure {
                                Text(message).font(.callout).foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityIdentifier("secure-password-error")
                            }
                        }
                    }
                    .background(NativeLayoutMarker("secure-password-feedback"))
                    HStack {
                        Group {
                            if busy { ElephantoOperationIndicator() }
                            else { Color.clear }
                        }.frame(width: 16, height: 16).accessibilityHidden(!busy)
                        Spacer()
                        ElephantoDialogAction(kind: .cancel) { dismiss() }
                            .elephantoKeyboardFocusable().disabled(busy)
                        KeyboardButton("Show Hidden", systemImage: "eye", action: authorize)
                            .buttonStyle(ElephantoAccentProminentButtonStyle(minimumWidth: 133))
                            .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
                            .disabled(busy || password.isEmpty || model.settingsUnreadable || model.isBusy)
                    }
                    .background(NativeLayoutMarker("secure-password-footer"))
                }
                .padding(24).frame(width: 460)
                .background(NativeLayoutMarker("secure-password-sheet-card"))
                .interactiveDismissDisabled(busy)
                .keyboardNavigationScope { if !busy { dismiss() } }
                .onDisappear { password = "" }
            }
        }
    }
    private func authorize() {
        guard !busy, isCurrent(), !password.isEmpty, let expected = model.currentEnvelope else { return }
        let entered = password
        password = ""; busy = true; failure = nil
        Task {
            do {
                try await model.verifyHiddenElephantosPassword(entered, expected: expected)
                // Keep the checking footprint until the native sheet detaches;
                // publishing an idle frame here causes a visible intermediate resize.
                guard isCurrent() else { return }
                onAuthorize(expected)
                dismiss()
            } catch { busy = false; failure = error.localizedDescription }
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
            Label("Open Elephanto Secure", systemImage: "arrow.up.right")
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
                        KeyboardButton(model.currentEnvelope == nil ? "Set Up Password" : "Update Protection", systemImage: "key.fill") {
                            if model.currentEnvelope == nil { showSetup = true } else { showMigration = true }
                        }.buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
                            .keyboardControlLabel(model.currentEnvelope == nil ? "Set Up Password" : "Update Protection")
                            .disabled(model.isBusy || model.settingsUnreadable)
                            .quickHelp("One password protects archives and hidden Elephantos.")
                            .fixedSize()
                    }
                    if model.currentEnvelope != nil {
                        KeyboardButton("Change Password", systemImage: "key.fill") { showPasswordChange = true }
                            .buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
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
                Label(failure, systemImage: "exclamationmark.triangle").elephantoIconHoverFeedback().font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield").elephantoIconHoverFeedback().padding(.top, 1)
            Text("Keep your password and recovery keys safe. Elephanto does not upload them or offer account recovery. If you lose your password and all recovery keys, encrypted archives cannot be recovered.")
                .font(ElephantoTypography.supporting)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(scheme == .dark ? Color(red: 1, green: 0.78, blue: 0.43)
                         : Color(red: 0.48, green: 0.29, blue: 0.06))
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(scheme == .dark ? 0.13 : 0.10),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

private struct ArchivePasswordFormFeedback: View {
    let message: String?
    var guidance: String? = nil
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let guidance {
                Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .hidden().accessibilityHidden(true)
            }
        }
        .frame(height: guidance == nil ? 48 : nil)
        .overlay(alignment: .topLeading) {
            ScrollView {
                if let message {
                    Text(message).font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("secure-new-password-error")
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
    @State private var passwordInputFailure: String?
    @State private var confirmationInputFailure: String?
    @State private var manualSavePassword = ""
    @State private var showManualSave = false
    var body: some View {
        Group {
            if showManualSave {
                ManualPasswordSaveHelper(password: $manualSavePassword,
                    services: model.manualPasswordSaveServices) { dismiss() }
            } else { form }
        }
        .interactiveDismissDisabled(busy || showManualSave)
        .onDisappear { credential = ""; password = ""; confirmation = ""; manualSavePassword = "" }
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label("Change Elephanto Secure Password", systemImage: "lock.rotation").elephantoIconHoverFeedback().font(.title2.weight(.semibold))
            Picker("Verify with", selection: $useRecovery.withControlSound(deferred: true)) {
                Text("Current password").tag(false)
                Text("Recovery key").tag(true)
            }
            .pickerStyle(.segmented).elephantoKeyboardFocusable()
            .keyboardControlLabel("Password verification method").disabled(busy)
            .onChange(of: useRecovery) { _ in credential = ""; failure = nil }
            Text("Verify with your current password or a saved recovery key.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                .background(NativeLayoutMarker("secure-change-mode-guidance"))
            Text(useRecovery ? "Recovery key" : "Current password").font(.callout.weight(.semibold))
            ElephantoSecureInput(placeholder: useRecovery ? "Enter your recovery key" : "Enter your current password",
                text: $credential, label: useRecovery ? "Recovery key for password change" : "Current archive password",
                visibilityLabel: useRecovery ? "recovery key" : "current password", resetKey: useRecovery ? "recovery" : "password")
                .disabled(busy)
            Text("New password").font(.callout.weight(.semibold))
            ElephantoSecureInput(placeholder: "12–64 characters", text: $password,
                label: "New archive password", visibilityLabel: "new password", resetKey: useRecovery ? "recovery" : "password",
                enforcesNewPasswordLimits: true, inputValidationChanged: { passwordInputFailure = $0 }).disabled(busy)
            Text("Confirm new password").font(.callout.weight(.semibold))
            ElephantoSecureInput(placeholder: "Enter it again (12–64 characters)", text: $confirmation,
                label: "Confirm new archive password", visibilityLabel: "password confirmation", resetKey: useRecovery ? "recovery" : "password",
                enforcesNewPasswordLimits: true, inputValidationChanged: { confirmationInputFailure = $0 }).disabled(busy)
            ArchivePasswordHintField(hint: $hint).disabled(busy)
            ArchivePasswordFormFeedback(message: passwordInputFailure ?? confirmationInputFailure ?? failure,
                guidance: "Hidden Elephantos and future archives use the new password. Existing archives keep their original password. All saved recovery keys still work, and Archive Protection remains enabled on your plans.")
            ArchiveRecoveryNotice().background(NativeLayoutMarker("secure-change-warning"))
            HStack {
                if busy { ElephantoOperationIndicator() }
                Spacer()
                ElephantoDialogAction(kind: .cancel) { dismiss() }
                    .elephantoKeyboardFocusable().disabled(busy)
                KeyboardButton("Change Password", systemImage: "key.fill", action: save)
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction)
                    .disabled(busy || passwordInputFailure != nil || confirmationInputFailure != nil || credential.isEmpty || !NewPasswordPolicy.isValid(password)
                        || !NewPasswordPolicy.isValid(confirmation) || password != confirmation)
            }.background(NativeLayoutMarker("secure-change-footer"))
        }
        .padding(24).frame(width: 480)
        .interactiveDismissDisabled(busy)
        .keyboardNavigationScope { if !busy { dismiss() } }
    }
    private func save() {
        guard !busy, passwordInputFailure == nil, confirmationInputFailure == nil, !credential.isEmpty, NewPasswordPolicy.isValid(password),
              NewPasswordPolicy.isValid(confirmation), password == confirmation else { return }
        busy = true; failure = nil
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
                manualSavePassword = nextPassword
                credential = ""; password = ""; confirmation = ""
                showManualSave = true; busy = false
            } catch { failure = error.localizedDescription; busy = false }
        }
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
        .interactiveDismissDisabled(busy || showManualSave)
        .onDisappear {
            pendingSecretExpiryTask?.cancel()
            password = ""; confirmation = ""; recoveries = []; key = nil; manualSavePassword = ""
        }
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label(pending == nil ? "Set up Elephanto Secure" : "Save your five recovery keys", systemImage: "lock.shield").elephantoIconHoverFeedback()
                .font(.title2.weight(.semibold))
            Text(protectingHiddenElephantos
                 ? "Set up a password before changing hidden Elephanto visibility. This same password protects future encrypted archives. Cancel leaves visibility unchanged."
                 : "Save your password and recovery keys. This password also shows hidden Elephantos. Plans with Archive Protection enabled create encrypted archives automatically.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
            if pending == nil {
                ArchiveRecoveryNotice()
                Text("Elephanto Secure password").font(.callout.weight(.semibold))
                ElephantoSecureInput(placeholder: "12–64 characters", text: $password,
                    label: "Elephanto Secure password", visibilityLabel: "password", enforcesNewPasswordLimits: true,
                    inputValidationChanged: { passwordInputFailure = $0 }).disabled(busy)
                Text("Confirm password").font(.callout.weight(.semibold))
                ElephantoSecureInput(placeholder: "Enter it again (12–64 characters)", text: $confirmation,
                    label: "Confirm archive password", visibilityLabel: "password confirmation", enforcesNewPasswordLimits: true,
                    inputValidationChanged: { confirmationInputFailure = $0 }).disabled(busy)
                ArchivePasswordHintField(hint: $hint).disabled(busy)
                Text("Only future archives are encrypted. Existing archives and backup folders keep their current protection.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
            } else {
                ScrollView {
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
                KeyboardButton("Save Recovery Keys…", systemImage: "square.and.arrow.down", action: exportRecovery)
                    .buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable().disabled(busy)
                Text("Keep them separate from your backup drives. If the password, all recovery keys and saved Mac key are lost, those archives cannot be recovered.")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                KeyboardToggle("I saved all five recovery keys in a safe place.", isOn: $acknowledged)
                    .disabled(!exported || busy)
            }
            ArchivePasswordFormFeedback(message: passwordInputFailure ?? confirmationInputFailure ?? failure)
            HStack {
                if busy { ElephantoOperationIndicator() }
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
                    self.key = nil; recoveries = []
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
            exported = true; failure = nil
        } catch { manualSavePassword = ""; failure = error.localizedDescription; exported = false }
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
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ElephantoInlineAlertWindowControls(close: { if !busy { dismiss() } })
                .frame(width: 58, height: 14).disabled(busy)
                .background(NativeLayoutMarker("secure-dialog-native-window-controls"))
            Label(scheduled ? "Update Archive Protection" : "Unlock Archive", systemImage: "lock").elephantoIconHoverFeedback().font(.title2.weight(.semibold))
            Picker("Unlock with", selection: $recovery.withControlSound(deferred: true)) {
                Text("Password").tag(false); Text("Recovery key").tag(true)
            }.pickerStyle(.segmented).elephantoKeyboardFocusable().disabled(busy)
                .elephantoClickableShape(cornerRadius: 6)
                .keyboardControlLabel("Archive unlock method")
                .onChange(of: recovery) { _ in credential = ""; failure = nil }
            ElephantoSecureInput(placeholder: recovery ? "Recovery key" : "Archive password", text: $credential,
                label: recovery ? "Recovery key" : "Archive password", visibilityLabel: recovery ? "recovery key" : "archive password",
                resetKey: recovery ? "recovery" : "password")
                .disabled(busy)
            if let hint = envelope.passwordHint, !hint.isEmpty {
                Text("Password hint: \(hint)")
                    .font(.callout).foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(recovery ? 0 : 1)
                    .accessibilityHidden(recovery)
            }
            // The existing guidance sets the feedback height, including on retry.
            ArchivePasswordFormFeedback(message: failure, guidance: scheduled
                ? "Verify your existing password or a recovery key once. Future encrypted archives will be created automatically."
                : "Unlocks browsing for this app session. No files are restored when you unlock.")
            Text(scheduled ? "Enable Archive Protection in each plan you want to protect."
                 : "Restoring or previewing creates readable files. Archive contents remain encrypted on your backup drive.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
            HStack {
                if busy { ElephantoOperationIndicator() }
                Spacer()
                ElephantoDialogAction(kind: .cancel) { dismiss() }.elephantoKeyboardFocusable().disabled(busy)
                KeyboardButton(scheduled ? "Update Protection" : "Unlock", systemImage: scheduled ? "lock.shield" : "lock.open") { unlock() }
                    .buttonStyle(ElephantoAccentProminentButtonStyle())
                    .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction).disabled(credential.isEmpty || busy)
            }.background(NativeLayoutMarker("secure-unlock-footer"))
        }
        .padding(24).frame(width: 440)
        .interactiveDismissDisabled(busy)
        .keyboardNavigationScope { if !busy { dismiss() } }
        .onDisappear { credential = "" }
    }
    private func unlock() {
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
                credential = ""; busy = false; onUnlock(); dismiss()
            } catch {
                failure = (scheduled ? "Archive Protection could not be updated. " : "This archive could not be unlocked. ") + error.localizedDescription
                busy = false
            }
        }
    }
}

struct ArchivePasswordHintField: View {
    @Binding var hint: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Password hint (optional)").font(.callout.weight(.semibold))
            TextField("A reminder only you understand", text: $hint)
                .literalTextInput()
                .textFieldStyle(.roundedBorder)
                .keyboardControlLabel("Archive password hint")
                .onChange(of: hint) { value in
                    if value.count > 160 { hint = String(value.prefix(160)) }
                }
            Text("Visible before unlocking and saved with future archives. Do not include your password.")
                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
