import os
import AppKit
import SwiftUI
import Combine
import CryptoKit
import Foundation
import Security
import Darwin

/// One stable native root preserves controls while the appearance changes.
/// Reparent only when switching appearance; Dark uses the original native backdrop.
final class ElephantoDialogSurface: NSView {
    let dialogContent: NSView
    private let darkSurface: NSView
    private var showingLight: Bool?
    var usesWhiteBackground: Bool { showingLight == true }

    init(content: NSView, darkSurface: NSView) {
        self.dialogContent = content
        self.darkSurface = darkSurface
        super.init(frame: content.frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.masksToBounds = true
        updateSurface()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }

    override func layout() {
        super.layout()
        updateSurface()
        darkSurface.frame = bounds
        dialogContent.frame = bounds
    }

    private func updateSurface() {
        let light = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        guard showingLight != light else { return }
        showingLight = light
        if light {
            if #available(macOS 26.0, *),
               let glass = darkSurface.subviews.first(where: { $0 is NSGlassEffectView }) as? NSGlassEffectView {
                glass.contentView = nil
            }
            dialogContent.removeFromSuperview()
            darkSurface.removeFromSuperview()
            layer?.backgroundColor = NSColor.white.cgColor
            addSubview(dialogContent)
        } else {
            // The Dark factory may already own this content. Removing it first
            // leaves NSGlassEffectView.contentView pointing at a detached view;
            // assigning that same object again does not reattach it. Let the
            // contentView setter reparent only when ownership actually changes.
            layer?.backgroundColor = NSColor.clear.cgColor
            darkSurface.frame = bounds
            addSubview(darkSurface)
            if #available(macOS 26.0, *),
               let glass = darkSurface.subviews.first(where: { $0 is NSGlassEffectView }) as? NSGlassEffectView {
                glass.contentView = dialogContent
            } else { darkSurface.addSubview(dialogContent) }
        }
        dialogContent.frame = bounds
    }
}

enum UpdateInstallationStage: String, CaseIterable, Sendable {
    case verifyingDownload, openingInstaller, checkingApplication, stagingApplication, preparingRestart
    var title: String {
        switch self {
        case .verifyingDownload: "Verifying the downloaded update…"
        case .openingInstaller: "Opening the verified installer…"
        case .checkingApplication: "Checking the app version and signature…"
        case .stagingApplication: "Preparing the new app…"
        case .preparingRestart: "Preparing to restart Elephanto…"
        }
    }
    func follows(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        return Self.allCases.firstIndex(of: self)! >= Self.allCases.firstIndex(of: previous)!
    }
}

struct UpdateDownloadProgress: Equatable, Sendable {
    let received: Int64
    let expected: Int64

    var fraction: Double? {
        guard expected > 0 else { return nil }
        return min(1, max(0, Double(received) / Double(expected)))
    }

    var label: String {
        let downloaded = ByteCountFormatter.string(fromByteCount: max(0, received), countStyle: .file)
        guard let fraction else { return "\(downloaded) downloaded" }
        let total = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
        return "\(Int(fraction * 100))% · \(downloaded) of \(total)"
    }
}

/// One request per loader. Bound the response before buffering, including
/// responses without Content-Length, and never retain HTTP error bodies.
final class UpdateFeedLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumBytes = 65_536
    private let configuration: URLSessionConfiguration
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var session: URLSession?
    private var started = false
    private var cancelled = false
    private var response: URLResponse?
    private var body = Data()

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration.copy() as? URLSessionConfiguration ?? configuration
        self.configuration.urlCache = nil
        self.configuration.timeoutIntervalForResource = min(configuration.timeoutIntervalForResource, 15)
    }

    private static func trusted(_ url: URL?, origin: URL? = nil) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && ["test.elephantoapp.com", "elephantoapp.com", "www.elephantoapp.com"].contains(url.host ?? "")
            && (origin == nil || url.host == origin?.host)
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard Self.trusted(request.url) else { throw URLError(.badURL) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else {
                    lock.unlock(); continuation.resume(throwing: CancellationError()); return
                }
                guard !started else {
                    lock.unlock(); continuation.resume(throwing: URLError(.badURL)); return
                }
                started = true
                self.continuation = continuation
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.dataTask(with: request)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.lock.withLock { self.cancelled = true }
            self.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard let continuation else { lock.unlock(); return }
        self.continuation = nil
        let session = session
        self.session = nil
        body = Data()
        response = nil
        lock.unlock()
        // Includes early HTTP rejection: stop receiving its body immediately.
        session?.invalidateAndCancel()
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard Self.trusted(request.url, origin: task.originalRequest?.url) else {
            finish(.failure(URLError(.badURL))); completionHandler(nil); return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, Self.trusted(http.url, origin: dataTask.originalRequest?.url) else {
            finish(.failure(URLError(.badServerResponse))); completionHandler(.cancel); return
        }
        // AppUpdateChecker owns the HTTP-specific message (including 401/403).
        guard http.statusCode == 200 else {
            finish(.success((Data(), response))); completionHandler(.cancel); return
        }
        do {
            try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard self.response == nil else { throw URLError(.badServerResponse) }
                guard response.expectedContentLength <= Int64(Self.maximumBytes) else { throw URLError(.dataLengthExceedsMaximum) }
                self.response = response
            }
            completionHandler(.allow)
        } catch { finish(.failure(error)); completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard response != nil else { throw URLError(.badServerResponse) }
                guard data.count <= Self.maximumBytes - body.count else { throw URLError(.dataLengthExceedsMaximum) }
                body.append(data)
            }
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        do {
            let result = try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard let response else { throw URLError(.badServerResponse) }
                return (body, response)
            }
            finish(.success(result))
        } catch { finish(.failure(error)) }
    }
}

enum UpdateDownloadPolicy {
    static let maximumBytes: Int64 = 300 * 1_024 * 1_024

    static func permitsAdvertisedSize(_ bytes: Int64?, maximum: Int64 = maximumBytes) -> Bool {
        bytes.map { $0 > 0 && $0 <= maximum } ?? true
    }
}

/// A data task lets us reject headers before accepting a body and bound every
/// disk write, including responses without Content-Length. URLSession owns no
/// additional complete download file or cached response.
final class UpdateDownloadObserver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let onProgress: @Sendable (UpdateDownloadProgress) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var cancelled = false
    private var started = false
    private let configuration: URLSessionConfiguration
    private let maximumBytes: Int64
    private let temporaryDirectory: URL
    private var output: FileHandle?
    private var outputURL: URL?
    private var response: URLResponse?
    private var received: Int64 = 0

    init(configuration: URLSessionConfiguration = .default,
         maximumBytes: Int64 = UpdateDownloadPolicy.maximumBytes,
         temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         onProgress: @escaping @Sendable (UpdateDownloadProgress) -> Void) {
        self.configuration = configuration.copy() as? URLSessionConfiguration ?? configuration
        self.configuration.urlCache = nil
        self.maximumBytes = maximumBytes
        self.temporaryDirectory = temporaryDirectory
        self.onProgress = onProgress
    }

    func download(for request: URLRequest, advertisedSize: Int64? = nil) async throws -> (URL, URLResponse) {
        guard maximumBytes > 0, UpdateDownloadPolicy.permitsAdvertisedSize(advertisedSize, maximum: maximumBytes),
              let url = request.url, AppRelease.isTrustedDownloadURL(url) else {
            throw UpdateInstaller.Error.invalidDownload
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard !started else {
                    lock.unlock()
                    continuation.resume(throwing: UpdateInstaller.Error.invalidDownload)
                    return
                }
                started = true
                self.continuation = continuation
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.dataTask(with: request)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: { self.cancel() }
    }

    private func cancel() {
        lock.withLock { cancelled = true }
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        guard let continuation else { lock.unlock(); return }
        self.continuation = nil
        let session = session
        self.session = nil
        task = nil
        try? output?.close()
        output = nil
        if case .failure = result, let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        outputURL = nil
        lock.unlock()
        switch result {
        case .success: session?.finishTasksAndInvalidate()
        case .failure: session?.invalidateAndCancel()
        }
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, let origin = task.originalRequest?.url,
              url.host == origin.host, AppRelease.isTrustedDownloadURL(url) else {
            finish(.failure(UpdateInstaller.Error.invalidDownload))
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard self.response == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let url = http.url, let origin = dataTask.originalRequest?.url,
                      url.host == origin.host, AppRelease.isTrustedDownloadURL(url) else {
                    throw UpdateInstaller.Error.invalidDownload
                }
                guard response.expectedContentLength <= maximumBytes else { throw UpdateInstaller.Error.downloadTooLarge }
                let saved = temporaryDirectory.appendingPathComponent("ElephantoDownload-" + UUID().uuidString + ".dmg")
                let descriptor = open(saved.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                outputURL = saved
                output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                self.response = response
            }
            completionHandler(.allow)
        } catch {
            finish(.failure(error))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            let progress = try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard let output, let response else { throw URLError(.badServerResponse) }
                // Check before writing and subtract instead of adding to avoid overflow.
                guard Int64(data.count) <= maximumBytes - received else { throw UpdateInstaller.Error.downloadTooLarge }
                try output.write(contentsOf: data)
                received += Int64(data.count)
                return UpdateDownloadProgress(received: received, expected: response.expectedContentLength)
            }
            onProgress(progress)
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        do {
            let result = try lock.withLock {
                guard continuation != nil, !cancelled else { throw CancellationError() }
                guard let outputURL, let response, received > 0, received <= maximumBytes else {
                    throw UpdateInstaller.Error.invalidDownload
                }
                try output?.close()
                output = nil
                return (outputURL, response)
            }
            finish(.success(result))
        } catch { finish(.failure(error)) }
    }
}


struct AppRelease: Decodable, Sendable {
    let version: String
    let build: String
    let downloadURL: URL
    let sha256: String
    var fileSizeBytes: Int64? = nil
    var signedEnvelope: Data? = nil

    var identifier: String { "\(version)|\(build)" }

    /// The signed download URL binds the public beta label to this exact artifact.
    /// Internal build/sequence values remain exclusively update-ordering metadata.
    var publicVersion: String {
        let filename = downloadURL.lastPathComponent
        let prefix = "Elephanto-\(version)-beta."
        guard filename.hasPrefix(prefix), filename.hasSuffix(".dmg") else { return version }
        let iteration = filename.dropFirst(prefix.count).dropLast(4)
        guard iteration.first != "0", !iteration.isEmpty,
              iteration.allSatisfy({ $0.isASCII && $0.isNumber }),
              UInt64(iteration) != nil else { return version }
        return "\(version)-beta.\(iteration)"
    }

    var versionLabel: String { "Version \(publicVersion)" }
    var availableDescription: String { "\(versionLabel) is available." }
    var completedDescription: String { "Elephanto was updated to \(versionLabel)." }


