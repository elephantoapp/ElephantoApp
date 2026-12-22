import AppKit
import CryptoKit
import SwiftUI

enum ElephantoPolicy: String, CaseIterable, Codable, Identifiable {
    case eula, privacy, support
    var id: String { rawValue }
    var label: String {
        switch self {
        case .eula: return "App License (EULA)"
        case .privacy: return "Privacy Policy"
        case .support: return "Support Policy"
        }
    }
    var symbol: String {
        switch self {
        case .eula: return "doc.text"
        case .privacy: return "hand.raised.fill"
        case .support: return "lifepreserver"
        }
    }
}

struct ElephantoPolicyDocument: Codable, Equatable {
    struct Block: Codable, Equatable {
        let kind: String
        let text: String
        var linkedText: AttributedString {
            var value = AttributedString(text)
            if let email = value.range(of: "hello@elephantoapp.com") {
                value[email].link = URL(string: "mailto:hello@elephantoapp.com")
                value[email].inlinePresentationIntent = .stronglyEmphasized
            }
            return value
        }
    }
    let id: ElephantoPolicy
    let title: String
    let version: String
    let effectiveDate: String
    let sourcePath: String
    let sourceHTMLSHA256: String
    let textSHA256: String
    let blocks: [Block]

    // Contact details wrap naturally; long policy prose retains justification.
    func paragraphAlignment(at index: Int) -> NSTextAlignment {
        guard blocks.indices.contains(index), blocks[index].kind == "p" else { return .left }
        let heading = blocks[..<index].last(where: { $0.kind == "h2" })?.text
        return heading == "Contact" || heading?.hasSuffix("Contact Information") == true ? .left : .justified
    }

    var plainText: String { blocks.map(\.text).joined(separator: "\n\n") }
    var versionLabel: String { "Version \(version) · Effective November 12, 2026" }
    var isValid: Bool {
        version == "1.0" && effectiveDate == "2026-11-12"
            && sourcePath == (id == .support ? "/support-policy.html" : "/\(id.rawValue).html")
            && sourceHTMLSHA256.count == 64
            && blocks.count > 10 && blocks.first == Block(kind: "h1", text: title)
            && blocks.dropFirst().allSatisfy { ["h2", "p"].contains($0.kind) && !$0.text.isEmpty }
            && blocks[1].text == versionLabel
            && SHA256.hash(data: Data(plainText.utf8)).map { String(format: "%02x", $0) }.joined() == textSHA256
    }
}

enum ElephantoPolicies {
    private struct Payload: Decodable {
        let schemaVersion: Int
        let documents: [ElephantoPolicyDocument]
    }
    enum LoadingError: Error { case unavailable, invalid }

    // Cached, local and fail-closed. Reading a policy never needs the website.
    static let bundled: [ElephantoPolicy: ElephantoPolicyDocument] = {
        guard let url = Bundle.main.url(forResource: "ElephantoPolicies", withExtension: "json"),
              let data = try? Data(contentsOf: url), let documents = try? decode(data) else { return [:] }
        return documents
    }()

    static func decode(_ data: Data) throws -> [ElephantoPolicy: ElephantoPolicyDocument] {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.schemaVersion == 1, payload.documents.count == ElephantoPolicy.allCases.count,
              Set(payload.documents.map(\.id)) == Set(ElephantoPolicy.allCases),
              payload.documents.allSatisfy(\.isValid) else { throw LoadingError.invalid }
        return Dictionary(uniqueKeysWithValues: payload.documents.map { ($0.id, $0) })
    }
}

/// Local assent only. The old backup acknowledgement, viewing a policy, or a
/// reinstall is never interpreted as EULA acceptance or optional analytics consent.
enum ElephantoEULAAcceptance {
    static let receiptKey = "acceptedElephantoEULAReceipt"
    struct Receipt: Codable, Equatable {
        let version: String
        let contentSHA256: String
        let acceptedAt: Date
    }
    static func isAccepted(_ data: Data?, document: ElephantoPolicyDocument? = ElephantoPolicies.bundled[.eula]) -> Bool {
        guard let document, document.id == .eula, document.isValid,
              let data, let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return false }
        return receipt.version == document.version && receipt.contentSHA256 == document.textSHA256
            && receipt.acceptedAt.timeIntervalSince1970.isFinite && receipt.acceptedAt.timeIntervalSince1970 > 0
    }
}

struct ElephantoEULAReview {
    private(set) var reachedEnd = false
    var agrees = false
    mutating func didReachEnd(_ value: Bool) { reachedEnd = reachedEnd || value }
    var canAccept: Bool { reachedEnd && agrees }
    func receipt(document: ElephantoPolicyDocument?, now: Date = Date()) -> Data? {
        guard canAccept, let document, document.id == .eula, document.isValid else { return nil }
        let receipt = ElephantoEULAAcceptance.Receipt(version: document.version,
            contentSHA256: document.textSHA256, acceptedAt: now)
        guard let data = try? JSONEncoder().encode(receipt),
              ElephantoEULAAcceptance.isAccepted(data, document: document) else { return nil }
        return data
    }
}

