import SwiftUI
import AppKit

/// Rich and plain representations contain the same allowlisted report. Formatting
/// does not read journals, interpret HTML, access URLs or modify the report text.
@MainActor
enum SupportSummaryClipboard {
    static func item(for text: String) -> NSPasteboardItem? {
        let bodyFont = NSFont.systemFont(ofSize: 12)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: bodyFont, .foregroundColor: NSColor(white: 0.15, alpha: 1), .paragraphStyle: paragraph
        ])
        var offset = 0
        var htmlBlocks: [String] = []
        var paragraphLines: [String] = []
        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            htmlBlocks.append("<p style=\"margin:0 0 8px\">" + paragraphLines.joined(separator: "<br/>") + "</p>")
            paragraphLines.removeAll()
        }
        for line in text.components(separatedBy: "\n") {
            let isTitle = line == SupportReportLayout.title
            let isHeading = SupportReportLayout.headings.contains(line)
            let isGroup = line.hasPrefix("• ")
            if isTitle || isHeading || isGroup {
                attributed.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: isTitle ? 17 : 12),
                    range: NSRange(location: offset, length: (line as NSString).length))
            }
            let escaped = line.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
            if isTitle || isHeading || isGroup || line.isEmpty {
                flushParagraph()
                if isTitle { htmlBlocks.append("<p style=\"font-size:18px;line-height:1.25;margin:0 0 12px\"><strong>\(escaped)</strong></p>") }
                else if isHeading { htmlBlocks.append("<p style=\"font-size:13px;margin:16px 0 5px\"><strong>\(escaped)</strong></p>") }
                else if isGroup { htmlBlocks.append("<p style=\"font-size:13px;margin:9px 0 3px\"><strong>\(escaped)</strong></p>") }
            } else { paragraphLines.append(escaped) }
            offset += (line as NSString).length + 1
        }
        flushParagraph()
        // Paragraphs preserve breaks when destinations discard CSS. Bold labels
        // avoid the oversized heading defaults some paste destinations apply.
        let html = "<html><head><meta charset=\"utf-8\"/></head><body><article style=\"max-width:680px;font-family:-apple-system,sans-serif;font-size:13px;line-height:1.5;color:#262626;background:#ffffff\">"
            + htmlBlocks.joined(separator: "\n") + "</article></body></html>"
        guard let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) else { return nil }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), item.setString(html, forType: .html),
              item.setData(rtf, forType: .rtf) else { return nil }
        return item
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        guard let item = item(for: text) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}