    func isNewer(than version: String, build: String) throws -> Bool {
        func components(_ value: String) throws -> [Int] {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.count <= 4,
                  parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
                  parts.allSatisfy({ Int($0) != nil }) else { throw URLError(.cannotParseResponse) }
            return parts.compactMap { Int($0) }
        }
        let remote = try components(self.version)
        let local = try components(version)
        let remoteBuild = try components(self.build)
        let localBuild = try components(build)
        for index in 0..<max(remote.count, local.count) {
            let a = index < remote.count ? remote[index] : 0
            let b = index < local.count ? local[index] : 0
            if a != b { return a > b }
        }
        for index in 0..<max(remoteBuild.count, localBuild.count) {
            let a = index < remoteBuild.count ? remoteBuild[index] : 0
            let b = index < localBuild.count ? localBuild[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    var hasTrustedDownloadURL: Bool {
        Self.isTrustedDownloadURL(downloadURL)
    }

    var hasValidDownloadSize: Bool { UpdateDownloadPolicy.permitsAdvertisedSize(fileSizeBytes) }

    var hasValidChecksum: Bool {
        sha256.utf8.count == 64 && sha256.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    static func isTrustedDownloadURL(_ url: URL) -> Bool {
        url.scheme == "https" &&
        [
            "test.elephantoapp.com",
            "elephantoapp.com",
            "www.elephantoapp.com"
        ].contains(url.host ?? "") &&
        url.user == nil && url.password == nil &&
        (url.port == nil || url.port == 443) &&
        url.pathExtension.lowercased() == "dmg"
    }
}

extension AppRelease {
    init(authorized: AuthorizedUpdate) {
        let m = authorized.manifest
        self.init(version: m.version, build: m.build, downloadURL: m.downloadURL,
                  sha256: m.sha256, fileSizeBytes: m.fileSizeBytes, signedEnvelope: authorized.envelope)
    }

    func authenticate(policy: UpdateTrustPolicy, minimumSequence: UInt64? = nil,
                      now: Date = Date()) throws -> AuthorizedUpdate {
        guard let signedEnvelope else { throw UpdateAuthenticationError.invalidSignature }
        let authorized = try UpdateAuthorization.verify(signedEnvelope, policy: policy,
            minimumSequence: minimumSequence, now: now)
        let m = authorized.manifest
        guard m.version == version, m.build == build, m.downloadURL == downloadURL,
              m.sha256 == sha256, m.fileSizeBytes == fileSizeBytes else {
            throw UpdateAuthenticationError.invalidManifest
        }
        return authorized
    }
}

@MainActor
final class AppUpdateChecker: ObservableObject {
    static let shared = AppUpdateChecker()
    static let ignoredReleaseKey = "ignoredAvailableUpdateRelease"

    enum Status {
        case unchecked, checking, current, available, downloading, installing, unavailable
    }

    @Published private(set) var status: Status = .unchecked
    @Published private(set) var downloadProgress: UpdateDownloadProgress?
    @Published private(set) var installationStage: UpdateInstallationStage?
    private var installationID: UUID?
    @Published private(set) var release: AppRelease?
    @Published private(set) var checkErrorMessage: String?
    @Published private(set) var isAheadOfUpdateChannel = false
    @Published private(set) var ignoredReleaseIdentifier: String
    private let defaults: UserDefaults
    private let updateTrust: UpdateTrustPolicy?
    private let fetchUpdate: (URLRequest) async throws -> (Data, URLResponse)
    let version: String
    let build: String
    var versionLabel: String {
        Self.applicationVersionLabel(version: version, build: build,
            label: Bundle.main.object(forInfoDictionaryKey: "ElephantoReleaseLabel") as? String,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            developmentVersion: Bundle.main.object(forInfoDictionaryKey: "ElephantoDevelopmentVersion") as? String)
    }
    static func applicationVersionLabel(version: String, build: String, label: String?, bundleIdentifier: String?, developmentVersion: String? = nil) -> String {
        let context: String?
        if bundleIdentifier == "com.harishchandu.elephanto.debug" { context = "Development" }
        else if bundleIdentifier?.hasPrefix("com.harishchandu.elephanto.qa.") == true { context = "QA" }
        else { context = nil }
        if let context {
            if let developmentVersion, developmentVersion.range(of: #"^[1-9][0-9]*\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)-beta\.[1-9][0-9]*$"#, options: .regularExpression) != nil {
                return "\(context) · \(developmentVersion)"
            }
            // Missing/malformed working-target metadata must still expose the
            // true baseline numbers, rather than hide all version information.
            return "\(context) · \(version)"
        }
        return releaseVersionLabel(version: version, build: build, label: label)
    }
    static func releaseVersionLabel(version: String, build: String, label: String?) -> String {
        // Only source-validated package metadata may supply a beta/production label.
        if let label, version.range(of: #"^[1-9][0-9]*\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"#, options: .regularExpression) != nil,
           label == version || (label.hasPrefix(version + "-beta.") && label.dropFirst((version + "-beta.").count).range(of: #"^[1-9][0-9]*$"#, options: .regularExpression) != nil) {
            return "Version \(label)"
        }
        return "Version \(version)"
    }
    static func completedUpdateMessage(versionLabel: String) -> String {
        "Elephanto was updated to \(versionLabel)."
    }
    var isBusy: Bool { [.checking, .downloading, .installing].contains(status) }
    var isConfiguredForUpdates: Bool {
        updateTrust != nil || (try? UpdateTrustPolicy.load()) != nil
    }
    var unconfiguredUpdateMessage: String {
        "Updates are unavailable in this Development build. Install an official signed release to check for updates."
    }
    var hasIgnoredAvailableUpdate: Bool {
        guard status == .available, let release else { return false }
        return Self.isIgnored(release, ignoredIdentifier: ignoredReleaseIdentifier)
    }
    var ignoredUpdateHelp: String {
        guard let release, hasIgnoredAvailableUpdate else { return "Download ignored update" }
        return "Download \(release.versionLabel)"
    }

    init(defaults: UserDefaults = .standard,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown",
         build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown",
         updateTrust: UpdateTrustPolicy? = nil,
         fetchUpdate: @escaping (URLRequest) async throws -> (Data, URLResponse) = {
             try await UpdateFeedLoader().fetch($0)
         }) {
        self.defaults = defaults
        self.updateTrust = updateTrust
        self.version = version
        self.build = build
        self.fetchUpdate = fetchUpdate
        ignoredReleaseIdentifier = defaults.string(forKey: Self.ignoredReleaseKey) ?? ""
    }

    var checkStatusMessage: String? {
        switch status {
        case .unchecked: return nil
        case .checking: return "Checking for updates…"
        case .current: return isAheadOfUpdateChannel
            ? "Your installed version is newer than this update channel."
            : "This version is up to date."
        case .available:
            guard let release else { return nil }
            return release.availableDescription
        case .downloading: return "Downloading the update…"
        case .installing: return installationStage?.title ?? "Verifying and preparing the update…"
        case .unavailable: return checkErrorMessage
        }
    }

    static func isIgnored(_ release: AppRelease, ignoredIdentifier: String) -> Bool {
        release.identifier == ignoredIdentifier
    }

    func ignore(_ release: AppRelease) {
        ignoredReleaseIdentifier = release.identifier
        defaults.set(release.identifier, forKey: Self.ignoredReleaseKey)
    }

    private func clearIgnoredRelease() {
        guard !ignoredReleaseIdentifier.isEmpty else { return }
        ignoredReleaseIdentifier = ""
        defaults.removeObject(forKey: Self.ignoredReleaseKey)
    }

    static func availableUpdateMessage(for release: AppRelease) -> String {
        "\(release.availableDescription) Click Restart and Update to close Elephanto, install the update, and open the latest version."
    }

    static func centeredDialogOrigin(dialogSize: NSSize, in hostFrame: NSRect) -> NSPoint {
        NSPoint(
            x: hostFrame.midX - dialogSize.width / 2,
            y: hostFrame.midY - dialogSize.height / 2
        )
    }

    /// Centers update dialogs inside the detail canvas, beginning at the sidebar divider.
    static func updateDialogHostFrame(in windowFrame: NSRect) -> NSRect {
        let sidebarWidth = ElephantoSidebarLayout.width
        guard windowFrame.width > sidebarWidth else { return windowFrame }
        return NSRect(
            x: windowFrame.minX + sidebarWidth,
            y: windowFrame.minY,
            width: windowFrame.width - sidebarWidth,
            height: windowFrame.height
        )
    }

    /// Returns the visible app window behind a dialog. A just-dismissed NSPanel
    /// can remain `keyWindow` briefly and must never become the next dialog's host.
    @MainActor
    static func visibleDialogHostWindow() -> NSWindow? {
        visibleDialogHostWindow(
            keyWindow: NSApp.keyWindow,
            mainWindow: NSApp.mainWindow,
            windows: NSApp.windows
        )
    }

    @MainActor
    static func visibleDialogHostWindow(
        keyWindow: NSWindow?,
        mainWindow: NSWindow?,
        windows: [NSWindow]
    ) -> NSWindow? {
        ([keyWindow, mainWindow].compactMap { $0 } + windows).first {
            $0.isVisible && !($0 is NSPanel)
        }
    }

    static let currentVersionDialogStyleMask: NSWindow.StyleMask = [
        .titled,
        .closable,
        .fullSizeContentView
    ]
    static let currentVersionDialogIconSize: CGFloat = 58

    /// Resolve the icon from the bundle resource before consulting the
    /// process-global AppKit icon cache, which can be empty after a clean build.
    static func applicationIcon(bundle: Bundle = .main) -> NSImage {
        if let iconName = (bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String) {
            let resourceName = (iconName as NSString).deletingPathExtension
            let resourceExtension = (iconName as NSString).pathExtension.isEmpty
                ? "icns"
                : (iconName as NSString).pathExtension
            if let iconURL = bundle.url(forResource: resourceName, withExtension: resourceExtension),
               let icon = NSImage(contentsOf: iconURL),
               icon.isValid {
                return icon
            }
        }
        return NSWorkspace.shared.icon(forFile: bundle.bundleURL.path)
    }

    static func configureCurrentVersionDialogPanel(_ panel: NSPanel) {
        panel.title = "Elephanto"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.standardWindowButton(.closeButton)?.isHidden = false
        panel.standardWindowButton(.closeButton)?.isEnabled = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = false
        panel.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        panel.standardWindowButton(.zoomButton)?.isHidden = false
        panel.standardWindowButton(.zoomButton)?.isEnabled = false
    }

    /// Light alerts use opaque white; Dark keeps the existing native glass hierarchy.
    static func dialogSurface(content: NSView) -> NSView {
        content.identifier = NSUserInterfaceItemIdentifier("elephanto-dialog-content")
        content.autoresizingMask = [.width, .height]
        return ElephantoDialogSurface(content: content, darkSurface: darkDialogSurface(content: content))
    }

    private static func darkDialogSurface(content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: content.frame)
            glass.style = .regular
            glass.cornerRadius = 20
            glass.contentView = content
            glass.autoresizingMask = [.width, .height]
            // Glass samples within its window. Supply a native behind-window backdrop
            // so a separate alert panel can frost the app page beneath it too.
            let backdrop = NSVisualEffectView(frame: content.frame)
            backdrop.material = .underWindowBackground
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            backdrop.wantsLayer = true
            backdrop.layer?.cornerRadius = 20
            backdrop.layer?.masksToBounds = true
            backdrop.addSubview(glass)
            return backdrop
        }
        let material = NSVisualEffectView(frame: content.frame)
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 20
        material.layer?.masksToBounds = true
        material.addSubview(content)
        return material
    }

    static func dialogContent(in surface: NSView) -> NSView {
        if let surface = surface as? ElephantoDialogSurface { return surface.dialogContent }
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView,
           let content = glass.contentView { return content }
        if #available(macOS 26.0, *), let glass = surface.subviews.first(where: { $0 is NSGlassEffectView }) as? NSGlassEffectView,
           let content = glass.contentView { return content }
        return surface.subviews.first { $0.identifier?.rawValue == "elephanto-dialog-content" } ?? surface
    }

    static func installDialogContent(_ content: NSView, in panel: NSPanel) {
        // The layout already reserves room for the traffic lights. With full-size
        // content, adding another titlebar height would leave excess blank space.
        panel.setFrame(NSRect(origin: panel.frame.origin, size: content.bounds.size), display: false)
        panel.contentView = content
    }

    static func configureDialogKeyboard(_ panel: NSPanel, content: NSView, defaultPrimary: Bool = true) {
        (panel as? ActionDialogPanel)?.prepareKeyboardFocus(openingEvent: NSApp.currentEvent)
        let buttons = dialogButtons(in: content)
        let chosen = defaultPrimary ? buttons.first(where: { $0.identifier?.rawValue == "update-dialog-primary" || $0.identifier?.rawValue == "current-version-dialog-ok" })
            : buttons.first(where: { ($0 as? CompactDialogButton)?.isDefaultAction == true })
        panel.defaultButtonCell = chosen?.cell as? NSButtonCell
        panel.initialFirstResponder = chosen
        panel.autorecalculatesKeyViewLoop = false
        for index in buttons.indices { buttons[index].nextKeyView = buttons[(index + 1) % buttons.count] }
        panel.makeFirstResponder(chosen)
    }

    static func dialogButtons(in surface: NSView) -> [NSButton] {
        dialogContent(in: surface).subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
    }

    static func currentVersionDialogContent(versionLabel: String, icon: NSImage?,
                                           installedAheadOfChannel: Bool = false) -> NSView {
        let content = updateActionDialogContent(
            title: installedAheadOfChannel ? "Your installed version is newer" : "No updates available",
            detail: installedAheadOfChannel
                ? "\(versionLabel) is newer than the version currently listed on this update channel. No update is needed."
                : "\(versionLabel) is the latest version on this update channel.",
            primaryButtonTitle: "OK", compact: true,
            details: installedAheadOfChannel ? .init(badge: .information) : .success, icon: icon)
        dialogButtons(in: content).first?.identifier = NSUserInterfaceItemIdentifier("current-version-dialog-ok")
        return content
    }

    func check() async {
        guard !isBusy else { return }
        guard !DevelopmentSchedules.enabled || isConfiguredForUpdates else {
            release = nil
            checkErrorMessage = unconfiguredUpdateMessage
            status = .unavailable
            return
        }
        status = .checking
        release = nil
        checkErrorMessage = nil
        isAheadOfUpdateChannel = false
        do {
            let channel = updateTrust?.channel ?? (Bundle.main.object(forInfoDictionaryKey: "ElephantoUpdateChannel") as? String)
            let url = UpdateTrustPolicy.manifestURL(channel: channel ?? "test")
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let (data, response) = try await fetchUpdate(request)
            if let response = response as? HTTPURLResponse,
               [401, 403].contains(response.statusCode) {
                checkErrorMessage = "The update server denied access (HTTP \(response.statusCode)). The update-site access rule must allow this network before updates can be checked."
                throw URLError(.noPermissionsToReadFile)
            }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.url?.scheme == "https", response.url?.host == url.host,
                  data.count <= UpdateFeedLoader.maximumBytes else { throw URLError(.badServerResponse) }
            let policy = try updateTrust ?? UpdateTrustPolicy.load()
            let highest = UInt64(defaults.string(forKey: policy.sequencePreferenceKey) ?? "") ?? policy.currentSequence
            let trustedTime = max(Date().timeIntervalSince1970, defaults.double(forKey: policy.timePreferenceKey))
            let authorized: AuthorizedUpdate
            do {
                authorized = try UpdateAuthorization.verify(data, policy: policy,
                    minimumSequence: highest, now: Date(timeIntervalSince1970: trustedTime))
            } catch UpdateAuthenticationError.replay
                where highest <= policy.currentSequence && UInt64(build) == policy.currentSequence {
                // A manual install can precede feed publication. Authenticate the
                // older metadata for this informational result only; never expose
                // it as an installable release or lower either trusted floor.
                let inspectionPolicy = UpdateTrustPolicy(appIdentifier: policy.appIdentifier,
                    channel: policy.channel, publicKeys: policy.publicKeys,
                    teamIdentifier: policy.teamIdentifier, currentSequence: 0)
                let older = try UpdateAuthorization.verify(data, policy: inspectionPolicy,
                    now: Date(timeIntervalSince1970: trustedTime))
                guard older.manifest.sequence < policy.currentSequence,
                      try !AppRelease(authorized: older).isNewer(than: version, build: build) else {
                    throw UpdateAuthenticationError.replay
                }
                defaults.set(String(policy.currentSequence), forKey: policy.sequencePreferenceKey)
                defaults.set(trustedTime, forKey: policy.timePreferenceKey)
                isAheadOfUpdateChannel = true
                status = .current
                clearIgnoredRelease()
                return
            }
            let latest = AppRelease(authorized: authorized)
            guard latest.hasTrustedDownloadURL, latest.hasValidChecksum, latest.hasValidDownloadSize else { throw URLError(.badURL) }
            let newer = try latest.isNewer(than: version, build: build)
            defaults.set(String(authorized.manifest.sequence), forKey: policy.sequencePreferenceKey)
            defaults.set(trustedTime, forKey: policy.timePreferenceKey)
            release = latest
            status = newer ? .available : .current
            if !newer { clearIgnoredRelease() }
        } catch {
            if checkErrorMessage == nil {
                checkErrorMessage = "Could not check for updates. \(error.localizedDescription) Try Check Updates again."
            }
            status = .unavailable
        }
    }

    #if ELEPHANTO_DEV_UPDATE_PREVIEW
    // Uses the production dialog without entering the updater or writing Ignore state.
    func presentDevelopmentUpdatePreview() {
        guard DevelopmentSchedules.enabled, !isBusy else { return }
        _ = UpdateActionDialog.present(
            title: "Update available",
            detail: "Dev preview only. Ignore and Restart and Update close this preview without changing anything.",
            primaryButtonTitle: "Restart and Update",
            secondaryButtonTitle: "Ignore",
            details: .init(badge: .update),
            icon: Self.applicationIcon(),
            donationAction: {
                guard let url = URL(string: ElephantoHelpLinks.donate) else { return }
                NSWorkspace.shared.open(url)
            }
        )
    }
    #endif

    func checkAndPresent(onlyWhenUpdateAvailable: Bool = false) async {
        guard !isBusy else { return }
        await check()
        if onlyWhenUpdateAvailable, status != .available { return }
        if onlyWhenUpdateAvailable, hasIgnoredAvailableUpdate { return }
        switch status {
        case .available:
            guard let release else { return }
            await presentAvailableUpdate(release, playsSelectionSound: onlyWhenUpdateAvailable)
        case .current:
            // The initiating menu or KeyboardButton already played its activation cue.
            CurrentVersionDialog.present(
                versionLabel: versionLabel,
                icon: Self.applicationIcon(),
                installedAheadOfChannel: isAheadOfUpdateChannel
            )
        default:
            _ = UpdateActionDialog.present(
                title: "Unable to check for updates",
                detail: checkErrorMessage ?? "The update service may be unavailable. Check your internet connection and try again later.",
                primaryButtonTitle: "OK",
                details: .init(badge: .failure),
                icon: Self.applicationIcon()
            )
        }
    }

    func presentIgnoredUpdate() async {
        guard status == .available, let release, hasIgnoredAvailableUpdate else {
            await checkAndPresent()
            return
        }
        await presentAvailableUpdate(release)
    }

    private func presentAvailableUpdate(_ release: AppRelease, playsSelectionSound: Bool = true) async {
        if playsSelectionSound { ElephantoSoundPlayer.playSelected() }
        let shouldInstall = UpdateActionDialog.present(
            title: "Update available",
            detail: Self.availableUpdateMessage(for: release),
            primaryButtonTitle: "Restart and Update",
            secondaryButtonTitle: "Ignore",
            details: .init(badge: .update),
            icon: Self.applicationIcon(),
            donationAction: {
                guard let url = URL(string: ElephantoHelpLinks.donate) else { return }
                NSWorkspace.shared.open(url)
            }
        )
        guard shouldInstall else {
            ignore(release)
            return
        }
        await downloadInstallAndRestart(release)
    }

    func presentPendingInstallationResult() {
        guard let result = UserDefaults.standard.string(forKey: UpdateInstaller.pendingResultKey) else { return }
        UserDefaults.standard.removeObject(forKey: UpdateInstaller.pendingResultKey)
        if result.hasPrefix("success:") {
            _ = UpdateActionDialog.present(
                title: "Elephanto was updated",
                // The previous app owns the helper and may have written legacy Build wording.
                // Format from this newly installed app instead of replaying that old copy.
                detail: Self.completedUpdateMessage(versionLabel: versionLabel),
                primaryButtonTitle: "OK",
                compact: true,
                details: .success,
                playsSelectionSoundOnPrimaryAction: true,
                icon: Self.applicationIcon()
            )
        } else {
            _ = UpdateActionDialog.present(
                title: "The update could not be installed",
                detail: String(result.dropFirst("failure:".count)),
                primaryButtonTitle: "OK",
                details: .init(badge: .failure),
                icon: Self.applicationIcon()
            )
        }
    }

    private func downloadInstallAndRestart(_ release: AppRelease) async {
        do {
            guard UpdateInstaller.isInstalledApplication(Bundle.main.bundleURL) else {
                throw UpdateInstaller.Error.appNotInstalled
            }
            try UpdateInstaller.checkReplacementAccess(to: Bundle.main.bundleURL)
            status = .downloading
            downloadProgress = .init(received: 0, expected: release.fileSizeBytes ?? 0)
            defer { downloadProgress = nil }
            let request = URLRequest(
                url: release.downloadURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 180
            )
            let observer = UpdateDownloadObserver { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.status == .downloading else { return }
                    self.downloadProgress = progress
                }
            }
            let (temporaryURL, response) = try await observer.download(for: request, advertisedSize: release.fileSizeBytes)
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  let finalURL = response.url, finalURL.host == release.downloadURL.host,
                  AppRelease.isTrustedDownloadURL(finalURL) else {
                throw UpdateInstaller.Error.invalidDownload
            }
            status = .installing
            let installationID = UUID()
            self.installationID = installationID
            installationStage = .verifyingDownload
            defer { self.installationID = nil }
            let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.elephanto.app"
            let allowsAdHocTestUpdates = Bundle.main.object(
                forInfoDictionaryKey: "ElephantoAllowsAdHocTestUpdates"
            ) as? Bool ?? false
            let stagedApp = try await Task.detached {
                try UpdateInstaller.prepare(
                    downloadedDMG: temporaryURL,
                    release: release,
                    expectedBundleIdentifier: bundleIdentifier,
                    allowsAdHocTestUpdates: allowsAdHocTestUpdates,
                    progress: { [weak self] stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.status == .installing, self.installationID == installationID else { return }
                            if stage.follows(self.installationStage) { self.installationStage = stage }
                        }
                    }
                )
            }.value
            installationStage = .preparingRestart
            try UpdateInstaller.startReplacementHelper(stagedApp: stagedApp, release: release)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                NSApp.terminate(nil)
            }
        } catch {
            installationStage = nil
            status = .available
            _ = UpdateActionDialog.present(
                title: "The update could not be installed",
                detail: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                primaryButtonTitle: "OK",
                details: .init(badge: .failure),
                icon: Self.applicationIcon()
            )
        }
    }

    static func updateActionDialogContent(
        title: String, detail: String, primaryButtonTitle: String,
        secondaryButtonTitle: String? = nil, thirdButtonTitle: String? = nil,
        compact: Bool = false, destructive: Bool = false, secondaryDestructive: Bool = false,
        details: ElephantoAlertDetails? = nil, defaultPrimary: Bool = true, icon: NSImage?,
        showsDonateAction: Bool = false
    ) -> NSView {
        if let outcome = details?.manualBackupOutcome, thirdButtonTitle == nil, !destructive, !secondaryDestructive {
            return manualBackupOutcomeDialogContent(outcome: outcome, primaryButtonTitle: primaryButtonTitle,
                secondaryButtonTitle: secondaryButtonTitle, defaultPrimary: defaultPrimary, icon: icon, badge: details?.badge)
        }
        let titles = [primaryButtonTitle, secondaryButtonTitle, thirdButtonTitle].compactMap { $0 }
        let buttonIDs = ["update-dialog-primary", "update-dialog-secondary", "update-dialog-third"]
        let donationTitle = "Donate Us"
        let donationWidth = showsDonateAction ? CompactDialogButton.width(for: donationTitle, font: .systemFont(ofSize: 12))
            + CompactDialogButton.symbolSpacing : 0
        let donationSpace = showsDonateAction ? donationWidth + 12 : 0
        let width = max(compact ? 380 : 400,
            titles.enumerated().reduce(CGFloat(0)) { total, item in
                total + CompactDialogButton.width(for: item.element, font: .systemFont(ofSize: 12))
                    + (details?.buttonSymbols[buttonIDs[item.offset]] == nil ? 0 : CompactDialogButton.symbolSpacing)
            } + CGFloat(max(0, titles.count - 1)) * 12 + 40 + donationSpace)
        let bodyWidth = width - 40, iconSize: CGFloat = 58, textX: CGFloat = 74
        let textWidth = bodyWidth - textX
        let headingHeight = max(19, measuredDialogTextHeight(title, font: .systemFont(ofSize: 14, weight: .semibold), width: textWidth) + 2)
        let messageHeight = max(17, measuredDialogTextHeight(detail, font: .systemFont(ofSize: 12), width: textWidth) + 2)
        let badge = details?.badge ?? (destructive || secondaryDestructive ? .warning : .information)
        var bodyHeight = max(iconSize + 8, headingHeight + 6 + messageHeight)
        let body = ElephantoFlippedAlertView(frame: .init(x: 0, y: 0, width: bodyWidth, height: bodyHeight))
        let iconView = NSImageView(image: applicationIcon())
        iconView.identifier = .init("alert-app-icon")
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.frame = .init(x: 0, y: 0, width: iconSize, height: iconSize)
        body.addSubview(iconView)
        do {
            let badgeView = ElephantoAlertBadgeView(badge, drawsSuccess: details?.drawsSuccessBadge != false)
            let origin: CGFloat = badge.isStatus ? 40 : 42
            badgeView.frame = .init(x: origin, y: origin, width: 24, height: 24)
            body.addSubview(badgeView)
        }
        func label(_ value: String, font: NSFont, id: String, frame: NSRect, secondary: Bool = false) -> NSTextField {
            let label = NSTextField(wrappingLabelWithString: value)
            label.font = font; label.textColor = secondary ? ElephantoAlertPalette.secondary : ElephantoAlertPalette.primary
            label.alignment = .left; label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping; label.cell?.wraps = true
            label.cell?.isScrollable = false; label.cell?.usesSingleLineMode = false
            label.preferredMaxLayoutWidth = frame.width; label.frame = frame; label.identifier = .init(id)
            body.addSubview(label); return label
        }
        _ = label(title, font: .systemFont(ofSize: 14, weight: .semibold), id: "alert-heading",
            frame: .init(x: textX, y: 0, width: textWidth, height: headingHeight))
        _ = label(detail, font: .systemFont(ofSize: 12), id: "alert-message",
            frame: .init(x: textX, y: headingHeight + 6, width: textWidth, height: messageHeight), secondary: true)
        if let details, !details.chips.isEmpty {
            var x = textX, y = headingHeight + 6 + messageHeight + 12
            var rowHeight: CGFloat = 0
            for (index, title) in details.chips.enumerated() {
                let w = min(bodyWidth - textX, ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width) + 16)
                let h = max(22, measuredDialogTextHeight(title, font: .systemFont(ofSize: 11), width: w - 12) + 4)
                if x + w > bodyWidth { x = textX; y += rowHeight + 4; rowHeight = 0 }
                let box = NSBox(frame: .init(x: x, y: y, width: w, height: h))
                box.boxType = .custom; box.cornerRadius = 5; box.borderWidth = 0
                box.fillColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)
                body.addSubview(box)
                _ = label(title, font: .systemFont(ofSize: 11), id: "alert-chip-\(index)",
                    frame: .init(x: x + 6, y: y + 2, width: w - 12, height: h - 4))
                x += w + 7; rowHeight = max(rowHeight, h)
            }
            bodyHeight = max(bodyHeight, y + rowHeight)
        }
        if let details, !details.rows.isEmpty {
            let start = bodyHeight + 20
            var y = start
            let titleHeights = details.rows.map { measuredDialogTextHeight($0.title,
                font: .systemFont(ofSize: 13, weight: .semibold), width: bodyWidth - 60) + 2 }
            let detailHeights = details.rows.map { measuredDialogTextHeight($0.detail,
                font: .systemFont(ofSize: 13), width: bodyWidth - 60) + 2 }
            let heights = details.rows.indices.map { max(54, 11 + titleHeights[$0] + 4 + detailHeights[$0] + 11) }
            let box = NSBox(frame: .init(x: 0, y: start, width: bodyWidth, height: heights.reduce(0,+)))
            box.boxType = .custom; box.cornerRadius = 8; box.borderWidth = 1
            box.borderColor = .separatorColor; box.fillColor = .controlBackgroundColor
            body.addSubview(box)
            for (index, row) in details.rows.enumerated() {
                let glyph = NSImageView(image: NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil) ?? NSImage())
                glyph.contentTintColor = index == 0 ? .systemOrange : .systemGreen
                glyph.frame = .init(x: 16, y: y + 14, width: 16, height: 16); body.addSubview(glyph)
                _ = label(row.title, font: .systemFont(ofSize: 13, weight: .semibold), id: "alert-row-\(index)-title",
                    frame: .init(x: 46, y: y + 11, width: bodyWidth - 60, height: titleHeights[index]))
                _ = label(row.detail, font: .systemFont(ofSize: 13), id: "alert-row-\(index)-detail",
                    frame: .init(x: 46, y: y + 11 + titleHeights[index] + 4, width: bodyWidth - 60, height: detailHeights[index]), secondary: true)
                y += heights[index]
                if index < details.rows.count - 1 {
                    let divider = NSBox(frame: .init(x: 1, y: y, width: bodyWidth - 2, height: 1))
                    divider.boxType = .separator; body.addSubview(divider)
                }
            }
            bodyHeight = y
        }
        body.frame.size.height = bodyHeight
        let visibleBodyHeight = min(bodyHeight, 440)
        let height = 32 + visibleBodyHeight + 18 + 30 + 16
        let root = ElephantoFlippedAlertView(frame: .init(x: 0, y: 0, width: width, height: height))
        if bodyHeight > visibleBodyHeight {
            let scroll = NSScrollView(frame: .init(x: 20, y: 32, width: bodyWidth, height: visibleBodyHeight))
            scroll.documentView = body; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
            scroll.hasHorizontalScroller = false; scroll.drawsBackground = false
            scroll.contentView.drawsBackground = false; scroll.scrollerStyle = .overlay
            scroll.sizeElephantoVerticalScroller()
            root.addSubview(scroll)
        } else { body.frame.origin = .init(x: 20, y: 32); root.addSubview(body) }
        func button(_ title: String, id: String, key: String, destructive: Bool, symbol: String? = nil) -> CompactDialogButton {
            let b = CompactDialogButton(title: title, target: nil, action: nil)
            b.identifier = .init(id); b.font = .systemFont(ofSize: 12)
            b.actionSymbol = symbol ?? details?.buttonSymbols[id]
            b.keyEquivalent = key; b.advertisedShortcut = key; b.hasDestructiveAction = destructive
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width).isActive = true
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return b
        }
        let primary = button(primaryButtonTitle, id: "update-dialog-primary", key: defaultPrimary ? "\r" : "", destructive: destructive)
        primary.isPrimaryAction = true
        var buttons: [CompactDialogButton] = []
        if let title = secondaryButtonTitle {
            buttons.append(button(title, id: "update-dialog-secondary", key: thirdButtonTitle == nil ? "\u{1b}" : "", destructive: secondaryDestructive))
        }
        if let title = thirdButtonTitle { buttons.append(button(title, id: "update-dialog-third", key: "\u{1b}", destructive: false)) }
        buttons.append(primary)
        if !defaultPrimary, let cancel = buttons.first { cancel.keyEquivalent = "\u{1b}"; cancel.isDefaultAction = true }
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 12
        let rowWidth = buttons.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width } + CGFloat(max(0, buttons.count - 1)) * 12
        stack.frame = .init(x: width - 20 - rowWidth, y: height - 46, width: rowWidth, height: 30)
        var keyboardOrder = buttons
        if showsDonateAction {
            let donate = button(donationTitle, id: "update-dialog-donate", key: "", destructive: false, symbol: "heart.fill")
            donate.actionSymbolTint = .systemRed
            donate.setAccessibilityHelp("Opens the Elephanto donation page in your browser.")
            let leadingActions = NSStackView(views: [donate])
            leadingActions.orientation = .horizontal
            leadingActions.alignment = .centerY
            leadingActions.frame = .init(x: 20, y: height - 46, width: donationWidth, height: 30)
            root.addSubview(leadingActions)
            keyboardOrder.insert(donate, at: 0)
        }
        root.addSubview(stack)
        for index in keyboardOrder.indices {
            keyboardOrder[index].nextKeyView = keyboardOrder[(index + 1) % keyboardOrder.count]
        }
        return dialogSurface(content: root)
    }

    /// Native, display-only manual outcome layout. The existing modal presenter
    /// still owns all button actions, keyboard behavior and current-plan guards.
    static func manualBackupOutcomeDialogContent(outcome: ManualBackupOutcomePresentation,
        primaryButtonTitle: String, secondaryButtonTitle: String? = nil, defaultPrimary: Bool = true,
        icon: NSImage?, preferredWidth: CGFloat = 520, badge: ElephantoAlertBadge? = nil) -> NSView {
        let titles = [secondaryButtonTitle, primaryButtonTitle].compactMap { $0 }
        let buttonWidth = titles.reduce(CGFloat(0)) { $0 + CompactDialogButton.width(for: $1, font: .systemFont(ofSize: 12)) }
            + CGFloat(max(0, titles.count - 1)) * 12
        let width = max(400, max(preferredWidth, buttonWidth + 40)), bodyWidth = width - 40
        let body = ElephantoFlippedAlertView(frame: .init(x: 0, y: 0, width: bodyWidth, height: 1))
        func text(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat, font: NSFont,
                  id: String, secondary: Bool = false, selectable: Bool = false, characterWrapping: Bool = false) -> CGFloat {
            let height = max(16, measuredDialogTextHeight(value, font: font, width: width,
                lineBreakMode: characterWrapping ? .byCharWrapping : .byWordWrapping) + 2)
            let field = NSTextField(wrappingLabelWithString: value)
            field.font = font; field.textColor = secondary ? ElephantoAlertPalette.secondary : ElephantoAlertPalette.primary
            field.alignment = .left; field.maximumNumberOfLines = 0
            field.isSelectable = selectable; field.lineBreakMode = characterWrapping ? .byCharWrapping : .byWordWrapping
            field.cell?.wraps = true; field.cell?.isScrollable = false; field.cell?.usesSingleLineMode = false
            field.preferredMaxLayoutWidth = width
            field.frame = .init(x: x, y: y, width: width, height: height)
            field.identifier = .init(id)
            if selectable { field.toolTip = value }
            body.addSubview(field)
            return height
        }
        let appIcon = NSImageView(image: icon ?? applicationIcon())
        appIcon.identifier = .init("alert-app-icon")
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.frame = .init(x: 0, y: 0, width: 40, height: 40); body.addSubview(appIcon)
        let outcomeBadge = ElephantoAlertBadgeView(badge ?? (outcome.busy ? .run : outcome.completedCount > 0 ? .warning : .failure),
            drawsSuccess: false)
        outcomeBadge.frame = .init(x: 27, y: 27, width: 20, height: 20); body.addSubview(outcomeBadge)
        let heading = text(outcome.heading, x: 56, y: 1, width: bodyWidth - 56,
            font: .systemFont(ofSize: 15, weight: .semibold), id: "manual-outcome-heading")
        let summary = text(outcome.summary, x: 56, y: heading + 7, width: bodyWidth - 56,
            font: .systemFont(ofSize: 12), id: "manual-outcome-summary", secondary: true)
        var y = max(48, heading + summary + 8) + 18
        for (index, destination) in outcome.destinations.enumerated() {
            let reason = destination.reason, start = y
            // Backing is inserted first, then sized to the measured native text.
            let card = NSBox(frame: .zero)
            card.boxType = .custom; card.cornerRadius = 10; card.borderWidth = 1
            card.borderColor = .separatorColor; card.fillColor = .controlBackgroundColor
            card.identifier = .init("manual-outcome-destination-\(index)")
            body.addSubview(card)
            let glyph = NSImageView(image: NSImage(systemSymbolName: "externaldrive", accessibilityDescription: nil) ?? NSImage())
            glyph.contentTintColor = destination.role.hasPrefix("Secondary") ? .systemTeal : .systemBlue
            glyph.frame = .init(x: 14, y: y + 14, width: 16, height: 16); body.addSubview(glyph)
            y += 12
            y += text(destination.role, x: 38, y: y, width: bodyWidth - 52,
                font: .systemFont(ofSize: 13, weight: .semibold), id: "manual-outcome-role-\(index)") + 7
            y += text(reason.title, x: 14, y: y, width: bodyWidth - 28,
                font: .systemFont(ofSize: 12, weight: .semibold), id: "manual-outcome-cause-\(index)") + 8
            if let capacity = ManualBackupOutcomePresentation.measuredCapacity(in: reason) {
                let column = (bodyWidth - 42) / 2
                let requiredHeight = text("Required", x: 14, y: y, width: column,
                    font: .systemFont(ofSize: 11), id: "manual-outcome-required-label-\(index)", secondary: true)
                let availableHeight = text("Available", x: 28 + column, y: y, width: column,
                    font: .systemFont(ofSize: 11), id: "manual-outcome-available-label-\(index)", secondary: true)
                y += max(requiredHeight, availableHeight) + 2
                let requiredValueHeight = text(capacity.required, x: 14, y: y, width: column,
                    font: .monospacedDigitSystemFont(ofSize: 14, weight: .semibold), id: "manual-outcome-required-\(index)")
                let availableValueHeight = text(capacity.available, x: 28 + column, y: y, width: column,
                    font: .monospacedDigitSystemFont(ofSize: 14, weight: .semibold), id: "manual-outcome-available-\(index)")
                y += max(requiredValueHeight, availableValueHeight) + 10
            } else {
                y += text(reason.detail, x: 14, y: y, width: bodyWidth - 28,
                    font: .systemFont(ofSize: 12), id: "manual-outcome-detail-\(index)", secondary: true, selectable: true) + 9
            }
            y += text(reason.path == nil ? "Destination folder" : "Affected folder", x: 14, y: y, width: bodyWidth - 28,
                font: .systemFont(ofSize: 11), id: "manual-outcome-folder-label-\(index)", secondary: true) + 2
            y += text(reason.path ?? destination.target, x: 14, y: y, width: bodyWidth - 28,
                font: .systemFont(ofSize: 11), id: "manual-outcome-folder-\(index)", secondary: true, selectable: true, characterWrapping: true)
            if outcome.sharedNextStep == nil, !reason.recovery.isEmpty {
                y += 9
                y += text("Next step: " + reason.recovery, x: 14, y: y, width: bodyWidth - 28,
                    font: .systemFont(ofSize: 12), id: "manual-outcome-next-step-\(index)", secondary: true)
            }
            y += 12
            card.frame = .init(x: 0, y: start, width: bodyWidth, height: y - start)
            y += 10
        }
        if let next = outcome.sharedNextStep {
            y += 2
            y += text("Next step", x: 0, y: y, width: bodyWidth,
                font: .systemFont(ofSize: 12, weight: .semibold), id: "manual-outcome-shared-next-label") + 3
            y += text(next, x: 0, y: y, width: bodyWidth,
                font: .systemFont(ofSize: 12), id: "manual-outcome-shared-next-step", secondary: true)
        }
        let bodyHeight = y, visibleHeight = min(bodyHeight, 480)
        body.frame.size.height = bodyHeight
        let height = 32 + visibleHeight + 18 + 30 + 16
        let root = ElephantoFlippedAlertView(frame: .init(x: 0, y: 0, width: width, height: height))
        root.identifier = .init("manual-backup-outcome-dialog")
        if bodyHeight > visibleHeight {
            let scroll = NSScrollView(frame: .init(x: 20, y: 32, width: bodyWidth, height: visibleHeight))
            scroll.documentView = body; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
            scroll.hasHorizontalScroller = false; scroll.drawsBackground = false
            scroll.contentView.drawsBackground = false
            scroll.scrollerStyle = .overlay
            scroll.sizeElephantoVerticalScroller()
            scroll.identifier = .init("manual-backup-outcome-scroll")
            root.addSubview(scroll)
        } else { body.frame.origin = .init(x: 20, y: 32); root.addSubview(body) }
        func button(_ title: String, id: String, key: String) -> CompactDialogButton {
            let b = CompactDialogButton(title: title, target: nil, action: nil)
            b.identifier = .init(id); b.font = .systemFont(ofSize: 12)
            b.keyEquivalent = key; b.advertisedShortcut = key
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width).isActive = true
            b.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return b
        }
        let primary = button(primaryButtonTitle, id: "update-dialog-primary", key: defaultPrimary ? "\r" : "")
        primary.isPrimaryAction = true
        var buttons: [CompactDialogButton] = []
        if let secondaryButtonTitle { buttons.append(button(secondaryButtonTitle, id: "update-dialog-secondary", key: "\u{1b}")) }
        buttons.append(primary)
        if !defaultPrimary, let cancel = buttons.first { cancel.keyEquivalent = "\u{1b}"; cancel.isDefaultAction = true }
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 12
        stack.frame = .init(x: width - 20 - buttonWidth, y: height - 46, width: buttonWidth, height: 30)
        root.addSubview(stack)
        for index in buttons.indices { buttons[index].nextKeyView = buttons[(index + 1) % buttons.count] }
        return dialogSurface(content: root)
    }

    private static func measuredDialogTextHeight(_ text: String, font: NSFont, width: CGFloat,
        lineBreakMode: NSLineBreakMode = .byWordWrapping) -> CGFloat {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font; field.maximumNumberOfLines = 0; field.lineBreakMode = lineBreakMode
        field.cell?.wraps = true; field.cell?.isScrollable = false; field.cell?.usesSingleLineMode = false
        field.preferredMaxLayoutWidth = width
        let measured = field.cell?.cellSize(forBounds: .init(x: 0, y: 0, width: width,
            height: .greatestFiniteMagnitude)).height ?? field.fittingSize.height
        return ceil(measured)
    }
}