/// TextKit supplies true paragraph justification while retaining selection and
/// the explicit contact link. Headings and controls keep their normal alignment.
private struct PolicyParagraph: NSViewRepresentable {
    let block: ElephantoPolicyDocument.Block
    let alignment: NSTextAlignment
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineSpacing = 3
        let value = NSMutableAttributedString(string: block.text, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor(ElephantoSecondaryText.color(for: colorScheme)),
            .paragraphStyle: paragraph
        ])
        let email = (block.text as NSString).range(of: "hello@elephantoapp.com")
        if email.location != NSNotFound {
            value.addAttributes([.link: URL(string: "mailto:hello@elephantoapp.com")!,
                                 .font: NSFont.systemFont(ofSize: 13, weight: .semibold)], range: email)
        }
        view.linkTextAttributes = [.foregroundColor: NSColor.systemBlue]
        if !view.attributedString().isEqual(to: value) { view.textStorage?.setAttributedString(value) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}

private struct PolicyText: View {
    let document: ElephantoPolicyDocument
    var reachedEnd: (Bool) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ElephantoVerticalScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(document.blocks.dropFirst(2).enumerated()), id: \.offset) { offset, block in
                    if block.kind == "h2" {
                        Text(block.text).font(.system(size: 14, weight: .semibold, design: .default)).padding(.top, 6)
                    } else {
                        PolicyParagraph(block: block, alignment: document.paragraphAlignment(at: offset + 2))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text("End of \(document.title)")
                    .font(.caption).foregroundStyle(ElephantoSecondaryText())
                AgreementScrollCompletionObserver(didChange: reachedEnd).frame(height: 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .elephantoBalancedGlass(radius: 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(ElephantoCardBorder.color(for: colorScheme), lineWidth: 1)
            .allowsHitTesting(false))
        .padding(.horizontal, 20).padding(.vertical, 4)
        .accessibilityIdentifier("policy-text")
    }
}

private struct PolicyHeading: View {
    let document: ElephantoPolicyDocument
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: document.id.symbol).font(.title2).foregroundStyle(.blue).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(document.id == .eula ? "\(document.title) (EULA)" : document.title)
                    .font(.system(size: 19, weight: .semibold, design: .default))
                Text(document.versionLabel).font(.system(size: 12, weight: .medium, design: .default))
                    .foregroundStyle(ElephantoSecondaryText())
            }
            Spacer()
        }.padding(.horizontal, 24).padding(.vertical, 18)
        .elephantoBalancedGlass(tint: .blue, surface: .band)
    }
}

@MainActor
private enum PolicyPDFExport {
    static func save(_ document: ElephantoPolicyDocument) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(document.title) v\(document.version).pdf"
        panel.title = "Save \(document.id.label)"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        try AgreementPDFRenderer.makePDF(text: document.plainText, title: document.title)
            .write(to: destination, options: .atomic)
    }
}

struct ElephantoPolicyReader: View {
    let policy: ElephantoPolicy
    let done: () -> Void
    @State private var saveError: String?
    var body: some View {
        VStack(spacing: 0) {
            if let document = ElephantoPolicies.bundled[policy] {
                PolicyHeading(document: document)
                PolicyText(document: document)
                HStack {
                    KeyboardButton("Save PDF", systemImage: "square.and.arrow.down") {
                        do { try PolicyPDFExport.save(document) } catch { saveError = error.localizedDescription }
                    }.buttonStyle(ElephantoSecondaryButtonStyle()).elephantoKeyboardFocusable()
                        .controlSize(.small).consistentControlBorder()
                    Spacer()
                    KeyboardButton("Done", systemImage: "checkmark", action: done)
                        .buttonStyle(ElephantoDialogActionStyle(prominent: true)).elephantoKeyboardFocusable()
                        .keyboardShortcut(.defaultAction).onExitCommand(perform: done)
                }.padding(.horizontal, 20).padding(.vertical, 14)
                .elephantoBalancedGlass()
            } else {
                Text("Policy unavailable").font(.title2.bold()).padding()
                Text("This copy of Elephanto is missing the complete policy document. Download a fresh copy from the Elephanto website.")
                    .foregroundStyle(ElephantoSecondaryText()).padding()
                KeyboardButton("Done", action: done).elephantoNativeControlGlass().elephantoKeyboardFocusable().keyboardShortcut(.cancelAction).padding()
            }
        }
        .frame(width: 720, height: 640)
        .environment(\.elephantoNativeModalHoverScope, true)
        .environment(\.elephantoNeutralDarkActions, true)
        .elephantoAlert("Unable to Save Policy", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        ), detail: saveError ?? "The PDF could not be saved.", badge: .failure)
    }
}