private struct HelpActionLabel: View {
    @Environment(\.elephantoAccentTheme) private var accentTheme
    let title: String
    let symbol: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark && accentTheme == .blue {
            Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                Image(systemName: symbol).foregroundStyle(ElephantoReadableTint(.accentColor))
            }
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

struct SupportDiagnosticsCopyButton: View {
    let summary: @MainActor () -> String
    var copy: @MainActor (String) -> Bool = { text in
        SupportSummaryClipboard.copy(text, to: .general)
    }
    var report: (@MainActor () async -> String)? = nil
    var clipboardChangeCount: @MainActor () -> Int = { NSPasteboard.general.changeCount }
    @State private var busy = false
    @State private var copyFailed = false
    @State private var copied = false
    @State private var pendingCopy: Task<Void, Never>?
    @State private var copyRequest: UUID?
    var body: some View {
        KeyboardButton {
            guard !busy else { return }
            let request = UUID()
            let originalClipboard = clipboardChangeCount()
            copyRequest = request
            busy = true
            copyFailed = false
            copied = false
            pendingCopy = Task { @MainActor in
                let text: String
                if let report { text = await report() } else { text = summary() }
                guard !Task.isCancelled, copyRequest == request else { return }
                defer {
                    pendingCopy = nil
                    copyRequest = nil
                    busy = false
                }
                guard clipboardChangeCount() == originalClipboard else {
                    copyFailed = true
                    return
                }
                copied = copy(text)
                copyFailed = !copied
            }
        } label: {
            HelpActionLabel(title: busy ? "Preparing…" : copied ? "Copied" : copyFailed ? "Try Again" : "Copy Summary", symbol: copied ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(ElephantoSecondaryButtonStyle())
        .elephantoKeyboardFocusable()
        .keyboardControlLabel("Copy support diagnostics")
        .disabled(busy)
        .accessibilityValue(busy ? "Preparing" : copied ? "Copied" : copyFailed ? "Copy failed" : "Ready")
        .controlSize(ElephantoControlMetrics.standardControlSize)
        .consistentControlBorder()
        .elephantoRetryControlGlass(when: copyFailed)
        .quickHelp("Copy settings and recent technical outcomes without scanning, repairing or uploading. Private names, paths, raw messages and credentials are excluded.")
        .onDisappear {
            copyRequest = nil
            pendingCopy?.cancel()
            pendingCopy = nil
            busy = false
            copied = false
            copyFailed = false
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            copied = false
        }
    }
}

extension RemindersContentView {
    // One aligned lane accommodates an icon and the complete support action title.
    private var helpActionWidth: CGFloat { 144 }
    var helpAndSupportContent: some View {
        Group {
            listGroup(title: "Support Resources", systemImage: "questionmark.circle.fill", color: RemindersSidebarItem.help.color) {
                preferenceRow("Quick Tour", icon: "sparkles", tint: blue, controlWidth: helpActionWidth) {
                    KeyboardButton {
                        playControlSound()
                        showingHelpTour = true
                    } label: {
                        HelpActionLabel(title: "Open Tour", symbol: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                        .customHoverHighlight()
                        .frame(width: helpActionWidth)
                        .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "help-open-tour-hover"))
                        .elephantoKeyboardFocusable()
                        .keyboardControlLabel("Open Tour")
                        .controlSize(ElephantoControlMetrics.standardControlSize)
                        .consistentControlBorder()
                        .quickHelp("Review the Elephanto quick tour.")
                }
                listDivider
                preferenceRow("Help and FAQs", icon: "book.fill", tint: blue, controlWidth: helpActionWidth) {
                    KeyboardButton {
                        playControlSound()
                        controller.openHelp()
                    } label: {
                        HelpActionLabel(title: "Open Help", symbol: "book")
                            .frame(maxWidth: .infinity)
                    }
                        .customHoverHighlight()
                        .frame(width: helpActionWidth)
                        .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "help-open-help-hover"))
                        .elephantoKeyboardFocusable()
                        .keyboardControlLabel("Open Help")
                        .controlSize(ElephantoControlMetrics.standardControlSize)
                        .consistentControlBorder()
                        .quickHelp("Open Elephanto help and frequently asked questions.")
                }
                listDivider
                preferenceRow("Support", icon: "bubble.left.and.bubble.right.fill", tint: .purple, controlWidth: helpActionWidth) {
                    KeyboardButton {
                        playControlSound()
                        controller.openSupport()
                    } label: {
                        HelpActionLabel(title: "Get Support", symbol: "bubble.left.and.bubble.right")
                            .frame(maxWidth: .infinity)
                    }
                        .frame(width: helpActionWidth)
                        .buttonStyle(ElephantoSecondaryButtonStyle())
                        .elephantoKeyboardFocusable()
                        .keyboardControlLabel("Get Support")
                        .controlSize(ElephantoControlMetrics.standardControlSize)
                        .consistentControlBorder()
                        .quickHelp("Open Elephanto support.")
                }
                listDivider
                preferenceRow("Policies",
                              icon: "checkmark.shield", tint: blue, controlWidth: helpActionWidth) {
                    KeyboardButton {
                        playControlSound()
                        controller.openPolicies()
                    } label: {
                        HelpActionLabel(title: "Open Policies", symbol: "checkmark.shield")
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: helpActionWidth)
                    .buttonStyle(ElephantoSecondaryButtonStyle())
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel("Open Policies")
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .consistentControlBorder()
                    .quickHelp("Open the Elephanto website policies.")
                }
            }

            listGroup(title: "Support Diagnostics", systemImage: "stethoscope", color: RemindersSidebarItem.help.color) {
                preferenceRow("Diagnostic summary", subtitle: "Copy settings and recent technical outcomes. Private names and paths are excluded. Nothing is uploaded.",
                              icon: "doc.text", tint: blue, controlWidth: helpActionWidth) {
                    SupportDiagnosticsCopyButton(summary: { controller.supportDiagnostics.text }, report: { await controller.supportReport() })
                        .frame(width: helpActionWidth)
                }
            }

            listGroup(title: "About Elephanto", color: RemindersSidebarItem.help.color, icon: {
                Image(systemName: "info.circle")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 24, height: 24)
                    .overlay(NativeLayoutMarker("help-about-info-icon").allowsHitTesting(false))
            }) {
                preferenceRow("Version", icon: "app.badge", tint: blue) {
                    Text(updates.versionLabel)
                        .font(.callout)
                        .foregroundStyle(ElephantoSecondaryText())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .overlay(NativeLayoutMarker("help-version").allowsHitTesting(false))
                }
                listDivider
                preferenceRow("Automatic Updates",
                              subtitle: updates.isConfiguredForUpdates
                                ? "Automatically check for updates when Elephanto opens"
                                : updates.unconfiguredUpdateMessage,
                              icon: "arrow.triangle.2.circlepath", tint: .purple) {
                    KeyboardToggle("Automatic Updates", isOn: $automaticUpdatesEnabled)
                        .labelsHidden()
                        .toggleStyle(ElephantoLabeledSwitchStyle(accessibilityLabel: "Automatic Updates"))
                        .onChange(of: automaticUpdatesEnabled) { enabled in
                            playControlSound()
                            if enabled && updates.isConfiguredForUpdates { Task { await updates.check() } }
                        }
                        .disabled(!updates.isConfiguredForUpdates)
                }
                listDivider
                preferenceRow("Software updates", subtitle: updates.isConfiguredForUpdates
                                ? updates.checkStatusMessage : updates.unconfiguredUpdateMessage,
                              icon: "arrow.down.circle.fill", tint: blue, controlWidth: helpActionWidth) {
                    KeyboardButton {
                        playControlSound()
                        Task { await updates.checkAndPresent() }
                    } label: {
                        Group {
                            if colorScheme == .dark {
                                HelpActionLabel(title: updates.isBusy ? "Working…" : "Check Updates", symbol: "arrow.down.circle")
                            } else {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.circle")
                                    Text(updates.isBusy ? "Working…" : "Check Updates")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .customHoverHighlight()
                    .frame(width: helpActionWidth)
                    .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "help-check-updates-hover"))
                    .elephantoKeyboardFocusable()
                    .keyboardControlLabel(updates.isBusy ? "Working" : "Check Updates")
                    .controlSize(ElephantoControlMetrics.standardControlSize)
                    .consistentControlBorder()
                    .disabled(updates.isBusy || !updates.isConfiguredForUpdates)
                    .quickHelp(updates.isBusy ? (updates.checkStatusMessage ?? "Updating Elephanto.") : "Check for a newer Elephanto version.")
                }
                if updates.isBusy {
                    VStack(alignment: .leading, spacing: 8) {
                        if updates.status == .downloading,
                           let progress = updates.downloadProgress, let fraction = progress.fraction {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .accessibilityLabel("Update download")
                            Text(progress.label).font(.callout).monospacedDigit()
                        } else {
                            UpdateActivityStatus(title: updates.checkStatusMessage ?? "Preparing the update…")
                            if updates.status == .downloading, let progress = updates.downloadProgress {
                                Text(progress.label).font(.callout).monospacedDigit()
                            }
                        }
                        if updates.status != .checking {
                            Text("Elephanto will restart when the update is ready.")
                                .font(.callout).foregroundStyle(ElephantoSecondaryText())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
    }
}