struct ElephantoAlertDetails {
    struct Row { let title: String; let detail: String; let symbol: String }
    var chips: [String] = []
    var rows: [Row] = []
    var badge: ElephantoAlertBadge? = nil
    var manualBackupOutcome: ManualBackupOutcomePresentation? = nil
    /// Explicit action metadata; action icons are never inferred from dialog/button titles.
    var buttonSymbols: [String: String] = [:]
    var drawsSuccessBadge = true
    static var success: Self { .init(badge: .success) }
    static func completion(for alert: ElephantoAlert) -> Self? {
        .init(badge: alert.attentionRequired ? .warning : alert.badge
            ?? (alert.hasSuccessfulOutcome ? .success : alert.tone == .failure ? .failure : .information),
            manualBackupOutcome: alert.manualBackupOutcome,
            drawsSuccessBadge: alert.hasSuccessfulOutcome && !alert.attentionRequired &&
                alert.drawsNativeSuccessBadge && alert.manualBackupOutcome == nil)
    }
    static func nativeAlert(_ alert: NSAlert) -> Self {
        var details: Self
        switch alert.alertStyle {
        case .critical: details = .init(badge: .failure)
        case .warning: details = .init(badge: .warning)
        case .informational: details = .init(badge: .information)
        @unknown default: details = .init(badge: .warning)
        }
        let ids = ["update-dialog-primary", "update-dialog-secondary", "update-dialog-third"]
        for (index, button) in alert.buttons.enumerated() where index < ids.count {
            switch button.identifier?.rawValue {
            case ScheduleConfirmationWindow.discardActionIdentifier:
                details.buttonSymbols[ids[index]] = ScheduleConfirmationWindow.discardActionSymbol
            case ScheduleConfirmationWindow.saveActionIdentifier:
                details.buttonSymbols[ids[index]] = ElephantoAlertBadge.save.symbol
            default: break
            }
        }
        return details
    }
}