struct ElephantoEULAAcceptanceView: View {
    let accept: (Data) -> Void
    let decline: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var review = ElephantoEULAReview()
    @State private var policyToReview: ElephantoPolicy?
    @State private var saveError: String?
    var body: some View {
        VStack(spacing: 0) {
            if let document = ElephantoPolicies.bundled[.eula] {
                PolicyHeading(document: document)
                PolicyText(document: document) { review.didReachEnd($0) }
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        KeyboardButton("Save PDF", systemImage: "square.and.arrow.down") {
                            do { try PolicyPDFExport.save(document) } catch { saveError = error.localizedDescription }
                        }.customHoverHighlight()
                            .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "license-save-pdf-hover"))
                            .elephantoKeyboardFocusable().controlSize(.small).consistentControlBorder()
                        KeyboardButton("Privacy Policy", systemImage: ElephantoPolicy.privacy.symbol) { policyToReview = .privacy }
                            .customHoverHighlight()
                            .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "license-privacy-hover")).elephantoKeyboardFocusable()
                            .controlSize(.small).consistentControlBorder()
                        KeyboardButton("Support Policy", systemImage: ElephantoPolicy.support.symbol) { policyToReview = .support }
                            .customHoverHighlight()
                            .buttonStyle(ElephantoSecondaryButtonStyle(shinyHoverMarker: "license-support-hover")).elephantoKeyboardFocusable()
                            .controlSize(.small).consistentControlBorder()
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        KeyboardToggle("I agree to the Elephanto End User License Agreement, version \(document.version).", isOn: $review.agrees)
                            .toggleStyle(.checkbox).font(.system(size: 13, weight: .semibold))
                            .controlSize(.regular).fixedSize()
                            .elephantoKeyboardFocusable()
                            .accessibilityIdentifier("eula-consent")
                        Text("This accepts the license only. It does not opt you into analytics, marketing or payments.")
                            .font(.system(size: 12)).foregroundStyle(ElephantoSecondaryText())
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 24)
                            .overlay(NativeLayoutMarker("eula-consent-explanation").allowsHitTesting(false))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .elephantoBalancedGlass(radius: 9)
                    .background(Color.accentColor.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ElephantoCardBorder.color(for: colorScheme)).allowsHitTesting(false))
                    .overlay(NativeLayoutMarker("eula-consent-row").allowsHitTesting(false))
                    HStack {
                        KeyboardButton("Decline & Quit", systemImage: "xmark", action: decline)
                            .customHoverHighlight()
                            .buttonStyle(ElephantoDialogActionStyle(prominent: false, shinyHoverMarker: "license-decline-hover"))
                            .elephantoKeyboardFocusable().keyboardShortcut(.cancelAction)
                            .disabled(review.agrees)
                        Spacer()
                        if !review.reachedEnd {
                            Text("Scroll to the end to continue")
                                .font(.caption).foregroundStyle(ElephantoSecondaryText())
                        } else if !review.agrees {
                            Text("Check the box to continue")
                                .font(.caption).foregroundStyle(ElephantoSecondaryText())
                                .overlay(NativeLayoutMarker("eula-continue-hint").allowsHitTesting(false))
                        }
                        KeyboardButton("Accept & Continue", systemImage: "checkmark") {
                            guard let data = review.receipt(document: document) else { return }
                            accept(data)
                        }
                        .customHoverHighlight()
                        .buttonStyle(ElephantoDialogActionStyle(prominent: true, shinyHoverMarker: "license-accept-hover"))
                        .elephantoKeyboardFocusable().keyboardShortcut(.defaultAction).disabled(!review.canAccept)
                        .accessibilityIdentifier("accept-eula")
                    }
                }.padding(.horizontal, 20).padding(.vertical, 14)
                .elephantoBalancedGlass()
            } else {
                Text("License unavailable").font(.title2.bold()).padding()
                Text("The complete license could not be loaded. Download a fresh copy of Elephanto to review and accept it. No acceptance has been recorded.")
                    .foregroundStyle(ElephantoSecondaryText()).padding()
                KeyboardButton("Quit", action: decline).elephantoNativeControlGlass().elephantoKeyboardFocusable().keyboardShortcut(.cancelAction).padding()
            }
        }
        .frame(width: 760, height: 650)
        .environment(\.elephantoNativeModalHoverScope, true)
        .environment(\.elephantoNeutralDarkActions, true)
        .sheet(item: $policyToReview) { policy in
            ElephantoPolicyReader(policy: policy) { policyToReview = nil }
        }
        .accessibilityIdentifier("eula-acceptance")
        .elephantoAlert("Unable to Save Policy", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        ), detail: saveError ?? "The PDF could not be saved.", badge: .failure)
    }
}