enum ElephantoAlertBadge: String, CaseIterable {
    case skip, pause, stop, remove, resume, discard, success, failure, warning, information, save, update, recovery, run
    var isStatus: Bool { self == .success || self == .failure || self == .warning || self == .information || self == .recovery }
    var symbol: String {
        switch self {
        case .skip: return "forward.end.fill"
        case .pause: return "pause.fill"
        case .stop: return "stop.fill"
        case .remove: return "trash.fill"
        case .resume: return "play.fill"
        case .discard: return "arrow.uturn.backward"
        case .success: return "checkmark"
        case .failure: return "xmark"
        case .warning: return "exclamationmark"
        case .information: return "info"
        case .save: return "square.and.arrow.down.fill"
        case .update: return "arrow.down"
        case .recovery: return "arrow.clockwise"
        case .run: return "play.fill"
        }
    }
    var color: NSColor {
        switch self {
        case .skip, .information, .save, .update, .run: return .systemBlue
        case .pause, .stop, .discard, .warning, .recovery: return .systemOrange
        case .remove, .failure: return NSColor(calibratedRed: 0.77, green: 0.19, blue: 0.14, alpha: 1)
        case .resume: return .systemGreen
        case .success:
            return NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return dark ? NSColor(calibratedRed: 95 / 255, green: 207 / 255, blue: 147 / 255, alpha: 1)
                    : NSColor(calibratedRed: 31 / 255, green: 122 / 255, blue: 77 / 255, alpha: 1)
            }
        }
    }
}

extension AppUpdateChecker {
    /// Actual presentation only. Rendering a preview or relayout is not a new result.
    static func drawConfirmedSuccessBadge(in view: NSView?, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                          allowInTests: Bool = false) {
        guard !reduceMotion,
              allowInTests || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let view else { return }
        if let badge = view as? ElephantoAlertBadgeView {
            badge.beginSuccessDraw(allowInTests: allowInTests)
            return
        }
        for subview in view.subviews {
            drawConfirmedSuccessBadge(in: subview, reduceMotion: false, allowInTests: allowInTests)
        }
    }
}

private final class ElephantoAlertBadgeView: NSView {
    let badge: ElephantoAlertBadge
    private let drawsSuccess: Bool
    private var drawing = false
    init(_ badge: ElephantoAlertBadge, drawsSuccess: Bool = true) {
        self.badge = badge
        self.drawsSuccess = drawsSuccess
        super.init(frame: .init(x: 0, y: 0, width: 24, height: 24))
        identifier = .init("alert-action-badge-" + badge.rawValue)
        let image = NSImage(systemSymbolName: badge.symbol, accessibilityDescription: badge.rawValue) ?? NSImage()
        let symbol = NSImageView(image: badge.isStatus
            ? image.withSymbolConfiguration(.init(pointSize: 12, weight: .bold)) ?? image : image)
        symbol.contentTintColor = .white
        symbol.frame = .init(x: 6, y: 6, width: 12, height: 12)
        symbol.imageScaling = .scaleProportionallyUpOrDown
        addSubview(symbol)
    }
    required init?(coder: NSCoder) { return nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard !drawing else { return }
        badge.color.setFill(); NSBezierPath(ovalIn: bounds).fill()
    }

    func beginSuccessDraw(allowInTests: Bool) {
        guard badge == .success, drawsSuccess, !drawing, window?.isVisible == true else { return }
        drawing = true
        for child in subviews { child.isHidden = true }
        let glyph = ElephantoDrawnCheckmark(size: min(bounds.width, bounds.height), ink: .white,
            fill: Color(nsColor: badge.color), cue: ElephantoCheckmarkCue(expiresAfter: nil))
            .environment(\.scenePhase, .active)
            .environment(\.elephantoMotionOverride, allowInTests ? true : nil)
        let host = NSHostingView(rootView: glyph)
        host.identifier = .init("alert-success-draw")
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        host.setAccessibilityElement(false)
        addSubview(host)
        needsDisplay = true
    }
}

private final class ElephantoFlippedAlertView: NSView { override var isFlipped: Bool { true } }

private enum ElephantoAlertPalette {
    static let primary = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(calibratedWhite: dark ? 0.95 : 0.12, alpha: 1)
    }
    static let secondary = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? NSColor(calibratedWhite: 0.76, alpha: 1)
                    : NSColor(ElephantoSecondaryText.color(for: .light))
    }
    static let destructive = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.97, green: 0.50, blue: 0.46, alpha: 1)
            : NSColor(calibratedRed: 0.78, green: 0.15, blue: 0.10, alpha: 1)
    }
}

/// Animate only a custom-drawn control's ink. Its native bounds, cursor and focus
/// geometry stay fixed. The timer runs only during a transition, including reversal.
@MainActor
final class ElephantoNativeHoverMotion {
    var motionAllowed = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    private var timer: Timer?
    private var progress: CGFloat = 0
    private var lifted = false

    private func canAnimate(_ control: NSControl) -> Bool {
        motionAllowed && control.isEnabled && NSApp.isActive && control.window?.isKeyWindow == true
            && !control.isHiddenOrHasHiddenAncestor && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func reset(_ control: NSControl) {
        timer?.invalidate()
        timer = nil
        lifted = false
        progress = 0
        control.needsDisplay = true
    }

    func update(_ control: NSControl, hovered: Bool, pressed: Bool = false) {
        if pressed {
            if lifted || timer != nil { reset(control) }
            return
        }
        guard lifted != hovered else { return }
        guard canAnimate(control) else { reset(control); return }
        lifted = hovered
        timer?.invalidate()
        let start = progress
        let end: CGFloat = hovered ? 1 : 0
        let began = ProcessInfo.processInfo.systemUptime
        let transition = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak control] tick in
            guard let self, let control else { tick.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.canAnimate(control) else { self.reset(control); return }
                let t = min(1, CGFloat((ProcessInfo.processInfo.systemUptime - began) / 0.16))
                self.progress = start + (end - start) * (1 - (1 - t) * (1 - t))
                control.needsDisplay = true
                if t == 1 { self.timer?.invalidate(); self.timer = nil }
            }
        }
        timer = transition
        RunLoop.main.add(transition, forMode: .common)
    }

    /// Orthographic projection of the shared horizontal-axis tilt into AppKit's 2D drawing context.
    func beginDrawing(_ control: NSControl, in rect: NSRect) -> CGContext? {
        guard progress > 0, let context = NSGraphicsContext.current?.cgContext else { return nil }
        let pose = ElephantoControlHoverPose(hovered: true, pressed: control.cell?.isHighlighted == true,
                                            enabled: control.isEnabled, motionEnabled: canAnimate(control))
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY + (control.isFlipped ? -1 : 1) * pose.lift * progress)
        context.scaleBy(x: 1, y: cos(CGFloat(pose.tilt) * .pi / 180 * progress))
        context.translateBy(x: -rect.midX, y: -rect.midY)
        return context
    }
}

/// A native button with its own label width and no outer focus frame.
/// Compact paint and trailing shortcut hints retain a thirty-point native hit target.
final class CompactDialogButton: NSButton {
    // Match the native hit target, including the symbol, padding and key hint.
    // These buttons are AppKit controls, outside the SwiftUI keyboard overlays.
    private var actionCursorArea: NSTrackingArea?
    private let hoverMotion = ElephantoNativeHoverMotion()
    private(set) var actionHovered = false

    func updateActionHover(_ inside: Bool) {
        let next = inside && pointingHandRect != nil
        guard next != actionHovered else { return }
        actionHovered = next
        hoverMotion.update(self, hovered: next)
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        guard let actionCursorArea, event.trackingArea === actionCursorArea,
              NSApp.isActive, let window, event.window === window,
              window.isKeyWindow, window.isVisible, !window.isMiniaturized else { return }
        updateActionHover(cursorForAction(at: event.locationInWindow) != nil)
    }

    override func mouseExited(with event: NSEvent) {
        guard let actionCursorArea, event.trackingArea === actionCursorArea,
              event.window === window else { return }
        updateActionHover(false)
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateActionHover(false)
    }

    private var actionCursor: NSCursor { .pointingHand }
    private var pointingHandRect: NSRect? {
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else { return nil }
        let rect = bounds.intersection(visibleRect)
        return rect.isEmpty ? nil : rect
    }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateActionHover(false)
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let actionCursorArea {
            removeTrackingArea(actionCursorArea)
            self.actionCursorArea = nil
        }
        guard pointingHandRect != nil else {
            updateActionHover(false)
            return
        }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: ["dialogAction": actionCursor])
        addTrackingArea(area)
        actionCursorArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let rect = pointingHandRect { addCursorRect(rect, cursor: actionCursor) }
    }

    func cursorForAction(at windowPoint: NSPoint) -> NSCursor? {
        guard pointingHandRect?.contains(convert(windowPoint, from: nil)) == true else { return nil }
        return actionCursor
    }

    override func cursorUpdate(with event: NSEvent) {
        guard NSApp.isActive, let window, event.window === window, window.isKeyWindow,
              window.isVisible, !window.isMiniaturized,
              let cursor = cursorForAction(at: event.locationInWindow) else {
            super.cursorUpdate(with: event)
            return
        }
        cursor.set()
    }

    var advertisedShortcut: String?
    var actionSymbol: String?
    var actionSymbolTint: NSColor?
    static let symbolSpacing: CGFloat = 19
    var isPrimaryAction = false
    var isDefaultAction = false
    static let horizontalPadding: CGFloat = 20

    static func width(for title: String, font: NSFont = .systemFont(ofSize: 13)) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2 * horizontalPadding
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width(for: title, font: font ?? .systemFont(ofSize: 13))
            + (actionSymbol == nil ? 0 : Self.symbolSpacing), height: 30)
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    var hasDialogKeyboardFocus: Bool {
        guard isEnabled, let window, window.firstResponder === self else { return false }
        return (window as? ActionDialogPanel)?.dialogKeyboardFocusVisible ?? true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { needsDisplay = true }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { needsDisplay = true }
        return accepted
    }

    override var focusRingType: NSFocusRingType {
        get { .none }
        set { }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48:
            (window as? ActionDialogPanel)?.setDialogKeyboardFocusVisible(true)
            let next = event.modifierFlags.contains(.shift) ? previousKeyView : nextKeyView
            if let next { window?.makeFirstResponder(next) }
        case 36, 76:
            if let button = window?.defaultButtonCell?.controlView as? NSButton { button.performClick(nil) }
            else if keyEquivalent == "\r" || isDefaultAction { performClick(nil) }
            else { super.keyDown(with: event) }
        case 49:
            performClick(nil)
        default:
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = hoverMotion.beginDrawing(self, in: bounds)
        defer { ink?.restoreGState() }
        let isDefault = isPrimaryAction || (keyEquivalent == "\r" && !isDefaultAction)
        let accentTheme = ElephantoAccentTheme.resolved(UserDefaults.standard.string(forKey: ElephantoAccentTheme.preferenceKey) ?? "")
        let accentScheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let fill = isDefault ? (hasDestructiveAction
            ? NSColor(calibratedRed: 0.77, green: 0.19, blue: 0.14, alpha: 1) : NSColor(accentTheme.fill(for: accentScheme)))
            : NSColor(calibratedWhite: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.28 : 0.90,
                      alpha: 1)
        (cell?.isHighlighted == true ? fill.withAlphaComponent(0.65) : fill).setFill()
        let surface = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 2.5), xRadius: 6, yRadius: 6)
        if isDefault { surface.fill() }
        else {
            (hasDialogKeyboardFocus ? NSColor(accentTheme.subtleSurface(for: accentScheme))
                : NSColor.controlBackgroundColor).setFill(); surface.fill()
        }
        // Only the app-owned bezel reflects light. Keep native focus, press,
        // shortcuts, symbols and the text above this decorative layer.
        if isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            let glass = ElephantoLiquidGlass.resolved(UserDefaults.standard.string(forKey: ElephantoLiquidGlass.preferenceKey) ?? "")
            if glass != .normal {
                let strength = CGFloat(glass.intensity) * (isDefault ? 0.30 : 0.68)
                let highlight = NSColor.white.withAlphaComponent(strength * (accentScheme == .dark ? 0.22 : 0.74))
                let tint = isDefault ? NSColor.black : NSColor(accentTheme.fill(for: accentScheme))
                let amount = accentScheme == .dark ? strength * 0.11 : CGFloat(glass.lightTint) * (isDefault ? 0.18 : 0.74)
                let shade = tint.withAlphaComponent(amount)
                NSGradient(colors: [highlight, .clear, shade])?.draw(in: surface, angle: isFlipped ? 90 : -90)
            }
        }
        if isEnabled && actionHovered && cell?.isHighlighted != true {
            let tint: NSColor = isDefault
                ? (hasDestructiveAction ? .black : NSColor(accentTheme.onFill(for: accentScheme)))
                : (accentScheme == .dark ? .white : .black)
            tint.withAlphaComponent(0.16).setFill()
            surface.fill()
        }
        if !isDefault {
            (hasDialogKeyboardFocus ? NSColor(accentTheme.foreground(for: accentScheme))
                : NSColor.separatorColor).setStroke()
            let border = hasDialogKeyboardFocus
                ? NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 3.5), xRadius: 5, yRadius: 5) : surface
            border.lineWidth = hasDialogKeyboardFocus ? 2 : 1; border.stroke()
        }
        if isDefault && hasDialogKeyboardFocus {
            // Focus lives inside the existing button surface, independently of
            // its persistent default-action fill and trailing Return hint.
            NSColor(accentTheme.onFill(for: accentScheme)).withAlphaComponent(0.85).setStroke()
            let inset = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 5), xRadius: 4, yRadius: 4)
            inset.lineWidth = 1.5; inset.stroke()
        }
        let color: NSColor = !isEnabled ? .disabledControlTextColor
            : isDefault ? (hasDestructiveAction ? .white : NSColor(accentTheme.onFill(for: accentScheme))) : hasDestructiveAction ? ElephantoAlertPalette.destructive : ElephantoAlertPalette.primary
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: cell?.isHighlighted == true ? color.withAlphaComponent(0.65) : color
        ]
        let shownKey = advertisedShortcut ?? keyEquivalent
        let hint = shownKey == "\r" ? "↩" : shownKey == "\u{1b}" ? "⎋" : ""
        let hintSize = (hint as NSString).size(withAttributes: attributes)
        let labelSize = (title as NSString).size(withAttributes: attributes)
        let symbolWidth = actionSymbol == nil ? CGFloat(0) : Self.symbolSpacing
        let groupWidth = labelSize.width + symbolWidth + (hint.isEmpty ? 0 : 8 + hintSize.width)
        let groupX = (bounds.width - groupWidth) / 2
        if let actionSymbol, let image = NSImage(systemSymbolName: actionSymbol, accessibilityDescription: nil) {
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [actionSymbolTint ?? color]))
            let symbol = image.withSymbolConfiguration(configuration) ?? image
            symbol.draw(in: NSRect(x: groupX, y: (bounds.height - 12) / 2, width: 12, height: 12),
                from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.42,
                respectFlipped: true, hints: nil)
        }
        let rect = NSRect(x: groupX + symbolWidth,
                          y: (bounds.height - labelSize.height) / 2,
                          width: labelSize.width, height: labelSize.height)
        (title as NSString).draw(in: rect, withAttributes: attributes)
        if !hint.isEmpty {
            var hintAttributes = attributes
            hintAttributes[.foregroundColor] = color.withAlphaComponent(isEnabled ? 0.72 : 0.42)
            (hint as NSString).draw(at: NSPoint(x: rect.maxX + 8, y: rect.minY), withAttributes: hintAttributes)
        }
    }

}

@MainActor
private final class CurrentVersionDialog: NSObject, NSWindowDelegate {
    private let panel: NSPanel

    private init(versionLabel: String, icon: NSImage?, installedAheadOfChannel: Bool) {
        let content = AppUpdateChecker.currentVersionDialogContent(versionLabel: versionLabel, icon: icon,
            installedAheadOfChannel: installedAheadOfChannel)
        panel = ActionDialogPanel(
            contentRect: content.bounds,
            styleMask: AppUpdateChecker.currentVersionDialogStyleMask,
            backing: .buffered,
            defer: false
        )
        super.init()
        AppUpdateChecker.configureCurrentVersionDialogPanel(panel)
        panel.isReleasedWhenClosed = false
        AppUpdateChecker.installDialogContent(content, in: panel)
        panel.delegate = self
        AppUpdateChecker.configureDialogKeyboard(panel, content: content)
        if let button = AppUpdateChecker.dialogButtons(in: content).first {
            button.target = self
            button.action = #selector(dismiss)
            button.nextKeyView = button
            panel.initialFirstResponder = button
            panel.makeFirstResponder(button)
        }
    }

    static func present(versionLabel: String, icon: NSImage?, installedAheadOfChannel: Bool = false) {
        let hostWindow = AppUpdateChecker.visibleDialogHostWindow()
        let dialog = CurrentVersionDialog(versionLabel: versionLabel, icon: icon,
            installedAheadOfChannel: installedAheadOfChannel)
        if let hostWindow {
            dialog.panel.setFrameOrigin(AppUpdateChecker.centeredDialogOrigin(
                dialogSize: dialog.panel.frame.size,
                in: AppUpdateChecker.updateDialogHostFrame(in: hostWindow.frame)
            ))
        } else {
            dialog.panel.center()
        }
        dialog.panel.makeKeyAndOrderFront(nil)
        AppUpdateChecker.drawConfirmedSuccessBadge(in: dialog.panel.contentView)
        NSApp.runModal(for: dialog.panel)
    }

    @objc private func dismiss() {
        ElephantoSoundPlayer.playSelected()
        NSApp.stopModal()
        panel.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        ElephantoSoundPlayer.playSelected()
        NSApp.stopModal()
    }
}

@MainActor
final class ActionDialogPanel: NSPanel {
    override func resignKey() {
        super.resignKey()
        if let content = contentView {
            for case let button as CompactDialogButton in AppUpdateChecker.dialogButtons(in: content) {
                button.updateActionHover(false)
            }
        }
    }

    // A save prompt can be replaced by the folder check without another mouse
    // event. Reconcile once after AppKit has laid out and ordered the new panel.
    override func becomeKey() {
        super.becomeKey()
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, NSApp.isActive, self.isKeyWindow, self.isVisible,
                      !self.isMiniaturized, NSEvent.pressedMouseButtons == 0,
                      let content = self.contentView else { return }
                let screenPoint = NSEvent.mouseLocation
                guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == self.windowNumber else { return }
                let point = self.convertPoint(fromScreen: screenPoint)
                guard content.visibleRect.contains(content.convert(point, from: nil)) else { return }
                for case let button as CompactDialogButton in AppUpdateChecker.dialogButtons(in: content) {
                    if let cursor = button.cursorForAction(at: point) {
                        button.updateActionHover(true)
                        cursor.set()
                        return
                    }
                }
                if NSCursor.current === NSCursor.pointingHand { NSCursor.arrow.set() }
            }
        }
    }

    private(set) var dialogKeyboardFocusVisible = false

    func prepareKeyboardFocus(openingEvent: NSEvent?) {
        setDialogKeyboardFocusVisible(openingEvent?.type == .keyDown || openingEvent?.type == .keyUp)
    }

    fileprivate func setDialogKeyboardFocusVisible(_ visible: Bool) {
        guard dialogKeyboardFocusVisible != visible else { return }
        dialogKeyboardFocusVisible = visible
        if let contentView {
            for button in AppUpdateChecker.dialogButtons(in: contentView) { button.needsDisplay = true }
        }
    }

    /// Dialog traversal is local and does not depend on macOS's optional
    /// all-controls keyboard preference. Return still chooses the default,
    /// while Space chooses the focused action.
    override func sendEvent(_ event: NSEvent) {
        if event.window === self,
           event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            setDialogKeyboardFocusVisible(false)
        }
        guard event.type == .keyDown, event.window === self,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let contentView else { super.sendEvent(event); return }
        let buttons = AppUpdateChecker.dialogButtons(in: contentView)
            .filter { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor && $0.window === self }
        switch event.keyCode {
        case 48:
            guard !buttons.isEmpty else { return }
            setDialogKeyboardFocusVisible(true)
            let reverse = event.modifierFlags.contains(.shift)
            let current = buttons.firstIndex { $0 === firstResponder }
            let index = current.map { ($0 + (reverse ? buttons.count - 1 : 1)) % buttons.count }
                ?? (reverse ? buttons.count - 1 : 0)
            makeFirstResponder(buttons[index])
        case 49:
            if let focused = buttons.first(where: { $0 === firstResponder }) { focused.performClick(nil) }
        case 36, 76:
            if let button = defaultButtonCell?.controlView as? NSButton,
               buttons.contains(where: { $0 === button }) { button.performClick(nil) }
        case 53:
            if let cancel = buttons.first(where: { $0.keyEquivalent == "\u{1b}" }) { cancel.performClick(nil) }
            else { cancelOperation(nil) }
        default:
            super.sendEvent(event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

@MainActor
final class UpdateActionDialog: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private weak var hostWindow: NSWindow?
    private let playsSelectionSoundOnPrimaryAction: Bool
    private let donationAction: (() -> Void)?

    private init(
        title: String,
        detail: String,
        primaryButtonTitle: String,
        secondaryButtonTitle: String?,
        thirdButtonTitle: String?,
        compact: Bool,
        destructive: Bool,
        secondaryDestructive: Bool,
        details: ElephantoAlertDetails?, defaultPrimary: Bool,
        playsSelectionSoundOnPrimaryAction: Bool,
        icon: NSImage?,
        donationAction: (() -> Void)?
    ) {
        let content = AppUpdateChecker.updateActionDialogContent(
            title: title,
            detail: detail,
            primaryButtonTitle: primaryButtonTitle,
            secondaryButtonTitle: secondaryButtonTitle,
            thirdButtonTitle: thirdButtonTitle,
            compact: compact,
            destructive: destructive,
            secondaryDestructive: secondaryDestructive,
            details: details, defaultPrimary: defaultPrimary, icon: icon,
            showsDonateAction: donationAction != nil
        )
        panel = ActionDialogPanel(
            contentRect: content.bounds,
            styleMask: AppUpdateChecker.currentVersionDialogStyleMask,
            backing: .buffered,
            defer: false
        )
        self.playsSelectionSoundOnPrimaryAction = playsSelectionSoundOnPrimaryAction
        self.donationAction = donationAction
        super.init()
        AppUpdateChecker.configureCurrentVersionDialogPanel(panel)
        panel.isReleasedWhenClosed = false
        AppUpdateChecker.installDialogContent(content, in: panel)
        panel.delegate = self

        let buttons = AppUpdateChecker.dialogContent(in: content).subviews
            .compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews)
            .compactMap { $0 as? NSButton }
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-primary" })?.target = self
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-primary" })?.action = #selector(accept)
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-secondary" })?.target = self
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-secondary" })?.action = #selector(cancel)
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-third" })?.target = self
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-third" })?.action = #selector(thirdAction)
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-donate" })?.target = self
        buttons.first(where: { $0.identifier?.rawValue == "update-dialog-donate" })?.action = #selector(donate)
        AppUpdateChecker.configureDialogKeyboard(panel, content: content, defaultPrimary: defaultPrimary)
    }

    /// An explicit SwiftUI review owner can be a sheet/panel; never replace it with the main dashboard.
    static func presentationHost(owningWindow: NSWindow?, fallback: NSWindow?) -> NSWindow? {
        if let owningWindow, owningWindow.isVisible { return owningWindow }
        return fallback
    }

    static func presentationHostFrame(owningWindow: NSWindow?, hostWindow: NSWindow) -> NSRect {
        owningWindow === hostWindow ? hostWindow.frame
            : AppUpdateChecker.updateDialogHostFrame(in: hostWindow.frame)
    }

    static func present(
        title: String,
        detail: String,
        primaryButtonTitle: String,
        secondaryButtonTitle: String? = nil,
        compact: Bool = false,
        destructive: Bool = false,
        details: ElephantoAlertDetails? = nil, defaultPrimary: Bool = true,
        playsSelectionSoundOnPrimaryAction: Bool = false,
        icon: NSImage?,
        owningWindow: NSWindow? = nil,
        donationAction: (() -> Void)? = nil
    ) -> Bool {
        presentResponse(title: title, detail: detail, primaryButtonTitle: primaryButtonTitle,
                        secondaryButtonTitle: secondaryButtonTitle, compact: compact,
                        destructive: destructive, details: details, defaultPrimary: defaultPrimary,
                        playsSelectionSoundOnPrimaryAction: playsSelectionSoundOnPrimaryAction,
                        icon: icon, owningWindow: owningWindow, donationAction: donationAction) == .alertFirstButtonReturn
    }

    static func presentResponse(
        title: String,
        detail: String,
        primaryButtonTitle: String,
        secondaryButtonTitle: String? = nil,
        thirdButtonTitle: String? = nil,
        compact: Bool = false,
        destructive: Bool = false,
        secondaryDestructive: Bool = false,
        details: ElephantoAlertDetails? = nil, defaultPrimary: Bool = true,
        playsSelectionSoundOnPrimaryAction: Bool = false,
        icon: NSImage?,
        owningWindow: NSWindow? = nil,
        donationAction: (() -> Void)? = nil,
        onPresentation: ((NSPanel) -> Void)? = nil
    ) -> NSApplication.ModalResponse {
        let hostWindow = presentationHost(owningWindow: owningWindow,
            fallback: AppUpdateChecker.visibleDialogHostWindow())
        let dialog = UpdateActionDialog(
            title: title,
            detail: detail,
            primaryButtonTitle: primaryButtonTitle,
            secondaryButtonTitle: secondaryButtonTitle,
            thirdButtonTitle: thirdButtonTitle,
            compact: compact,
            destructive: destructive,
            secondaryDestructive: secondaryDestructive, details: details, defaultPrimary: defaultPrimary,
            playsSelectionSoundOnPrimaryAction: playsSelectionSoundOnPrimaryAction,
            icon: icon,
            donationAction: donationAction
        )
        if let hostWindow {
            dialog.hostWindow = hostWindow
            dialog.panel.setFrameOrigin(AppUpdateChecker.centeredDialogOrigin(
                dialogSize: dialog.panel.frame.size,
                in: presentationHostFrame(owningWindow: owningWindow, hostWindow: hostWindow)
            ))
            // Keep the modal panel in the same window family. Without this,
            // AppKit can briefly order the main Elephanto window out between a
            // confirmation dialog and the following success dialog.
            hostWindow.addChildWindow(dialog.panel, ordered: .above)
        } else {
            dialog.panel.center()
        }
        dialog.panel.makeKeyAndOrderFront(nil)
        dialog.panel.makeFirstResponder(dialog.panel.initialFirstResponder)
        AppUpdateChecker.drawConfirmedSuccessBadge(in: dialog.panel.contentView)
        onPresentation?(dialog.panel)
        let response = NSApp.runModal(for: dialog.panel)
        dialog.dismissPanel()
        return response
    }

    @objc private func donate() {
        // The link must not stop the modal or return the Ignore/install result.
        donationAction?()
    }

    @objc private func accept() {
        if playsSelectionSoundOnPrimaryAction {
            ElephantoSoundPlayer.playSelected()
        }
        NSApp.stopModal(withCode: .alertFirstButtonReturn)
    }

    @objc private func cancel() {
        NSApp.stopModal(withCode: .alertSecondButtonReturn)
    }

    @objc private func thirdAction() {
        NSApp.stopModal(withCode: .alertThirdButtonReturn)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.stopModal(withCode: .abort)
    }

    private func dismissPanel() {
        if let hostWindow {
            hostWindow.removeChildWindow(panel)
        }
        panel.orderOut(nil)
        // Ordering out leaves the panel registered until its autorelease pool
        // drains. Repeated dialogs should release window resources immediately.
        panel.delegate = nil
        panel.makeFirstResponder(nil)
        panel.initialFirstResponder = nil
        panel.defaultButtonCell = nil
        panel.contentView = nil
        panel.close()
    }
}

enum UpdateInstaller {
    static let helperArgument = "--elephanto-install-update"
    static let pendingResultKey = "pendingUpdateInstallationResult"
    private static let maximumDownloadSize = UpdateDownloadPolicy.maximumBytes

    struct HelperRequest {
        let currentApp: URL
        let stagedApp: URL
        let parentPID: Int32
        let version: String
        let build: String
    }

    enum Error: LocalizedError {
        case appNotInstalled
        case administratorRequired
        case restorationFailed
        case invalidDownload
        case downloadTooLarge
        case checksumMismatch
        case invalidDiskImage
        case invalidApplication
        case invalidSignature
        case helperFailed

        var errorDescription: String? {
            switch self {
            case .appNotInstalled:
                return "Move Elephanto to the Applications folder, open that copy, and try again."
            case .administratorRequired:
                return "This account can’t replace Elephanto in its current folder. Ask an administrator to install the signed update from the official Elephanto download."
            case .restorationFailed:
                return "Elephanto couldn’t restore the previous version. Its backup was retained. Ask an administrator to reinstall the signed app."
            case .invalidDownload:
                return "The downloaded update was incomplete or came from an untrusted location."
            case .downloadTooLarge:
                return "This update is too large to download. Check for updates again later."
            case .checksumMismatch:
                return "The downloaded update did not match the checksum published by Elephanto."
            case .invalidDiskImage:
                return "The downloaded disk image could not be opened."
            case .invalidApplication:
                return "The disk image does not contain the expected Elephanto version."
            case .invalidSignature:
                return "The downloaded Elephanto application failed code-signature validation."
            case .helperFailed:
                return "Elephanto could not start the update replacement process."
            }
        }
    }

    /// Only app-created UUID workspaces with known contents are eligible.
    /// Keep one rollback; never follow a link, touch an active owner/mount, or
    /// remove unknown user contents. Incomplete downloads expire after a day.
    static func pruneUpdateWorkspaces(in updates: URL, now: Date = Date(), keeping activeRoot: URL? = nil) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: updates.path) else { return }
        func ownedDirectory(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == geteuid()
        }
        guard updates.standardizedFileURL == updates.resolvingSymlinksInPath().standardizedFileURL,
              ownedDirectory(updates) else { throw POSIXError(.EACCES) }
        let allowed: Set<String> = ["update.dmg", "release.signed.json", "mount", "Elephanto.app", "Previous-Elephanto.app", "workspace-owner.pid", ".DS_Store"]
        var completed: [(url: URL, modified: Date)] = []
        for root in try fm.contentsOfDirectory(at: updates, includingPropertiesForKeys: nil) {
            guard UUID(uuidString: root.lastPathComponent) != nil, ownedDirectory(root) else { continue }
            let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            guard children.allSatisfy({ allowed.contains($0.lastPathComponent) }) else { continue }
            var valid = true
            for child in children {
                var info = stat()
                guard lstat(child.path, &info) == 0, info.st_uid == geteuid(),
                      (info.st_mode & S_IFMT) != S_IFLNK else { valid = false; break }
                let kind = info.st_mode & S_IFMT
                if ["update.dmg", "release.signed.json", "workspace-owner.pid", ".DS_Store"].contains(child.lastPathComponent) {
                    guard kind == S_IFREG, info.st_nlink == 1,
                          child.lastPathComponent != "workspace-owner.pid" || info.st_size <= 128 else { valid = false; break }
                } else if kind != S_IFDIR { valid = false; break }
                if child.lastPathComponent == "mount" {
                    guard ownedDirectory(child), (try? fm.contentsOfDirectory(atPath: child.path).isEmpty) == true else { valid = false; break }
                }
            }
            guard valid else { continue }
            let lease = root.appendingPathComponent("workspace-owner.pid")
            if let text = try? String(contentsOf: lease, encoding: .utf8), let pid = Int32(text), pid > 0,
               kill(pid, 0) == 0 || errno == EPERM { continue }
            var info = stat(); guard lstat(root.path, &info) == 0 else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            let previous = root.appendingPathComponent("Previous-Elephanto.app")
            let staged = root.appendingPathComponent("Elephanto.app")
            if ownedDirectory(previous) {
                // Both bundles can coexist after a failed installation and
                // failed restoration. This is never an abandoned download.
                guard !fm.fileExists(atPath: staged.path) else { continue }
                completed.append((root, modified))
            } else if root != activeRoot, now.timeIntervalSince(modified) > 86_400 {
                try fm.removeItem(at: root)
            }
        }
        completed.sort { $0.modified == $1.modified ? $0.url.path > $1.url.path : $0.modified > $1.modified }
        // The successful replacement's current root is the rollback to keep.
        let retained = activeRoot.flatMap { active in completed.first(where: { $0.url == active })?.url } ?? completed.first?.url
        for item in completed {
            if item.url != retained { try fm.removeItem(at: item.url) }
            else {
                for name in ["update.dmg", "mount", "workspace-owner.pid"] {
                    let url = item.url.appendingPathComponent(name)
                    if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                }
            }
        }
    }

    static func isInstalledApplication(_ appURL: URL) -> Bool {
        let path = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        return ElephantoLaunchLocation.applicationsDirectories.contains {
            path.hasPrefix($0.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        }
    }

    static func prepare(
        downloadedDMG: URL,
        release: AppRelease,
        expectedBundleIdentifier: String,
        allowsAdHocTestUpdates: Bool = false,
        trustPolicy: UpdateTrustPolicy? = nil,
        progress: @Sendable (UpdateInstallationStage) -> Void = { _ in }
    ) throws -> URL {
        let fm = FileManager.default
        progress(.verifyingDownload)
        let policy = try trustPolicy ?? UpdateTrustPolicy.load()
        guard policy.appIdentifier == expectedBundleIdentifier else { throw Error.invalidApplication }
        let authorized = try authenticateForInstallation(release, policy: policy)
        let size = try downloadedDMG.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        guard size > 0, size <= maximumDownloadSize else { throw Error.invalidDownload }

        let caches = try fm.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let updates = caches.appendingPathComponent("Elephanto/Updates", isDirectory: true)
        try fm.createDirectory(at: updates, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try pruneUpdateWorkspaces(in: updates)
        let updateRoot = updates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dmgURL = updateRoot.appendingPathComponent("update.dmg")
        let mountURL = updateRoot.appendingPathComponent("mount", isDirectory: true)
        let stagedURL = updateRoot.appendingPathComponent("Elephanto.app", isDirectory: true)
        var shouldRemoveUpdateRoot = true
        defer {
            if shouldRemoveUpdateRoot {
                try? fm.removeItem(at: updateRoot)
            }
        }
        try fm.createDirectory(at: updateRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: mountURL, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(String(getpid()).utf8).write(to: updateRoot.appendingPathComponent("workspace-owner.pid"), options: .atomic)
        try fm.copyItem(at: downloadedDMG, to: dmgURL)
        // Authenticate the private copy actually mounted, not a previous read
        // of the caller-owned download path.
        try UpdateAuthorization.verifyArchive(dmgURL, authorized: authorized)
        try authorized.envelope.write(to: updateRoot.appendingPathComponent("release.signed.json"), options: .atomic)

        progress(.openingInstaller)
        do {
            _ = try runProcess("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mountURL.path, dmgURL.path])
        } catch {
            throw Error.invalidDiskImage
        }
        defer { _ = try? runProcess("/usr/bin/hdiutil", ["detach", mountURL.path]) }

        let mountedApp = mountURL.appendingPathComponent("Elephanto.app", isDirectory: true)
        progress(.checkingApplication)
        guard fm.fileExists(atPath: mountedApp.path),
              let bundle = Bundle(url: mountedApp),
              bundle.bundleIdentifier == expectedBundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == release.build else {
            throw Error.invalidApplication
        }
        try validateSignature(of: mountedApp, policy: policy)
        progress(.stagingApplication)
        try fm.copyItem(at: mountedApp, to: stagedURL)
        try validateSignature(of: stagedURL, policy: policy)
        if policy.channel == "production" || requiresGatekeeperValidation(
            for: release.downloadURL,
            allowsAdHocTestUpdates: allowsAdHocTestUpdates
        ) {
            try validateGatekeeper(of: stagedURL)
        }
        shouldRemoveUpdateRoot = false
        return stagedURL
    }

    static func requiresGatekeeperValidation(
        for downloadURL: URL,
        allowsAdHocTestUpdates: Bool
    ) -> Bool {
        !(allowsAdHocTestUpdates && downloadURL.host == "test.elephantoapp.com")
    }

    static func sha256(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func checkReplacementAccess(to current: URL) throws {
        let directory = current.resolvingSymlinksInPath().deletingLastPathComponent()
        guard access(directory.path, W_OK | X_OK) == 0 else { throw Error.administratorRequired }
    }

    static func startReplacementHelper(stagedApp: URL, release: AppRelease) throws {
        let policy = try UpdateTrustPolicy.load()
        _ = try authenticateForInstallation(release, policy: policy)
        let root = try validatedUpdateWorkspace(for: stagedApp)
        guard try readSignedRelease(in: root, policy: policy).signedEnvelope == release.signedEnvelope else {
            throw UpdateAuthenticationError.invalidManifest
        }
        guard let executable = Bundle.main.executableURL else { throw Error.helperFailed }
        try checkReplacementAccess(to: Bundle.main.bundleURL)
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            helperArgument,
            Bundle.main.bundleURL.path,
            stagedApp.path,
            String(ProcessInfo.processInfo.processIdentifier),
            release.version,
            release.build
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try AppInstanceLifetime.runOwnedProcess(process)
    }

    static func runHelperIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let request = helperRequest(from: arguments) else { return false }
        installFromHelper(
            currentApp: request.currentApp,
            stagedApp: request.stagedApp,
            parentPID: request.parentPID,
            version: request.version,
            build: request.build
        )
        return true
    }

    static func helperRequest(from arguments: [String]) -> HelperRequest? {
        guard let markerIndex = arguments.firstIndex(of: helperArgument),
              arguments.count >= markerIndex + 6,
              let parentPID = Int32(arguments[markerIndex + 3]) else { return nil }
        return HelperRequest(
            currentApp: URL(fileURLWithPath: arguments[markerIndex + 1], isDirectory: true).standardizedFileURL,
            stagedApp: URL(fileURLWithPath: arguments[markerIndex + 2], isDirectory: true).standardizedFileURL,
            parentPID: parentPID,
            version: arguments[markerIndex + 4],
            build: arguments[markerIndex + 5]
        )
    }

    private static func installFromHelper(
        currentApp: URL,
        stagedApp: URL,
        parentPID: Int32,
        version: String,
        build: String
    ) {
        let fm = FileManager.default
        let currentBundle = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedCurrentApp = currentApp.resolvingSymlinksInPath().standardizedFileURL
        let resolvedStagedApp = stagedApp.resolvingSymlinksInPath().standardizedFileURL
        let cachesRoot = try? fm.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ).appendingPathComponent("Elephanto/Updates", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let stagedBundle = Bundle(url: resolvedStagedApp)
        guard resolvedCurrentApp == currentBundle,
              isInstalledApplication(resolvedCurrentApp),
              let cachesRoot,
              resolvedStagedApp.path.hasPrefix(cachesRoot.path + "/"),
              stagedBundle?.bundleIdentifier == Bundle.main.bundleIdentifier,
              stagedBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              stagedBundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String == build else {
            recordFailure(Error.appNotInstalled)
            return
        }
        // Transfer the staging lease before the parent exits.
        try? Data(String(getpid()).utf8).write(to: resolvedStagedApp.deletingLastPathComponent().appendingPathComponent("workspace-owner.pid"), options: .atomic)
        for _ in 0..<300 where kill(parentPID, 0) == 0 {
            usleep(100_000)
        }
        guard kill(parentPID, 0) != 0 else {
            recordFailure(Error.helperFailed)
            return
        }

        do {
            let policy = try UpdateTrustPolicy.load()
            let originalRoot = try validatedUpdateWorkspace(for: stagedApp)
            let release = try readSignedRelease(in: originalRoot, policy: policy)
            guard release.version == version, release.build == build else { throw Error.invalidApplication }
            // The helper is independently invocable, and the parent may have
            // waited before exiting. Reverify the signed archive and restage it
            // now; never install the caller-supplied staged bundle.
            let freshStage = try prepare(downloadedDMG: originalRoot.appendingPathComponent("update.dmg"),
                release: release, expectedBundleIdentifier: policy.appIdentifier,
                allowsAdHocTestUpdates: policy.channel == "test", trustPolicy: policy)
            try validateSignature(of: freshStage, policy: policy)
            guard AppInstanceLifetime.beginValidatedReplacement(of: resolvedCurrentApp) else {
                throw Error.invalidApplication
            }
            let launched = try replaceValidatedApplication(at: resolvedCurrentApp, with: freshStage,
                finishReplacement: { AppInstanceLifetime.finishValidatedReplacement(at: resolvedCurrentApp) },
                launch: launch)
            UserDefaults.standard.set(
                "success:\(release.completedDescription)",
                forKey: pendingResultKey
            )
            if !launched { recordFailure(Error.helperFailed) }
        } catch {
            recordFailure(error)
            AppInstanceLifetime.finishValidatedReplacement(at: resolvedCurrentApp)
            // A failed restoration can leave an unrelated item at the original URL.
            if case Error.restorationFailed = error { return }
            if fm.fileExists(atPath: resolvedCurrentApp.path) { launch(resolvedCurrentApp) }
        }
    }

    /// Called only after helper identity, signature and replacement ownership
    /// validation. Inject launch in disposable lifecycle tests; file moves and
    /// rollback retention use the same path as an installed update.
    static func replaceValidatedApplication(at current: URL, with staged: URL,
                                            moveItem: (URL, URL) throws -> Void = FileManager.default.moveItem(at:to:),
                                            finishReplacement: () -> Void,
                                            launch: (URL) -> Bool) throws -> Bool {
        let fm = FileManager.default
        let root = staged.deletingLastPathComponent()
        let previous = root.appendingPathComponent("Previous-Elephanto.app", isDirectory: true)
        try checkReplacementAccess(to: current)
        try moveItem(current, previous)
        do { try moveItem(staged, current) }
        catch {
            // Only this fresh workspace contains the copy we moved. Never
            // recover from the caller's original staging directory.
            do { try moveItem(previous, current) }
            catch {
                guard !fm.fileExists(atPath: current.path) else { throw Error.restorationFailed }
                do { try moveItem(previous, current) }
                catch { throw Error.restorationFailed }
            }
            throw error
        }
        finishReplacement()
        guard launch(current) else { return false }
        try? fm.removeItem(at: root.appendingPathComponent("workspace-owner.pid"))
        try? pruneUpdateWorkspaces(in: root.deletingLastPathComponent(), keeping: root)
        return true
    }

    private static func recordFailure(_ error: Swift.Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        UserDefaults.standard.set("failure:\(message)", forKey: pendingResultKey)
    }

    @discardableResult
    private static func launch(_ appURL: URL) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: false)
        NSWorkspace.shared.openApplication(at: appURL, configuration: .init()) { app, error in
            result.withLock { $0 = app != nil && error == nil }
            semaphore.signal()
        }
        return semaphore.wait(timeout: .now() + 15) == .success && result.withLock { $0 }
    }

    private static func validateSignature(of appURL: URL, policy: UpdateTrustPolicy) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { throw Error.invalidSignature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(staticCode, flags, try policy.publisherRequirement()) == errSecSuccess else {
            throw Error.invalidSignature
        }
    }

    static func authenticateForInstallation(_ release: AppRelease, policy: UpdateTrustPolicy) throws -> AuthorizedUpdate {
        let defaults = UserDefaults.standard
        let highest = UInt64(defaults.string(forKey: policy.sequencePreferenceKey) ?? "") ?? policy.currentSequence
        let now = max(Date().timeIntervalSince1970, defaults.double(forKey: policy.timePreferenceKey))
        let authorized = try release.authenticate(policy: policy, minimumSequence: highest,
            now: Date(timeIntervalSince1970: now))
        guard authorized.manifest.sequence > policy.currentSequence,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              try release.isNewer(than: version, build: build) else { throw UpdateAuthenticationError.replay }
        return authorized
    }

    static func validatedUpdateWorkspace(for staged: URL) throws -> URL {
        let fm = FileManager.default
        let normalized = staged.standardizedFileURL
        let root = normalized.deletingLastPathComponent()
        let cache = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Elephanto/Updates", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard normalized.lastPathComponent == "Elephanto.app", UUID(uuidString: root.lastPathComponent) != nil,
              root.deletingLastPathComponent() == cache,
              normalized.resolvingSymlinksInPath() == normalized else { throw Error.invalidApplication }
        let attrs = try fm.attributesOfItem(atPath: root.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o077 == 0 else {
            throw Error.invalidApplication
        }
        return root
    }

    private static func readSignedRelease(in root: URL, policy: UpdateTrustPolicy) throws -> AppRelease {
        let file = root.appendingPathComponent("release.signed.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw Error.invalidApplication }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: UpdateAuthorization.maximumManifestBytes + 1) ?? Data()
        return AppRelease(authorized: try UpdateAuthorization.verify(data, policy: policy))
    }

    private static func validateGatekeeper(of appURL: URL) throws {
        do {
            _ = try runProcess("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", appURL.path])
        } catch {
            throw Error.invalidSignature
        }
    }

    @discardableResult
    private static func runProcess(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try AppInstanceLifetime.runOwnedProcess(process)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Error.invalidDiskImage }
        return data
    }
}
