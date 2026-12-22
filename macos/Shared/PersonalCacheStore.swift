import Darwin
import Foundation
import AppKit
import CryptoKit
import os

/// Read-only observations with no filesystem-cleanup capability. Docker reports
/// logical/shared storage; project metadata does not measure a whole project.
struct PersonalCacheManagedInventory: Sendable {
    struct Item: Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        var bytes: Int64? = nil
        var url: URL? = nil
    }
    var items: [Item] = []
    var dockerStatus: String? = nil
    var canInspectDocker = false
    var issues: [String] = []

    /// Small metadata only. Walk every ancestor without following links and do
    /// not read a FIFO, device, another user's file, or a changing payload.
    static func metadata(_ url: URL, limit: Int = 262_144) -> Data? {
        guard !Task.isCancelled, url.isFileURL, url.path.hasPrefix("/"), limit > 0, limit <= 1_048_576 else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let leaf = parts.last, !parts.contains(".."), !parts.contains(".") else { return nil }
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        for component in parts.dropLast() {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(parent); parent = next
            guard parent >= 0 else { return nil }
        }
        defer { close(parent) }
        let fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_uid == getuid(), before.st_size >= 0, before.st_size <= limit else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while data.count <= limit {
            if Task.isCancelled { return nil }
            let count = read(fd, &buffer, min(buffer.count, limit - data.count + 1))
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard data.count <= limit, fstat(fd, &after) == 0, before.st_dev == after.st_dev,
              before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { return nil }
        return data
    }

    static func directChildren(_ directory: URL, limit: Int = 64, system: Bool = false) -> (urls: [URL], limited: Bool)? {
        guard !Task.isCancelled, let fd = try? PersonalCacheStore(root: directory, readOnlyReview: system).inspectionRootDescriptor() else { return nil }
        guard let stream = fdopendir(fd) else { close(fd); return nil }
        defer { closedir(stream) }
        var urls: [URL] = []
        let bound = min(128, max(1, limit))
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? (urls.sorted { $0.path < $1.path }, false) : nil }
            if Task.isCancelled { return nil }
            guard let name = try? StorageDirectoryEntryName.read(UnsafePointer(entry)) else { return nil }
            if name == "." || name == ".." { continue }
            urls.append(directory.appendingPathComponent(name))
            if urls.count > bound { return (Array(urls.prefix(bound)).sorted { $0.path < $1.path }, true) }
        }
    }

    /// A timestamped transcript is not evidence that its project is inactive.
    /// Unknown, oversized or partly timestamped transcripts keep age unknown.
    static func lastRecordedActivity(_ url: URL, now: Date = Date(), maximumBytes: Int = 262_144) -> Date? {
        guard let data = metadata(url, limit: maximumBytes), let text = String(data: data, encoding: .utf8) else { return nil }
        let formatter = ISO8601DateFormatter()
        var latest: Date?
        for line in text.split(separator: "\n") where !line.isEmpty {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let value = record["timestamp"] as? String else { return nil }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = formatter.date(from: value) ?? { formatter.formatOptions = [.withInternetDateTime]; return formatter.date(from: value) }()
            guard let date, date <= now.addingTimeInterval(60) else { return nil }
            latest = max(latest ?? date, date)
        }
        return latest
    }

    static func projects(_ roots: [URL]) -> [Item] {
        var items: [Item] = [], seen: Set<String> = []
        if roots.count > 32 {
            items.append(Item(id: "project-source-limit", title: "Project source limit",
                detail: "Only the first 32 saved sources were inspected. Additional sources remain unmeasured."))
        }
        for source in roots.prefix(32) {
            guard !Task.isCancelled else { break }
            // Discovery stays at the already scoped source and immediate children.
            guard let listing = directChildren(source) else {
                items.append(Item(id: "project-unavailable:" + source.path, title: "Project inventory unavailable",
                    detail: "This saved source could not be inspected without following links. No activity or empty-state conclusion was made.", url: source))
                continue
            }
            if listing.limited {
                items.append(Item(id: "project-limit:" + source.path, title: "Project discovery limit",
                    detail: "Only a bounded set of immediate children was inspected. Additional projects may be present.", url: source))
            }
            for project in [source] + listing.urls.filter({ !$0.lastPathComponent.hasPrefix(".") }) {
                var info = stat()
                guard lstat(project.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                      info.st_uid == getuid(), seen.insert(project.path).inserted else { continue }
                let manifests = ["package.json", "Package.swift", "Cargo.toml", "pyproject.toml", "requirements.txt", "Pipfile", "Podfile"]
                let recognized = manifests.contains { metadata(project.appendingPathComponent($0), limit: 65_536) != nil }
                let git = project.appendingPathComponent(".git")
                let gitLink = metadata(git, limit: 4096).flatMap { String(data: $0, encoding: .utf8) }
                let isWorktree = gitLink?.hasPrefix("gitdir: ") == true && gitLink?.contains("/worktrees/") == true
                guard recognized || isWorktree else { continue }
                let title = (isWorktree ? "Git worktree · " : "Project · ") + project.lastPathComponent
                items.append(Item(id: "project:" + project.path, title: title,
                    detail: "Activity and completion are unknown. A folder timestamp does not establish 90 days of inactivity. Inspect the project and its owning tools; direct cleanup is disabled.", url: project))
                if items.count >= 128 { return items }
            }
        }
        return items
    }

    /// Decode the Engine's own usage facts. Missing/invalid use flags cannot
    /// classify an object as unused. Shared layers are never summed as reclaimable.
    static func dockerItems(from data: Data) throws -> [Item] {
        struct Report: Decodable {
            struct Image: Decodable { let Id: String; let RepoTags: [String]?; let Size: Int64; let SharedSize: Int64?; let Containers: Int? }
            struct Cache: Decodable { let ID: String; let Description: String?; let InUse: Bool?; let Shared: Bool?; let Size: Int64 }
            let Images: [Image]?
            let BuildCache: [Cache]?
        }
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.Images != nil && report.BuildCache != nil else { throw POSIXError(.EINVAL) }
        var result: [Item] = [], seen: Set<String> = []
        for image in (report.Images ?? []).prefix(512) where image.Containers == 0 && image.Size >= 0 {
            guard seen.insert("image:" + image.Id).inserted else { continue }
            let tags = (image.RepoTags ?? []).filter { $0 != "<none>:<none>" }
            let name = String((tags.first ?? String(image.Id.prefix(24))).prefix(256))
            let shared = image.SharedSize.flatMap { $0 >= 0 && $0 <= image.Size ? $0 : nil }
            result.append(Item(id: "docker:image:" + image.Id, title: "Unused Docker image · " + name,
                detail: "The local Engine reports zero container references. Image size can include shared layers; removal and recoverable space must be reviewed in Docker.",
                bytes: shared.map { image.Size - $0 }))
        }
        for cache in (report.BuildCache ?? []).prefix(512) where cache.InUse == false && cache.Size >= 0 {
            guard seen.insert("cache:" + cache.ID).inserted else { continue }
            result.append(Item(id: "docker:cache:" + cache.ID, title: "Docker build cache · " + String((cache.Description ?? String(cache.ID.prefix(24))).prefix(256)),
                detail: cache.Shared == true ? "The Engine reports this cache is not in use, but its data is shared. Manage it in Docker; no reclaimable total is inferred."
                    : "The Engine reports this builder record is not in use. Manage it in Docker; no cleanup is performed here.",
                bytes: cache.Shared == false ? cache.Size : nil))
        }
        return result
    }

    static func permitsExternalInspection(home: URL, environment: [String: String], bundleIdentifier: String?) -> Bool {
        guard !QAProfiles.isEnabled(bundleIdentifier: bundleIdentifier),
              environment["ELEPHANTO_UI_TEST_HOME"] == nil,
              environment["ELEPHANTO_BACKGROUND_QA"] == nil,
              environment["ELEPHANTO_QA_TRASH_ROOT"] == nil else { return false }
        return home.standardized.path == FileManager.default.homeDirectoryForCurrentUser.standardized.path
    }

    static func capture(home: URL, projectRoots: [URL], dockerInstalled: Bool, inspectDocker: Bool = false,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        var result = Self(items: projects(projectRoots))
        // Injected/QA homes never contact the real user's engine. Only the
        // current user's documented Docker Desktop socket is supported.
        guard permitsExternalInspection(home: home, environment: environment, bundleIdentifier: Bundle.main.bundleIdentifier) else { return result }
        var runtimeParents = [URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/Runtimes")]
        let volumes = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes")
        if let listing = directChildren(volumes, limit: 16, system: true) {
            runtimeParents += listing.urls.map { $0.appendingPathComponent("Library/Developer/CoreSimulator/Profiles/Runtimes") }
            if listing.limited { result.issues.append("Simulator volume inventory reached its discovery limit.") }
        }
        for parent in runtimeParents {
            guard let listing = directChildren(parent, limit: 16, system: true) else { continue }
            for runtime in listing.urls where runtime.pathExtension == "simruntime" {
                var metadata = stat()
                guard lstat(runtime.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                      [uid_t(0), getuid()].contains(metadata.st_uid) else { continue }
                result.items.append(Item(id: "runtime:" + runtime.path, title: "Simulator runtime · " + runtime.deletingPathExtension().lastPathComponent,
                    detail: "Availability and active use have not been verified. Inspect installed or unavailable runtimes in Xcode Components; direct cleanup is disabled.", url: runtime))
            }
            if listing.limited { result.issues.append("Simulator runtime inventory reached its discovery limit.") }
        }
        let socket = home.appendingPathComponent(".docker/run/docker.sock")
        var info = stat()
        let exists = lstat(socket.path, &info) == 0
        guard dockerInstalled || exists else { return result }
        result.canInspectDocker = true
        guard inspectDocker, !Task.isCancelled else {
            result.dockerStatus = "Docker usage has not been inspected. Inspect Docker storage to read the local Engine."
            return result
        }
        result.dockerStatus = "Docker usage is unavailable. Start the local Docker Engine and inspect again."
        guard environment["DOCKER_HOST"] == nil, environment["DOCKER_CONTEXT"] == nil,
              exists, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid(),
              let parent = try? PersonalCacheStore(root: socket.deletingLastPathComponent()).inspectionRootDescriptor() else { return result }
        close(parent)
        let config = home.appendingPathComponent(".docker/config.json")
        if FileManager.default.fileExists(atPath: config.path) {
            guard let data = metadata(config), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return result }
            let context = object["currentContext"] as? String ?? "default"
            guard ["default", "desktop-linux"].contains(context) else {
                result.dockerStatus = "A non-default Docker context is selected. Remote and custom engines are not inspected."
                return result
            }
        }
        do {
            let reply = try PersonalCacheActivityProbe.run(URL(fileURLWithPath: "/usr/bin/curl"),
                arguments: ["-q", "--noproxy", "*", "--unix-socket", socket.path, "--connect-timeout", "1", "--max-time", "2",
                    "--silent", "--fail", "http://localhost/v1.41/system/df"], timeout: 2.5, outputLimit: 4 * 1_024 * 1_024)
            guard reply.status == 0 else { return result }
            let items = try dockerItems(from: reply.output)
            result.items += items
            result.dockerStatus = items.isEmpty ? "No unused images or builder records were positively identified in this Engine report. Unknown use flags remain unclassified; no cleanup was performed."
                : "Read-only local Engine usage. Shared sizes and unknown sizes are excluded; these records are not included in physical cache totals."
        } catch { /* Unavailable is distinct from a measured zero. */ }
        return result
    }
}

enum PersonalCacheLocationStatusKind: String, Sendable { case measurement, ownership }

struct PersonalCacheMeasurementIssue: Sendable, Equatable {
    enum Kind: String, Sendable { case read, metadata, changed, limit }
    let kind: Kind
    let operation: String
    var entry: String? = nil
    var posixCode: Int32? = nil
    static let errorKey = "ElephantoCacheMeasurementIssue"

    var message: String {
        let target = entry.map { " ‘" + $0 + "’" } ?? ""
        let detail = posixCode.map { " (" + String(cString: strerror($0)) + "; POSIX \($0))" } ?? ""
        switch kind {
        case .limit: return "Measurement reached an inspection limit while trying to \(operation)\(target)\(detail)."
        case .changed: return "An entry changed or disappeared while trying to \(operation)\(target)\(detail)."
        case .read, .metadata: return "Could not \(operation)\(target)\(detail)."
        }
    }

    func publicMessage(location: PersonalReviewLocation?) -> String {
        let subject = location == .quickLook ? "this thumbnail cache" : "this location"
        if posixCode == EPERM || posixCode == EACCES { return "macOS denied access to \(subject)." }
        switch kind {
        case .limit: return "The scan reached an inspection limit before \(subject) was fully measured."
        case .changed: return "\(subject.prefix(1).uppercased() + String(subject.dropFirst())) changed or disappeared during measurement."
        case .read, .metadata: return "\(subject.prefix(1).uppercased() + String(subject.dropFirst())) could not be fully inspected."
        }
    }

    static func from(_ error: Error, operation: String, entry: String? = nil,
                     kind: Kind = .read) -> Self {
        if let issue = (error as NSError).userInfo[errorKey] as? Self {
            var result = issue
            if let entry, result.entry == nil || result.entry.map({ entry.hasSuffix("/" + $0) }) == true { result.entry = entry }
            return result
        }
        if error is PersonalCacheScanLimitReached { return .init(kind: .limit, operation: operation, entry: entry) }
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let value = current else { break }
            if value.domain == NSPOSIXErrorDomain {
                let code = Int32(exactly: value.code)
                return .init(kind: code == ENOENT ? .changed : kind, operation: operation, entry: entry, posixCode: code)
            }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .init(kind: kind, operation: operation, entry: entry)
    }
}

struct PersonalCacheFolder: Identifiable, Sendable {
    let name: String
    let inode: UInt64
    let device: UInt64
    let bytes: Int64
    let issue: String?
    let isProtected: Bool
    let measurementComplete: Bool

    var location: PersonalReviewLocation? = nil
    var sourceRoot: URL? = nil
    var canDeleteAfterReview = false
    var appBundleIdentifier: String? = nil
    var displayName: String? = nil
    var requiresReview = false
    var modifiedAt: Date? = nil
    var recipeIdentity: String? = nil
    var cleanupAccessIssue: String? = nil
    var measurementLimited = false
    var isLooseFile = false
    var unfinishedDownloadSnapshot: UnfinishedDownloadSnapshot? = nil
    /// A failed scope/discovery is not a detected physical item.
    var isLocationStatus = false
    var isManagedInspection = false
    var locationStatusKind: PersonalCacheLocationStatusKind = .measurement
    var measurementIssue: PersonalCacheMeasurementIssue? = nil
    var id: String {
        if isLocationStatus {
            let fields = [location?.rawValue ?? "", sourceRoot?.path ?? "", name, issue ?? "", locationStatusKind.rawValue,
                          measurementIssue?.message ?? ""]
            return "location-status:" + SHA256.hash(data: Data(fields.joined(separator: "\0").utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        if let sourceRoot { return sourceRoot.standardizedFileURL.path + "/" + name }
        return (location.map { $0.rawValue + "/" } ?? "") + name
    }
    var isOwnStorage: Bool {
        PersonalStorageProtection.isOwnStorage(name) || appBundleIdentifier.map(PersonalStorageProtection.isOwnStorage) == true
    }
    var cleanupDescription: String { PersonalCacheGuidance.description(for: self) }

    var canClean: Bool { !isLocationStatus && isCacheCleanupScope && location != .orphans && location != .unfinishedDownloads && !isOwnStorage && measurementComplete && !isProtected && !requiresReview && issue == nil && cleanupAccessIssue == nil && bytes > 0 }

    /// A known folder stopped by a scan limit is not a measured empty folder.
    /// Keep it visible and blocked; genuinely empty/unavailable rows stay omitted.
    var isVisibleForCleanup: Bool {
        !isLocationStatus && (isManagedInspection || (location == .unfinishedDownloads && unfinishedDownloadSnapshot != nil) || bytes > 0 || !measurementComplete)
    }

    /// Review visibility is independent of permission to delete.
    var needsReview: Bool { isVisibleForCleanup && !canClean }

    var canReviewForCleanup: Bool {
        guard !isLocationStatus else { return false }
        if location == .unfinishedDownloads {
            return unfinishedDownloadSnapshot != nil && canDeleteAfterReview && requiresReview && !isProtected
                && measurementComplete && inode != 0 && device != 0 && cleanupAccessIssue == nil
        }
        return isCacheCleanupScope && (!isActivityProtected || allowsReviewedInUseCleanup) && !isOwnStorage && needsReview && measurementComplete && inode != 0 && device != 0 && cleanupAccessIssue == nil
    }

    private var isCacheCleanupScope: Bool {
        guard unfinishedDownloadSnapshot == nil || location == .unfinishedDownloads else { return false }
        // Keep these locations visible in measured storage, never in cleanup.
        return (!isLooseFile || (location == .unfinishedDownloads && unfinishedDownloadSnapshot != nil))
            && (location.map { ![PersonalReviewLocation.containers, .ollama, .movies, .systemUpdates, .quickLook].contains($0) } ?? true)
    }

    var cleanupBlockReason: String? {
        if isLocationStatus { return issue ?? "This location has not been measured; it is not a cleanup item." }
        guard !canClean && !canReviewForCleanup else { return nil }
        if isLooseFile && location != .unfinishedDownloads { return "Loose files are included in measured storage. Review them in Finder; folder cleanup is disabled." }
        if isOwnStorage { return "Elephanto keeps its own app data; cleanup is disabled" }
        if isActivityProtected { return activityRecoveryHelp ?? issue }
        if !isCacheCleanupScope {
            switch location {
            case .ollama: return "Downloaded models are not disposable caches; manage them in Ollama."
            case .containers: return "App containers include documents and settings. Size is shown for inspection; cleanup is disabled."
            case .movies: return "Videos are shown for inspection; cache cleanup is disabled."
            case .quickLook: return "macOS manages Quick Look thumbnails. Size is shown for inspection; cleanup is disabled."
            default: return "macOS manages update downloads. Size is shown for inspection; cleanup is disabled."
            }
        }
        return cleanupAccessIssue ?? (!measurementComplete ? Self.incompleteCleanupReason : issue)
            ?? "This folder cannot be safely cleared. Scan again after checking its access."
    }

    var reviewWarning: String? {
        guard needsReview else { return nil }
        if isOwnStorage { return cleanupBlockReason }
        if let cleanupAccessIssue { return cleanupAccessIssue }
        if !measurementComplete { return measurementIssue?.publicMessage(location: location) ?? Self.incompleteCleanupReason }
        if isActivityProtected { return activityRecoveryHelp ?? issue }
        if !isCacheCleanupScope { return cleanupBlockReason }
        if location == .systemCaches { return "System cache. Reviewed authorizes cleanup; macOS permissions still apply." }
        guard let issue else { return "Review these contents before authorizing deletion." }
        return issue.replacingOccurrences(of: "cleanup is disabled", with: "explicit Reviewed authorization is required")
            .replacingOccurrences(of: "whole-container cleanup is disabled", with: "Reviewed authorizes deleting these contents")
            .replacingOccurrences(of: "Elephanto excludes its own caches from cleanup", with: "Elephanto is using this cache. Clearing it may interrupt the app")
            .replacingOccurrences(of: "Elephanto excludes system and updater caches from cleanup", with: "System or updater cache. Clearing it may disrupt updates")
    }

    private static let incompleteCleanupReason = "Some contents could not be inspected. Check folder access and scan again before selecting it for cleanup."
    private static let activityIssue = "Related app or developer tool is running. Close it and scan again."
    private static let activityUnavailableIssue = "App or developer-tool activity could not be verified. Scan again before selecting this cache."
    var isActivityProtected: Bool { isProtected && (issue == Self.activityIssue || issue == Self.activityUnavailableIssue) }
    var allowsReviewedInUseCleanup: Bool {
        issue == Self.activityIssue && isProtected && canDeleteAfterReview && isRebuildableCacheForInUseReview
    }
    private var isRebuildableCacheForInUseReview: Bool {
        if isPhaseAInUseCacheScope { return true }
        switch location {
        case .caches: return true
        case .applicationSupportCaches, .browserProfiles, .communicationCaches:
            return ["Cache", "Code Cache", "GPUCache", "ShaderCache", "DawnWebGPUCache", "DawnGraphiteCache",
                "GraphiteDawnCache", "GrShaderCache", "GPUPersistentCache", "CachedData", "component_crx_cache", "cache2"].contains(name)
        case .developer: return appBundleIdentifier?.hasPrefix("developer-project:") == false
        default: return false
        }
    }

    /// The aggregator re-discovers and binds these recipes at confirmation and cleanup.
    var needsPhaseARecipeValidation: Bool {
        location == .containerCaches || ((location == .browserProfiles || location == .communicationCaches)
            && ["Previews", "CacheStorage"].contains(name))
    }

    private var isPhaseAInUseCacheScope: Bool {
        guard let sourceRoot, sourceRoot.isFileURL,
              sourceRoot.host == nil || sourceRoot.host == "" || sourceRoot.host == "localhost",
              let appBundleIdentifier, !appBundleIdentifier.isEmpty,
              !appBundleIdentifier.contains("/"), !isOwnStorage else { return false }
        if location == .containerCaches {
            let parts = Array(sourceRoot.pathComponents.suffix(6))
            return parts.count == 6 && parts[0] == "Library" && parts[1] == "Containers"
                && parts[2] == appBundleIdentifier && Array(parts.suffix(3)) == ["Data", "Library", "Caches"]
        }
        if location == .communicationCaches && name == "Previews" {
            return appBundleIdentifier == "com.apple.MobileSMS"
                && Array(sourceRoot.pathComponents.suffix(3)) == ["Library", "Messages", "Caches"]
        }
        guard name == "CacheStorage", sourceRoot.lastPathComponent == "Service Worker" else { return false }
        if location == .communicationCaches { return appBundleIdentifier == "com.microsoft.teams2" }
        return location == .browserProfiles && ["com.google.chrome", "com.microsoft.edgemac",
            "company.thebrowser.browser", "company.thebrowser.dia"].contains(appBundleIdentifier.lowercased())
    }
    var activityRecoveryHelp: String? {
        guard issue == Self.activityIssue, measurementComplete, cleanupAccessIssue == nil, isCacheCleanupScope else { return nil }
        if allowsReviewedInUseCleanup {
            return "The related app or tool is running. Reviewed allows clearing this rebuildable cache. It may be recreated immediately; the app may need to restart."
        }
        return "Close the related app, then scan again to make this cache eligible for review or cleanup."
    }

    mutating func isProtectedForActivity(unverified: Bool = false, reviewable: Bool = true) {
        // Preserve existing protection and errors that cannot be made selectable by closing an app.
        guard isCacheCleanupScope, !isOwnStorage, measurementComplete, cleanupAccessIssue == nil,
              !isProtected || canDeleteAfterReview, issue == nil || canDeleteAfterReview else { return }
        self = PersonalCacheFolder(name: name, inode: inode, device: device, bytes: bytes,
            issue: unverified ? Self.activityUnavailableIssue : Self.activityIssue,
            isProtected: true, measurementComplete: measurementComplete, location: location,
            sourceRoot: sourceRoot, canDeleteAfterReview: reviewable && !unverified && isRebuildableCacheForInUseReview, appBundleIdentifier: appBundleIdentifier,
            displayName: displayName, requiresReview: requiresReview, modifiedAt: modifiedAt,
            recipeIdentity: recipeIdentity, cleanupAccessIssue: cleanupAccessIssue,
            isLooseFile: isLooseFile, unfinishedDownloadSnapshot: unfinishedDownloadSnapshot, isLocationStatus: isLocationStatus,
            locationStatusKind: locationStatusKind, measurementIssue: measurementIssue)
    }

    mutating func requiringExplicitReview(_ explanation: String) {
        let limited = measurementLimited
        self = PersonalCacheFolder(name: name, inode: inode, device: device, bytes: bytes,
            issue: explanation, isProtected: isProtected, measurementComplete: measurementComplete,
            location: location, sourceRoot: sourceRoot, canDeleteAfterReview: true,
            appBundleIdentifier: appBundleIdentifier, displayName: displayName, requiresReview: true, modifiedAt: modifiedAt,
            recipeIdentity: recipeIdentity, cleanupAccessIssue: cleanupAccessIssue,
            isLooseFile: isLooseFile, unfinishedDownloadSnapshot: unfinishedDownloadSnapshot, isLocationStatus: isLocationStatus,
            locationStatusKind: locationStatusKind, measurementIssue: measurementIssue)
        measurementLimited = limited
    }

}

private struct PersonalCacheCleanupAccessError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

struct PersonalCacheScanProgress: Sendable, Equatable {
    let measuredBytes: Int64
    let foldersChecked: Int
    var bytesByLocation: [PersonalReviewLocation: Int64] = [:]
    func bytes(in locations: Set<PersonalReviewLocation>) -> Int64 {
        if locations.contains(.all) { return measuredBytes }
        return PersonalCacheReviewAccounting.total(locations.map { bytesByLocation[$0] ?? 0 })
    }
}

struct PersonalCacheScan: Sendable {
    let folders: [PersonalCacheFolder]
    let rootFileBytes: Int64
    let measurementComplete: Bool
    var readableLocations: Set<PersonalReviewLocation> = []
    /// Positive structured EACCES/EPERM evidence; a budget stop is not denial.
    var accessDeniedCount = 0
    var rootEnumerationComplete = true
    var managedInventory: PersonalCacheManagedInventory? = nil

    /// Measurement is independent of cleanup eligibility. A measured protected
    /// or review-only folder must not inflate the amount that can be deleted.
    var measuredBytes: Int64 { folders.filter { !$0.isLocationStatus }.reduce(0) { $0 + $1.bytes } }
    var cleanableBytes: Int64 { folders.filter(\.canClean).reduce(0) { $0 + $1.bytes } }

    /// A partial scan with no readable folders is not a measured zero.
    var isUnavailable: Bool {
        !measurementComplete && readableLocations.isEmpty && !folders.contains { !$0.isLocationStatus && $0.measurementComplete }
    }
}

/// One classification supplies both the measured review total and its selectable subset.
struct PersonalCacheReviewAccounting: Sendable {
    let readyBytes: Int64
    let reviewBytes: Int64
    let eligibleReviewBytes: Int64
    let blockedReviewBytes: Int64
    let inspectionLocationBytes: Int64
    let inspectionLocations: Set<PersonalReviewLocation>
    let eligibleReviewCount: Int
    let blockedReviewCount: Int
    let blockedMeasurementIncomplete: Bool

    static func total(_ bytes: [Int64]) -> Int64 {
        bytes.reduce(0) { result, value in
            let (sum, overflow) = result.addingReportingOverflow(max(0, value))
            return overflow ? Int64.max : sum
        }
    }
    init(folders: [PersonalCacheFolder]) {
        let unique = Array(Dictionary(folders.filter { !$0.isLocationStatus }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values)
        let review = unique.filter(\.needsReview)
        let eligible = review.filter(\.canReviewForCleanup)
        let blocked = review.filter { !$0.canReviewForCleanup }
        readyBytes = Self.total(unique.filter(\.canClean).map(\.bytes))
        reviewBytes = Self.total(review.map(\.bytes))
        eligibleReviewBytes = Self.total(eligible.map(\.bytes))
        blockedReviewBytes = Self.total(blocked.map(\.bytes))
        eligibleReviewCount = eligible.count; blockedReviewCount = blocked.count
        blockedMeasurementIncomplete = blocked.contains { !$0.measurementComplete }

        // This is a subset of blocked bytes, never additional space or a cleanup estimate.
        var locations = Set<PersonalReviewLocation>()
        var measured: Int64 = 0
        for folder in blocked where folder.bytes > 0 {
            guard let location = folder.location, location == .ollama || location == .movies else { continue }
            locations.insert(location)
            measured = Self.total([measured, folder.bytes])
        }
        inspectionLocationBytes = measured
        inspectionLocations = locations
    }
    static func breakdown(eligible: Int64, blocked: Int64, incomplete: Bool) -> String {
        func size(_ n: Int64) -> String { n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        return "\(size(eligible)) eligible after review · " + (incomplete ? "at least " : "")
            + "\(size(blocked)) Protected or Blocked"
    }
    var breakdown: String { Self.breakdown(eligible: eligibleReviewBytes, blocked: blockedReviewBytes,
                                          incomplete: blockedMeasurementIncomplete) }
}

/// Dashboard numbers only. Last-known amounts never restore rows or cleanup eligibility.
struct PersonalCacheDashboardAmounts: Equatable, Sendable {
    let safeBytes: Int64
    let reviewBytes: Int64
    let eligibleReviewBytes: Int64
    let blockedReviewBytes: Int64
    let blockedReviewIncomplete: Bool
    let hasInUseReview: Bool
    let reviewIncomplete: Bool
    let reviewIsLastKnown: Bool
    let safeIsLastKnown: Bool
    let safeIncomplete: Bool
    private let safeHistory: [String: Int64]
    private let reviewHistory: [String: Int64]

    init(snapshot: PersonalCacheScan, previous: Self? = nil) {
        func total<S: Sequence>(_ amounts: S) -> Int64 where S.Element == Int64 {
            amounts.reduce(0) { amount, bytes in
                let (sum, overflow) = amount.addingReportingOverflow(max(0, bytes))
                return overflow ? Int64.max : sum
            }
        }

        let safeFolders = snapshot.folders.filter(\.canClean)
        let reviewFolders = snapshot.folders.filter(\.needsReview)
        let accounting = PersonalCacheReviewAccounting(folders: snapshot.folders)
        let currentSafeBytes = accounting.readyBytes
        let currentReviewBytes = accounting.reviewBytes
        var rememberedSafe = snapshot.measurementComplete ? [:] : previous?.safeHistory ?? [:]
        var rememberedReview = snapshot.measurementComplete ? [:] : previous?.reviewHistory ?? [:]

        for folder in snapshot.folders {
            // Unavailable placeholders use zero identities; they do not establish new protection.
            let knownHardProtection = folder.isProtected && !folder.isActivityProtected
                && folder.inode != 0 && folder.device != 0
            let knownReviewClassification = folder.isActivityProtected
                || (!folder.canClean && !folder.isProtected && folder.canDeleteAfterReview)
            if folder.measurementComplete || folder.canClean || knownHardProtection {
                rememberedReview[folder.id] = nil
            }
            if folder.measurementComplete || knownReviewClassification || knownHardProtection {
                rememberedSafe[folder.id] = nil
            }
        }
        for folder in safeFolders where folder.bytes > 0 { rememberedSafe[folder.id] = folder.bytes }
        for folder in reviewFolders where folder.bytes > 0 { rememberedReview[folder.id] = folder.bytes }
        safeHistory = rememberedSafe
        reviewHistory = rememberedReview

        let rememberedReviewBytes = total(rememberedReview.values)
        reviewIsLastKnown = currentReviewBytes == 0 && snapshot.isUnavailable && rememberedReviewBytes > 0
        reviewBytes = reviewIsLastKnown ? rememberedReviewBytes : currentReviewBytes
        eligibleReviewBytes = reviewIsLastKnown ? 0 : accounting.eligibleReviewBytes
        blockedReviewBytes = reviewIsLastKnown ? reviewBytes : accounting.blockedReviewBytes
        blockedReviewIncomplete = reviewIsLastKnown || accounting.blockedMeasurementIncomplete
        reviewIncomplete = !snapshot.measurementComplete || reviewFolders.contains { !$0.measurementComplete }
        hasInUseReview = reviewFolders.contains { $0.isActivityProtected && $0.bytes > 0 }

        let rememberedSafeBytes = total(rememberedSafe.values)
        safeIsLastKnown = currentSafeBytes == 0 && snapshot.isUnavailable && rememberedSafeBytes > 0
        safeBytes = safeIsLastKnown ? rememberedSafeBytes : currentSafeBytes
        safeIncomplete = !snapshot.measurementComplete
    }

    private init(afterFailure previous: Self) {
        safeBytes = previous.safeBytes
        reviewBytes = previous.reviewBytes
        eligibleReviewBytes = 0
        blockedReviewBytes = previous.reviewBytes
        blockedReviewIncomplete = true
        hasInUseReview = false
        reviewIncomplete = true
        reviewIsLastKnown = previous.reviewBytes > 0
        safeIsLastKnown = previous.safeBytes > 0
        safeIncomplete = true
        safeHistory = previous.safeHistory
        reviewHistory = previous.reviewHistory
    }

    func retainingAfterFailure() -> Self { Self(afterFailure: self) }
}

/// Structured per-folder outcomes keep presentation independent of localized error text.
struct PersonalCacheCleanupDetail: Identifiable, Sendable {
    enum Disposition: Sendable { case skipped, incomplete }
    let folder: PersonalCacheFolder
    let reason: String
    let disposition: Disposition
    var runningApp = false
    var id: String { folder.id }
    var parentPath: String? { folder.sourceRoot?.standardizedFileURL.path }
    var title: String { folder.displayName ?? folder.name }
    var groupTitle: String {
        let suffix = " · " + folder.name
        return title.hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title
    }
}

struct PersonalCacheCleanResult: Sendable {
    let cleanedFolders: Int
    let problems: [String]
    var skippedFolders = 0
    var cleanedBytes: Int64 = 0
    var cleanedSizeComplete = true
    var requestedBytes: Int64? = nil
    var details: [PersonalCacheCleanupDetail] = []
    var trashRefreshID = UUID()
    var savingsWarning: String? = nil
    var includedUnfinishedDownloads = false
    var movedUnfinishedDownloadIDs: Set<String> = []
    /// Monotonic durations; absent on historical/uninstrumented outcomes.
    var timing: PersonalCacheCleanupTiming? = nil
    var didMoveToTrash = false

    var canDrawCleanupSuccess: Bool {
        didMoveToTrash && cleanedFolders > 0 && problems.isEmpty &&
            skippedFolders == 0 && incompleteFolders == 0 && cleanedSizeComplete && savingsWarning == nil
    }

    var incompleteFolders: Int {
        max(max(0, problems.count - skippedFolders),
            Set(details.filter { $0.disposition == .incomplete }.map(\.id)).count)
    }

    var cacheRecreationNote: String? {
        guard cleanedBytes > 0,
              !includedUnfinishedDownloads || cleanedFolders > movedUnfinishedDownloadIDs.count else { return nil }
        return "Apps may recreate caches. If an app was open, restart it if needed."
    }

    var summary: String {
        let completed = "Cleanup finished for \(cleanedFolders) \(includedUnfinishedDownloads ? "item(s)" : "folder(s)")."
        let recovery = includedUnfinishedDownloads
            ? " Selected unfinished downloads moved whole to Trash and may no longer be resumable. Space is released when Trash is emptied."
            : " Contents were moved to Trash. Space is released when Trash is emptied. Apps may recreate cache files."
        return problems.isEmpty ? completed + recovery
            : completed + " \(skippedFolders) skipped; \(incompleteFolders) could not be fully cleaned. Some contents may already have been removed. See details."
    }
}

struct PersonalCacheCleanupTiming: Codable, Equatable, Sendable {
    var preparationSeconds: TimeInterval = 0
    var moveSeconds: TimeInterval = 0
    var refreshSeconds: TimeInterval = 0
    /// Actual confirmation click to results readiness. Old receipts and
    /// pre-confirmation checks have no user-facing cleanup total.
    var confirmedElapsedSeconds: TimeInterval? = nil
    var totalSeconds: TimeInterval { preparationSeconds + moveSeconds + refreshSeconds }
    var confirmedLabel: String? {
        guard let confirmedElapsedSeconds, confirmedElapsedSeconds.isFinite, confirmedElapsedSeconds >= 0 else { return nil }
        return String(format: "%.2f seconds", confirmedElapsedSeconds)
    }
}

enum PersonalCacheCleanupMetrics {
    /// The cleanup pass is serial. Time the filesystem calls separately from
    /// validation and accounting, including calls that throw after a partial move.
    struct TrashMoves: Sendable {
        let confirmedAt: TimeInterval
        var nativeAttempts = 0
        var disposableAttempts = 0
        var successes = 0
        var failures = 0
        var moverSeconds: TimeInterval = 0
        var liveActivityChecks = 0
        var liveActivitySeconds: TimeInterval = 0
        var wholeTreeChecks = 0
        var wholeTreeCheckSeconds: TimeInterval = 0
        var postActivityTreeChecks = 0
        var postActivityTreeCheckSeconds: TimeInterval = 0
        var confirmedToLastMoveSeconds: TimeInterval?

        mutating func record(disposable: Bool, succeeded: Bool, started: TimeInterval, ended: TimeInterval) {
            if disposable { disposableAttempts += 1 } else { nativeAttempts += 1 }
            moverSeconds += max(0, ended - started)
            if succeeded {
                successes += 1
                confirmedToLastMoveSeconds = max(0, ended - confirmedAt)
            } else {
                failures += 1
            }
        }
    }

    // Scope observations to this confirmed cleanup. Unrelated Trash activity
    // in other tasks must never contribute to its count or completion time.
    @TaskLocal static var activeMoves: OSAllocatedUnfairLock<TrashMoves>?

    enum ValidationStage { case liveActivity, wholeTree, postActivityTree }

    static func timeValidation<T>(_ stage: ValidationStage, _ operation: () throws -> T) rethrows -> T {
        guard let metrics = activeMoves else { return try operation() }
        let started = ProcessInfo.processInfo.systemUptime
        defer {
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
            metrics.withLock {
                switch stage {
                case .liveActivity:
                    $0.liveActivityChecks += 1; $0.liveActivitySeconds += elapsed
                case .wholeTree:
                    $0.wholeTreeChecks += 1; $0.wholeTreeCheckSeconds += elapsed
                case .postActivityTree:
                    $0.postActivityTreeChecks += 1; $0.postActivityTreeCheckSeconds += elapsed
                }
            }
        }
        return try operation()
    }

    /// Local diagnostics requested for cleanup investigations. No paths or app
    /// names are logged, and nothing is sent to a service.
    static func record(operation: UUID, phase: String, timing: PersonalCacheCleanupTiming,
                       selected: Int, finished: Int = 0, skipped: Int = 0,
                       incomplete: Int = 0, movedBytes: Int64 = 0, moves: TrashMoves? = nil) {
        var fields: [String: Any] = ["operation": operation.uuidString, "phase": phase,
            "selected": selected, "finished": finished, "skipped": skipped,
            "incomplete": incomplete, "movedBytes": movedBytes,
            "preparationSeconds": timing.preparationSeconds, "moveSeconds": timing.moveSeconds,
            "refreshSeconds": timing.refreshSeconds, "operationSeconds": timing.totalSeconds]
        if let elapsed = timing.confirmedElapsedSeconds { fields["confirmedElapsedSeconds"] = elapsed }
        if let moves {
            fields["nativeTrashAttempts"] = moves.nativeAttempts
            fields["disposableTrashAttempts"] = moves.disposableAttempts
            fields["successfulTrashMoves"] = moves.successes
            fields["failedTrashMoves"] = moves.failures
            fields["trashMoverSeconds"] = moves.moverSeconds
            fields["liveActivityChecks"] = moves.liveActivityChecks
            fields["liveActivitySeconds"] = moves.liveActivitySeconds
            fields["wholeTreeChecks"] = moves.wholeTreeChecks
            fields["wholeTreeCheckSeconds"] = moves.wholeTreeCheckSeconds
            fields["postActivityTreeChecks"] = moves.postActivityTreeChecks
            fields["postActivityTreeCheckSeconds"] = moves.postActivityTreeCheckSeconds
            fields["validationAndOverheadSeconds"] = max(0, timing.moveSeconds - moves.moverSeconds)
            if let elapsed = moves.confirmedToLastMoveSeconds { fields["confirmedToLastMoveSeconds"] = elapsed }
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let message = String(data: bytes, encoding: .utf8) else { return }
        NSLog("ElephantoCleanupMetrics %@", message)
    }
}

/// Confirmation is a per-folder read-only preflight. A rejected tree must not
/// prevent unrelated eligible folders from reaching the user's confirmation.
struct PersonalCacheCleanupPreparation: Sendable {
    let folders: [PersonalCacheFolder]
    let blockedFolders: [PersonalCacheFolder]
    var problems: [String] {
        blockedFolders.map { "\($0.name): \($0.cleanupAccessIssue ?? "This folder cannot be safely cleared.")" }
    }
    var skippedNotice: String {
        guard !blockedFolders.isEmpty else { return "" }
        let containsDownloads = blockedFolders.contains { $0.location == .unfinishedDownloads }
        let noun = containsDownloads ? (blockedFolders.count == 1 ? "item stays" : "items stay")
            : (blockedFolders.count == 1 ? "folder stays" : "folders stay")
        return "\n\(blockedFolders.count) blocked \(noun) untouched."
    }
    func combining(_ result: PersonalCacheCleanResult) -> PersonalCacheCleanResult {
        PersonalCacheCleanResult(cleanedFolders: result.cleanedFolders,
            problems: problems + result.problems,
            skippedFolders: blockedFolders.count + result.skippedFolders,
            cleanedBytes: result.cleanedBytes, cleanedSizeComplete: result.cleanedSizeComplete, requestedBytes: result.requestedBytes,
            details: blockedFolders.map { .init(folder: $0,
                reason: $0.cleanupAccessIssue ?? "This folder cannot be safely cleared.", disposition: .skipped) } + result.details,
            includedUnfinishedDownloads: result.includedUnfinishedDownloads
                || folders.contains(where: { $0.location == .unfinishedDownloads })
                || blockedFolders.contains(where: { $0.location == .unfinishedDownloads }),
            movedUnfinishedDownloadIDs: result.movedUnfinishedDownloadIDs, timing: result.timing,
            didMoveToTrash: result.didMoveToTrash)
    }
}

/// Reviewed is an acknowledgement; the badge separately describes eligibility.
enum PersonalCacheReviewAvailability {
    static func label(for folders: [PersonalCacheFolder]) -> String? {
        let review = folders.filter(\.needsReview)
        guard !review.isEmpty else { return nil }
        let eligible = review.filter(\.canReviewForCleanup).count
        if review.allSatisfy({ $0.activityRecoveryHelp != nil }) { return "Running app" }
        if eligible == review.count { return "Eligible to Clean" }
        if eligible > 0 { return "Some Eligible to Clean" }
        return "Blocked"
    }
}

/// Normal review finishes every discovered cache. Explicit limits remain available for
/// bounded probes/tests; cancellation is checked throughout discovery and traversal.
struct PersonalCacheScanLimits: Sendable {
    var maximumEntries = Int.max
    var maximumDuration: TimeInterval = .infinity
    var now: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    static let `default` = Self()
}

private struct PersonalCacheScanLimitReached: LocalizedError {
    var errorDescription: String? { "Scan limit reached. Some folders could not be fully measured; scan again to refresh." }
}

/// Owned by one synchronous scan, including its nested folders and location stores.
fileprivate final class PersonalCacheScanBudget {
    private var remaining: Int
    private let deadline: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let parent: PersonalCacheScanBudget?
    private(set) var exhausted = false
    private(set) var accessDeniedCount = 0
    private struct AllocationID: Hashable { let device: dev_t; let inode: ino_t }
    // An environment can also sit under a separately measured project cache.
    // Reserve its directory once, rather than retaining every single-link file.
    private var environmentRoots: Set<AllocationID> = []
    func reserveEnvironmentRoots(_ recipes: [PersonalCacheRecipe]) {
        for recipe in recipes where recipe.isPythonEnvironment {
            guard let leaf = recipe.leaf,
                  let fd = try? PersonalCacheStore(root: recipe.parent, readOnlyReview: true).inspectionRootDescriptor() else { continue }
            defer { close(fd) }
            var info = stat()
            if fstatat(fd, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR {
                environmentRoots.insert(AllocationID(device: info.st_dev, inode: info.st_ino))
            }
        }
    }
    func measuredAsEnvironment(_ info: stat) -> Bool {
        !environmentRoots.isEmpty && environmentRoots.contains(AllocationID(device: info.st_dev, inode: info.st_ino))
    }
    private final class AllocationClaims { var owners: [AllocationID: String] = [:] }
    private var allocationClaims: AllocationClaims?
    private var inspectionOwner: String?
    private var localInspectionFiles: Set<AllocationID> = []
    private var earlierSharedFiles: Set<AllocationID> = []
    private var earlierSharedOverflow = false
    func partitionInspectionAllocations() { allocationClaims = AllocationClaims() }
    func bindInspectionOwner(_ owner: String) { inspectionOwner = owner }
    private func earlierSharedProof(_ id: AllocationID) -> (seen: Bool, complete: Bool) {
        if let parent { return parent.earlierSharedProof(id) }
        return (earlierSharedFiles.contains(id), !earlierSharedOverflow)
    }
    func claimInspectionAllocation(_ info: stat, owner: String? = nil) -> (include: Bool, complete: Bool) {
        let id = AllocationID(device: info.st_dev, inode: info.st_ino)
        let owner = inspectionOwner ?? owner
        if inspectionOwner != nil, !localInspectionFiles.insert(id).inserted { return (false, true) }
        if let allocationClaims, let owner {
            if info.st_nlink > 1, let proof = parent?.earlierSharedProof(id) {
                if proof.seen { return (false, true) }
                if !proof.complete { return (false, false) }
            }
            if let existing = allocationClaims.owners[id] { return (existing == owner, true) }
            allocationClaims.owners[id] = owner
            return (true, true)
        }
        if let parent { return parent.claimInspectionAllocation(info, owner: owner) }
        // Preserve existing measurements; only remember bounded positive proof
        // so the additional inventory does not count their hard links again.
        if info.st_nlink > 1 {
            if earlierSharedFiles.count < 100_000 { earlierSharedFiles.insert(id) }
            else if !earlierSharedFiles.contains(id) { earlierSharedOverflow = true }
        }
        return (true, true)
    }
    var allocationObserver: ((Int64) -> Void)?
    func recordMeasuredAllocation(_ bytes: Int64) {
        if let allocationObserver { allocationObserver(max(0, bytes)) }
        else { parent?.recordMeasuredAllocation(bytes) }
    }
    func recordAccessError(_ error: Error) {
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain, [Int(EACCES), Int(EPERM)].contains(failure.code) {
            recordAccessCode(Int32(failure.code))
        } else if let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError { recordAccessError(underlying) }
    }
    func recordAccessCode(_ code: Int32) {
        guard code == EACCES || code == EPERM else { return }
        accessDeniedCount += 1; parent?.recordAccessCode(code)
    }

    init(_ limits: PersonalCacheScanLimits) {
        remaining = limits.maximumEntries == Int.max ? Int.max : max(0, min(limits.maximumEntries, 1_000_000))
        now = limits.now
        parent = nil
        let duration = limits.maximumDuration == .infinity ? .infinity
            : limits.maximumDuration.isFinite ? max(0, min(limits.maximumDuration, 60)) : 0
        deadline = duration == .infinity ? .infinity : now() + duration
    }

    func check(consumeEntry: Bool = false) throws {
        // Child deadlines never outlive their parent. Only an entirely
        // untimed chain can skip the clock; entry caps and cancellation remain.
        try check(consumeEntry: consumeEntry, at: deadline == .infinity ? 0 : now())
    }

    /// Directory listing reserves entries before metadata is read. Exhausting
    /// that reservation must not discard metadata work already paid for, but it
    /// must still stop at the original deadline or cancellation.
    func checkReservedEntry() throws {
        try checkReservedEntry(at: deadline == .infinity ? 0 : now())
    }

    private func checkReservedEntry(at instant: TimeInterval) throws {
        try Task.checkCancellation()
        guard instant < deadline else {
            exhausted = true
            throw PersonalCacheScanLimitReached()
        }
        try parent?.checkReservedEntry(at: instant)
    }

    /// A new target has no reserved entry work yet, unlike a listed child.
    func checkNewTarget() throws {
        try check()
        guard remaining > 0 else {
            exhausted = true
            throw PersonalCacheScanLimitReached()
        }
    }

    var limitReached: Bool { exhausted || parent?.limitReached == true }

    var diagnosticStatus: [String: Any] {
        ["remainingEntries": remaining, "deadlineReached": now() >= deadline,
         "exhausted": exhausted, "accessDeniedCount": accessDeniedCount]
    }

    private init(recipeOf parent: PersonalCacheScanBudget, remainingTargets: Int, minimumEntries: Int) {
        environmentRoots = parent.environmentRoots
        self.parent = parent
        now = parent.now
        let targets = max(1, remainingTargets)
        remaining = min(parent.remaining, max(minimumEntries, parent.remaining / targets))
        // Reserve deterministic entry work, not a subsecond wall-clock slice.
        // Nested time slices made unchanged folders vary with filesystem warmth.
        // Every child still checks the original aggregate deadline.
        deadline = parent.deadline
    }

    func recipeBudget(remainingTargets: Int, minimumEntries: Int = 1) -> PersonalCacheScanBudget {
        PersonalCacheScanBudget(recipeOf: self, remainingTargets: remainingTargets, minimumEntries: minimumEntries)
    }

    private init(bounded parent: PersonalCacheScanBudget, maximumEntries: Int, maximumDuration: TimeInterval) {
        environmentRoots = parent.environmentRoots
        self.parent = parent; now = parent.now
        remaining = min(parent.remaining, maximumEntries)
        deadline = min(parent.deadline, now() + maximumDuration)
    }

    func boundedBudget(maximumEntries: Int, maximumDuration: TimeInterval) -> PersonalCacheScanBudget {
        PersonalCacheScanBudget(bounded: self, maximumEntries: maximumEntries, maximumDuration: maximumDuration)
    }

    private func check(consumeEntry: Bool, at instant: TimeInterval) throws {
        try Task.checkCancellation()
        guard !exhausted, instant < deadline, !consumeEntry || remaining > 0 else {
            exhausted = true
            throw PersonalCacheScanLimitReached()
        }
        try parent?.check(consumeEntry: consumeEntry, at: instant)
        if consumeEntry { remaining -= 1 }
    }
}

/// Identity changes are race evidence; errno is meaningful only after a failed syscall.
enum PersonalCacheDirectoryValidation: Equatable {
    case matching, changed, failed(Int32)
    static func validate(_ descriptor: Int32, expected: stat) -> Self {
        var opened = stat()
        guard fstat(descriptor, &opened) == 0 else { return .failed(errno) }
        return opened.st_ino == expected.st_ino && opened.st_dev == expected.st_dev ? .matching : .changed
    }
}

/// Inspects immediate folders in an explicitly selected personal storage root.
/// Every descendant is opened relative to an already verified directory descriptor.
/// Darwin returns variable-sized records; taking d_name as a Swift tuple can
/// copy all 1,024 bytes beyond the final short record in libc's buffer.
enum StorageDirectoryEntryName {
    static func read(_ entry: UnsafePointer<dirent>) throws -> String {
        let raw = UnsafeRawPointer(entry)
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        let recordLength = Int(raw.loadUnaligned(fromByteOffset: MemoryLayout<dirent>.offset(of: \.d_reclen)!, as: UInt16.self))
        let nameLength = Int(raw.loadUnaligned(fromByteOffset: MemoryLayout<dirent>.offset(of: \.d_namlen)!, as: UInt16.self))
        guard recordLength > nameOffset, nameLength > 0,
              nameLength < Int(MAXPATHLEN), nameLength < recordLength - nameOffset else { throw POSIXError(.EIO) }
        let start = raw.advanced(by: nameOffset).assumingMemoryBound(to: UInt8.self)
        let bytes = UnsafeBufferPointer(start: start, count: nameLength)
        guard start[nameLength] == 0, !bytes.contains(0), !bytes.contains(47) else { throw POSIXError(.EIO) }
        guard let name = String(bytes: bytes, encoding: .utf8) else { throw POSIXError(.EILSEQ) }
        return name
    }
}

/// Optional Development-only receipts contain private scan metadata. A shared
/// temporary path is not consent: the opt-in and every output must be owned by
/// this user, private, and reached through pinned non-symlink descriptors.
enum DevelopmentCacheDiagnostics {
    static let directory = URL(fileURLWithPath: "/private/tmp/ElephantoCacheScanDiagnostics", isDirectory: true)

    private static func hasNoACL(_ descriptor: Int32) -> Bool {
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { return false }
        var entry: acl_entry_t?
        errno = 0
        return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1 && errno == EINVAL
    }

    private static func isPrivate(_ descriptor: Int32, kind: mode_t, permissions: mode_t) -> Bool {
        var info = stat()
        return fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == kind
            && info.st_uid == geteuid() && info.st_mode & mode_t(0o7777) == permissions
            && (kind == S_IFDIR || info.st_nlink == 1) && hasNoACL(descriptor)
    }

    private static func receiptCount(_ directory: Int32) -> Int? {
        let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(stream) }
        var count = 0, entries = 0
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 ? count : nil }
            guard !Task.isCancelled, let name = try? StorageDirectoryEntryName.read(UnsafePointer(entry)) else { return nil }
            entries += 1
            guard entries <= 1_024 else { return nil }
            if name.hasSuffix(".json") { count += 1 }
            if count >= 8 { return count }
        }
    }

    /// Requires an existing 0700 directory and 0600 single-link `enabled` file,
    /// both owned by this user without an extended ACL. Does not create,
    /// repair, chmod, or remove an existing opt-in directory.
    /// Unsafe/missing opt-ins silently suppress diagnostics, never the scan.
    @discardableResult
    static func record(in directory: URL = DevelopmentCacheDiagnostics.directory, payload: () -> Data?) -> Bool {
        let parts = directory.pathComponents.filter { $0 != "/" }
        guard !Task.isCancelled, directory.isFileURL, directory.path.hasPrefix("/"),
              !parts.isEmpty, !parts.contains("."), !parts.contains(".."),
              !directory.path.contains("\0") else { return false }
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return false }
        for component in parts {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(parent); parent = next
            guard parent >= 0 else { return false }
        }
        defer { close(parent) }
        guard isPrivate(parent, kind: S_IFDIR, permissions: 0o700) else { return false }
        let marker = openat(parent, "enabled", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard marker >= 0 else { return false }
        defer { close(marker) }
        guard isPrivate(marker, kind: S_IFREG, permissions: 0o600),
              flock(marker, LOCK_EX | LOCK_NB) == 0 else { return false }
        defer { _ = flock(marker, LOCK_UN) }
        guard let count = receiptCount(parent), count < 8, let data = payload(), !Task.isCancelled else { return false }
        let identity = UUID().uuidString
        let temporary = ".receipt-" + identity + ".tmp"
        let descriptor = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor); _ = unlinkat(parent, temporary, 0) }
        guard isPrivate(parent, kind: S_IFDIR, permissions: 0o700),
              isPrivate(descriptor, kind: S_IFREG, permissions: 0o600) else { return false }
        let written = data.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            while offset < bytes.count {
                guard !Task.isCancelled, let address = bytes.baseAddress else { return false }
                let count = Darwin.write(descriptor, address.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        // linkat publishes the complete private file without overwriting any
        // pre-existing entry, including a link. The owned temporary is removed.
        guard written, fsync(descriptor) == 0, !Task.isCancelled,
              isPrivate(parent, kind: S_IFDIR, permissions: 0o700),
              linkat(parent, temporary, parent, identity + ".json", 0) == 0 else { return false }
        return true
    }
}

struct PersonalCacheStore: Sendable {
    let root: URL
    var readOnlyReview = false
    var trashMover: @Sendable (URL) throws -> Void = { try CacheTrashService.move($0) }
    var beforeTrash: @Sendable () throws -> Void = {}
    var modelProtection: @Sendable () -> AIModelInventory.CleanupProtection = {
        AIModelInventory.cleanupProtection(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    // Only the aggregate review store supplies an activity check. A direct
    // store, including one replaying an old selection, defaults to blocked.
    var sharedXcodeIdle: (@Sendable () -> Bool)? = nil

    private func validateToolPolicy(_ entry: PersonalCacheFolder, reviewed: Bool) throws {
        let url = root.appendingPathComponent(entry.name)
        if PersonalCacheToolManagement.isSharedXcodeCache(url) {
            guard reviewed, entry.requiresReview, entry.canDeleteAfterReview,
                  entry.canReviewForCleanup, !entry.isProtected else {
                throw PersonalCacheCleanupAccessError(reason: "Review this shared Xcode cache before cleanup.")
            }
        }
        if let issue = PersonalCacheToolManagement.cleanupIssue(for: url, sharedXcodeIdle: sharedXcodeIdle) {
            throw PersonalCacheCleanupAccessError(reason: issue)
        }
    }

    private func failure(_ message: String, errnoCode: Int32? = nil,
                         measurementIssue: PersonalCacheMeasurementIssue? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: message]
        if let errnoCode { info[NSUnderlyingErrorKey] = NSError(domain: NSPOSIXErrorDomain, code: Int(errnoCode)) }
        if let measurementIssue { info[PersonalCacheMeasurementIssue.errorKey] = measurementIssue }
        return NSError(domain: "ElephantoPersonalCache", code: 1, userInfo: info)
    }

    private func openRoot() throws -> Int32 {
        let parts = root.pathComponents.filter { $0 != "/" }
        guard root.isFileURL, root.path.hasPrefix("/"), !parts.isEmpty,
              !parts.contains("."), !parts.contains("..") else {
            throw failure("The personal cache location is invalid.")
        }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure("Cannot open the personal cache location.") }
        for part in parts {
            let next = openat(descriptor, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let failureCode = errno
            close(descriptor)
            guard next >= 0 else {
                throw failure("The personal cache location is unavailable or protected by macOS.", errnoCode: failureCode,
                    measurementIssue: .init(kind: .read, operation: "open directory", entry: part, posixCode: failureCode))
            }
            descriptor = next
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno; close(descriptor)
            throw failure("The cache location metadata could not be read.", errnoCode: code,
                measurementIssue: .init(kind: .metadata, operation: "verify cache location", entry: root.path, posixCode: code))
        }
        guard (info.st_uid == getuid() || (readOnlyReview && info.st_uid == 0)),
              (readOnlyReview || info.st_mode & mode_t(0o022) == 0) else {
            close(descriptor)
            throw failure("The personal cache location is not privately owned by this user.")
        }
        return descriptor
    }

    private func names(in descriptor: Int32, scanBudget: PersonalCacheScanBudget? = nil) throws -> [String] {
        try Task.checkCancellation()
        try scanBudget?.check()
        // An independent open keeps repeated scans from inheriting a consumed directory offset.
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { throw failure("Could not inspect a cache folder.", errnoCode: errno) }
        guard let stream = fdopendir(copy) else {
            let failureCode = errno
            close(copy)
            throw failure("Could not inspect a cache folder.", errnoCode: failureCode)
        }
        defer { closedir(stream) }
        var result: [String] = []
        var listingLimited = false
        errno = 0
        while let entry = readdir(stream) {
            try Task.checkCancellation()
            let name = try StorageDirectoryEntryName.read(entry)
            if name != "." && name != ".." {
                do { try scanBudget?.check(consumeEntry: true) }
                catch is PersonalCacheScanLimitReached {
                    // Retain the bounded prefix. Its entries were charged to
                    // every parent budget and can still contribute a partial
                    // size; no new entry or cleanup permission is granted.
                    if result.isEmpty { throw PersonalCacheScanLimitReached() }
                    listingLimited = true
                    break
                }
                result.append(name)
            }
            if scanBudget == nil && result.count > 100_000 { throw failure("Cache is too large to inspect safely.") }
            errno = 0
        }
        guard listingLimited || errno == 0 else { throw failure("macOS prevented a complete cache scan.", errnoCode: errno) }
        try Task.checkCancellation()
        // Traversal only needs a stable order; natural-language sorting belongs to the review UI.
        result.sort()
        try Task.checkCancellation()
        return result
    }

    private func metadata(_ name: String, in parent: Int32) throws -> stat {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            let code = errno
            throw failure("Some cache files are unavailable or protected.", errnoCode: code,
                measurementIssue: .init(kind: code == ENOENT ? .changed : .metadata,
                    operation: "read entry metadata", entry: name, posixCode: code))
        }
        return info
    }

    private func isDirectory(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    private func isRegular(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }

    private func cleanupAccessIssue(_ info: stat, name: String, in parent: Int32) -> String? {
        // The marker can appear after discovery, including during the final
        // activity check. Never move it or an enclosing directory via Reviewed.
        if name == "pyvenv.cfg" || (name == ".venv" && isDirectory(info)) {
            return PersonalCacheToolManagement.environmentReason
        }
        let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        if info.st_flags & locked != 0 {
            return "\(name) is locked. Unlock it in Finder, then scan again before cleanup."
        }
        if isDirectory(info), faccessat(parent, name, W_OK | X_OK, 0) != 0 {
            return "macOS does not allow clearing \(name). Check its permissions and scan again."
        }
        return nil
    }

    /// Darwin reports allocated storage in 512-byte blocks. Logical file length
    /// can include unallocated holes (for example a terabyte-sized sparse VM disk).
    private func allocatedBytes(_ info: stat) throws -> Int64 {
        let (bytes, overflow) = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
        guard info.st_blocks >= 0, !overflow else {
            throw failure("Allocated file size is unavailable.")
        }
        try Task.checkCancellation()
        return bytes
    }

    /// Container Manager owns this root-level record. It is never cache payload.
    /// Preserve it without opening it, and use the same exclusion in scan, preflight and removal.
    private func preservesContainerMetadata(_ name: String, depth: Int) -> Bool {
        depth == 0 && name == ".com.apple.containermanagerd.metadata.plist"
            && ["Containers", "Group Containers"].contains(root.lastPathComponent)
    }

    private struct RemovedContents {
        var bytes: Int64 = 0
        var complete = true
        var didMoveToTrash = false
        mutating func add(_ value: Int64) {
            didMoveToTrash = true
            let (sum, overflow) = bytes.addingReportingOverflow(value)
            bytes = overflow ? Int64.max : sum
            complete = complete && !overflow
        }
    }

    private func modelCleanupIssue(for directory: URL, protection: AIModelInventory.CleanupProtection) -> String? {
        protection.intersectsManagedRoot(canonicalPath: BackupSafety.canonicalPath(directory.path))
            ? PersonalCacheModelProtection.reason : nil
    }

    private func managedCleanupIssue(for name: String, modelProtection: AIModelInventory.CleanupProtection) -> String? {
        let candidate = root.appendingPathComponent(name)
        return modelCleanupIssue(for: candidate, protection: modelProtection)
            ?? PersonalCacheToolManagement.cleanupIssue(for: candidate, sharedXcodeIdle: sharedXcodeIdle)
    }

    private func protectedReason(for name: String, modelProtection: AIModelInventory.CleanupProtection) -> String? {
        managedCleanupIssue(for: name, modelProtection: modelProtection) ?? locationProtection(for: name)
    }

    private func locationProtection(for name: String) -> String? {
        if readOnlyReview { return "System-wide cache: available for review; automatic cleanup is disabled" }
        // Containers remain excluded from automatic cleanup because they include documents
        // and settings. Reviewed cannot authorize whole-container cleanup.
        if root.lastPathComponent.caseInsensitiveCompare("Containers") == .orderedSame {
            return "App containers include documents and settings; whole-container cleanup is disabled"
        }
        // Xcode's DerivedData project directories are generated build products.
        // A project called Elephanto (or Installer/Updater) is not that app's data.
        // Keep explicit app identities and document/archive packages protected.
        let derivedData = Array(root.standardizedFileURL.pathComponents.suffix(4))
            == ["Library", "Developer", "Xcode", "DerivedData"]
        if derivedData && !PersonalStorageProtection.isOwnStorage(name)
            && !PersonalStorageProtection.isMediaProject(name) { return nil }
        // User caches are reconstructible by location, not by an app's spelling.
        // Keep broad storage rules for containers, leftovers and other roots.
        // openRoot and measurement still enforce ownership, access and no links.
        let userCaches = root.lastPathComponent == "Caches"
            && root.deletingLastPathComponent().lastPathComponent == "Library"
            && !["/Library/Caches", "/System/Library/Caches"].contains(root.standardizedFileURL.path)
        return PersonalStorageProtection.reason(for: name, userCaches: userCaches)
    }

    private func measure(_ parent: Int32, device: dev_t, budget: inout Int,
                         depth: Int = 0, allowLinks: Bool = false, allowProtectedContents: Bool = false,
                         scanBudget: PersonalCacheScanBudget? = nil) throws -> Int64 {
        guard depth < 64 else { throw failure("Cache nesting exceeds the scan limit.") }
        var bytes: Int64 = 0
        for name in try names(in: parent, scanBudget: scanBudget) {
            try Task.checkCancellation()
            // names() already charged this entry. Retain the deadline and
            // cancellation check without charging the same file twice.
            try scanBudget?.checkReservedEntry()
            budget -= 1
            guard budget >= 0 else { throw failure("Cache is too large to inspect safely.") }
            if preservesContainerMetadata(name, depth: depth) { continue }
            let info = try metadata(name, in: parent)
            if isDirectory(info), scanBudget?.measuredAsEnvironment(info) == true {
                throw PersonalCacheCleanupAccessError(reason: PersonalCacheToolManagement.environmentReason)
            }
            if let reason = cleanupAccessIssue(info, name: name, in: parent) {
                throw PersonalCacheCleanupAccessError(reason: reason)
            }
            if PersonalCacheModelProtection.isModel(name: name, size: info.st_size, directory: isDirectory(info)) {
                throw PersonalCacheCleanupAccessError(reason: PersonalCacheModelProtection.reason)
            }
            if !allowProtectedContents, isDirectory(info), PersonalStorageProtection.isMediaProject(name) {
                throw failure("Contains a media library or project; cleanup is disabled")
            }
            guard info.st_dev == device, info.st_uid == getuid() else {
                throw failure("Contains files owned by another user or volume")
            }
            let addition: Int64
            if isRegular(info) {
                guard info.st_nlink == 1, info.st_size >= 0 else {
                    throw failure("Contains shared files; cleanup is disabled")
                }
                addition = try allocatedBytes(info)
            } else if isDirectory(info) {
                let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw failure("A cache folder is unavailable or protected", errnoCode: errno) }
                defer { close(child) }
                switch PersonalCacheDirectoryValidation.validate(child, expected: info) {
                case .matching: break
                case .failed(let code): throw failure("Cache metadata could not be read; scan again", errnoCode: code)
                case .changed: throw failure("Cache changed during scanning; scan again")
                }
                addition = try measure(child, device: device, budget: &budget, depth: depth + 1,
                                       allowLinks: allowLinks, allowProtectedContents: allowProtectedContents, scanBudget: scanBudget)
            } else if allowLinks, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
                addition = try allocatedBytes(info)
            } else {
                throw failure("Contains links or special files; cleanup is disabled")
            }
            let (sum, overflow) = bytes.addingReportingOverflow(addition)
            guard !overflow else { throw failure("Cache size exceeds the scan limit.") }
            bytes = sum
            if !isDirectory(info) { scanBudget?.recordMeasuredAllocation(addition) }
        }
        if scanBudget?.limitReached == true { throw PersonalCacheScanLimitReached() }
        return bytes
    }

    /// Counts regular files for display without following links or changing cleanup eligibility.
    /// A partial result stays visible so one unsafe descendant does not hide an entire folder's size.
    private typealias DisplayMeasurement = (bytes: Int64, complete: Bool, cleanupAccessIssue: String?, measurementIssue: PersonalCacheMeasurementIssue?)

    private func measureForDisplay(_ parent: Int32, device: dev_t, budget: inout Int,
                                   depth: Int = 0, scanBudget: PersonalCacheScanBudget,
                                   relativePath: String = "") throws -> DisplayMeasurement {
        try Task.checkCancellation()
        guard depth < 64 else { return (0, false, nil, .init(kind: .limit, operation: "inspect folder depth", entry: relativePath)) }
        let entries: [String]
        do { entries = try names(in: parent, scanBudget: scanBudget) }
        catch is CancellationError { throw CancellationError() }
        catch {
            scanBudget.recordAccessError(error)
            return (0, false, nil, .from(error, operation: "list directory", entry: relativePath))
        }
        var bytes: Int64 = 0
        var complete = true
        var accessIssue: String?
        var measurementIssue: PersonalCacheMeasurementIssue?
        for name in entries {
            try Task.checkCancellation()
            if preservesContainerMetadata(name, depth: depth) { continue }
            // Only directories and failures need a diagnostic path.
            var entry: String { relativePath.isEmpty ? name : relativePath + "/" + name }
            do { try scanBudget.checkReservedEntry() }
            catch is PersonalCacheScanLimitReached {
                return (bytes, false, accessIssue, measurementIssue ?? .init(kind: .limit, operation: "inspect directory entries", entry: entry))
            }
            budget -= 1
            guard budget >= 0 else { return (bytes, false, accessIssue, measurementIssue ?? .init(kind: .limit, operation: "inspect directory entries", entry: entry)) }
            let info: stat
            do { info = try metadata(name, in: parent) }
            catch {
                scanBudget.recordAccessError(error); complete = false
                measurementIssue = measurementIssue ?? .from(error, operation: "read entry metadata", entry: entry, kind: .metadata)
                continue
            }
            guard info.st_dev == device else {
                complete = false
                measurementIssue = measurementIssue ?? .init(kind: .metadata, operation: "verify the measured volume", entry: entry)
                continue
            }
            if isDirectory(info), scanBudget.measuredAsEnvironment(info) {
                accessIssue = PersonalCacheToolManagement.environmentReason
                continue
            }
            accessIssue = accessIssue ?? cleanupAccessIssue(info, name: name, in: parent)
            if info.st_uid != getuid() {
                accessIssue = accessIssue ?? "Contains files owned by another user; cleanup is disabled"
            } else if isRegular(info), info.st_nlink != 1 {
                accessIssue = accessIssue ?? "Contains shared files; cleanup is disabled"
            } else if !isRegular(info), !isDirectory(info), info.st_mode & mode_t(S_IFMT) != mode_t(S_IFLNK) {
                accessIssue = accessIssue ?? "Contains special files; cleanup is disabled"
            }
            let addition: Int64
            if !isDirectory(info), info.st_size >= 0 {
                do {
                    let allocated = try allocatedBytes(info)
                    let claim = scanBudget.claimInspectionAllocation(info)
                    addition = claim.include ? allocated : 0
                    if !claim.complete {
                        complete = false
                        measurementIssue = measurementIssue ?? .init(kind: .limit, operation: "account for shared allocations", entry: entry)
                    }
                }
                catch {
                    complete = false
                    measurementIssue = measurementIssue ?? .from(error, operation: "read allocated size", entry: entry, kind: .metadata)
                    continue
                }
            } else if isDirectory(info) {
                let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    let code = errno
                    scanBudget.recordAccessCode(code); complete = false
                    measurementIssue = measurementIssue ?? .init(kind: .read, operation: "open directory", entry: entry, posixCode: code)
                    continue
                }
                switch PersonalCacheDirectoryValidation.validate(child, expected: info) {
                case .matching:
                    let result: DisplayMeasurement
                    do {
                        result = try measureForDisplay(child, device: device, budget: &budget,
                            depth: depth + 1, scanBudget: scanBudget, relativePath: entry)
                    } catch { close(child); throw error }
                    addition = result.bytes
                    complete = complete && result.complete
                    accessIssue = accessIssue ?? result.cleanupAccessIssue
                    measurementIssue = measurementIssue ?? result.measurementIssue
                case .failed(let code):
                    scanBudget.recordAccessCode(code)
                    addition = 0; complete = false
                    measurementIssue = measurementIssue ?? .init(kind: .metadata, operation: "verify opened directory", entry: entry, posixCode: code)
                case .changed:
                    addition = 0; complete = false
                    measurementIssue = measurementIssue ?? .init(kind: .changed, operation: "verify opened directory", entry: entry)
                }
                close(child)
            } else {
                complete = false
                measurementIssue = measurementIssue ?? .init(kind: .metadata, operation: "read allocated size", entry: entry)
                continue
            }
            let (sum, overflow) = bytes.addingReportingOverflow(addition)
            guard !overflow else { return (bytes, false, accessIssue, measurementIssue ?? .init(kind: .limit, operation: "sum measured sizes", entry: entry)) }
            bytes = sum
            if !isDirectory(info) { scanBudget.recordMeasuredAllocation(addition) }
        }
        try Task.checkCancellation()
        if scanBudget.limitReached {
            measurementIssue = measurementIssue ?? .init(kind: .limit, operation: "measure directory", entry: relativePath)
        }
        return (bytes, complete && !scanBudget.limitReached, accessIssue, measurementIssue)
    }

    fileprivate func inspectionRootDescriptor() throws -> Int32 { try openRoot() }

    func scan() throws -> [PersonalCacheFolder] {
        try scanWithTotals().folders
    }

    func scanWithTotals(measureProtectedForDisplay: Bool = false,
                        including: (String) -> Bool = { _ in true },
                        limits: PersonalCacheScanLimits = .default,
                        progress: ((Int64) -> Void)? = nil) throws -> PersonalCacheScan {
        try scanWithTotals(measureProtectedForDisplay: measureProtectedForDisplay, including: including,
                           scanBudget: PersonalCacheScanBudget(limits), progress: progress)
    }

    fileprivate func scanWithTotals(measureProtectedForDisplay: Bool = false,
                                   including: (String) -> Bool = { _ in true },
                                   onlyEntry: String? = nil,
                                   includeLooseFileRows: Bool = false,
                                   scanBudget: PersonalCacheScanBudget,
                                   includeRootFilesInProgress: Bool = true,
                                   progress: ((Int64) -> Void)? = nil) throws -> PersonalCacheScan {
        try Task.checkCancellation()
        let descriptor = try openRoot()
        defer { close(descriptor) }
        var rootInfo = stat()
        guard fstat(descriptor, &rootInfo) == 0 else {
            throw failure("Cannot inspect the personal cache location.")
        }
        var result: [PersonalCacheFolder] = []
        var rootFileBytes: Int64 = 0
        var completedProgressBytes: Int64 = 0
        var measurementComplete = true
        var modifiedDates: [String: Date] = [:]
        var cleanupAccessIssues: [String: String] = [:]
        let entries: [String]
        do {
            if let onlyEntry {
                guard !onlyEntry.isEmpty, !onlyEntry.contains("/"), onlyEntry != ".", onlyEntry != ".." else {
                    throw failure("Invalid cache recipe leaf.")
                }
                // Recipes already identify an exact immediate child. Re-listing
                // its parent for every leaf charged unrelated persistent data
                // repeatedly and starved later cache locations.
                try scanBudget.check(consumeEntry: true)
                entries = [onlyEntry]
            } else { entries = try names(in: descriptor, scanBudget: scanBudget) }
        }
        catch is PersonalCacheScanLimitReached {
            try Task.checkCancellation()
            return PersonalCacheScan(folders: [], rootFileBytes: 0, measurementComplete: false, rootEnumerationComplete: false)
        }
        let rootEnumerationComplete = !scanBudget.exhausted
        // Eligible folders get measured before optional protected display totals.
        let modelProtection = self.modelProtection()
        // Classify once for stable ordering. One-entry recipes need no ordering.
        // Never reuse an ordering decision to grant cleanup permission below.
        var ordered = entries
        if entries.count > 1 {
            ordered = []
            ordered.reserveCapacity(entries.count)
            var protectedEntries: [String] = []
            for name in entries {
                try Task.checkCancellation()
                if protectedReason(for: name, modelProtection: modelProtection) == nil { ordered.append(name) }
                else { protectedEntries.append(name) }
            }
            ordered.append(contentsOf: protectedEntries)
        }
        for (index, name) in ordered.enumerated() {
            try Task.checkCancellation()
            do { try scanBudget.checkReservedEntry() }
            catch is PersonalCacheScanLimitReached { measurementComplete = false; break }
            guard including(name) else { continue }
            // Reserve work for later siblings inside this root, not only later recipes.
            let targetBudget = ordered.count == 1 ? scanBudget
                : scanBudget.recipeBudget(remainingTargets: ordered.count - index, minimumEntries: 2)
            let completedBefore = completedProgressBytes
            let previousCount = result.count, previousLooseBytes = rootFileBytes
            var attemptBytes: Int64 = 0, highWaterBytes: Int64 = 0
            var nextFileProgress: UInt64 = 0
            let previousObserver = targetBudget.allocationObserver
            targetBudget.allocationObserver = { amount in
                    // recordMeasuredAllocation supplies a nonnegative byte count.
                    let (sum, overflow) = attemptBytes.addingReportingOverflow(amount)
                    attemptBytes = overflow ? Int64.max : sum
                    highWaterBytes = max(highWaterBytes, attemptBytes)
                    guard let progress else { return }
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now >= nextFileProgress else { return }
                    progress(PersonalCacheReviewAccounting.total([completedBefore, highWaterBytes]))
                    nextFileProgress = now + 150_000_000
            }
            defer {
                targetBudget.allocationObserver = previousObserver
                if let progress {
                    let folderBytes = result.count > previousCount ? result.last?.bytes ?? 0 : 0
                    completedProgressBytes = PersonalCacheReviewAccounting.total([
                        completedBefore, folderBytes, includeRootFilesInProgress ? max(0, rootFileBytes - previousLooseBytes) : 0])
                    progress(completedProgressBytes)
                }
            }
            var observedInfo: stat?
            do {
                let info = try metadata(name, in: descriptor)
                observedInfo = info
                modifiedDates[name] = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                    + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
                if !isDirectory(info), info.st_size >= 0 {
                    let allocated = try allocatedBytes(info)
                    let claim = targetBudget.claimInspectionAllocation(info)
                    let assignedBytes = claim.include ? allocated : 0
                    measurementComplete = measurementComplete && claim.complete
                    let (sum, overflow) = rootFileBytes.addingReportingOverflow(assignedBytes)
                    if overflow { measurementComplete = false }
                    else {
                        rootFileBytes = sum
                        if includeLooseFileRows {
                            var file = PersonalCacheFolder(name: name, inode: UInt64(info.st_ino),
                                device: UInt64(info.st_dev), bytes: assignedBytes,
                                issue: "Loose cache file; inspect in Finder", isProtected: true,
                                measurementComplete: claim.complete)
                            file.isLooseFile = true
                            result.append(file)
                        }
                    }
                    continue
                }
                guard isDirectory(info) else {
                    measurementComplete = false
                    continue
                }
                // Resolve this path again after stat. The same managed restriction
                // determines both the row's reason and its non-overridable block.
                let managedIssue = managedCleanupIssue(for: name, modelProtection: modelProtection)
                let reason = managedIssue ?? locationProtection(for: name)
                cleanupAccessIssues[name] = managedIssue
                if (measureProtectedForDisplay || readOnlyReview) && info.st_uid != getuid() {
                    cleanupAccessIssues[name] = "Owned by another account or macOS. Reviewed records inspection; this app cannot clear its contents."
                } else if let reason = cleanupAccessIssue(info, name: name, in: descriptor) {
                    cleanupAccessIssues[name] = reason
                }
                guard (measureProtectedForDisplay || readOnlyReview || info.st_uid == getuid()), info.st_dev == rootInfo.st_dev else {
                    result.append(PersonalCacheFolder(name: name, inode: 0, device: 0,
                        bytes: 0, issue: "Cache belongs to another user or volume; cleanup is disabled",
                        isProtected: false, measurementComplete: false))
                    measurementComplete = false
                    continue
                }
                if let reason {
                    // Cache review may measure protected folders without allowing cleanup.
                    // Other personal locations and cleanup preflight keep this optional.
                    var display: DisplayMeasurement = (0, true, nil, nil)
                    var displayLimited = false
                    if measureProtectedForDisplay {
                        let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        if child >= 0 {
                            defer { close(child) }
                            switch PersonalCacheDirectoryValidation.validate(child, expected: info) {
                            case .matching:
                                var budget = Int.max
                                let displayBudget = targetBudget
                                display = try measureForDisplay(child, device: info.st_dev, budget: &budget,
                                                                scanBudget: displayBudget, relativePath: name)
                                displayLimited = displayBudget.limitReached
                            case .failed(let code):
                                targetBudget.recordAccessCode(code)
                                display = (0, false, nil, .init(kind: .metadata, operation: "verify opened directory", entry: name, posixCode: code))
                            case .changed:
                                display = (0, false, nil, .init(kind: .changed, operation: "verify opened directory", entry: name))
                            }
                        } else {
                            let code = errno; targetBudget.recordAccessCode(code)
                            display = (0, false, nil, .init(kind: .read, operation: "open directory", entry: name, posixCode: code))
                        }
                    }
                    cleanupAccessIssues[name] = cleanupAccessIssues[name] ?? display.cleanupAccessIssue
                    var protected = PersonalCacheFolder(name: name, inode: UInt64(info.st_ino),
                        device: UInt64(info.st_dev), bytes: display.bytes, issue: reason,
                        isProtected: true, measurementComplete: display.complete, measurementIssue: display.measurementIssue)
                    protected.measurementLimited = displayLimited
                    result.append(protected)
                    measurementComplete = measurementComplete && display.complete
                    continue
                }
                let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    let code = errno; targetBudget.recordAccessCode(code)
                    result.append(PersonalCacheFolder(name: name, inode: UInt64(info.st_ino), device: UInt64(info.st_dev),
                        bytes: 0, issue: reason ?? "Cache folder is unavailable or protected by macOS",
                        isProtected: reason != nil, measurementComplete: false,
                        measurementIssue: .init(kind: .read, operation: "open directory", entry: name, posixCode: code)))
                    measurementComplete = false
                    continue
                }
                defer { close(child) }
                switch PersonalCacheDirectoryValidation.validate(child, expected: info) {
                case .matching: break
                case .failed(let code): throw failure("Cache metadata could not be read; scan again", errnoCode: code,
                    measurementIssue: .init(kind: .metadata, operation: "verify opened directory", entry: name, posixCode: code))
                case .changed: throw failure("Cache changed during scanning; scan again",
                    measurementIssue: .init(kind: .changed, operation: "verify opened directory", entry: name))
                }
                var budget = Int.max
                do {
                    let bytes = try measure(child, device: info.st_dev, budget: &budget, scanBudget: targetBudget)
                    result.append(PersonalCacheFolder(name: name, inode: UInt64(info.st_ino),
                        device: UInt64(info.st_dev), bytes: bytes, issue: nil,
                        isProtected: false, measurementComplete: true))
                } catch {
                    targetBudget.recordAccessError(error)
                    try Task.checkCancellation()
                    if error is PersonalCacheScanLimitReached {
                        // A second traversal cannot run on an exhausted budget.
                        // Preserve the first traversal's measured bytes without
                        // turning an incomplete measurement into cleanup permission.
                        var limited = PersonalCacheFolder(name: name, inode: UInt64(info.st_ino),
                            device: UInt64(info.st_dev), bytes: attemptBytes,
                            issue: error.localizedDescription, isProtected: false,
                            measurementComplete: false)
                        limited.measurementLimited = true
                        limited.measurementIssue = .init(kind: .limit, operation: "measure directory", entry: name)
                        result.append(limited)
                        measurementComplete = false
                        continue
                    }
                    budget = Int.max
                    attemptBytes = 0
                    let display = try measureForDisplay(child, device: info.st_dev, budget: &budget,
                                                       scanBudget: targetBudget, relativePath: name)
                    cleanupAccessIssues[name] = cleanupAccessIssues[name] ?? display.cleanupAccessIssue
                        ?? (error as? PersonalCacheCleanupAccessError)?.reason
                    budget = Int.max
                    attemptBytes = 0
                    let reviewed = !targetBudget.exhausted && (try? measure(child, device: info.st_dev,
                        budget: &budget, allowLinks: true, scanBudget: targetBudget)) != nil
                    try Task.checkCancellation()
                    var measured = PersonalCacheFolder(name: name, inode: UInt64(info.st_ino),
                        device: UInt64(info.st_dev), bytes: display.bytes,
                        issue: error.localizedDescription, isProtected: false,
                        measurementComplete: display.complete, canDeleteAfterReview: reviewed,
                        measurementIssue: display.measurementIssue)
                    measured.measurementLimited = !display.complete && targetBudget.limitReached
                    result.append(measured)
                    measurementComplete = measurementComplete && display.complete
                }
            } catch {
                targetBudget.recordAccessError(error)
                try Task.checkCancellation()
                result.append(PersonalCacheFolder(name: name, inode: observedInfo.map { UInt64($0.st_ino) } ?? 0,
                    device: observedInfo.map { UInt64($0.st_dev) } ?? 0,
                    bytes: observedInfo == nil ? 0 : highWaterBytes, issue: error.localizedDescription,
                    isProtected: false, measurementComplete: false,
                    isLocationStatus: onlyEntry != nil && observedInfo == nil,
                    measurementIssue: .from(error, operation: "inspect entry", entry: name, kind: .metadata)))
                measurementComplete = false
            }
        }
        try Task.checkCancellation()
        let derivedData = root.lastPathComponent.lowercased() == "deriveddata"
        return PersonalCacheScan(folders: result.map { folder in
            var copy = folder; copy.modifiedAt = modifiedDates[folder.name]
            copy.cleanupAccessIssue = cleanupAccessIssues[folder.name]
            if derivedData && PersonalCacheToolManagement.isSharedXcodeCache(root.appendingPathComponent(copy.name)) {
                if copy.canClean {
                    copy.requiringExplicitReview("Shared Xcode compiler cache. Review before clearing. The next build may take longer.")
                } else if copy.canReviewForCleanup {
                    copy.cleanupAccessIssue = copy.issue ?? "This shared Xcode cache could not be verified. Scan again before cleanup."
                }
            }
            return copy
        }, rootFileBytes: rootFileBytes,
                                 measurementComplete: measurementComplete && !scanBudget.exhausted, accessDeniedCount: scanBudget.accessDeniedCount,
                                 rootEnumerationComplete: rootEnumerationComplete)
    }

    /// Keep the cache root/container metadata; move verified immediate contents to Trash.
    /// The entire tree is checked by clean() before the first move. A failure never
    /// falls back to unlinking, so every successful move remains recoverable.
    private func removeContents(_ parent: Int32, device: dev_t, budget: inout Int, sharedXcode: Bool,
                                depth: Int = 0, allowLinks: Bool = false,
                                allowProtectedContents: Bool = false, removed: inout RemovedContents,
                                movedBytes: ((Int64) -> Void)? = nil) throws {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(parent, F_GETPATH, &path) == 0 else { throw failure("Cache location changed; scan again.") }
        let base = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        guard sharedXcode == PersonalCacheToolManagement.isSharedXcodeCache(base) else {
            throw failure("The Xcode cache location changed. Scan again before cleanup.")
        }
        let environmentAncestors = PersonalCacheToolManagement.environmentAncestors(of: base)
        for name in try names(in: parent) {
            if preservesContainerMetadata(name, depth: depth) { continue }
            budget -= 1
            guard budget >= 0 else { throw failure("Cleanup limit reached; scan again.") }
            let info = try metadata(name, in: parent)
            guard info.st_dev == device, info.st_uid == getuid() else {
                throw failure("Some cache files are protected; cleanup was partial.")
            }
            // clean() already validated the entire selected tree before any move.
            // Only check the immediate entry here; the post-activity walk below
            // revalidates live descendants and accounts for what will actually move.
            guard isDirectory(info) || (isRegular(info) && info.st_nlink == 1)
                    || (allowLinks && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK)) else {
                throw failure("Links, shared files, and special files are not cleaned.")
            }
            // The activity probe can take time. Recheck which item the mover
            // will see after it returns.
            try PersonalCacheCleanupMetrics.timeValidation(.liveActivity) {
                try beforeTrash()
                // The initial whole-tree validation has already completed.
                // Sample shared Xcode activity immediately before the final
                // per-item identity, descendant and model-store checks. A
                // probe may itself take time or introduce new protected data.
                if sharedXcode && sharedXcodeIdle?() != true {
                    throw PersonalCacheCleanupAccessError(reason: PersonalCacheToolManagement.xcodeBusyReason)
                }
            }
            if PersonalCacheToolManagement.containsEnvironment(in: parent) ||
                environmentAncestors.contains(where: PersonalCacheToolManagement.hasEnvironmentMarker) {
                throw PersonalCacheCleanupAccessError(reason: PersonalCacheToolManagement.environmentReason)
            }
            let current = try metadata(name, in: parent)
            guard current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  current.st_mode == info.st_mode, current.st_uid == info.st_uid,
                  current.st_nlink == info.st_nlink else {
                throw failure("Cache contents changed; scan again.")
            }
            // Directory identity alone does not protect descendants changed
            // during the activity probe. Reapply the same eligibility policy
            // after it, and report the allocation observed by this final check.
            if let reason = cleanupAccessIssue(current, name: name, in: parent) {
                throw PersonalCacheCleanupAccessError(reason: reason)
            }
            if PersonalCacheModelProtection.isModel(name: name, size: current.st_size, directory: isDirectory(current)) {
                throw PersonalCacheCleanupAccessError(reason: PersonalCacheModelProtection.reason)
            }
            if !allowProtectedContents, isDirectory(current), PersonalStorageProtection.isMediaProject(name) {
                throw failure("Contains a media library or project; cleanup is disabled")
            }
            let bytes: Int64
            if isDirectory(current) {
                let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw failure("Cache contents changed; scan again.") }
                defer { close(child) }
                switch PersonalCacheDirectoryValidation.validate(child, expected: current) {
                case .matching: break
                case .failed(let code): throw failure("Cache metadata could not be read; scan again", errnoCode: code)
                case .changed: throw failure("Cache contents changed; scan again.")
                }
                bytes = try PersonalCacheCleanupMetrics.timeValidation(.postActivityTree) {
                    try measure(child, device: device, budget: &budget,
                        allowLinks: allowLinks, allowProtectedContents: allowProtectedContents)
                }
            } else {
                bytes = try allocatedBytes(current)
            }
            let source = base.appendingPathComponent(name)
            // The activity probe may change configured locations or their aliases.
            // Recompute ownership without scanning model contents; Reviewed cannot
            // authorize either a model subtree or an ancestor containing a store.
            let currentModelProtection = modelProtection()
            if let reason = modelCleanupIssue(for: base, protection: currentModelProtection)
                ?? modelCleanupIssue(for: source, protection: currentModelProtection) {
                throw PersonalCacheCleanupAccessError(reason: reason)
            }
            // All activity providers have returned. No additional external
            // probe can invalidate the descendant/model checks before moving.
            var visible = stat()
            guard lstat(source.path, &visible) == 0, visible.st_dev == info.st_dev,
                  visible.st_ino == info.st_ino, visible.st_mode == info.st_mode,
                  visible.st_uid == info.st_uid, visible.st_nlink == info.st_nlink else {
                throw failure("Cache location changed; scan again.")
            }
            try trashMover(source)
            removed.add(bytes)
            movedBytes?(removed.bytes)
        }
    }

    func refreshingForConfirmation(_ entry: PersonalCacheFolder, reviewed: Bool,
                                  remeasureContents: Bool = true) throws -> PersonalCacheFolder {
        if let reason = modelCleanupIssue(for: root.appendingPathComponent(entry.name), protection: modelProtection()) {
            throw PersonalCacheCleanupAccessError(reason: reason)
        }
        guard !entry.isLocationStatus else { throw failure("A location status is not a physical cleanup item.") }
        guard !entry.needsPhaseARecipeValidation || entry.sourceRoot?.path == root.path else {
            throw failure("The selected cache does not match its captured recipe location. Scan again.")
        }
        guard entry.location != .unfinishedDownloads, entry.unfinishedDownloadSnapshot == nil else {
            throw failure("Unfinished downloads require their whole-item review, not cache-folder cleanup.")
        }
        guard !["Containers", "Group Containers"].contains(root.lastPathComponent) else {
            throw PersonalCacheCleanupAccessError(reason: "Whole app containers include documents and settings. Size is shown for inspection; cleanup is disabled.")
        }
        try validateToolPolicy(entry, reviewed: reviewed)
        guard !entry.name.contains("/"), entry.name != ".", entry.name != "..",
              entry.canClean || (reviewed && entry.canReviewForCleanup) else {
            throw failure(entry.cleanupBlockReason ?? "This folder needs explicit review before cleanup.")
        }
        let descriptor = try openRoot()
        defer { close(descriptor) }
        let info = try metadata(entry.name, in: descriptor)
        guard isDirectory(info), info.st_uid == getuid(), UInt64(info.st_ino) == entry.inode,
              UInt64(info.st_dev) == entry.device else { throw failure("Folder changed since scanning. Scan again before cleanup.") }
        if let reason = cleanupAccessIssue(info, name: entry.name, in: descriptor) {
            throw PersonalCacheCleanupAccessError(reason: reason)
        }
        let child = openat(descriptor, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw failure("macOS could not inspect the selected folder. Check its access and scan again.") }
        defer { close(child) }
        var opened = stat()
        guard fstat(child, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == info.st_dev else {
            throw failure("Folder changed since scanning. Scan again before cleanup.")
        }
        var budget = 100_000
        // The fast path can check immediate markers without walking the tree.
        if !remeasureContents, PersonalCacheToolManagement.containsEnvironment(in: child) {
            throw PersonalCacheCleanupAccessError(reason: PersonalCacheToolManagement.environmentReason)
        }
        // The UI already labels the scan amount as an estimate. Its confirmation
        // needs current root identity/access, not another recursive size scan.
        // clean() still validates all descendants before its first Trash move.
        let bytes = remeasureContents ? try measure(child, device: info.st_dev, budget: &budget,
            allowLinks: reviewed, allowProtectedContents: reviewed && (entry.isProtected || !entry.canDeleteAfterReview) && !entry.allowsReviewedInUseCleanup) : entry.bytes
        return PersonalCacheFolder(name: entry.name, inode: entry.inode, device: entry.device,
            bytes: bytes, issue: entry.issue, isProtected: entry.isProtected, measurementComplete: true,
            location: entry.location, sourceRoot: entry.sourceRoot, canDeleteAfterReview: entry.canDeleteAfterReview,
            appBundleIdentifier: entry.appBundleIdentifier, displayName: entry.displayName, requiresReview: entry.requiresReview,
            modifiedAt: entry.modifiedAt, recipeIdentity: entry.recipeIdentity, cleanupAccessIssue: entry.cleanupAccessIssue,
            measurementLimited: entry.measurementLimited, isLooseFile: entry.isLooseFile,
            unfinishedDownloadSnapshot: entry.unfinishedDownloadSnapshot, isLocationStatus: entry.isLocationStatus,
                    locationStatusKind: entry.locationStatusKind, measurementIssue: entry.measurementIssue)
    }

    func clean(_ selected: [PersonalCacheFolder], reviewedIDs: Set<String> = [],
               protectionOverrides: Set<String> = [],
               movedBytes: ((Int64) -> Void)? = nil) -> PersonalCacheCleanResult {
        guard !readOnlyReview || !protectionOverrides.isEmpty else {
            let reason = "System-wide caches are read-only in Cache Review"
            return PersonalCacheCleanResult(cleanedFolders: 0, problems: [reason],
                details: selected.map { .init(folder: $0, reason: reason, disposition: .incomplete) })
        }
        let sharedGroupRoot = root.pathComponents.contains { $0.caseInsensitiveCompare("Group Containers") == .orderedSame }
        guard !protectionOverrides.isEmpty || !sharedGroupRoot else {
            let reason = "Shared app-group data is protected; ownership cannot be verified for cleanup"
            return PersonalCacheCleanResult(cleanedFolders: 0, problems: [reason],
                details: selected.map { .init(folder: $0, reason: reason, disposition: .incomplete) })
        }
        do {
            let descriptor = try openRoot()
            defer { close(descriptor) }
            var cleaned = 0
            var removed = RemovedContents()
            var problems: [String] = []
            var details: [PersonalCacheCleanupDetail] = []
            for entry in selected {
                do {
                    let modelProtection = self.modelProtection()
                    if let reason = modelCleanupIssue(for: root.appendingPathComponent(entry.name), protection: modelProtection) {
                        throw PersonalCacheCleanupAccessError(reason: reason)
                    }
                    guard !entry.isLocationStatus else { throw failure("A location status is not a physical cleanup item.") }
                    guard !entry.needsPhaseARecipeValidation || entry.sourceRoot?.path == root.path else {
                        throw failure("The selected cache does not match its captured recipe location. Scan again.")
                    }
                    guard entry.location != .unfinishedDownloads, entry.unfinishedDownloadSnapshot == nil else {
                        throw failure("Unfinished downloads require their whole-item review, not cache-folder cleanup.")
                    }
                    guard !["Containers", "Group Containers"].contains(root.lastPathComponent) else {
                        throw PersonalCacheCleanupAccessError(reason: "Whole app containers include documents and settings. Size is shown for inspection; cleanup is disabled.")
                    }
                    try validateToolPolicy(entry, reviewed: reviewedIDs.contains(entry.id))
                    guard !entry.isOwnStorage else {
                        throw failure(entry.cleanupBlockReason ?? "Elephanto keeps its own app data; cleanup is disabled")
                    }
                    let override = protectionOverrides.contains(entry.id) && reviewedIDs.contains(entry.id)
                        && entry.canReviewForCleanup
                    let reviewed = reviewedIDs.contains(entry.id) && (entry.canDeleteAfterReview || override)
                    guard (entry.canClean || reviewed), (!entry.isProtected || override), !entry.name.contains("/"),
                          entry.name != ".", entry.name != "..",
                          (protectedReason(for: entry.name, modelProtection: modelProtection) == nil || override),
                          (!readOnlyReview || override),
                          (!sharedGroupRoot || override) else {
                        throw failure(entry.cleanupBlockReason ?? "This cache is not eligible for cleanup.")
                    }
                    let info = try metadata(entry.name, in: descriptor)
                    guard isDirectory(info), info.st_uid == getuid(),
                          UInt64(info.st_ino) == entry.inode,
                          UInt64(info.st_dev) == entry.device else {
                        throw failure("Cache changed since scanning; scan again.")
                    }
                    // Confirmation uses the scan estimate. Check the selected
                    // root's current locks and permissions here before removal.
                    if let reason = cleanupAccessIssue(info, name: entry.name, in: descriptor) {
                        throw PersonalCacheCleanupAccessError(reason: reason)
                    }
                    let child = openat(descriptor, entry.name,
                                       O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw failure("Cache is unavailable.") }
                    defer { close(child) }
                    var opened = stat()
                    guard fstat(child, &opened) == 0, opened.st_ino == info.st_ino,
                          opened.st_dev == info.st_dev else {
                        throw failure("Cache changed since scanning; scan again.")
                    }
                    var budget = 100_000
                    // Revalidate the entire reviewed tree before deleting anything.
                    // Only links themselves are removed; their targets are never opened.
                    _ = try PersonalCacheCleanupMetrics.timeValidation(.wholeTree) {
                        try measure(child, device: info.st_dev, budget: &budget, allowLinks: reviewed,
                            allowProtectedContents: override && !entry.allowsReviewedInUseCleanup)
                    }
                    budget = 100_000
                    try removeContents(child, device: info.st_dev, budget: &budget,
                        sharedXcode: PersonalCacheToolManagement.isSharedXcodeCache(root.appendingPathComponent(entry.name)),
                        allowLinks: reviewed, allowProtectedContents: override && !entry.allowsReviewedInUseCleanup, removed: &removed, movedBytes: movedBytes)
                    cleaned += 1
                } catch {
                    problems.append("\(entry.name): \(error.localizedDescription)")
                    details.append(.init(folder: entry, reason: error.localizedDescription, disposition: .incomplete))
                }
            }
            return PersonalCacheCleanResult(cleanedFolders: cleaned, problems: problems, cleanedBytes: removed.bytes, cleanedSizeComplete: removed.complete,
                requestedBytes: PersonalCacheReviewAccounting.total(selected.map(\.bytes)), details: details,
                didMoveToTrash: removed.didMoveToTrash)
        } catch {
            return PersonalCacheCleanResult(cleanedFolders: 0, problems: [error.localizedDescription],
                details: selected.map { .init(folder: $0, reason: error.localizedDescription, disposition: .incomplete) })
        }
    }
}

enum PersonalReviewLocation: String, CaseIterable, Identifiable {
    case all = "All Locations"
    case caches = "~/Library/Caches"
    case systemCaches = "/Library/Caches"
    case systemUpdates = "/Library/Updates"
    case quickLook = "Quick Look thumbnails"
    case movies = "~/Movies"
    case logs = "~/Library/Logs"
    case containers = "~/Library/Containers" // Legacy inspection rows remain ineligible.
    case containerCaches = "App Container Caches"
    case ollama = "~/.ollama"
    case orphans = "Orphan App Leftovers"
    case developer = "Developer Caches"
    case browserProfiles = "Browser Profile Caches"
    case communicationCaches = "Communication Caches"
    case applicationSupportCaches = "App Support Caches"
    case unfinishedDownloads = "Unfinished Downloads"

    var id: String { rawValue }
    var displayTitle: String { self == .orphans ? "App Leftovers" : rawValue }
    /// Location visibility does not authorize cleanup of protected storage.
    static var cacheLocations: [Self] { allCases.filter { $0 != .containers } }
    var usesRecipes: Bool { [.developer, .browserProfiles, .communicationCaches, .applicationSupportCaches, .containerCaches, .systemUpdates, .quickLook].contains(self) }
    func root(relativeTo cacheRoot: URL) -> URL {
        if self == .unfinishedDownloads { return Self.home(relativeTo: cacheRoot).appendingPathComponent("Downloads", isDirectory: true) }
        if self == .quickLook {
            let personal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
            guard cacheRoot.standardizedFileURL == personal.standardizedFileURL else {
                return Self.home(relativeTo: cacheRoot).appendingPathComponent("System User Cache", isDirectory: true)
            }
            let count = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
            guard count > 1 else { return cacheRoot.appendingPathComponent(".unavailable-quicklook-cache") }
            var buffer = [CChar](repeating: 0, count: count)
            guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, count) == count else {
                return cacheRoot.appendingPathComponent(".unavailable-quicklook-cache")
            }
            let systemPath = String(cString: buffer)
            // Darwin exposes this root through the root-owned /var alias. Resolve
            // only that fixed system component; descriptor traversal still rejects
            // links beneath the user cache directory and every custom fixture root.
            if systemPath.hasPrefix("/var/folders/") {
                var alias = stat(), target = stat()
                if lstat("/var", &alias) == 0, alias.st_mode & S_IFMT == S_IFLNK, alias.st_uid == 0,
                   lstat("/private/var", &target) == 0, target.st_mode & S_IFMT == S_IFDIR, target.st_uid == 0,
                   let canonical = realpath("/var", nil) {
                    defer { free(canonical) }
                    if String(cString: canonical) == "/private/var" {
                        return URL(fileURLWithPath: "/private" + systemPath, isDirectory: true)
                    }
                }
            }
            return URL(fileURLWithPath: systemPath, isDirectory: true)
        }
        if self == .systemCaches || self == .systemUpdates {
            let personal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
            // Never let fixtures or custom review roots scan the real machine.
            return cacheRoot.standardizedFileURL == personal.standardizedFileURL
                ? URL(fileURLWithPath: self == .systemCaches ? "/Library/Caches" : "/Library/Updates")
                : Self.home(relativeTo: cacheRoot).appendingPathComponent(self == .systemCaches ? "System Library/Caches" : "System Library/Updates")
        }
        if [.developer, .browserProfiles, .communicationCaches, .applicationSupportCaches, .containerCaches].contains(self) {
            return Self.home(relativeTo: cacheRoot)
        }
        if self == .orphans { return Self.orphanRoots(relativeTo: cacheRoot)[0] }
        guard self != .caches && self != .all else { return cacheRoot }
        // Fixture/custom roots must never escape into unrelated personal locations.
        guard cacheRoot.lastPathComponent == "Caches",
              cacheRoot.deletingLastPathComponent().lastPathComponent == "Library" else {
            return cacheRoot.appendingPathComponent(String(rawValue.dropFirst(2)), isDirectory: true)
        }
        let home = cacheRoot.deletingLastPathComponent().deletingLastPathComponent()
        return home.appendingPathComponent(String(rawValue.dropFirst(2)), isDirectory: true)
    }

    static func home(relativeTo cacheRoot: URL) -> URL {
        if cacheRoot.lastPathComponent == "Caches",
           cacheRoot.deletingLastPathComponent().lastPathComponent == "Library" {
            return cacheRoot.deletingLastPathComponent().deletingLastPathComponent()
        }
        return cacheRoot
    }

    static func orphanRoots(relativeTo cacheRoot: URL) -> [URL] {
        // Custom roots stay inside their fixture or user-selected directory.
        let library = cacheRoot.lastPathComponent == "Caches"
            && cacheRoot.deletingLastPathComponent().lastPathComponent == "Library"
            ? cacheRoot.deletingLastPathComponent()
            : cacheRoot.appendingPathComponent("Orphan App Leftovers", isDirectory: true)
        return ["Application Support", "Group Containers", "Saved Application State"].map {
            library.appendingPathComponent($0, isDirectory: true)
        }
    }
}

/// Discovery and deletion must agree, including shared app-group identifiers.
enum PersonalStorageProtection {
    static func isOwnStorage(_ name: String) -> Bool {
        let value = identifier(for: name).lowercased()
        return value == "elephanto" || value == "com.harishchandu.elephanto"
            || value.hasPrefix("com.harishchandu.elephanto.")
    }
    static func isMediaProject(_ name: String) -> Bool {
        ["imovielibrary", "photoslibrary", "photolibrary", "aplibrary", "fcpbundle", "band", "logicx", "xcodeproj", "xcworkspace", "playground", "xcarchive", "scriv"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    static func identifier(for name: String) -> String {
        var identifier = name
        while identifier.lowercased().hasPrefix("group.") { identifier.removeFirst("group.".count) }
        if identifier.lowercased().hasSuffix(".savedstate") { identifier.removeLast(".savedstate".count) }
        return identifier
    }

    static func reason(for name: String, userCaches: Bool = false) -> String? {
        if isMediaProject(name) {
            return "Media libraries and projects contain personal files; cleanup is disabled"
        }
        let identifier = identifier(for: name).lowercased()
        if userCaches {
            if ["cloudkit", "geoservices", "passkit",
                "com.apple.cloudkit", "com.apple.geoservices", "com.apple.passkit"].contains(identifier) {
                return "Elephanto excludes system and updater caches from cleanup"
            }
            if identifier == "elephanto" || identifier == "com.harishchandu.elephanto"
                || identifier.hasPrefix("com.harishchandu.elephanto.") {
                return "Elephanto excludes its own caches from cleanup"
            }
            return nil
        }
        if identifier == "com.apple" || identifier.hasPrefix("com.apple.")
            || ["cloudkit", "geoservices", "passkit"].contains(identifier)
            || identifier.contains("update") || identifier.contains("install") {
            return "Elephanto excludes system and updater caches from cleanup"
        }
        if identifier.contains("elephanto") { return "Elephanto excludes its own caches from cleanup" }
        if name.lowercased().hasPrefix("group.") {
            return "Shared app-group ownership cannot be verified from its name; cleanup is disabled"
        }
        return nil
    }
}

enum PossibleOrphanApp {
    static func matches(_ name: String, isInstalled: (String) -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
    }) -> Bool {
        let bundleID = PersonalStorageProtection.identifier(for: name)
        let ungrouped = bundleID.lowercased()
        guard ["com.", "org.", "net.", "io."].contains(where: ungrouped.hasPrefix),
              ungrouped.split(separator: ".").count >= 3,
              PersonalStorageProtection.reason(for: name) == nil else { return false }
        // Helper and extension cache identifiers commonly extend the owning
        // app's identifier. An installed parent is evidence against an orphan.
        let components = bundleID.split(separator: ".")
        for length in stride(from: components.count, through: 3, by: -1) {
            if isInstalled(components.prefix(length).joined(separator: ".")) { return false }
        }
        return true
    }
}


/// Explicit cache leaves only. App documents, browser profiles and container roots
/// are never deletion targets. The same discovery allowlist is checked at cleanup.
struct PersonalCacheCatalogIssue: Sendable, Equatable {
    enum Kind: String, Sendable { case missingIdentifier, unreadable, invalidMetadata, unsearched, limit }
    let kind: Kind
    let path: String
    var code: Int32? = nil
}

struct PersonalCacheInstalledApp: Sendable {
    let bundleIdentifier: String
    let supportNames: Set<String>
    let usesChromiumCacheLayout: Bool
    var identity: String = ""
    var bundlePath: String? = nil

    var cacheIdentity: String {
        let parts = [bundleIdentifier.lowercased(), usesChromiumCacheLayout ? "chromium" : "other", identity]
            + supportNames.sorted()
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Only bounded bundle metadata beneath installed-app roots; never enter app
    /// bundles recursively or read app user data. Unsearched branches stay unknown.
    /// A fresh catalog is captured again before cleanup.
    struct Catalog: Sendable {
        let apps: [PersonalCacheInstalledApp]
        let complete: Bool
        /// A legacy app can expose its names without an identifier. That does
        /// not establish orphan absence, but unrelated Support owners stay known.
        var supportOwnershipComplete: Bool? = nil
        var issues: [PersonalCacheCatalogIssue] = []
        var issueCount = 0

        var canValidateSupportOwnership: Bool { supportOwnershipComplete ?? complete }

        var ownershipBlockReason: String {
            if !issues.isEmpty && issues.allSatisfy({ $0.kind == .missingIdentifier }) && issueCount == issues.count {
                let names = Set(issues.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }).sorted().prefix(3).joined(separator: ", ")
                return "Ownership is unverified because \(issueCount) installed app bundles lack valid identifiers (\(names)). This app data is inspection-only; cleanup is disabled."
            }
            return "Installed app ownership could not be verified completely. This app data is inspection-only; cleanup is disabled."
        }

        func owns(_ name: String) -> Bool {
            let identifier = PersonalStorageProtection.identifier(for: name).lowercased()
            return apps.contains { app in
                let id = app.bundleIdentifier.lowercased()
                return (!id.isEmpty && (identifier == id || identifier.hasPrefix(id + ".")))
                    || app.supportNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
            }
        }
    }

    static func discover(in roots: [URL], maximumEntries: Int = 5_000,
                         timeout: TimeInterval = 2, maximumDepth: Int = 8) -> Catalog {
        let manager = FileManager.default
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        var remaining = max(0, maximumEntries)
        var complete = true
        var supportComplete = true
        var found: [Self] = []
        var issues: [PersonalCacheCatalogIssue] = []
        var issueCount = 0
        func record(_ kind: PersonalCacheCatalogIssue.Kind, _ path: String, code: Int32? = nil) {
            issueCount += 1
            if issues.count < 32 { issues.append(.init(kind: kind, path: path, code: code)) }
        }
        let identifierCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        func stopped() -> Bool {
            let stop = Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline || remaining <= 0
            if stop {
                complete = false; supportComplete = false
                record(Task.isCancelled ? .unsearched : .limit, "Installed application roots")
            }
            return stop
        }
        func directory(_ url: URL) -> stat? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            return info
        }
        func visit(_ root: URL, depth: Int) {
            guard !stopped() else { return }
            var rootInfo = stat()
            guard lstat(root.path, &rootInfo) == 0 else {
                if errno != ENOENT { let code = errno; complete = false; supportComplete = false; record(.unreadable, root.path, code: code) }
                return
            }
            guard rootInfo.st_mode & S_IFMT == S_IFDIR,
                  let entries = try? manager.contentsOfDirectory(at: root,
                    includingPropertiesForKeys: nil, options: []) else {
                complete = false
                supportComplete = false
                record(.unreadable, root.path)
                return
            }
            for url in entries.sorted(by: { $0.path < $1.path }) {
                guard !stopped() else { return }
                remaining -= 1
                var bundleInfo = stat()
                var bundleURL = url
                var systemAlias = false
                guard lstat(url.path, &bundleInfo) == 0 else {
                    complete = false
                    supportComplete = false
                    record(.unreadable, url.path, code: errno)
                    continue
                }
                if bundleInfo.st_mode & S_IFMT == S_IFLNK, url.pathExtension.lowercased() == "app",
                   let target = realpath(url.path, nil) {
                    let path = String(cString: target)
                    free(target)
                    if path.hasPrefix("/System/"), let actual = directory(URL(fileURLWithPath: path)) {
                        bundleURL = URL(fileURLWithPath: path)
                        bundleInfo = actual
                        systemAlias = true
                    }
                }
                guard bundleInfo.st_mode & S_IFMT == S_IFDIR else {
                    if url.pathExtension.lowercased() == "app" || bundleInfo.st_mode & S_IFMT == S_IFLNK {
                        complete = false
                        supportComplete = false
                        record(.unsearched, url.path)
                    }
                    continue
                }
                guard url.pathExtension.lowercased() == "app" else {
                    if depth > 0 { visit(url, depth: depth - 1) }
                    else { complete = false; supportComplete = false; record(.unsearched, url.path) }
                    continue
                }
                let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
                var info = stat()
                guard directory(bundleURL.appendingPathComponent("Contents")) != nil,
                      lstat(infoURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_size > 0, info.st_size <= 262_144,
                      let data = try? Data(contentsOf: infoURL), data.count <= 262_144,
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                      let values = plist as? [String: Any] else {
                    complete = false
                    supportComplete = false
                    record(.invalidMetadata, bundleURL.path)
                    continue
                }
                let candidateID = values["CFBundleIdentifier"] as? String ?? ""
                let validID = !candidateID.isEmpty && candidateID.utf8.count <= 255
                    && candidateID.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
                    && candidateID.unicodeScalars.allSatisfy(identifierCharacters.contains)
                let id = validID ? candidateID : ""
                if id.isEmpty { complete = false; record(.missingIdentifier, bundleURL.path) }
                guard !systemAlias || id.lowercased().hasPrefix("com.apple.") else {
                    complete = false; supportComplete = false; record(.invalidMetadata, bundleURL.path)
                    continue
                }
                var names: Set<String> = [url.deletingPathExtension().lastPathComponent]
                if !id.isEmpty { names.insert(id) }
                for key in ["CFBundleName", "CFBundleDisplayName"] {
                    if let name = values[key] as? String { names.insert(name) }
                }
                let frameworks = bundleURL.appendingPathComponent("Contents/Frameworks")
                let runtime = ["Electron Framework.framework", "Chromium Framework.framework",
                               "Google Chrome Framework.framework"].compactMap { name -> String? in
                    let path = frameworks.appendingPathComponent(name)
                    guard let info = directory(path) else { return nil }
                    return name + ":" + String(info.st_dev) + ":" + String(info.st_ino)
                }
                let fingerprint = bundleURL.standardizedFileURL.path + ":" + String(bundleInfo.st_dev)
                    + ":" + String(bundleInfo.st_ino) + ":" + runtime.sorted().joined(separator: ",")
                    + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                found.append(Self(bundleIdentifier: id, supportNames: names,
                    usesChromiumCacheLayout: !runtime.isEmpty, identity: fingerprint, bundlePath: bundleURL.path))
            }
        }
        for root in roots { visit(root, depth: min(32, max(0, maximumDepth))) }
        return Catalog(apps: found, complete: complete, supportOwnershipComplete: supportComplete, issues: issues, issueCount: issueCount)
    }

    static func catalog(relativeTo root: URL) -> Catalog {
        let home = PersonalReviewLocation.home(relativeTo: root)
        guard home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL else {
            return Catalog(apps: [], complete: true)
        }
        return discover(in: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")])
    }
}

/// Presentation aliases only. Paths, eligibility and activity checks keep their original identity.
enum PersonalCacheDisplayNames {
    static func name(for folder: String) -> String? {
        switch folder.lowercased() {
        case "com.apple.parsecd": "Siri Knowledge Engine"
        case "com.google.chrome": "Google Chrome"
        case "com.apple.ctcategories.service": "Content Type Service"
        case "com.apple.applemediaservices": "Apple Media Services"
        case "com.apple.appstoreagent": "App Store Agent"
        case "com.apple.cache_delete": "System Cache Manager"
        case "com.apple.feedbacklogger": "Apple Feedback Logger"
        case "homebrew": "Homebrew Package Cache"
        case "org.swift.swiftpm": "Swift Package Cache"
        case "pnpm": "pnpm download cache"
        default: nil
        }
    }
}

enum PersonalCacheModelProtection {
    static let reason = "Downloaded AI models may be needed offline. Size is shown for inspection; manage models in their app."
    static func isModel(name: String, size: Int64, directory: Bool) -> Bool {
        let lower = name.lowercased()
        let ext = lower.utf8.contains(UInt8(ascii: ".")) ? (lower as NSString).pathExtension : ""
        if directory { return ["mlmodelc", "mlpackage"].contains(ext) || ["ml_model", "executorchcoreml"].contains(lower) }
        if ["gguf", "safetensors", "mlmodel", "pt", "pth", "ckpt", "onnx"].contains(ext) { return true }
        return lower == "pytorch_model.bin" || lower.hasPrefix("pytorch_model-")
    }
}

/// These exact default roots require their owner's cache/version/lock management.
/// Inspection is allowed; Reviewed must not bypass this policy, even for an old row.
enum PersonalCacheToolManagement {
    private static let sharedXcodeCaches: Set<String> = [
        "modulecache.noindex", "sdkexplicitprecompiledmodules", "sdkstatcaches.noindex",
        "compilationcache.noindex", "symbolcache.noindex"
    ]
    private static let managedNames: Set<String> = [
        ".m2", ".nuget", ".pub-cache", ".rustup", ".nvm", ".volta", ".conda",
        ".vscode", ".cursor", ".windsurf", ".claude", ".codex", ".lmstudio", ".venv"
    ]
    static let environmentReason = "This folder includes a Python environment. Manage it with the project’s tools."

    // Discovery requires a verified config to advertise a Python installation.
    // For cleanup, fail closed on a marker we cannot inspect. Never follow it.
    private static func hasMarker(in directory: Int32) -> Bool {
        var info = stat()
        return fstatat(directory, "pyvenv.cfg", &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
    }

    static func containsEnvironment(in directory: Int32) -> Bool {
        if hasMarker(in: directory) { return true }
        let child = openat(directory, "venv", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { return errno != ENOENT && errno != ENOTDIR && errno != ELOOP }
        defer { close(child) }
        return hasMarker(in: child)
    }

    static func environmentAncestors(of directory: URL) -> [URL] {
        let components = directory.standardized.pathComponents
        return components.indices.compactMap { index in
            guard components[index].lowercased() == "venv" else { return nil }
            let path = NSString.path(withComponents: Array(components.prefix(index + 1)))
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    static func hasEnvironmentMarker(_ directory: URL) -> Bool {
        guard let fd = try? PersonalCacheStore(root: directory, readOnlyReview: true).inspectionRootDescriptor() else { return true }
        defer { close(fd) }
        return hasMarker(in: fd)
    }

    static let xcodeBusyReason = "Shared Xcode cache is protected. Quit Xcode and wait for builds to finish, then scan again."
    static let xcodeUnknownReason = "Shared Xcode cache is protected because build activity could not be verified. Scan again when builds finish."

    static func isSharedXcodeCache(_ directory: URL) -> Bool {
        guard sharedXcodeCaches.contains(directory.lastPathComponent.lowercased()) else { return false }
        return directory.standardizedFileURL.deletingLastPathComponent().pathComponents.suffix(4)
            .map { $0.lowercased() } == ["library", "developer", "xcode", "deriveddata"]
    }

    static func cleanupIssue(for directory: URL, sharedXcodeIdle: (@Sendable () -> Bool)? = nil) -> String? {
        let parts = directory.standardizedFileURL.pathComponents.map { $0.lowercased() }
        // Descendants never qualify independently, even with an idle owner.
        for i in parts.indices where parts[i] == "deriveddata" && i + 1 < parts.count {
            if sharedXcodeCaches.contains(parts[i + 1]),
               parts[..<i].suffix(3).elementsEqual(["library", "developer", "xcode"]) {
                guard i + 2 == parts.count, sharedXcodeIdle?() == true else { return xcodeBusyReason }
            }
        }
        if parts.contains("venv"), environmentAncestors(of: directory).contains(where: hasEnvironmentMarker) {
            return environmentReason
        }
        // These are installations or saved user data, even if an older snapshot
        // represented the same physical path as an ordinary cache. Neither a
        // changed location flag nor Reviewed can bypass this current-path rule.
        func contains(_ sequence: [String]) -> Bool {
            guard parts.count >= sequence.count else { return false }
            return (0...(parts.count - sequence.count)).contains { start in
                parts[start] == sequence.first && parts[start..<(start + sequence.count)].elementsEqual(sequence)
            }
        }
        let condaBases = ["miniconda3", "anaconda3", "miniforge3", "mambaforge"]
        let managedCondaStore = condaBases.contains { contains([$0, "pkgs"]) || contains([$0, "envs"]) }
        let managedPath = parts.contains { managedNames.contains($0) } || managedCondaStore
            || ["cypress", "jetbrains", "homebrew"].contains { contains(["library", "caches", $0]) }
            || contains(["library", "application support", "jetbrains"])
            || contains(["library", "application support", "claude", "vm_bundles"])
            || contains(["library", "application support", "claude", "local-agent-mode-sessions"])
            || contains(["library", "application support", "codex", "runtimes"])
            || contains(["library", "application support", "code", "logs"])
            || contains(["library", "application support", "code", "service worker", "cachestorage"])
            || contains([".android", "avd"]) || contains(["android", "sdk", "system-images"])
            || contains([".cache", "chrome-devtools-mcp"]) || contains([".cache", "lm-studio"])
            || parts.contains { ["pvm", "vmwarevm", "utm", "xcarchive", "simruntime"].contains(($0 as NSString).pathExtension) }
        if managedPath {
            return "Tool-managed installations or saved user data. Inspect here and manage these contents with the owning tool; direct cleanup is disabled."
        }
        if let i = parts.lastIndex(of: "google"), i >= 2, parts[i - 1] == "caches", parts[i - 2] == "library", i + 1 < parts.count,
           parts[i + 1] != "chrome" && !parts[i + 1].hasPrefix("androidstudio") {
            return "Unrecognized Google app cache. Inspection only; installed app ownership is not established."
        }
        if parts.contains("huggingface") || parts.contains(".ollama")
            || parts.contains("ml_model") || parts.contains("executorchcoreml") {
            return PersonalCacheModelProtection.reason
        }
        if parts.contains("group containers") {
            return "Shared app-group data requires its owning apps. Size is shown for inspection; direct cleanup is disabled."
        }
        if parts.contains(".ollama") { return "Downloaded models are not disposable caches. Manage models in Ollama." }
        if let index = parts.lastIndex(of: ".cache"), index + 1 < parts.count {
            let known: Set<String> = ["uv", "org.swift.swiftpm", "pip", "yarn", "puppeteer", "ms-playwright", "huggingface", "composer"]
            if !known.contains(parts[index + 1]) { return "Unrecognized cache data. Inspection only; its contents may be needed by another tool." }
            if parts[index + 1] == "huggingface" {
                return "Downloaded models and datasets may be needed offline. Direct cleanup is disabled; manage revisions with Hugging Face cache tools."
            }
        }
        if parts.suffix(2) == [".cache", "ms-playwright"] {
            return "This Playwright root may include saved browser sessions and profiles as well as browser downloads. Whole-root cleanup is disabled; use Playwright management."
        }
        if parts.suffix(2) == [".cache", "puppeteer"] {
            return "Installed test projects may need these browsers. Direct cleanup is disabled; manage browser installations with their tool."
        }
        if parts.suffix(4) == ["go", "pkg", "mod", "cache"] {
            return "Go manages the module download cache. Direct cleanup is disabled; use Go's module-cache management."
        }
        if let index = parts.lastIndex(where: { $0 == "library" || $0 == "system library" }), index + 1 < parts.count, parts[index + 1] == "updates" {
            return "macOS manages update downloads. Inspection only; use Software Update to manage them."
        }
        if parts.suffix(3) == ["xcode", "userdata", "previews"] {
            return "Xcode manages preview simulator data. Inspection only; manage previews with Xcode."
        }
        if parts.suffix(2) == [".cache", "uv"] {
            return "uv manages cache locks and linked environments. Direct cleanup is disabled; review it with uv cache tools."
        }
        if parts.suffix(3) == ["go", "pkg", "mod"] {
            return "Go module sources support offline builds and may be read-only. Direct cleanup is disabled; use Go's module-cache management."
        }
        if parts.suffix(3) == ["library", "caches", "ms-playwright"] {
            return "This Playwright root may include saved browser sessions and profiles as well as browser downloads. Whole-root cleanup is disabled; use Playwright management."
        }
        if parts.suffix(3) == [".cache", "huggingface", "hub"] {
            return "Downloaded models and datasets may be needed offline. Direct cleanup is disabled; manage revisions with Hugging Face cache tools."
        }
        if parts.contains("6n38vws5bx.ru.keepcoder.telegram"), parts.suffix(2) == ["postbox", "media"] {
            return "Telegram media may contain local-only secret-chat files. Direct cleanup is disabled; use Telegram's storage settings."
        }
        return nil
    }
}

/// Purpose and removal impact are separate from measured eligibility and live access warnings.
enum PersonalCacheGuidance {
    struct ScopeSection: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
    }
    static let scopeSections: [ScopeSection] = [
        .init(id: "measured", title: "Measured caches", detail: "Known cache roots are measured. Review eligible contents before clearing.", symbol: "folder.badge.gearshape"),
        .init(id: "inspection", title: "Inspection only", detail: "Tool-managed browsers, Go downloads, models, Xcode previews and macOS updates are measured for inspection; direct cleanup stays disabled.", symbol: "eye"),
        .init(id: "projects", title: "Project scope", detail: "Project dependencies and Next.js caches are inspected only within selected backup sources.", symbol: "curlybraces"),
        .init(id: "unfinished-downloads", title: "Unfinished downloads", detail: "Recognized unfinished items directly in Downloads are available for review. Open, changed or unverifiable items stay protected. Moving the whole selected item to Trash can prevent resuming its download.", symbol: "arrow.down.circle"),
        .init(id: "external", title: "Managed elsewhere", detail: "Time Machine snapshots and Docker storage need macOS or Docker management, not folder deletion.", symbol: "externaldrive"),
        .init(id: "kept", title: "Kept out of cleanup", detail: "App documents, settings and downloaded Ollama models are outside cache cleanup. App Leftovers has its own review section.", symbol: "lock.shield")
    ]

    static func description(for folder: PersonalCacheFolder) -> String {
        if folder.location == .unfinishedDownloads { return "Unfinished download, which may still be resumable. Review first. The whole selected item, including Safari resume metadata, moves to Trash. An open item, changed identity, unsafe contents or unverifiable activity prevents cleanup." }
        if folder.isOwnStorage { return "Elephanto app data and working files are kept out of cleanup." }
        if folder.isManagedInspection {
            return "Read-only tool-managed or saved data. Shared allocations are assigned once across the inventory. Review the item’s warning for the owning workflow; these contents cannot be selected for cleanup."
        }
        let id = (folder.appBundleIdentifier ?? folder.name).lowercased()
        if id == "com.apple.wallpaper" {
            return "Downloaded aerial wallpaper videos. Review first; macOS may download them again. Video files and wallpaper preferences are outside this folder."
        }
        if id == "com.apple.mobilesms", folder.name == "Previews" {
            return "Generated Messages previews. Review first; previews may need to be recreated. Messages, attachments and the chat database are outside this folder."
        }
        if id == "ru.keepcoder.telegram", folder.name == "media" {
            return "Downloaded Telegram media can include files available only on this Mac. Inspect here and manage the cache in Telegram's storage settings; direct cleanup is disabled."
        }
        let source = folder.sourceRoot?.path.lowercased() ?? ""
        if folder.location == .systemUpdates { return "Downloaded macOS update files. Inspection only; Software Update manages these contents." }
        if source.hasSuffix("/xcode/ios devicesupport") {
            return "Device symbols used for debugging and crash reports. Review each version; reconnecting a device may download support files again."
        }
        if source.hasSuffix("/xcode/userdata"), folder.name == "Previews" {
            return "Xcode preview simulator data may include preview app state. Inspect here; manage preview devices through Xcode."
        }
        if source.hasSuffix("/coresimulator"), folder.name == "Caches" {
            return "Generated simulator caches. Close Xcode and Simulator before review; simulator devices and installed apps are outside this folder."
        }
        if folder.location == .containerCaches { return "An individual cache folder inside this app’s sandbox. Review its contents; the app may recreate them. Documents, settings and container metadata are outside this target." }
        if folder.location == .containers { return "App documents, settings and caches are measured together for inspection. Whole-container cleanup is disabled." }
        if folder.location == .ollama { return "Downloaded Ollama models. Size is shown for inspection; manage models in Ollama." }
        if folder.location == .movies { return "Videos are measured for inspection and excluded from cache cleanup." }
        if id.hasPrefix("unknown-cache:") { return "Unrecognized data under ~/.cache. Size is shown for inspection; direct cleanup is disabled." }
        if id == "puppeteer" { return "Downloaded test browsers may be shared by projects. Inspect here and manage installed browsers with Puppeteer." }
        if id == "com.apple.dt.xcode", folder.location == .developer {
            if let root = folder.sourceRoot, PersonalCacheToolManagement.isSharedXcodeCache(root.appendingPathComponent(folder.name)) {
                return "Shared Xcode compiler cache. Review only when Xcode is closed and builds are idle. Xcode recreates files as needed, so the next build may take longer. Project sources and archives stay in place."
            }
            return "Generated Xcode build files and indexes. The next build recreates them and may take longer; saved Archives and project sources are outside this cache."
        }
        if id.hasPrefix("com.microsoft.vscode"), folder.location == .developer,
           folder.name == "CachedExtensionVSIXs" {
            return "Downloaded VS Code extension installers. Installed extensions, settings and workspaces are kept; future installs may download these packages again."
        }
        if id.hasPrefix("com.microsoft.vscode"), folder.location == .developer {
            return "Editor and rendering caches recreated by VS Code. The next launch may be slower; settings, extensions and local history are outside these cache folders."
        }
        if id == "pnpm", ["store", ".pnpm-store"].contains(folder.name) {
            return "Shared downloaded packages used by pnpm projects. Packages may be linked to projects; prefer pnpm store prune to remove unused entries."
        }
        if id == "homebrew" {
            return "Downloaded Homebrew installation files. Future installs may download them again; installed packages are outside this cache."
        }
        if id == "npm" { return "Downloaded npm packages and temporary npx installs. Later installs may need to download these packages again." }
        if id == "uv", folder.location == .developer {
            return "Downloaded and built Python packages, with cache locks and links shared by uv environments. Direct removal can disrupt them; inspect uv cache management. Later installs may need downloads or rebuilds."
        }
        if id == "go", folder.name == "go-build", folder.location == .developer {
            return "Compiled Go build outputs. Stop related builds before reviewing cleanup; later builds regenerate them. Downloaded module sources are managed separately."
        }
        if id == "cocoapods", folder.location == .developer {
            return "Downloaded CocoaPods cache files. Stop related package operations before review; future installs may download them again. Project Pods and local source changes are outside this cache."
        }
        if id == "go", folder.location == .developer {
            return "Downloaded Go module sources used by projects and offline builds. Use go clean -modcache only after reviewing the impact; later builds may need to download dependencies again."
        }
        if id == "playwright" || id == "ms-playwright" {
            return "This Playwright root may include saved browser sessions and profiles as well as downloaded test browsers. Whole-root cleanup is disabled; manage profiles and installed browsers with Playwright's own tools."
        }
        if id == "huggingface", folder.location == .developer {
            return "Downloaded Hugging Face models and datasets, including shared blobs and revision links. Removing them can break offline use and require downloads or renewed access. Inspect specific revisions with Hugging Face cache tools."
        }
        if id.hasPrefix("developer-project:") {
            if folder.name == "target" {
                return "Generated Rust project build outputs. Stop related builds and inspect these contents before cleanup; later builds regenerate them. Project sources and manifests are outside this target."
            }
            if folder.name == "node_modules" {
                return "Installed project dependencies may include local changes and workspace links. Inspect them before removal; reinstall may need downloads and package scripts. Project source and lockfiles are outside this entry."
            }
            if folder.name == "cache", folder.sourceRoot?.lastPathComponent == ".next" {
                return "Next.js cached build work, images and server responses. Stop the project's server before reviewing removal; the next build or request may regenerate content. The full production build is outside this entry."
            }
        }
        if id == "org.swift.swiftpm" { return "Downloaded Swift package data. Future builds may need to fetch dependencies again." }
        if id == "gradle" { return "Gradle dependency and build caches. Clearing them can require downloads and a longer next build, including for offline projects." }
        if id == "cargo" { return "Downloaded Rust crate archives. Cargo may download them again; offline builds may need these cached files." }
        if folder.location == .containers { return "App container contents include documents and settings. Inspection only; cleanup is disabled." }
        if folder.location == .systemCaches { return "Caches managed by macOS and shared apps. Review the access and protection warnings before cleanup." }
        if let location = folder.location, [PersonalReviewLocation.movies, .ollama, .orphans].contains(location) { return "May include offline downloads, models or app documents. Inspect these contents before deciding what to remove." }
        if folder.location == .logs { return "Diagnostic logs record app activity. Removing them can discard information needed to investigate an issue." }
        if folder.requiresReview { return "Review these files and their removal impact before marking them as Reviewed. Access and protection checks still apply." }
        return "Temporary app cache files. The app may recreate them, use more network data or take longer to open after cleanup."
    }

    static func reviewExplanation(for appID: String) -> String {
        switch appID.lowercased() {
        case "pnpm": return "Shared package store. Review first; linked package files remain protected. Prefer pnpm store prune for unused packages."
        case "gradle", "cargo": return "May be needed for offline builds. Review first; future builds may need downloads."
        default: return "May contain offline content. Review before deleting."
        }
    }
}

struct PersonalCacheRecipe: Sendable {
    let parent: URL
    let leaf: String? // nil means individual DerivedData projects
    let location: PersonalReviewLocation
    let appID: String
    let title: String
    var review = false
    var projectRoot: URL? = nil
    var identity: String? = nil
    var ownerBundlePaths: Set<String> = []
    var requiresClosedOwner = false
    var readOnly = false
    var additionalLocation = false
    var inspectionOnlyReason: String? = nil
    var managedInventory = false
    var isPythonEnvironment: Bool {
        managedInventory && projectRoot != nil && (leaf == "venv" || leaf == ".venv")
    }

    private static func children(_ directory: URL, home: URL, location: PersonalReviewLocation,
                                 limit: Int = Int.max,
                                 issue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [URL] {
        // Discovery is read-only and does not follow aliases out of a cache scope.
        guard !Task.isCancelled else { return [] }
        var path = home
        guard directory.path.hasPrefix(home.path + "/") else { return [] }
        for part in directory.path.dropFirst(home.path.count + 1).split(separator: "/") {
            path.appendPathComponent(String(part))
            var info = stat()
            guard lstat(path.path, &info) == 0 else {
                if errno != ENOENT && errno != ENOTDIR {
                    issue?(directory, location, "Cache discovery could not read this location. Check access and scan again.")
                }
                return []
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                if info.st_mode & S_IFMT == S_IFLNK {
                    issue?(directory, location, "Linked cache location was not followed. Review its target separately in Finder.")
                }
                return []
            }
        }
        do {
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .sorted { $0.path < $1.path }
            if entries.count > limit {
                issue?(directory, location, "Cache discovery reached its folder limit. Some locations were not inspected.")
            }
            return Array(entries.prefix(limit))
        } catch {
            issue?(directory, location, "Cache discovery could not list this location. Check access and scan again.")
            return []
        }
    }

    static func discover(relativeTo root: URL, projectRoots: [URL] = [],
                         installedApps: [PersonalCacheInstalledApp]? = nil,
                         installedAppsComplete: Bool = true,
                         supportOwnershipComplete: Bool? = nil,
                         includeActivityMetadata: Bool = true,
                         discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)? = nil) -> [Self] {
        let home = PersonalReviewLocation.home(relativeTo: root)
        func url(_ path: String) -> URL { home.appendingPathComponent(path, isDirectory: true) }
        var result = [Self(parent: url(".npm"), leaf: "_cacache", location: .developer,
                           appID: "npm", title: "npm download cache"),
                      Self(parent: url(".npm"), leaf: "_npx", location: .developer,
                           appID: "npm", title: "npm npx cache"),
                      Self(parent: url("Library/pnpm"), leaf: "store", location: .developer,
                           appID: "pnpm", title: "pnpm Package Store", review: true),
                      Self(parent: home, leaf: ".pnpm-store", location: .developer,
                           appID: "pnpm", title: "pnpm Package Store · legacy", review: true),
                      Self(parent: url(".cache"), leaf: "uv", location: .developer,
                           appID: "uv", title: "uv Python package cache", review: true),
                      Self(parent: url("go/pkg"), leaf: "mod", location: .developer,
                           appID: "go", title: "Go module cache", review: true),
                      Self(parent: url("Library/Caches"), leaf: "ms-playwright", location: .developer,
                           appID: "playwright", title: "Playwright browser downloads", review: true),
                      Self(parent: url(".cache/huggingface"), leaf: "hub", location: .developer,
                           appID: "huggingface", title: "Hugging Face models and datasets", review: true),
                      Self(parent: url(".cache"), leaf: "org.swift.swiftpm", location: .developer,
                           appID: "org.swift.swiftpm", title: "Swift Package cache"),
                      Self(parent: url(".swiftpm"), leaf: "cache", location: .developer,
                           appID: "org.swift.swiftpm", title: "Swift Package cache"),
                      Self(parent: url(".gradle"), leaf: "caches", location: .developer,
                           appID: "gradle", title: "Gradle dependency caches", review: true),
                      Self(parent: url(".cargo/registry"), leaf: "cache", location: .developer,
                           appID: "cargo", title: "Cargo downloaded crates", review: true),
                      Self(parent: url("Library/Developer/Xcode/DerivedData"), leaf: nil,
                           location: .developer, appID: "com.apple.dt.Xcode", title: "Xcode DerivedData"),
                      Self(parent: url("Library/Containers/com.apple.mail/Data/Library"), leaf: "Mail Downloads",
                           location: .communicationCaches, appID: "com.apple.mail", title: "Mail downloaded attachments",
                           review: true, inspectionOnlyReason: "Downloaded Mail attachments may be needed offline. Size is shown for inspection; manage them in Mail."),
                      Self(parent: url("Library/Messages/Caches"), leaf: "Previews",
                           location: .communicationCaches, appID: "com.apple.MobileSMS", title: "Messages Previews", review: true),
                      Self(parent: url("Library/Application Support/com.apple.wallpaper/aerials"), leaf: "videos",
                           location: .applicationSupportCaches, appID: "com.apple.wallpaper", title: "Aerial Wallpaper Videos", review: true)]
        // Additive coverage runs after the established locations. Already covered
        // Library/Caches leaves keep their original measurement pass and budget.
        let additionalStart = result.count
        result += [
            Self(parent: url("Library/Developer/Xcode/iOS DeviceSupport"), leaf: nil, location: .developer,
                 appID: "com.apple.dt.Xcode", title: "iOS Device Support", review: true),
            Self(parent: url("Library/Developer/CoreSimulator"), leaf: "Caches", location: .developer,
                 appID: "com.apple.CoreSimulator", title: "Simulator caches", review: true),
            Self(parent: url("Library/Developer/Xcode/UserData"), leaf: "Previews", location: .developer,
                 appID: "com.apple.dt.Xcode", title: "Xcode Previews", review: true),
            Self(parent: url("Library/Developer/Xcode"), leaf: "DocumentationCache", location: .developer,
                 appID: "com.apple.dt.Xcode", title: "Xcode documentation downloads", review: true),
            Self(parent: url("Library/Developer/Xcode"), leaf: "Products", location: .developer,
                 appID: "com.apple.dt.Xcode", title: "Xcode build products", review: true),
            Self(parent: url(".yarn"), leaf: "cache", location: .developer, appID: "yarn", title: "Yarn package cache", review: true),
            Self(parent: url(".bun/install"), leaf: "cache", location: .developer, appID: "bun", title: "Bun package cache", review: true),
            Self(parent: url(".composer"), leaf: "cache", location: .developer, appID: "composer", title: "Composer package cache", review: true),
            Self(parent: url(".android"), leaf: "cache", location: .developer, appID: "com.google.android.studio", title: "Android tooling cache", review: true),
            Self(parent: url(".cache"), leaf: "puppeteer", location: .developer, appID: "puppeteer", title: "Puppeteer browser downloads", review: true),
            Self(parent: url(".cache"), leaf: "ms-playwright", location: .developer, appID: "playwright", title: "Playwright browser downloads", review: true)]
        for (leaf, owner) in [("pip", "pip"), ("yarn", "yarn"), ("composer", "composer")] {
            result.append(Self(parent: url(".cache"), leaf: leaf, location: .developer, appID: owner, title: owner + " download cache", review: true))
        }
        // Unknown ~/.cache children are sized for inspection, never offered for blind deletion.
        let knownCacheChildren: Set<String> = ["uv", "org.swift.swiftpm", "pip", "yarn", "composer", "puppeteer", "ms-playwright", "huggingface", "lm-studio", "chrome-devtools-mcp"]
        for child in children(url(".cache"), home: home, location: .developer, issue: discoveryIssue)
            where !knownCacheChildren.contains(child.lastPathComponent.lowercased()) {
            result.append(Self(parent: url(".cache"), leaf: child.lastPathComponent, location: .developer,
                               appID: "unknown-cache:" + child.lastPathComponent, title: "Other cache data · " + child.lastPathComponent, review: true))
        }
        // The hub is an existing recipe; retain other Hugging Face data for
        // inspection without counting the hub twice or making model data disposable.
        for child in children(url(".cache/huggingface"), home: home, location: .developer, issue: discoveryIssue)
            where child.lastPathComponent != "hub" {
            result.append(Self(parent: url(".cache/huggingface"), leaf: child.lastPathComponent, location: .developer,
                appID: "unknown-cache:huggingface", title: "Hugging Face data · " + child.lastPathComponent, review: true))
        }
        let thumbnails = PersonalReviewLocation.quickLook.root(relativeTo: root)
        // Default command-line compiler caches live in Darwin's per-user cache
        // directory, independently of Xcode DerivedData. Never scan the whole C root.
        for (parent, leaf) in [("clang", "ModuleCache"), ("org.llvm.clang", "ModuleCache.noindex")] {
            result.append(Self(parent: thumbnails.appendingPathComponent(parent), leaf: leaf, location: .developer,
                appID: "clang", title: "Clang module cache"))
        }
        result.append(Self(parent: url(".npm"), leaf: "_logs", location: .developer,
            appID: "npm", title: "npm logs", review: true))
        for parent in [thumbnails, thumbnails.appendingPathComponent("com.apple.quicklook.ThumbnailsAgent")] {
            result.append(Self(parent: parent, leaf: "com.apple.QuickLook.thumbnailcache", location: .quickLook,
                appID: "com.apple.quicklook.ThumbnailsAgent", title: "Quick Look thumbnail cache", review: true, readOnly: true))
        }
        let updates = PersonalReviewLocation.systemUpdates.root(relativeTo: root)
        result.append(Self(parent: updates.deletingLastPathComponent(), leaf: updates.lastPathComponent,
                           location: .systemUpdates, appID: "com.apple.SoftwareUpdate", title: "macOS update downloads", review: true, readOnly: true))
        for index in additionalStart..<result.count { result[index].additionalLocation = true }
        result += telegramMediaRecipes(home: home, discoveryIssue: discoveryIssue)
        for (directory, id) in [("Code", "com.microsoft.VSCode"), ("Code - Insiders", "com.microsoft.VSCodeInsiders")] {
            for leaf in ["Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs"] {
                result.append(Self(parent: url("Library/Application Support/" + directory), leaf: leaf,
                    location: .developer, appID: id, title: "VS Code · " + leaf))
            }
        }
        let browsers = [("Google/Chrome", "com.google.Chrome", "Chrome"),
                        ("Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge"),
                        ("Arc", "company.thebrowser.Browser", "Arc"),
                        ("Dia", "company.thebrowser.Dia", "Dia"),
                        ("Firefox/Profiles", "org.mozilla.firefox", "Firefox")]
        for (path, id, title) in browsers {
            let base = url("Library/Application Support/" + path)
            // Inspect just known profile parents, never recursively match arbitrary Cache names.
            var parents = [base]
            if id == "company.thebrowser.Browser" { parents += [base.appendingPathComponent("User Data")] }
            if id == "company.thebrowser.Dia" { parents += [base.appendingPathComponent("User Data")] }
            for parent in parents {
                let profiles = children(parent, home: home, location: .browserProfiles, issue: discoveryIssue)
                let known = profiles.filter { entry in
                    let name = entry.lastPathComponent
                    let valid = id == "org.mozilla.firefox" ? name.contains(".default")
                        : name == "Default" || (name.hasPrefix("Profile ") && Int(name.dropFirst(8)) != nil)
                    let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return valid && values?.isDirectory == true && values?.isSymbolicLink != true
                }
                for profile in [parent] + known {
                    guard !Task.isCancelled else { return result }
                    let leaves = id == "org.mozilla.firefox" ? ["cache2"] : ["Cache", "Code Cache", "GPUCache"]
                    for leaf in leaves {
                        result.append(Self(parent: profile, leaf: leaf, location: .browserProfiles,
                            appID: id, title: title + " · " + leaf))
                    }
                    if id != "org.mozilla.firefox" {
                        result.append(Self(parent: profile.appendingPathComponent("Service Worker"),
                            leaf: "CacheStorage", location: .browserProfiles, appID: id,
                            title: title + " · Offline website cache", review: true))
                    }
                }
            }
        }
        for container in ["com.microsoft.teams2", "com.msteams"] {
            let base = url("Library/Containers/" + container
                + "/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw")
            for leaf in ["Cache", "Code Cache", "GPUCache"] {
                result.append(Self(parent: base, leaf: leaf, location: .communicationCaches,
                    appID: "com.microsoft.teams2", title: "Teams · " + leaf))
            }
            result.append(Self(parent: base.appendingPathComponent("Service Worker"), leaf: "CacheStorage",
                location: .communicationCaches, appID: "com.microsoft.teams2",
                title: "Teams · Offline app cache", review: true))
        }
        let catalog = installedApps.map { PersonalCacheInstalledApp.Catalog(apps: $0, complete: installedAppsComplete,
            supportOwnershipComplete: supportOwnershipComplete) }
            ?? PersonalCacheInstalledApp.catalog(relativeTo: root)
        result += applicationSupportRecipes(home: home, apps: catalog.apps,
            ownershipComplete: catalog.canValidateSupportOwnership, discoveryIssue: discoveryIssue)
        result += projectRecipes(in: projectRoots, home: home, discoveryIssue: discoveryIssue)
        let code = url("Library/Application Support/Code")
        result.append(Self(parent: code, leaf: "logs", location: .developer, appID: "com.microsoft.VSCode",
            title: "VS Code · Logs", review: true, readOnly: true, additionalLocation: true,
            inspectionOnlyReason: "Diagnostic logs may be needed for troubleshooting. Manage them in VS Code.", managedInventory: true))
        result.append(Self(parent: code.appendingPathComponent("Service Worker"), leaf: "CacheStorage",
            location: .developer, appID: "com.microsoft.VSCode", title: "VS Code · Offline cache",
            review: true, readOnly: true, additionalLocation: true,
            inspectionOnlyReason: "Offline data may be needed by VS Code or its extensions. Direct cleanup is disabled.", managedInventory: true))
        result += containerCacheRecipes(home: home, apps: catalog.apps, discoveryIssue: discoveryIssue)
        result += managedInventoryRecipes(home: home, includeActivityMetadata: includeActivityMetadata, discoveryIssue: discoveryIssue)
        var seen: Set<String> = []
        return result.filter { seen.insert($0.parent.path + "/" + ($0.leaf ?? "*")).inserted }
    }

    /// Additive inspection stays separate from automatic cleanup. Tool-managed
    /// installations and user documents never become selectable through Reviewed.
    private static func managedInventoryRecipes(home: URL, includeActivityMetadata: Bool,
        discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [Self] {
        var result: [Self] = []
        let maximumCandidates = 768
        var reportedLimit = false
        var remainingActivityBytes: Int64 = 4 * 1_024 * 1_024
        let activityDeadline = ProcessInfo.processInfo.systemUptime + 0.5
        func add(_ target: URL, id: String, title: String, reason: String?, project: URL? = nil) {
            guard !Task.isCancelled else { return }
            guard result.count < maximumCandidates else {
                if !reportedLimit {
                    reportedLimit = true
                    discoveryIssue?(home, .developer, "Additional storage discovery reached its item limit. Some tool-managed locations were not inspected.")
                }
                return
            }
            var info = stat()
            guard lstat(target.path, &info) == 0 else { return }
            if info.st_mode & S_IFMT == S_IFLNK {
                discoveryIssue?(target, .developer, "Linked tool-managed storage was not followed. Inspect its target separately in Finder.")
                return
            }
            guard info.st_uid == getuid(), [mode_t(S_IFDIR), mode_t(S_IFREG)].contains(info.st_mode & S_IFMT) else { return }
            var displayTitle = title
            var inspectionReason = reason
            if target.pathExtension == "jsonl" {
                let allowance = min(262_144, remainingActivityBytes)
                let canReadAge = includeActivityMetadata && ProcessInfo.processInfo.systemUptime < activityDeadline
                    && info.st_size > 0 && info.st_size <= allowance
                if canReadAge { remainingActivityBytes -= allowance }
                if canReadAge, let date = PersonalCacheManagedInventory.lastRecordedActivity(target, maximumBytes: Int(allowance)) {
                    let old = date < Date().addingTimeInterval(-30 * 86_400)
                    displayTitle += old ? " · recorded activity over 30 days ago" : " · recent recorded activity"
                    inspectionReason = (reason ?? "") + " Last recorded timestamp: " + date.formatted(date: .abbreviated, time: .shortened) + ". This does not prove the session is inactive."
                } else { displayTitle += " · age unknown" }
            }
            result.append(Self(parent: target.deletingLastPathComponent(), leaf: target.lastPathComponent,
                location: .developer, appID: id, title: displayTitle, review: true, projectRoot: project,
                readOnly: inspectionReason != nil, additionalLocation: true,
                inspectionOnlyReason: inspectionReason, managedInventory: true))
        }
        func at(_ relative: String) -> URL { home.appendingPathComponent(relative) }
        func list(_ parent: URL) -> [URL] {
            guard result.count < maximumCandidates else { return [] }
            guard let listing = PersonalCacheManagedInventory.directChildren(parent, limit: 16) else {
                var info = stat()
                if lstat(parent.path, &info) == 0 || ![ENOENT, ENOTDIR].contains(errno) {
                    discoveryIssue?(parent, .developer, "Additional storage discovery could not read this location without following links. Check access and scan again.")
                }
                return []
            }
            if listing.limited { discoveryIssue?(parent, .developer, "Additional storage discovery reached its folder limit. Some items were not inspected.") }
            return listing.urls
        }
        func tree(_ relative: String, depth: Int = 1, id: String, title: String, reason: String,
                  accepts: (URL) -> Bool = { url in
                      var info = stat()
                      return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                  }) {
            let base = at(relative)
            func visit(_ parent: URL, remaining: Int) {
                guard remaining > 0, !Task.isCancelled, result.count < maximumCandidates else { return }
                for child in list(parent) {
                    var info = stat()
                    guard lstat(child.path, &info) == 0, info.st_uid == getuid() else { continue }
                    if info.st_mode & S_IFMT == S_IFLNK {
                        discoveryIssue?(child, .developer, "Linked tool-managed storage was not followed. Inspect its target separately in Finder.")
                        continue
                    }
                    if remaining > 1 {
                        if info.st_mode & S_IFMT == S_IFDIR { visit(child, remaining: remaining - 1) }
                    } else if accepts(child) {
                        let suffix = child.path.hasPrefix(base.path + "/") ? String(child.path.dropFirst(base.path.count + 1)) : child.lastPathComponent
                        add(child, id: id, title: title + " · " + suffix, reason: reason)
                    }
                }
            }
            visit(base, remaining: depth)
        }
        let packageReason = "Tool-managed packages may be used by active or offline projects. Inspect here and use the owning package manager; direct cleanup is disabled."
        for (path, id, title) in [
            (".m2/repository", "maven", "Maven local repository"),
            (".nuget/packages", "nuget", "NuGet packages"),
            (".pub-cache", "pub", "Dart and Flutter Pub cache")
        ] { tree(path, id: id, title: title, reason: packageReason) }
        for (path, id, title) in [
            ("Library/Caches/CocoaPods", "cocoapods", "CocoaPods download cache"),
            ("Library/Caches/go-build", "go", "Go build cache")
        ] { add(at(path), id: id, title: title, reason: nil) }
        for (path, id, title) in [
            ("Library/Caches/Cypress", "cypress", "Cypress installed runners"),
            ("Library/Caches/Homebrew", "homebrew", "Homebrew managed downloads"),
            ("Library/Caches/JetBrains", "jetbrains", "JetBrains caches and local history"),
            (".local/share/NuGet/v3-cache", "nuget", "NuGet HTTP cache"),
            (".local/share/NuGet/plugins-cache", "nuget", "NuGet plugin cache")
        ] { add(at(path), id: id, title: title, reason: packageReason) }
        let installationReason = "Installed versions may be active or pinned by a project. Version age and unused status are not verified. Manage installations in the owning tool; direct cleanup is disabled."
        for (path, id, title) in [
            (".rustup/toolchains", "rustup", "Rust toolchain"),
            (".nvm/versions/node", "nvm", "nvm Node version"),
            (".volta/tools/image/node", "volta", "Volta Node version"),
            ("Library/Application Support/JetBrains", "jetbrains", "JetBrains settings and plugins"),
            (".vscode/extensions", "com.microsoft.VSCode", "VS Code extension"),
            (".cursor/extensions", "cursor", "Cursor extension"),
            (".windsurf/extensions", "windsurf", "Windsurf extension")
        ] { tree(path, id: id, title: title, reason: installationReason) }
        let environmentReason = "Environments and package caches can contain active dependencies or links. Use Conda to inspect and manage them; direct cleanup is disabled."
        for prefix in [".conda", "miniconda3", "anaconda3", "miniforge3", "mambaforge"] {
            tree(prefix + "/pkgs", id: "conda", title: "Conda package cache item", reason: environmentReason, accepts: { _ in true })
            tree(prefix + "/envs", id: "conda", title: "Conda environment", reason: environmentReason)
        }
        tree(".android/avd", id: "com.google.android.studio", title: "Android virtual device",
             reason: "Virtual devices contain apps, accounts and user data. Manage individual devices in Android Studio; direct cleanup is disabled.", accepts: { $0.pathExtension == "avd" })
        tree("Library/Android/sdk/system-images", depth: 3, id: "com.google.android.studio", title: "Android system image",
             reason: "Installed API, tag and architecture images may be required by virtual devices. Manage them with Android SDK Manager; direct cleanup is disabled.")
        for path in ["Library/Developer/CoreSimulator/Profiles/Runtimes"] {
            tree(path, id: "com.apple.CoreSimulator", title: "Simulator runtime",
                 reason: "Runtime availability has not been verified. Use Xcode Components to inspect installed or unavailable runtimes; direct cleanup is disabled.", accepts: { $0.pathExtension == "simruntime" })
        }
        tree("Library/Developer/Xcode/Archives", id: "com.apple.dt.Xcode", title: "Xcode archive",
             reason: "Archives may contain the only signed build and debugging symbols for a release. Review them in Xcode Organizer; direct cleanup is disabled.", accepts: { $0.pathExtension == "xcarchive" })
        tree("Library/Developer/Xcode/Archives", depth: 2, id: "com.apple.dt.Xcode", title: "Xcode archive",
             reason: "Archives may contain the only signed build and debugging symbols for a release. Review them in Xcode Organizer; direct cleanup is disabled.", accepts: { $0.pathExtension == "xcarchive" })
        let modelReason = PersonalCacheModelProtection.reason
        tree(".lmstudio/models", depth: 2, id: "lmstudio", title: "LM Studio model", reason: modelReason)
        tree(".cache/lm-studio/models", depth: 2, id: "lmstudio", title: "LM Studio model", reason: modelReason)
        tree(".cache/lm-studio", id: "lmstudio", title: "LM Studio managed data", reason: modelReason,
             accepts: { $0.lastPathComponent != "models" })
        let profileReason = "Browser profiles contain sessions and user data. Inspect the profile in its owning browser or tool; direct cleanup is disabled."
        tree(".cache/chrome-devtools-mcp", id: "chrome-devtools-mcp", title: "Chrome DevTools MCP data", reason: profileReason)
        let vmReason = "Virtual machines contain operating systems, documents and snapshots. Usage and backup status are not verified. Manage this machine in its owning app; direct cleanup is disabled."
        for path in ["Documents/Parallels", "Parallels", "Documents/Virtual Machines", "Documents/Virtual Machines.localized", "Virtual Machines.localized",
                     "Library/Containers/com.utmapp.UTM/Data/Documents"] {
            tree(path, id: "virtual-machine", title: "Virtual machine", reason: vmReason,
                 accepts: { ["pvm", "vmwarevm", "utm"].contains($0.pathExtension.lowercased()) })
        }
        for path in ["Library/Application Support/Claude/vm_bundles", "Library/Application Support/Claude/local-agent-mode-sessions"] {
            tree(path, id: "com.anthropic.claudefordesktop", title: "Claude Cowork data", reason: vmReason)
        }
        tree(".claude/plugins/cache", depth: 3, id: "claude-code", title: "Claude plugin version", reason: installationReason)
        for path in ["Library/Application Support/Codex/runtimes", ".codex/runtimes"] {
            tree(path, id: "com.openai.codex", title: "Codex runtime", reason: installationReason)
        }
        let chatReason = "Conversation history may be needed to resume work. Recorded age does not authorize removal; manage history in its owning app. Direct cleanup is disabled."
        tree(".claude/projects", depth: 2, id: "claude-code", title: "Claude conversation", reason: chatReason,
             accepts: { $0.pathExtension == "jsonl" })
        tree(".codex/sessions", depth: 4, id: "com.openai.codex", title: "Codex conversation", reason: chatReason,
             accepts: { $0.pathExtension == "jsonl" })
        tree(".codex/archived_sessions", id: "com.openai.codex", title: "Archived Codex conversation", reason: chatReason,
             accepts: { $0.pathExtension == "jsonl" })
        return result
    }

    /// Enumerate only the standard cache directory inside each sandbox container.
    /// Each immediate cache folder gets its own row; documents, preferences,
    /// Application Support and container metadata are never traversed here.
    /// The descriptor-based scanner and cleaner revalidate every path component.
    private static func containerCacheRecipes(home: URL, apps: [PersonalCacheInstalledApp],
                                             discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [Self] {
        var result: [Self] = []
        for (base, suffix, shared) in [("Library/Containers", "Data/Library/Caches", false),
                                       ("Library/Group Containers", "Library/Caches", true)] {
            let containers = home.appendingPathComponent(base)
            for container in children(containers, home: home, location: .containerCaches, issue: discoveryIssue) {
                guard !Task.isCancelled else { return result }
                let id = container.lastPathComponent
                guard !id.hasPrefix("."), id != ".", id != ".." else { continue }
                let cache = container.appendingPathComponent(suffix)
                var path = home
                var valid = true
                for part in (base + "/" + id + "/" + suffix).split(separator: "/") {
                    path.appendPathComponent(String(part))
                    var info = stat()
                    if lstat(path.path, &info) != 0 {
                        if errno != ENOENT && errno != ENOTDIR {
                            discoveryIssue?(cache, .containerCaches, "Container cache discovery was blocked. Check access and scan again.")
                        }
                        valid = false; break
                    }
                    if info.st_mode & S_IFMT != S_IFDIR {
                        if info.st_mode & S_IFMT == S_IFLNK {
                            discoveryIssue?(cache, .containerCaches, "Linked container cache was not followed. Inspect its target separately in Finder.")
                        }
                        valid = false; break
                    }
                }
                guard valid else { continue }
                let owners = apps.filter { $0.bundleIdentifier.caseInsensitiveCompare(id) == .orderedSame }
                let title = owners.flatMap { $0.supportNames }.sorted().first
                    ?? PersonalCacheDisplayNames.name(for: id) ?? id
                result.append(Self(parent: cache, leaf: nil, location: .containerCaches,
                    appID: id, title: title + (shared ? " · Shared cache" : " · Container cache"), review: true,
                    ownerBundlePaths: Set(owners.compactMap(\.bundlePath)),
                    inspectionOnlyReason: shared ? "Shared app-group cache. Size is shown for inspection; manage it in the owning apps." : nil))
            }
        }
        return result
    }

    private static func applicationSupportRecipes(home: URL, apps: [PersonalCacheInstalledApp],
                                                   ownershipComplete: Bool,
                                                   discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [Self] {
        let known = [("Claude", "com.anthropic.claudefordesktop"), ("Codex", "com.openai.codex"),
                     ("Antigravity", "com.google.antigravity"), ("Antigravity IDE", "com.google.antigravity-ide"),
                     ("Docker Desktop", "com.docker.docker"), ("Notion", "notion.id"),
                     ("Notion Calendar", "com.cron.electron"), ("draw.io", "com.jgraph.drawio.desktop"),
                     ("pgAdmin 4", "org.pgadmin.pgadmin4"),
                     ("azuredatastudio", "com.azuredatastudio.oss"), ("Claude-3p", "com.anthropic.claudefordesktop")]
        let leaves = ["Cache", "Code Cache", "GPUCache", "ShaderCache", "DawnWebGPUCache", "DawnGraphiteCache",
                      "GraphiteDawnCache", "GrShaderCache", "GPUPersistentCache", "CachedData", "component_crx_cache"]
        let sensitive: Set<String> = ["mobilesync", "addressbook", "callhistorydb", "syncservices", "knowledge",
            "library", "containers", "group containers", "preferences", "keychains", "mail", "music",
            "pictures", "photos", "screentime", "history", "local storage", "indexeddb"]
        func allowedName(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && !name.hasPrefix(".")
                && !name.contains("/") && !name.contains("\\") && !name.contains("\0")
                && !sensitive.contains(name.lowercased()) && PersonalStorageProtection.reason(for: name) == nil
        }
        var byName: [String: [PersonalCacheInstalledApp]] = [:]
        // Keep conflicting identities, including protected IDs, in the index so
        // an ambiguous name cannot fall back to a known app's deletion recipe.
        for app in apps {
            for name in app.supportNames where allowedName(name) {
                byName[name.lowercased(), default: []].append(app)
            }
        }
        let support = home.appendingPathComponent("Library/Application Support")
        var result: [Self] = []
        var visited: Set<String> = []
        func append(_ name: String, id: String, identity: String, review: Bool, owners: Set<String> = [],
                    inspectionOnly: Bool = false, requiresClosedOwner: Bool = false) {
            guard allowedName(name), visited.insert(name.lowercased()).inserted else { return }
            let parent = support.appendingPathComponent(name, isDirectory: true)
            // Electron sessions use both the app root and persistent Partitions.
            // Only inspect one exact session level; never recurse through arbitrary
            // app data, account databases or linked directories to find Cache names.
            func ownedDirectory(_ path: URL) -> Bool {
                var current = home
                guard path.path.hasPrefix(home.path + "/") else { return false }
                for component in path.path.dropFirst(home.path.count + 1).split(separator: "/") {
                    current.appendPathComponent(String(component))
                    var info = stat()
                    guard lstat(current.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                          info.st_uid == getuid() else { return false }
                }
                return true
            }
            var sessions = [parent]
            // Chromium-based desktop apps may put their web cache in Default or
            // numbered profiles. Read only these exact layouts, never arbitrary
            // nested folders that merely contain a Cache name.
            if ownedDirectory(parent) {
                let profiles = children(parent, home: home, location: .applicationSupportCaches, issue: discoveryIssue)
                sessions += profiles.sorted { $0.path < $1.path }.filter {
                    let name = $0.lastPathComponent
                    return (name == "Default" || (name.hasPrefix("Profile ") && Int(name.dropFirst(8)) != nil))
                        && ownedDirectory($0)
                }
            }
            let partitions = parent.appendingPathComponent("Partitions")
            if ownedDirectory(partitions) {
                let entries = children(partitions, home: home, location: .applicationSupportCaches, issue: discoveryIssue)
                sessions += entries.sorted { $0.path < $1.path }.filter(ownedDirectory)
            }
            for session in sessions {
                for leaf in leaves {
                    result.append(Self(parent: session, leaf: leaf, location: .applicationSupportCaches,
                        appID: id, title: name + " · " + leaf, review: review, identity: identity, ownerBundlePaths: owners,
                        requiresClosedOwner: requiresClosedOwner, inspectionOnlyReason: inspectionOnly || !ownershipComplete
                            ? "App ownership is not verified. Cache size is shown for inspection; cleanup is disabled." : nil))
                }
            }
        }
        for (name, id) in known {
            let matches = byName[name.lowercased(), default: []]
            guard matches.allSatisfy({ $0.bundleIdentifier.isEmpty || $0.bundleIdentifier.caseInsensitiveCompare(id) == .orderedSame }) else { continue }
            let identities = Set(matches.map(\.cacheIdentity))
            // A second legacy copy of an explicitly known app is not evidence
            // that its exact cache leaves contain documents. Require review and
            // bind every owner fingerprint; conflicting nonempty IDs still fail
            // the guard above, and fresh cleanup revalidates the full owner set.
            let identity = identities.isEmpty ? "verified:" + id + ":" + name : identities.sorted().joined(separator: "|")
            let missingIdentifier = matches.contains { $0.bundleIdentifier.isEmpty }
            append(name, id: id, identity: identity,
                   review: ["azuredatastudio", "Claude-3p"].contains(name) || identities.count > 1 || missingIdentifier,
                   owners: Set(matches.compactMap(\.bundlePath)), requiresClosedOwner: missingIdentifier)
        }
        // Newly discovered Chromium apps expose the same bounded cache leaves,
        // with explicit review until a known app recipe establishes ready status.
        let entries = children(support, home: home, location: .applicationSupportCaches, issue: discoveryIssue)
        for parent in entries.sorted(by: { $0.path < $1.path }) {
            guard !Task.isCancelled else { break }
            let name = parent.lastPathComponent, matches = byName[name.lowercased(), default: []]
            guard !matches.isEmpty, matches.allSatisfy({ !$0.bundleIdentifier.isEmpty && $0.usesChromiumCacheLayout }),
                  matches.allSatisfy({ PersonalStorageProtection.reason(for: $0.bundleIdentifier) == nil }),
                  Set(matches.map { $0.bundleIdentifier.lowercased() }).count == 1,
                  Set(matches.map(\.cacheIdentity)).count == 1,
                  let app = matches.first else {
                append(name, id: "unverified-support:" + name, identity: "inspection:" + name,
                       review: true, inspectionOnly: true)
                continue
            }
            append(name, id: app.bundleIdentifier, identity: app.cacheIdentity, review: true,
                   owners: Set(matches.compactMap(\.bundlePath)))
        }
        return result
    }

    private static func telegramMediaRecipes(home: URL, discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [Self] {
        let group = home.appendingPathComponent("Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram")
        func directories(_ parent: URL) -> [URL] {
            var info = stat()
            return children(parent, home: home, location: .communicationCaches, issue: discoveryIssue).filter {
                lstat($0.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
            }
        }
        let immediate = directories(group)
        var accounts = immediate.filter { $0.lastPathComponent.hasPrefix("account-") }
        for channel in immediate where !channel.lastPathComponent.hasPrefix("account-") {
            if Task.isCancelled { break }
            accounts += directories(channel).filter { $0.lastPathComponent.hasPrefix("account-") }
        }
        return accounts.map {
            Self(parent: $0.appendingPathComponent("postbox"), leaf: "media", location: .communicationCaches,
                 appID: "ru.keepcoder.Telegram", title: "Telegram Media Cache", review: true)
        }
    }

    /// Only plan sources and their immediate children, plus two exact environment probes.
    private static func projectRecipes(in sources: [URL], home: URL, discoveryIssue: ((URL, PersonalReviewLocation, String) -> Void)?) -> [Self] {
        func directory(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }
        func manifest(_ name: String, in project: URL) -> Bool {
            var info = stat()
            return lstat(project.appendingPathComponent(name).path, &info) == 0
                && info.st_mode & S_IFMT == S_IFREG
        }
        var result: [Self] = []
        func inspectEnvironment(in project: URL) {
            // A folder named venv alone is not evidence of a Python installation.
            // Read only this bounded, user-owned config without following links.
            let marker = project.appendingPathComponent("venv/pyvenv.cfg")
            guard let data = PersonalCacheManagedInventory.metadata(marker, limit: 16_384),
                  let config = String(data: data, encoding: .utf8),
                  config.split(whereSeparator: \.isNewline).contains(where: { line in
                      let parts = line.split(separator: "=", maxSplits: 1)
                      return parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces) == "home"
                          && !parts[1].trimmingCharacters(in: .whitespaces).isEmpty
                  }) else { return }
            result.append(Self(parent: project, leaf: "venv", location: .developer,
                appID: "developer-project:" + project.path, title: project.lastPathComponent + " · Python venv",
                review: true, projectRoot: project, readOnly: true, additionalLocation: true,
                inspectionOnlyReason: "This Python environment may contain local changes. Manage it with the project’s tools.",
                managedInventory: true))
        }
        for name in ["python", "PycharmProjects"] {
            inspectEnvironment(in: home.appendingPathComponent(name))
        }
        var visited: Set<String> = []
        for source in sources where source.isFileURL && !Task.isCancelled {
            // Normalize dot components without replacing /private/tmp with its
            // /tmp symlink. openRoot() still rejects every linked ancestor.
            let source = source.standardized
            guard directory(source), !PersonalStorageProtection.isMediaProject(source.lastPathComponent) else { continue }
            let children: [URL]
            do { children = try FileManager.default.contentsOfDirectory(at: source,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) }
            catch {
                discoveryIssue?(source, .developer, "Project cache discovery could not list this location. Check access and scan again.")
                children = []
            }
            for (projectIndex, project) in ([source] + children.sorted(by: { $0.path < $1.path })).enumerated() {
                guard !Task.isCancelled else { return result }
                guard directory(project), visited.insert(project.path).inserted,
                      !PersonalStorageProtection.isMediaProject(project.lastPathComponent) else { continue }
                if projectIndex <= 64 { inspectEnvironment(in: project) }
                let node = manifest("package.json", in: project)
                let swift = manifest("Package.swift", in: project)
                let rust = projectIndex <= 64 && manifest("Cargo.toml", in: project)
                let python = projectIndex <= 64 && ["pyproject.toml", "requirements.txt", "Pipfile", "setup.py"].contains { manifest($0, in: project) }
                let cocoaPods = projectIndex <= 64 && manifest("Podfile", in: project)
                guard node || swift || rust || python || cocoaPods else { continue }
                let pnpm = node && manifest("pnpm-lock.yaml", in: project)
                // A store inside node_modules belongs to that one dependency target.
                // Only an independently named store beside a verified pnpm project needs a recipe.
                var paths: [String] = []
                if node { paths += ["node_modules", ".next/cache"] }
                if pnpm { paths.append(".pnpm-store") }
                if swift { paths.append(".build") }
                if rust { paths.append("target") }
                if python { paths.append(".venv") }
                if cocoaPods { paths.append("Pods") }
                for path in paths {
                    let target = project.appendingPathComponent(path)
                    guard directory(target) else { continue }
                    let inspectionReason: String? = [".venv", "Pods"].contains(path)
                        ? "Project environments and installed dependencies may contain local changes or active links. Inspect here and manage them with the project’s tools; direct cleanup is disabled." : nil
                    result.append(Self(parent: target.deletingLastPathComponent(), leaf: target.lastPathComponent,
                        location: .developer, appID: "developer-project:" + project.path,
                        title: project.lastPathComponent + " · " + path, review: true, projectRoot: project,
                        readOnly: inspectionReason != nil,
                        additionalLocation: ["target", ".venv", "Pods"].contains(path), inspectionOnlyReason: inspectionReason,
                        managedInventory: ["target", ".venv", "Pods"].contains(path)))
                }
            }
        }
        return result
    }
}

/// Activity checks must finish or cancel before a scan can be reused. In particular,
/// lsof may wait on an unavailable filesystem; never wait indefinitely for its pipe.
enum PersonalCacheActivityProbe {
    struct Result: Sendable {
        let status: Int32
        let output: Data
    }

    static func run(_ executable: URL, arguments: [String], timeout: TimeInterval = 2,
                    outputLimit: Int = 2 * 1_024 * 1_024,
                    processStarted: (@Sendable (Int32) -> Void)? = nil) throws -> Result {
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let descriptor = output.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) != -1 else {
            throw POSIXError(.EIO)
        }
        try AppInstanceLifetime.runOwnedProcess(process)
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }
        let duration = timeout.isFinite ? min(10, max(0, timeout)) : 2
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        // Tests can observe a real owned spawn without relying on a child's filesystem write.
        processStarted?(process.processIdentifier)
        let limit = min(8 * 1_024 * 1_024, max(0, outputLimit))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw POSIXError(.ETIMEDOUT) }
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                guard data.count <= limit - count else { throw POSIXError(.EFBIG) }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                // Closing stdout does not necessarily end a process. Keep the same
                // deadline while waiting for its exit rather than blocking in waitUntilExit.
                if !process.isRunning { break }
                usleep(10_000)
            } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                usleep(10_000)
            } else {
                throw POSIXError(.EIO)
            }
        }
        return Result(status: BackupProcessExitStatus.normalized(process), output: data)
    }
}

struct PersonalCacheActivity: Sendable {
    var bundleIDs: Set<String> = []
    var developerToolsRunning = false
    // nil means activity is unknown or supplied by an older conservative fixture.
    var activeDeveloperCacheOwners: Set<String>? = nil
    var runningBundlePaths: Set<String> = []
    var developerWorkingDirectories: Set<String> = []
    var projectActivityUnavailable = false
    var xcodeBuildToolRunning = false

    private static let xcodeBuildTools: Set<String> = [
        "xcode", "xcodebuild", "xcbuild", "xcbuildservice", "xcbbuildservice", "swbuildservice", "swbbuildservice", "swiftbuildservice", "swift-build", "swift-test",
        "swift", "swiftc", "swift-frontend", "swift-driver", "swift-package", "swift-run", "swiftlang",
        "sourcekit-lsp", "sourcekitservice", "sourcekitd", "clang", "clang++", "clangd", "clang-cl",
        "clang-scan-deps", "gcc", "g++", "cc", "c++", "ld", "ld64", "ld-classic", "ld.lld", "lld",
        "make", "gmake", "ninja", "cmake", "bazel", "bazelisk", "xcrun", "ibtool", "actool",
        "metal", "metallib", "libtool", "dsymutil", "rustc", "cargo", "gradle"
    ]

    static func isXcodeBuildTool(_ name: String) -> Bool {
        let key = name.lowercased()
        return xcodeBuildTools.contains(key) || key.hasPrefix("clang-") || key.hasPrefix("swift-frontend")
            || key.hasPrefix("sourcekitservic") || key.hasPrefix("sourcekit-lsp")
            || key.hasPrefix("swiftbuildservi") || key.hasPrefix("com.apple.dt.xc")
    }

    var sharedXcodeCachesIdle: Bool {
        guard !projectActivityUnavailable, !xcodeBuildToolRunning, !blocks("com.apple.dt.Xcode") else { return false }
        guard let owners = activeDeveloperCacheOwners else { return false }
        return owners.isDisjoint(with: ["com.apple.dt.xcode", "clang", "org.swift.swiftpm", "gradle", "cargo"])
    }

    func blocksCleanup(_ entry: PersonalCacheFolder, in root: URL, reviewed: Bool,
                       project: URL? = nil, owners: Set<String> = [], requiresClosedOwner: Bool = false) -> Bool {
        if entry.needsPhaseARecipeValidation && projectActivityUnavailable { return true }
        let target = root.appendingPathComponent(entry.name)
        if PersonalCacheToolManagement.isSharedXcodeCache(target),
           !reviewed || !entry.requiresReview || !sharedXcodeCachesIdle { return true }
        // Review never authorizes moving a running executable or a working tree
        // currently used by a process. Only its separate rebuildable cache qualifies.
        if containsRunningApp(in: target) || usesCacheDirectory(target) || blocksProject(project) { return true }
        let id = entry.appBundleIdentifier ?? entry.name
        let inUse = blocks(id) || owners.contains { containsRunningApp(in: URL(fileURLWithPath: $0)) }
        guard inUse else { return false }
        return requiresClosedOwner || !(reviewed && entry.allowsReviewedInUseCleanup && !activityUnavailable(for: id))
    }

    func blocksProject(_ project: URL?) -> Bool {
        blocksProject(project, resolve: Self.activityPath)
    }

    private func blocksProject(_ project: URL?, resolve: (URL) -> [String]?) -> Bool {
        guard let project else { return false }
        if projectActivityUnavailable { return true }
        guard let path = resolve(project) else { return true }
        return developerWorkingDirectories.contains {
            guard let cwd = resolve(URL(fileURLWithPath: $0)) else { return true }
            return cwd.starts(with: path)
        }
    }

    func usesCacheDirectory(_ directory: URL) -> Bool {
        !projectActivityUnavailable && blocksProject(directory)
    }

    func containsRunningApp(in directory: URL) -> Bool {
        containsRunningApp(in: directory, resolve: Self.activityPath)
    }

    private func containsRunningApp(in directory: URL, resolve: (URL) -> [String]?) -> Bool {
        guard let parent = resolve(directory) else { return true }
        return runningBundlePaths.contains { path in
            if let app = resolve(URL(fileURLWithPath: path)) { return app.starts(with: parent) }
            // An inaccessible, unrelated running bundle must not protect every
            // cache on the Mac. Bundle-ID checks independently protect its app's
            // caches; retain path protection for a possible lexical descendant.
            let app = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
            return app.starts(with: parent) || app.starts(with: directory.standardizedFileURL.pathComponents)
        }
    }

    /// Owned by one synchronous display scan. Resolve the activity snapshot's
    /// paths once instead of repeating filesystem calls for every measured row.
    /// Cleanup deliberately uses the uncached methods above with fresh activity.
    final class ScanPathChecks {
        private enum Resolution { case known([String]), unavailable }
        private let activity: PersonalCacheActivity
        private var resolutions: [String: Resolution] = [:]

        init(_ activity: PersonalCacheActivity) { self.activity = activity }

        private func resolve(_ url: URL) -> [String]? {
            guard !Task.isCancelled else { return nil }
            let key = url.path
            if let saved = resolutions[key] {
                if case .known(let components) = saved { return components }
                return nil
            }
            let components = PersonalCacheActivity.activityPath(url)
            resolutions[key] = components.map(Resolution.known) ?? .unavailable
            return components
        }

        func blocksProject(_ project: URL?) -> Bool {
            activity.blocksProject(project, resolve: resolve)
        }

        func usesCacheDirectory(_ directory: URL) -> Bool {
            !activity.projectActivityUnavailable && blocksProject(directory)
        }

        func containsRunningApp(in directory: URL) -> Bool {
            activity.containsRunningApp(in: directory, resolve: resolve)
        }
    }

    /// Foundation may standardize an existing /private/tmp path to /tmp while
    /// leaving an absent descendant unchanged. Resolve the nearest existing
    /// directory and project only its missing suffix, using component boundaries.
    /// Unverifiable activity paths fail closed; no file contents are opened.
    private static func activityPath(_ url: URL) -> [String]? {
        var ancestor = url
        var suffix: [String] = []
        for _ in 0..<1_024 {
            guard !Task.isCancelled else { return nil }
            var info = stat()
            let ancestorPath = ancestor.path
            if lstat(ancestorPath, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR || info.st_mode & S_IFMT == S_IFLNK,
                      let resolved = realpath(ancestorPath, nil) else { return nil }
                defer { free(resolved) }
                let canonical = String(cString: resolved)
                var target = stat()
                guard lstat(canonical, &target) == 0, target.st_mode & S_IFMT == S_IFDIR else { return nil }
                // realpath already returns absolute, normalized components.
                // Split UTF-8 on the POSIX separator even before a combining mark.
                var components = ["/"]
                components.append(contentsOf: canonical.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) })
                components.append(contentsOf: suffix.reversed())
                return components
            }
            guard errno == ENOENT || errno == ENOTDIR else { return nil }
            let parent = ancestor.deletingLastPathComponent()
            guard !ancestor.lastPathComponent.isEmpty, parent.path != ancestor.path else { return nil }
            suffix.append(ancestor.lastPathComponent)
            ancestor = parent
        }
        return nil
    }

    func blocks(_ id: String) -> Bool {
        let key = id.lowercased()
        // Aggregated generic roots retain all their measured children. Any
        // matching owner protects the aggregate rather than discarding its size.
        if key == "google", bundleIDs.contains(where: { $0.lowercased().hasPrefix("com.google.") }) { return true }
        if key == "jetbrains", bundleIDs.contains(where: { $0.lowercased().hasPrefix("com.jetbrains.") }) { return true }
        if developerToolsRunning && activeDeveloperCacheOwners == nil && id.hasPrefix("developer-project:") { return true }
        if ["com.apple.dt.xcode", "clang", "npm", "pnpm", "org.swift.swiftpm", "pip", "homebrew", "cargo", "gradle", "yarn", "bun", "composer", "cocoapods", "go", "puppeteer", "playwright", "com.apple.coresimulator", "com.google.android.studio", "jetbrains"].contains(id.lowercased()), developerToolsRunning {
            guard let owners = activeDeveloperCacheOwners else { return true }
            if owners.contains(id.lowercased()) { return true }
        }
        if ["com.microsoft.teams", "com.microsoft.teams2", "com.msteams"].contains(id.lowercased()) {
            return bundleIDs.contains { ["com.microsoft.teams", "com.microsoft.teams2", "com.msteams"].contains($0.lowercased()) }
        }
        if id.lowercased() == "jetbrains", bundleIDs.contains(where: { $0.lowercased().hasPrefix("com.jetbrains.") }) { return true }
        if id.lowercased() == "com.apple.coresimulator", bundleIDs.contains(where: { $0.lowercased().contains("iphonesimulator") || $0.lowercased().contains("coresimulator") }) { return true }
        let aliases = ["chrome": "com.google.Chrome", "google": "com.google.Chrome", "firefox": "org.mozilla.firefox",
                       "arc": "company.thebrowser.Browser", "dia": "company.thebrowser.Dia"]
        let identifier = aliases[id.lowercased()] ?? id
        return bundleIDs.contains { $0.caseInsensitiveCompare(identifier) == .orderedSame
            || $0.lowercased().hasPrefix(identifier.lowercased() + ".")
            || identifier.lowercased().hasPrefix($0.lowercased() + ".") }
    }

    private static let toolOwners: [String: Set<String>] = [
        "xcodebuild": ["com.apple.dt.xcode", "org.swift.swiftpm", "clang"],
        "swift": ["com.apple.dt.xcode", "org.swift.swiftpm", "clang"],
        "swiftc": ["com.apple.dt.xcode", "org.swift.swiftpm", "clang"],
        "swift-frontend": ["com.apple.dt.xcode", "org.swift.swiftpm", "clang"],
        "clang": ["com.apple.dt.xcode", "org.swift.swiftpm", "clang"],
        "npm": ["npm"], "npx": ["npm"], "pnpm": ["pnpm"], "yarn": ["yarn"], "bun": ["bun"],
        "brew": ["homebrew"], "pod": ["cocoapods"], "pip": ["pip"], "pip3": ["pip"],
        "cargo": ["cargo"], "rustc": ["cargo"], "rustup": ["cargo"], "gradle": ["gradle"],
        "go": ["go"], "composer": ["composer"], "playwright": ["playwright"], "puppeteer": ["puppeteer"],
        "simulator": ["com.apple.coresimulator"], "coresimulatorservice": ["com.apple.coresimulator"],
        "com.apple.coresimulator.coresimulatorservice": ["com.apple.coresimulator"], "com.apple.cores": ["com.apple.coresimulator"]
    ]

    func activityUnavailable(for id: String) -> Bool {
        guard developerToolsRunning, activeDeveloperCacheOwners == nil,
              !Self(bundleIDs: bundleIDs).blocks(id) else { return false }
        return id.hasPrefix("developer-project:") || ["jetbrains", "com.google.android.studio"].contains(id.lowercased())
            || Self.toolOwners.values.contains { $0.contains(id.lowercased()) }
    }

    static func cacheOwners(for processNames: Set<String>) -> Set<String> {
        processNames.reduce(into: Set<String>()) { owners, name in
            owners.formUnion(toolOwners[name.lowercased()] ?? [])
        }
    }

    /// A language runtime alone is not evidence that every package manager using
    /// that runtime is active. Recognize its actual CLI entrypoint instead.
    static func cacheOwners(in commandLines: Set<String>) -> Set<String> {
        cacheOwners(arguments: commandLines.map(commandArguments))
    }

    static func cacheOwners(arguments: [[String]]) -> Set<String> {
        arguments.reduce(into: Set<String>()) { owners, args in
            guard let executable = args.first else { return }
            let name = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
            owners.formUnion(cacheOwners(for: [name]))
            let components = URL(fileURLWithPath: executable).pathComponents.map { $0.lowercased() }
            if components.contains("ms-playwright") { owners.insert("playwright") }
            if components.contains("puppeteer") { owners.insert("puppeteer") }
            let rest = Array(args.dropFirst())
            if ["node", "nodejs"].contains(name), let script = rest.first(where: { !$0.hasPrefix("-") }) {
                let path = URL(fileURLWithPath: script)
                let leaf = path.lastPathComponent.lowercased()
                let entries: [String: String] = ["npm-cli.js": "npm", "npx-cli.js": "npm", "pnpm.cjs": "pnpm",
                    "pnpm.js": "pnpm", "yarn.js": "yarn", "yarn.cjs": "yarn"]
                if let owner = entries[leaf] { owners.insert(owner) }
                let parents = path.pathComponents.dropLast().map { $0.lowercased() }
                if ["cli.js", "cli.mjs", "cli.cjs"].contains(leaf) {
                    if parents.contains(where: { ["playwright", "playwright-core", "playwright-test"].contains($0) })
                        || parents.suffix(2) == ["@playwright", "test"] { owners.insert("playwright") }
                    if parents.contains(where: { ["puppeteer", "puppeteer-core"].contains($0) }) { owners.insert("puppeteer") }
                }
            } else if name == "python" || name.hasPrefix("python3") {
                if let module = rest.firstIndex(of: "-m"), rest.indices.contains(module + 1), rest[module + 1] == "pip" {
                    owners.insert("pip")
                } else if let script = rest.first(where: { !$0.hasPrefix("-") }), ["pip", "pip3"].contains(URL(fileURLWithPath: script).lastPathComponent) {
                    owners.insert("pip")
                }
            } else if name == "ruby", let script = rest.first(where: { !$0.hasPrefix("-") }) {
                let path = URL(fileURLWithPath: script)
                if path.lastPathComponent == "brew.rb", path.pathComponents.contains("Homebrew") { owners.insert("homebrew") }
                if path.lastPathComponent == "pod" { owners.insert("cocoapods") }
            } else if name == "java" {
                if rest.contains(where: { $0.hasPrefix("org.gradle.") || URL(fileURLWithPath: $0).lastPathComponent.hasPrefix("gradle-launcher-")
                    || URL(fileURLWithPath: $0).lastPathComponent == "gradle-wrapper.jar" }) { owners.insert("gradle") }
            } else if name == "php", let script = rest.first(where: { !$0.hasPrefix("-") }),
                      ["composer", "composer.phar"].contains(URL(fileURLWithPath: script).lastPathComponent) {
                owners.insert("composer")
            }
        }
    }

    private static func commandArguments(_ command: String) -> [String] {
        var result: [String] = [], word = ""
        var quote: Character?, escaped = false
        for character in command {
            if escaped { word.append(character); escaped = false }
            else if character == "\\" && quote != "'" { escaped = true }
            else if let current = quote {
                if character == current { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" { quote = character }
            else if character.isWhitespace {
                if !word.isEmpty { result.append(word); word = "" }
            } else { word.append(character) }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }

    static func capture(for root: URL, onUnavailable: (@Sendable (String, Int32) -> Void)? = nil) -> Self {
        // Disposable homes must not inherit activity from the user's real apps.
        guard PersonalReviewLocation.home(relativeTo: root).standardizedFileURL
            == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL else { return Self() }
        let running = NSWorkspace.shared.runningApplications
        let ids = Set(running.compactMap(\.bundleIdentifier))
        let paths = Set(running.compactMap { $0.bundleURL?.path })
        do {
            // A fresh native read at every mutation boundary avoids launching
            // pgrep + lsof for every immediate cache child. Never reuse a stale
            // developer snapshot to grant permission to a later Trash move.
            let snapshot = try PersonalCacheNativeActivity.capture()
            let owners = Self.cacheOwners(arguments: snapshot.arguments)
            return Self(bundleIDs: ids, developerToolsRunning: !owners.isEmpty,
                activeDeveloperCacheOwners: owners, runningBundlePaths: paths,
                developerWorkingDirectories: snapshot.directories, xcodeBuildToolRunning: snapshot.xcodeBuildToolRunning)
        } catch {
            if let failure = error as? PersonalCacheNativeActivity.Failure {
                onUnavailable?(failure.stage, failure.code)
            } else {
                onUnavailable?(error is CancellationError ? "cancelled" : "metadata", (error as? POSIXError)?.code.rawValue ?? EIO)
            }
            return Self(bundleIDs: ids, developerToolsRunning: true,
                activeDeveloperCacheOwners: nil, runningBundlePaths: paths,
                projectActivityUnavailable: true)
        }
    }
}

/// No helper processes, cached permissions, or content reads. Failure is unknown
/// activity, never an empty process list. PID start times bind argv/CWD reads.
enum PersonalCacheNativeActivity {
    struct Failure: Error, Sendable {
        let stage: String
        let code: Int32
    }
    struct Snapshot: Sendable {
        var arguments: [[String]] = []
        var directories: Set<String> = []
        var xcodeBuildToolRunning = false
    }

    static func arguments(from bytes: [UInt8]) throws -> [String] {
        guard bytes.count >= MemoryLayout<Int32>.size else { throw POSIXError(.EINVAL) }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0, count <= 65_536 else { throw POSIXError(.EINVAL) }
        var offset = MemoryLayout<Int32>.size
        func string() throws -> String {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0),
                  let value = String(bytes: bytes[offset..<end], encoding: .utf8) else { throw POSIXError(.EINVAL) }
            offset = end + 1
            return value
        }
        guard !(try string()).isEmpty else { throw POSIXError(.EINVAL) } // executable
        while offset < bytes.count && bytes[offset] == 0 { offset += 1 }
        var result: [String] = []
        for _ in 0..<count { result.append(try string()) }
        guard result.first?.isEmpty == false else { throw POSIXError(.EINVAL) }
        return result
    }

    // A running app can outlive its original executable after an update.
    // KERN_PROCARGS2 stores the kernel's executable path before argv[0].
    // Never infer this path from arguments or treat ENOENT as process exit.
    static func recoveredExecutablePath(from bytes: [UInt8], name: String) throws -> String {
        let start = MemoryLayout<Int32>.size
        guard bytes.count > start, !name.isEmpty, name.utf8.count < 31,
              (1...65_536).contains(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }),
              let end = bytes[start...].firstIndex(of: 0), end - start < 4096,
              let path = String(bytes: bytes[start..<end], encoding: .utf8),
              path.hasPrefix("/"), !path.hasSuffix("/"),
              name != ".", name != "..", path.split(separator: "/").last == Substring(name)
        else { throw Failure(stage: "executableIdentity", code: EINVAL) }
        return path
    }

    private static func text<T>(_ value: inout T) throws -> String {
        try withUnsafeBytes(of: &value) { bytes in
            guard let end = bytes.firstIndex(of: 0),
                  let string = String(bytes: bytes[..<end], encoding: .utf8) else { throw POSIXError(.EINVAL) }
            return string
        }
    }

    private static let toolNames: Set<String> = ["xcodebuild", "swift", "swiftc", "swift-frontend", "clang", "node", "nodejs", "npm", "npx", "pnpm", "brew", "ruby", "pip", "pip3", "python", "cargo", "rustc", "rustup", "gradle", "java", "go", "yarn", "bun", "composer", "php", "pod", "simulator", "coresimulatorservice", "com.apple.coresimulator.coresimulatorservice"]

    /// Keep the original String rules for non-ASCII input. Most processes
    /// have ASCII executable paths, so parse just their leaf rather than
    /// constructing and splitting a Swift String for each process on every move.
    static func isCandidateExecutablePath(_ path: UnsafeBufferPointer<CChar>) -> Bool {
        guard let start = path.baseAddress, path.last == 0 else { return false }
        func matchesToolName(_ name: String) -> Bool {
            let key = name.lowercased()
            return toolNames.contains(key) || key.hasPrefix("python3")
        }
        guard path.allSatisfy({ $0 >= 0 }) else {
            let decoded = String(cString: start)
            return matchesToolName(decoded.split(separator: "/").last.map(String.init) ?? "")
                || decoded.contains("/ms-playwright/") || decoded.contains("/puppeteer/")
        }
        if strstr(start, "/ms-playwright/") != nil || strstr(start, "/puppeteer/") != nil { return true }
        // proc_pidpath normally returns a file path. Preserve the original
        // empty-component behavior even when presented with a terminal slash.
        if path.count >= 2 && path[path.count - 2] == 47 {
            return matchesToolName(String(cString: start).split(separator: "/").last.map(String.init) ?? "")
        }
        let leaf = strrchr(start, 47).map { UnsafePointer($0.advanced(by: 1)) } ?? start
        return matchesToolName(String(cString: leaf))
    }

    static func capture(timeout: TimeInterval = 2) throws -> Snapshot {
        let deadline = ProcessInfo.processInfo.systemUptime + min(2, max(0, timeout))
        func checkpoint() throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw POSIXError(.ETIMEDOUT) }
        }
        try checkpoint()
        var processMIB: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var required = 0
        guard sysctl(&processMIB, UInt32(processMIB.count), nil, &required, nil, 0) == 0,
              required > 0, required < 65_280 * MemoryLayout<kinfo_proc>.size else { throw Failure(stage: "processListSize", code: errno) }
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: required / MemoryLayout<kinfo_proc>.size + 256)
        let capacity = processes.count * MemoryLayout<kinfo_proc>.size
        var filled = capacity
        guard sysctl(&processMIB, UInt32(processMIB.count), &processes, &filled, nil, 0) == 0,
              filled > 0, filled < capacity, filled % MemoryLayout<kinfo_proc>.size == 0 else { throw Failure(stage: "processList", code: errno) }
        var result = Snapshot()
        var argumentLimit: Int32 = 0
        var limitSize = MemoryLayout<Int32>.size
        var limitMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limitMIB, UInt32(limitMIB.count), &argumentLimit, &limitSize, nil, 0) == 0,
              argumentLimit > 0, argumentLimit <= 2 * 1_024 * 1_024 else { throw Failure(stage: "argumentLimit", code: errno) }
        var argumentBuffer = [UInt8](repeating: 0, count: Int(argumentLimit))
        var pathBytes = [CChar](repeating: 0, count: 4_096)
        for var process in processes.prefix(filled / MemoryLayout<kinfo_proc>.size) where process.kp_proc.p_pid > 0 {
            try checkpoint()
            let pid = process.kp_proc.p_pid
            if process.kp_proc.p_stat == SZOMB { continue }
            let shortName = try text(&process.kp_proc.p_comm).lowercased()
            // Use process names independently of the package-manager argv
            // filter. Build services can remain alive after the IDE exits.
            if PersonalCacheActivity.isXcodeBuildTool(shortName) { result.xcodeBuildToolRunning = true }
            let namedTool = toolNames.contains(shortName) || shortName.hasPrefix("python3")
                || shortName.hasPrefix("com.apple.cores")
            // Other accounts' unrelated system services do not own these user
            // caches. Relevant foreign tools remain protected if their argv or
            // CWD cannot be inspected; do not silently call them inactive.
            if process.kp_eproc.e_ucred.cr_uid != getuid(), !namedTool,
               !["chrome", "chromium", "firefox", "headless_shell", "google chrome"].contains(where: shortName.hasPrefix) { continue }
            let length = proc_pidpath(pid, &pathBytes, UInt32(pathBytes.count))
            if length <= 0 || length >= pathBytes.count {
                let code = errno
                if length <= 0 && code == ESRCH { continue }
                guard length <= 0, code == ENOENT else { throw Failure(stage: "executablePath", code: code) }
                func verifyIdentity() throws {
                    var identity = proc_bsdinfo()
                    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &identity, size) == size,
                          identity.pbi_pid == UInt32(pid), identity.pbi_uid == process.kp_eproc.e_ucred.cr_uid,
                          identity.pbi_start_tvsec == process.kp_proc.p_un.__p_starttime.tv_sec,
                          identity.pbi_start_tvusec == process.kp_proc.p_un.__p_starttime.tv_usec
                    else { throw Failure(stage: "executableIdentity", code: EAGAIN) }
                }
                try verifyIdentity()
                var executableMIB: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
                var byteCount = argumentBuffer.count
                guard sysctl(&executableMIB, UInt32(executableMIB.count), &argumentBuffer, &byteCount, nil, 0) == 0,
                      byteCount <= argumentBuffer.count else { throw Failure(stage: "executablePrefix", code: errno) }
                var nameBytes = [CChar](repeating: 0, count: 256)
                let nameLength = proc_name(pid, &nameBytes, UInt32(nameBytes.count))
                guard nameLength > 0, nameLength < nameBytes.count,
                      let name = String(bytes: nameBytes.prefix(Int(nameLength)).map({ UInt8(bitPattern: $0) }), encoding: .utf8)
                else { throw Failure(stage: "executableName", code: EINVAL) }
                let executable = try recoveredExecutablePath(from: Array(argumentBuffer.prefix(min(byteCount, 4100))), name: name)
                try verifyIdentity()
                let recovered = executable.utf8CString
                pathBytes.replaceSubrange(0..<recovered.count, with: recovered)
            }
            if !namedTool {
                let matches = try pathBytes.withUnsafeBufferPointer { buffer in
                    // The return count need not include its trailing NUL.
                    guard let start = buffer.baseAddress else { throw Failure(stage: "executablePath", code: EINVAL) }
                    let count = strnlen(start, buffer.count)
                    guard count > 0, count < buffer.count else { throw Failure(stage: "executablePath", code: EINVAL) }
                    if !result.xcodeBuildToolRunning {
                        let leaf = strrchr(start, 47).map { UnsafePointer($0.advanced(by: 1)) } ?? start
                        result.xcodeBuildToolRunning = PersonalCacheActivity.isXcodeBuildTool(String(cString: leaf))
                    }
                    return isCandidateExecutablePath(.init(start: start, count: count + 1))
                }
                guard matches else { continue }
            }
            var before = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &before, size) == size else {
                if errno == ESRCH { continue }
                throw Failure(stage: "beforeMetadata", code: errno)
            }
            guard before.pbi_start_tvsec == process.kp_proc.p_un.__p_starttime.tv_sec,
                  before.pbi_start_tvusec == process.kp_proc.p_un.__p_starttime.tv_usec else { throw Failure(stage: "initialIdentity", code: EAGAIN) }
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var count = argumentBuffer.count
            guard sysctl(&mib, UInt32(mib.count), &argumentBuffer, &count, nil, 0) == 0 else {
                if errno == ESRCH { continue }
                throw Failure(stage: "arguments", code: errno)
            }
            let args: [String]
            do { args = try arguments(from: Array(argumentBuffer.prefix(count))) }
            catch { throw Failure(stage: "argumentEncoding", code: (error as? POSIXError)?.code.rawValue ?? EINVAL) }
            var cwd = proc_vnodepathinfo()
            let cwdSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwd, cwdSize) == cwdSize else {
                if errno == ESRCH { continue }
                throw Failure(stage: "workingDirectory", code: errno)
            }
            let directory = try text(&cwd.pvi_cdir.vip_path)
            guard directory.hasPrefix("/") else { throw POSIXError(.EINVAL) }
            var after = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &after, size) == size else {
                if errno == ESRCH { continue }
                throw Failure(stage: "afterMetadata", code: errno)
            }
            guard before.pbi_start_tvsec == after.pbi_start_tvsec,
                  before.pbi_start_tvusec == after.pbi_start_tvusec,
                  before.pbi_uid == after.pbi_uid else { throw Failure(stage: "finalIdentity", code: EAGAIN) }
            result.arguments.append(args)
            result.directories.insert(URL(fileURLWithPath: directory).standardizedFileURL.path)
        }
        try checkpoint()
        return result
    }
}

/// Download snapshots bind whole entries, never permission to empty Downloads.
/// Change times and the complete package member list detect ordinary payload
/// writes even when a writer preserves a file's length or modification date.
struct UnfinishedDownloadSnapshot: Equatable, Sendable {
    struct Node: Codable, Equatable, Sendable {
        let path: String
        let device: UInt64
        let inode: UInt64
        let owner: UInt32
        let mode: UInt16
        let links: UInt64
        let flags: UInt32
        let size: Int64
        let blocks: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ info: stat, path: String) {
            self.path = path; device = UInt64(info.st_dev); inode = UInt64(info.st_ino)
            owner = info.st_uid; mode = info.st_mode; links = UInt64(info.st_nlink)
            flags = info.st_flags; size = info.st_size; blocks = Int64(info.st_blocks)
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec); modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec); changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
        }
        var isDirectory: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFDIR) }
        var latestChange: TimeInterval {
            max(Double(modifiedSeconds) + Double(modifiedNanoseconds) / 1_000_000_000,
                Double(changedSeconds) + Double(changedNanoseconds) / 1_000_000_000)
        }
        func sameRoot(as other: Self) -> Bool {
            // Removing an earlier selected entry changes its parent's dates and
            // size. Those unrelated membership changes do not replace the root.
            path == other.path && device == other.device && inode == other.inode
                && owner == other.owner && mode == other.mode && flags == other.flags
        }
    }
    let root: Node
    let nodes: [Node]
    let signature: String

    static func == (left: Self, right: Self) -> Bool {
        left.root.sameRoot(as: right.root) && left.nodes == right.nodes && left.signature == right.signature
    }
}

enum UnfinishedDownloadActivityState: Equatable, Sendable { case inactive, inUse, unavailable }

/// Only explicitly recognized immediate children are considered. The existing
/// cache cleaner empties directories and is deliberately not used for downloads.
struct UnfinishedDownloadReview: Sendable {
    let cacheRoot: URL
    var appActivity: @Sendable () -> PersonalCacheActivity = { PersonalCacheActivity() }
    var activityProvider: @Sendable ([URL]) -> UnfinishedDownloadActivityState = { UnfinishedDownloadReview.captureActivity($0) }
    var beforeTrash: @Sendable () throws -> Void = {}
    var trashMover: @Sendable (URL) throws -> Void = { try CacheTrashService.move($0) }
    var modelProtection: @Sendable () -> AIModelInventory.CleanupProtection = {
        AIModelInventory.cleanupProtection(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    static let warning = "This unfinished download may be resumable. Reviewed authorizes moving the whole item to Trash, including any Safari resume metadata."
    private static let active = "This unfinished download is open or in use. Stop or finish that download, then scan again."
    private static let unknown = "Download activity could not be verified. The item stays protected; scan again before cleanup."
    private static let safariPackageRegistration: Bool = {
        // Safari's public document declaration registers the download extension
        // as a package. Foundation's per-URL package value can lag registration
        // for newly created directories; no private resume-plist keys are used.
        for path in ["/Applications/Safari.app", "/System/Applications/Safari.app"] {
            guard let app = Bundle(url: URL(fileURLWithPath: path)), app.bundleIdentifier == "com.apple.Safari",
                  app.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                  let types = app.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] else { continue }
            if types.contains(where: { type in
                type["LSTypeIsPackage"] as? Bool == true
                    && (type["CFBundleTypeExtensions"] as? [String])?.contains(where: { $0.caseInsensitiveCompare("download") == .orderedSame }) == true
            }) { return true }
        }
        return false
    }()
    // Foundation standardization may rewrite /private/tmp into the /tmp alias.
    // Keep the derived lexical URL; descriptor traversal rejects every link.
    private var downloads: URL { PersonalReviewLocation.unfinishedDownloads.root(relativeTo: cacheRoot) }
    private func modelCleanupIssue(name: String, protection: AIModelInventory.CleanupProtection) -> String? {
        protection.intersectsManagedRoot(canonicalPath: BackupSafety.canonicalPath(downloads.appendingPathComponent(name).path))
            ? PersonalCacheModelProtection.reason : nil
    }
    private static func localFileURL(_ url: URL) -> Bool {
        url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
    }

    private static func kind(name: String, directory: Bool) -> String? {
        let lower = name.lowercased()
        let suffixes = directory ? [".download"] : [".crdownload", ".prlupd-part", ".part"]
        return suffixes.first { suffix in
            guard lower.hasSuffix(suffix), name.count > suffix.count else { return false }
            let stem = name.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return !stem.isEmpty && stem != "." && stem != ".."
        }
    }
    private func rejection(_ reason: String) -> PersonalCacheCleanupAccessError { .init(reason: reason) }
    private func node(_ name: String, in parent: Int32, path: String) throws -> UnfinishedDownloadSnapshot.Node {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return .init(info, path: path)
    }
    private func rootNode(_ descriptor: Int32) throws -> UnfinishedDownloadSnapshot.Node {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return .init(info, path: downloads.path)
    }
    private func validate(_ value: UnfinishedDownloadSnapshot.Node, directory: Bool, device: UInt64) throws {
        let expected = directory ? UInt16(S_IFDIR) : UInt16(S_IFREG)
        let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        guard value.mode & UInt16(S_IFMT) == expected, value.owner == getuid(), value.device == device,
              value.mode & 0o022 == 0, value.flags & locked == 0, value.size >= 0, value.blocks >= 0,
              directory || value.links == 1 else {
            throw rejection("This unfinished item contains linked, shared, locked or unsupported data. Inspect it in Finder; cleanup is disabled.")
        }
    }
    private func openRoot() throws -> Int32 {
        guard Self.localFileURL(downloads), downloads.path.hasPrefix("/"), !downloads.pathComponents.contains("..") else {
            throw rejection("The Downloads location is invalid.")
        }
        var current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard current >= 0 else { throw rejection("The Downloads location is unavailable.") }
        for part in downloads.pathComponents.dropFirst() {
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno; close(current)
            guard next >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            current = next
        }
        do {
            let value = try rootNode(current)
            try validate(value, directory: true, device: value.device)
            guard faccessat(current, ".", R_OK | W_OK | X_OK, 0) == 0 else {
                throw rejection("Downloads cannot be read or changed. Check its permissions and scan again.")
            }
            return current
        } catch { close(current); throw error }
    }
    private func names(_ descriptor: Int32, budget: PersonalCacheScanBudget) throws -> [String] {
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { throw POSIXError(.EIO) }
        guard let stream = fdopendir(copy) else { close(copy); throw POSIXError(.EIO) }
        defer { closedir(stream) }
        var result: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = try StorageDirectoryEntryName.read(entry)
            if name != "." && name != ".." { try budget.check(consumeEntry: true); result.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return result.sorted()
    }
    private func snapshot(_ name: String, in descriptor: Int32, budget: PersonalCacheScanBudget) throws -> UnfinishedDownloadSnapshot {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw rejection("Invalid unfinished-download selection.") }
        try budget.check()
        let root = try rootNode(descriptor)
        let initial = try node(name, in: descriptor, path: name)
        guard Self.kind(name: name, directory: initial.isDirectory) != nil else { throw rejection("This item is not a supported unfinished download.") }
        try validate(initial, directory: initial.isDirectory, device: root.device)
        if initial.isDirectory {
            // Safari publicly registers .download as a package. Do not infer
            // ownership from private resume-plist fields or descend other folders.
            guard (try? downloads.appendingPathComponent(name).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
                    || Self.safariPackageRegistration else {
                throw rejection("Only a Safari download package directly in Downloads is supported.")
            }
        }
        var nodes: [UnfinishedDownloadSnapshot.Node] = []
        var visited = Set<String>()
        func capture(_ value: UnfinishedDownloadSnapshot.Node, name: String, parent: Int32, depth: Int) throws {
            try budget.check(consumeEntry: true)
            guard depth <= 32 else { throw rejection("This unfinished package exceeds the safe inspection depth. Cleanup is disabled.") }
            try validate(value, directory: value.isDirectory, device: root.device)
            guard visited.insert("\(value.device):\(value.inode)").inserted else { throw rejection("Repeated or linked payload identity; cleanup is disabled.") }
            guard faccessat(parent, name, value.isDirectory ? R_OK | X_OK : R_OK, 0) == 0 else {
                throw rejection("Some unfinished-download contents are unreadable. Cleanup is disabled.")
            }
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (value.isDirectory ? O_DIRECTORY : 0)
            let opened = openat(parent, name, flags)
            guard opened >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(opened) }
            var first = stat()
            guard fstat(opened, &first) == 0, UnfinishedDownloadSnapshot.Node(first, path: value.path) == value else {
                throw rejection("The unfinished download changed during inspection. Scan again.")
            }
            nodes.append(value)
            if value.isDirectory {
                for child in try names(opened, budget: budget) {
                    let path = value.path + "/" + child
                    try capture(node(child, in: opened, path: path), name: child, parent: opened, depth: depth + 1)
                }
            }
            var last = stat()
            guard fstat(opened, &last) == 0, UnfinishedDownloadSnapshot.Node(last, path: value.path) == value,
                  try node(name, in: parent, path: value.path) == value else {
                throw rejection("The unfinished download changed during inspection. Scan again.")
            }
        }
        try capture(initial, name: name, parent: descriptor, depth: 0)
        guard try rootNode(descriptor).sameRoot(as: root) else { throw rejection("Downloads changed during inspection. Scan again.") }
        let ordered = nodes.sorted { $0.path < $1.path }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let digest = SHA256.hash(data: try encoder.encode(ordered)).map { String(format: "%02x", $0) }.joined()
        return .init(root: root, nodes: ordered, signature: digest)
    }
    private func bytes(_ snapshot: UnfinishedDownloadSnapshot) -> Int64 {
        PersonalCacheReviewAccounting.total(snapshot.nodes.filter { !$0.isDirectory }.map { value in
            let (size, overflow) = value.blocks.multipliedReportingOverflow(by: 512)
            return overflow ? Int64.max : size
        })
    }
    private func paths(_ snapshot: UnfinishedDownloadSnapshot) -> [URL] {
        // Include package/directory handles as well as payload files. An empty
        // Safari package is a reviewable item, not unverifiable empty input.
        snapshot.nodes.map { downloads.appendingPathComponent($0.path, isDirectory: $0.isDirectory) }
    }
    private func knownOwnerIsRunning(name: String, directory: Bool, activity: PersonalCacheActivity) -> Bool {
        let ids = activity.bundleIDs.map { $0.lowercased() }
        switch Self.kind(name: name, directory: directory) {
        case ".download": return ids.contains { $0 == "com.apple.safari" || $0.hasPrefix("com.apple.safari.") }
        case ".crdownload": return ids.contains { id in
            ["com.google.chrome", "com.microsoft.edgemac", "company.thebrowser.browser", "company.thebrowser.dia", "com.brave.browser", "com.operasoftware.opera"].contains { id == $0 || id.hasPrefix($0 + ".") }
        }
        case ".prlupd-part": return ids.contains { $0.hasPrefix("com.parallels.") }
        case ".part": return ids.contains { $0 == "org.mozilla.firefox" || $0.hasPrefix("org.mozilla.firefox.") }
        default: return true
        }
    }
    private func row(name: String, snapshot: UnfinishedDownloadSnapshot, blocked: String?, activity: PersonalCacheActivity,
                     complete: Bool = true) -> PersonalCacheFolder {
        let item = snapshot.nodes.first { $0.path == name }!
        let ownerInformation = knownOwnerIsRunning(name: name, directory: item.isDirectory, activity: activity)
            ? " A related browser or download app is open. Check its download before removing this item." : ""
        return PersonalCacheFolder(name: name, inode: item.inode, device: item.device, bytes: bytes(snapshot),
            issue: blocked ?? (Self.warning + ownerInformation), isProtected: blocked != nil, measurementComplete: complete,
            location: .unfinishedDownloads, sourceRoot: downloads, canDeleteAfterReview: blocked == nil && complete,
            requiresReview: true, modifiedAt: snapshot.nodes.map(\.latestChange).max().map { Date(timeIntervalSince1970: $0) },
            cleanupAccessIssue: blocked, isLooseFile: !item.isDirectory, unfinishedDownloadSnapshot: snapshot)
    }

    func scan(limits: PersonalCacheScanLimits = .default) throws -> PersonalCacheScan {
        try scan(budget: PersonalCacheScanBudget(limits))
    }
    fileprivate func scan(budget parentBudget: PersonalCacheScanBudget) throws -> PersonalCacheScan {
        let budget = parentBudget.boundedBudget(maximumEntries: 100_000, maximumDuration: 5)
        var missing = stat()
        if lstat(downloads.path, &missing) != 0, errno == ENOENT { return .init(folders: [], rootFileBytes: 0, measurementComplete: true) }
        let descriptor = try openRoot(); defer { close(descriptor) }
        var folders: [PersonalCacheFolder] = []
        var complete = true
        let activity = appActivity()
        let modelProtection = self.modelProtection()
        do {
            for name in try names(descriptor, budget: budget) {
                try budget.check()
                let info = try node(name, in: descriptor, path: name)
                // Other files, ordinary directories and all links/special nodes
                // remain outside discovery, even when their suffix resembles one.
                let type = info.mode & UInt16(S_IFMT)
                guard [UInt16(S_IFDIR), UInt16(S_IFREG)].contains(type), Self.kind(name: name, directory: info.isDirectory) != nil else { continue }
                do {
                    let value = try snapshot(name, in: descriptor, budget: budget)
                    folders.append(row(name: name, snapshot: value,
                        blocked: modelCleanupIssue(name: name, protection: modelProtection), activity: activity))
                } catch is CancellationError { throw CancellationError() }
                catch {
                    budget.recordAccessError(error); complete = false
                    folders.append(.init(name: name, inode: info.inode, device: info.device, bytes: 0,
                        issue: error.localizedDescription, isProtected: true, measurementComplete: false,
                        location: .unfinishedDownloads, sourceRoot: downloads, requiresReview: true,
                        cleanupAccessIssue: error.localizedDescription, isLooseFile: !info.isDirectory))
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { budget.recordAccessError(error); complete = false }
        for index in folders.indices where folders[index].cleanupAccessIssue == nil {
            guard let captured = folders[index].unfinishedDownloadSnapshot else { continue }
            var state: UnfinishedDownloadActivityState = .unavailable
            var verificationIssue: String?
            do {
                try budget.check()
                state = Self.boundedActivity(paths(captured), provider: activityProvider)
                if state == .inactive {
                    guard try snapshot(folders[index].name, in: descriptor, budget: budget) == captured else {
                        throw rejection("The unfinished download changed while checking its activity. Scan again.")
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { state = .unavailable; verificationIssue = error.localizedDescription; complete = false }
            if state != .inactive {
                // An open sibling must not protect unrelated inactive items.
                folders[index] = row(name: folders[index].name, snapshot: captured,
                    blocked: verificationIssue ?? (state == .inUse ? Self.active : Self.unknown),
                    activity: activity, complete: verificationIssue == nil)
            }
        }
        if !complete && folders.isEmpty {
            folders.append(.init(name: downloads.lastPathComponent, inode: 0, device: 0, bytes: 0,
                issue: "Unfinished downloads could not be fully inspected. Scan again before cleanup.",
                isProtected: true, measurementComplete: false, location: .unfinishedDownloads,
                sourceRoot: downloads.deletingLastPathComponent(), requiresReview: true,
                cleanupAccessIssue: "Unfinished downloads could not be fully inspected. Scan again before cleanup.", isLocationStatus: true))
        }
        return .init(folders: folders, rootFileBytes: 0, measurementComplete: complete, readableLocations: [.unfinishedDownloads],
                     accessDeniedCount: budget.accessDeniedCount, rootEnumerationComplete: !budget.exhausted)
    }

    private static func boundedActivity(_ urls: [URL], provider: @Sendable ([URL]) -> UnfinishedDownloadActivityState) -> UnfinishedDownloadActivityState {
        guard !urls.isEmpty, urls.count <= 2_048, urls.reduce(0, { $0 + $1.path.utf8.count + 1 }) <= 128 * 1_024 else { return .unavailable }
        return provider(urls)
    }
    static func captureActivity(_ urls: [URL]) -> UnfinishedDownloadActivityState {
        guard !urls.isEmpty, urls.count <= 2_048, urls.reduce(0, { $0 + $1.path.utf8.count + 1 }) <= 128 * 1_024 else { return .unavailable }
        do {
            // Paths are positional arguments, never interpolated shell code.
            // Merge diagnostics so an access failure cannot masquerade as no use.
            let result = try PersonalCacheActivityProbe.run(URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "exec /usr/sbin/lsof -F n -- \"$@\" 2>&1", "unfinished-download-activity"] + urls.map(\.path),
                timeout: 2, outputLimit: 256 * 1_024)
            return parseActivityOutput(status: result.status, output: result.output, requestedURLs: urls)
        } catch { return .unavailable }
    }
    static func parseActivityOutput(status: Int32, output: Data, requestedURLs: [URL]) -> UnfinishedDownloadActivityState {
        guard !requestedURLs.isEmpty, requestedURLs.count <= 2_048,
              requestedURLs.allSatisfy(localFileURL),
              requestedURLs.reduce(0, { $0 + $1.path.utf8.count + 1 }) <= 128 * 1_024,
              output.count <= 256 * 1_024 else { return .unavailable }
        // Only a normal, empty no-match exit establishes negative clearance.
        if status == 1 && output.isEmpty { return .inactive }
        guard status == 0 || status == 1, let text = String(data: output, encoding: .utf8),
              !output.contains(0) else { return .unavailable }
        let targets = Set(requestedURLs.map(\.path))
        var processID: Int32?
        var descriptor: Int32?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let token = line.dropFirst()
            switch line.first {
            case "p":
                processID = !token.isEmpty && token.utf8.allSatisfy({ (48...57).contains($0) })
                    ? Int32(token).flatMap { $0 > 0 ? $0 : nil } : nil
                descriptor = nil
            case "f":
                // Darwin emits this mandatory file-descriptor record even when
                // only the name field was requested. Accept observed numeric FDs;
                // unknown descriptor forms remain unverifiable, never inactive.
                descriptor = processID != nil && !token.isEmpty && token.utf8.allSatisfy({ (48...57).contains($0) })
                    ? Int32(token).flatMap { $0 >= 0 ? $0 : nil } : nil
            case "n":
                if processID != nil, descriptor != nil, targets.contains(String(token)) { return .inUse }
                descriptor = nil
            default:
                processID = nil; descriptor = nil
            }
        }
        // Unrelated diagnostics cannot erase a valid exact-target open record,
        // but malformed, wrong-path or incomplete output never clears an item.
        return .unavailable
    }
    static func currentApps(for root: URL) -> PersonalCacheActivity {
        // App presence supplies information only; exact item activity is checked
        // separately. Avoid unrelated developer-process probes for this scope.
        guard PersonalReviewLocation.home(relativeTo: root).path == FileManager.default.homeDirectoryForCurrentUser.path else {
            return .init()
        }
        return .init(bundleIDs: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)))
    }
    private func validated(_ entry: PersonalCacheFolder, reviewed: Bool, descriptor: Int32) throws -> PersonalCacheFolder {
        guard !entry.isLocationStatus, reviewed, entry.location == .unfinishedDownloads, entry.requiresReview, entry.canDeleteAfterReview,
              !entry.isProtected, entry.measurementComplete, entry.cleanupAccessIssue == nil,
              entry.sourceRoot.map(Self.localFileURL) == true, entry.sourceRoot?.path == downloads.path,
              let expected = entry.unfinishedDownloadSnapshot else {
            throw rejection("This unfinished download needs a fresh explicit Reviewed selection.")
        }
        if let reason = modelCleanupIssue(name: entry.name, protection: modelProtection()) { throw rejection(reason) }
        let current = try snapshot(entry.name, in: descriptor, budget: PersonalCacheScanBudget(.init(maximumEntries: 100_000, maximumDuration: 5)))
        guard current == expected, current.nodes.first(where: { $0.path == entry.name })?.inode == entry.inode,
              current.nodes.first(where: { $0.path == entry.name })?.device == entry.device, bytes(current) == entry.bytes else {
            throw rejection("The unfinished download or its payload changed since scanning. Scan again.")
        }
        let state = Self.boundedActivity(paths(current), provider: activityProvider)
        guard state == .inactive else { throw rejection(state == .inUse ? Self.active : Self.unknown) }
        // Include changes made while the process activity check was running.
        guard try snapshot(entry.name, in: descriptor, budget: PersonalCacheScanBudget(.init(maximumEntries: 100_000, maximumDuration: 5))) == current else {
            throw rejection("The unfinished download changed during the activity check. Scan again.")
        }
        let pathDescriptor = try openRoot(); defer { close(pathDescriptor) }
        guard try rootNode(pathDescriptor).sameRoot(as: current.root) else { throw rejection("The Downloads location changed. Scan again.") }
        if let reason = modelCleanupIssue(name: entry.name, protection: modelProtection()) { throw rejection(reason) }
        return row(name: entry.name, snapshot: current, blocked: nil, activity: appActivity())
    }
    func refreshingForConfirmation(_ entry: PersonalCacheFolder, reviewed: Bool) throws -> PersonalCacheFolder {
        let descriptor = try openRoot(); defer { close(descriptor) }
        return try validated(entry, reviewed: reviewed, descriptor: descriptor)
    }
    func isMissingAfterCleanup(_ entry: PersonalCacheFolder) -> Bool {
        guard entry.location == .unfinishedDownloads, entry.sourceRoot.map(Self.localFileURL) == true, entry.sourceRoot?.path == downloads.path,
              !entry.name.isEmpty, entry.name != ".", entry.name != "..", !entry.name.contains("/"),
              let expected = entry.unfinishedDownloadSnapshot else { return false }
        do {
            let descriptor = try openRoot(); defer { close(descriptor) }
            guard try rootNode(descriptor).sameRoot(as: expected.root) else { return false }
            var info = stat()
            return fstatat(descriptor, entry.name, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        } catch { return false }
    }
    func clean(_ entry: PersonalCacheFolder, reviewed: Bool) throws -> Int64 {
        let descriptor = try openRoot(); defer { close(descriptor) }
        _ = try validated(entry, reviewed: reviewed, descriptor: descriptor)
        try beforeTrash()
        let checked = try validated(entry, reviewed: reviewed, descriptor: descriptor)
        // This is a final bounded observation, not an atomic exclusion of every
        // possible external writer. Live checks and explicit review are required.
        if let reason = modelCleanupIssue(name: checked.name, protection: modelProtection()) { throw rejection(reason) }
        try trashMover(downloads.appendingPathComponent(checked.name, isDirectory: !checked.isLooseFile))
        return checked.bytes
    }
}

/// Aggregates explicitly listed locations without broadening the deletion root.
struct PersonalReviewStore: Sendable {
    var activityOverride: PersonalCacheActivity? = nil
    var activityProvider: (@Sendable () -> PersonalCacheActivity)? = nil
    /// Tests may exercise the real system reader while every path/mutation is
    /// disposable. Unlike the dynamic provider, this follows phase reuse.
    var systemActivityCapture: (@Sendable () -> PersonalCacheActivity)? = nil
    let root: URL
    let allLocations: Bool
    var projectRoots: [URL] = []
    var installedAppsOverride: [PersonalCacheInstalledApp]? = nil
    var installedAppsCompleteOverride = true
    var installedSupportOwnershipCompleteOverride: Bool? = nil
    var installedCatalogIssuesOverride: [PersonalCacheCatalogIssue] = []
    var installedCatalogIssueCountOverride: Int? = nil
    var unfinishedDownloadActivityProvider: @Sendable ([URL]) -> UnfinishedDownloadActivityState = { UnfinishedDownloadReview.captureActivity($0) }
    var unfinishedDownloadBeforeTrash: @Sendable () throws -> Void = {}
    var unfinishedDownloadTrashMover: @Sendable (URL) throws -> Void = { try CacheTrashService.move($0) }
    var isAppInstalled: @Sendable (String) -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
    }
    var modelProtection: @Sendable () -> AIModelInventory.CleanupProtection = {
        AIModelInventory.cleanupProtection(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    private var unfinishedDownloadReview: UnfinishedDownloadReview {
        let override = activityOverride, provider = activityProvider, root = self.root
        return UnfinishedDownloadReview(cacheRoot: root,
            appActivity: { override ?? provider?() ?? UnfinishedDownloadReview.currentApps(for: root) },
            activityProvider: unfinishedDownloadActivityProvider, beforeTrash: unfinishedDownloadBeforeTrash,
            trashMover: unfinishedDownloadTrashMover, modelProtection: modelProtection)
    }

    private func containsCacheRecipe(_ directory: URL, recipes: [PersonalCacheRecipe]) -> Bool {
        let path = directory.standardizedFileURL.path
        return recipes.contains {
            let parent = $0.parent.standardizedFileURL.path
            guard parent == path || parent.hasPrefix(path + "/") else { return false }
            guard let leaf = $0.leaf else { return true }
            return existsOrNeedsAccessCheck($0.parent.appendingPathComponent(leaf))
        }
    }

    private func existsOrNeedsAccessCheck(_ url: URL) -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        return errno != ENOENT && errno != ENOTDIR
    }

    private func ordinaryRoot(for entry: PersonalCacheFolder, location: PersonalReviewLocation) throws -> URL {
        let expected = location.root(relativeTo: root)
        if let captured = entry.sourceRoot {
            guard captured.isFileURL, captured.host == nil || captured.host == "" || captured.host == "localhost",
                  captured.path == expected.path else {
                throw PersonalCacheCleanupAccessError(reason: "The captured location does not match its review scope. Scan again before cleanup.")
            }
        }
        return expected
    }

    func scan(limits: PersonalCacheScanLimits = .default, progress: (@Sendable (PersonalCacheScanProgress) -> Void)? = nil) throws -> PersonalCacheScan {
        try measure(limits: limits, excludingCacheRoot: false, progress: progress)
    }

    /// A failed Caches probe only rules out that tree. Never return an actionable
    /// scan or populate the shared review cache from this reduced measurement.
    func overviewOutsideDeniedRoot() throws -> [PersonalCacheFolder] {
        guard allLocations, PersonalReviewLocation.home(relativeTo: root) != root else { return [] }
        return try measure(limits: .default, excludingCacheRoot: true, progress: nil).folders
    }

    private func measure(limits: PersonalCacheScanLimits, excludingCacheRoot: Bool,
                         progress: (@Sendable (PersonalCacheScanProgress) -> Void)?) throws -> PersonalCacheScan {
        try Task.checkCancellation()
        guard allLocations else {
            return try PersonalCacheStore(root: root, modelProtection: modelProtection).scanWithTotals(measureProtectedForDisplay: true,
                                                                    includeLooseFileRows: true, scanBudget: PersonalCacheScanBudget(limits))
        }
        var folders: [PersonalCacheFolder] = []
        var loose: Int64 = 0
        var looseByLocation: [PersonalReviewLocation: Int64] = [:]
        var complete = true
        var nextProgress = 0.0
        var checkedFolderIDs = Set<String>()
        // URL standardization can touch the filesystem. Progress/retry bookkeeping
        // must not resolve the same source root once per row, per callback.
        var identityRoots: [String: String] = [:]
        func folderID(_ folder: PersonalCacheFolder) -> String {
            if folder.isLocationStatus { return folder.id }
            guard let source = folder.sourceRoot else { return folder.id }
            let path = source.path
            let prefix: String
            if let existing = identityRoots[path] { prefix = existing }
            else { prefix = source.standardizedFileURL.path; identityRoots[path] = prefix }
            return prefix + "/" + folder.name
        }
        func publishProgress(partialBytes: Int64 = 0, location: PersonalReviewLocation? = nil,
                             replacingIDs: Set<String> = [], force: Bool = false) {
            guard let progress else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now >= nextProgress else { return }
            // A retry replaces bytes, not the fact that a folder was checked.
            // Keep distinct identities for this scan, including rows a later
            // retry no longer finds. Rechecking a row never counts it twice.
            var byLocation: [PersonalReviewLocation: Int64] = [:]
            var measured: Int64 = 0
            func adding(_ bytes: Int64, to total: Int64) -> Int64 {
                let (sum, overflow) = total.addingReportingOverflow(max(0, bytes))
                return overflow ? Int64.max : sum
            }
            // Both folder and loose-file rows feed the same total. A retry
            // replaces bytes but never increments the checked count twice.
            for folder in folders where !folder.isLocationStatus {
                let id = folderID(folder)
                checkedFolderIDs.insert(id)
                guard !replacingIDs.contains(id) else { continue }
                measured = adding(folder.bytes, to: measured)
                if let location = folder.location {
                    byLocation[location] = adding(folder.bytes, to: byLocation[location] ?? 0)
                }
            }
            if let location {
                byLocation[location] = adding(partialBytes, to: byLocation[location] ?? 0)
            }
            progress(PersonalCacheScanProgress(measuredBytes: adding(partialBytes, to: measured),
                foldersChecked: checkedFolderIDs.count, bytesByLocation: byLocation))
            nextProgress = now + 0.15
        }
        func progressForLocation(_ location: PersonalReviewLocation, replacingIDs: Set<String> = []) -> ((Int64) -> Void)? {
            guard progress != nil else { return nil }
            return { publishProgress(partialBytes: $0, location: location, replacingIDs: replacingIDs) }
        }
        let catalog = installedAppsOverride.map {
            PersonalCacheInstalledApp.Catalog(apps: $0, complete: installedAppsCompleteOverride,
                supportOwnershipComplete: installedSupportOwnershipCompleteOverride,
                issues: installedCatalogIssuesOverride, issueCount: installedCatalogIssueCountOverride ?? installedCatalogIssuesOverride.count)
        } ?? PersonalCacheInstalledApp.catalog(relativeTo: root)
        var discoveryRows: [PersonalCacheFolder] = []
        let excluded = excludingCacheRoot ? root.standardized.path.lowercased() : nil
        func overlapsExcludedTree(_ url: URL) -> Bool {
            guard let excluded else { return false }
            let path = url.standardized.path.lowercased()
            return path == excluded || path.hasPrefix(excluded + "/") || excluded.hasPrefix(path + "/")
        }
        let projects = excludingCacheRoot ? projectRoots.filter { !overlapsExcludedTree($0) } : projectRoots
        var recipes = PersonalCacheRecipe.discover(relativeTo: root, projectRoots: projects,
            installedApps: catalog.apps, installedAppsComplete: catalog.complete,
            supportOwnershipComplete: catalog.supportOwnershipComplete, discoveryIssue: { url, location, reason in
                discoveryRows.append(PersonalCacheFolder(name: url.lastPathComponent, inode: 0, device: 0, bytes: 0,
                    issue: reason, isProtected: true, measurementComplete: false, location: location,
                    sourceRoot: url.deletingLastPathComponent(), isLocationStatus: true))
            })
        if excludingCacheRoot {
            // Several developer tools have recipes below Library/Caches, even
            // though their rows appear in a separate location.
            recipes.removeAll { recipe in
                overlapsExcludedTree(recipe.leaf.map { recipe.parent.appendingPathComponent($0) } ?? recipe.parent)
            }
            complete = false
        }
        if !discoveryRows.isEmpty {
            complete = false
            folders += Array(Dictionary(discoveryRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values)
        }
        if !catalog.canValidateSupportOwnership {
            complete = false
            folders.append(PersonalCacheFolder(name: "App Support Caches", inode: 0, device: 0, bytes: 0,
                issue: catalog.ownershipBlockReason,
                isProtected: true, measurementComplete: false, location: .applicationSupportCaches, isLocationStatus: true,
                locationStatusKind: .ownership))
        }
        let activity = activityOverride ?? activityProvider?() ?? systemActivityCapture?() ?? PersonalCacheActivity.capture(for: root)
        let activityPaths = PersonalCacheActivity.ScanPathChecks(activity)
        // Catalogue/activity discovery must not consume the filesystem measurement budget.
        let scanBudget = PersonalCacheScanBudget(limits)
        scanBudget.reserveEnvironmentRoots(recipes)
        // First reach every independent recipe, then spend any remaining global
        // budget on incomplete large targets. Never turn a partial size into a
        // cleanup permission, increase the aggregate cap or count a retry twice.
        var deferredRecipes: [(recipe: PersonalCacheRecipe, looseBytes: Int64)] = []
        var deferredOrdinary: [PersonalCacheFolder] = []
        var deferredOrdinaryRoots: [(PersonalReviewLocation, Int64)] = []
        var managedInventoryBudget: PersonalCacheScanBudget?
        var remainingManagedTargets = recipes.filter(\.managedInventory).count
        func measureRecipe(_ recipe: PersonalCacheRecipe, budget: PersonalCacheScanBudget,
                           replacingIDs: Set<String> = []) throws -> PersonalCacheScan {
            let location = recipe.location
            let measurementBudget: PersonalCacheScanBudget
            if recipe.managedInventory {
                if managedInventoryBudget == nil {
                    managedInventoryBudget = scanBudget.boundedBudget(maximumEntries: 100_000, maximumDuration: 4)
                    managedInventoryBudget?.partitionInspectionAllocations()
                }
                measurementBudget = managedInventoryBudget!.recipeBudget(remainingTargets: max(1, remainingManagedTargets))
                measurementBudget.bindInspectionOwner(recipe.parent.path + "/" + (recipe.leaf ?? "*"))
                remainingManagedTargets = max(0, remainingManagedTargets - 1)
            } else { measurementBudget = budget }
            let result = try PersonalCacheStore(root: recipe.parent, readOnlyReview: recipe.readOnly,
                modelProtection: modelProtection, sharedXcodeIdle: { activity.sharedXcodeCachesIdle }).scanWithTotals(
                measureProtectedForDisplay: true, including: { name in
                    guard let leaf = recipe.leaf else { return true }
                    return name == leaf || (name.caseInsensitiveCompare(leaf) == .orderedSame
                        && PersonalCacheToolManagement.cleanupIssue(for: recipe.parent.appendingPathComponent(name)) != nil)
                },
                onlyEntry: recipe.leaf, includeLooseFileRows: true,
                scanBudget: measurementBudget,
                includeRootFilesInProgress: false,
                progress: progressForLocation(location, replacingIDs: replacingIDs))
            // Exact recipes identify a real target even when its listing hits a
            // limit before measuring a payload. Preserve that incomplete record;
            // an empty retry is not evidence that the target disappeared.
            var measured = result.folders
            if measured.isEmpty, !result.measurementComplete, let leaf = recipe.leaf,
               existsOrNeedsAccessCheck(recipe.parent.appendingPathComponent(leaf)) {
                var limited = PersonalCacheFolder(name: leaf, inode: 0, device: 0, bytes: 0,
                    issue: "Scan limit reached before this folder could be measured. Scan again.",
                    isProtected: false, measurementComplete: false, isLocationStatus: true)
                limited.measurementLimited = true
                measured.append(limited)
            }
            let measuredFolders = measured.map { folder in
                var copy = folder
                copy.location = location
                copy.sourceRoot = recipe.parent
                copy.appBundleIdentifier = recipe.appID
                copy.recipeIdentity = recipe.identity
                copy.isManagedInspection = recipe.managedInventory && recipe.inspectionOnlyReason != nil
                if let reason = recipe.inspectionOnlyReason {
                    copy.cleanupAccessIssue = reason + (recipe.managedInventory
                        ? " Shared file allocations are counted once across this additional inventory." : "")
                }
                copy.displayName = recipe.title + (recipe.leaf == nil ? " · " + folder.name : "")
                copy.requiresReview = copy.requiresReview || recipe.review
                if copy.cleanupAccessIssue == PersonalCacheToolManagement.xcodeBusyReason,
                   !activity.xcodeBuildToolRunning, !activity.bundleIDs.contains(where: { $0.lowercased() == "com.apple.dt.xcode" }),
                   activity.projectActivityUnavailable || activity.activeDeveloperCacheOwners == nil {
                    copy.cleanupAccessIssue = PersonalCacheToolManagement.xcodeUnknownReason
                }
                if activityPaths.blocksProject(recipe.projectRoot) || activity.blocks(recipe.appID)
                    || (copy.needsPhaseARecipeValidation && activity.projectActivityUnavailable)
                    || recipe.ownerBundlePaths.contains(where: { activityPaths.containsRunningApp(in: URL(fileURLWithPath: $0)) })
                    || activityPaths.containsRunningApp(in: recipe.parent.appendingPathComponent(folder.name))
                    || activityPaths.usesCacheDirectory(recipe.parent.appendingPathComponent(folder.name)) {
                    copy.isProtectedForActivity(unverified: activity.activityUnavailable(for: recipe.appID)
                        || ((recipe.projectRoot != nil || copy.needsPhaseARecipeValidation) && activity.projectActivityUnavailable),
                        reviewable: !recipe.requiresClosedOwner && !activityPaths.blocksProject(recipe.projectRoot)
                            && !activityPaths.containsRunningApp(in: recipe.parent.appendingPathComponent(folder.name))
                            && !activityPaths.usesCacheDirectory(recipe.parent.appendingPathComponent(folder.name)))
                } else if copy.requiresReview && copy.issue == nil && !copy.isProtected && copy.bytes > 0 {
                    copy.requiringExplicitReview(recipe.projectRoot != nil
                        ? "Generated project dependencies or build cache. Review first; the next build may need downloads."
                        : location == .applicationSupportCaches ? "Recognized app cache leaf. Inspect its contents before deleting."
                        : recipe.review ? PersonalCacheGuidance.reviewExplanation(for: recipe.appID) : "Build/download artifacts will need to be regenerated.")
                }
                return copy
            }
            return PersonalCacheScan(folders: measuredFolders, rootFileBytes: result.rootFileBytes,
                measurementComplete: result.measurementComplete, readableLocations: result.readableLocations,
                accessDeniedCount: result.accessDeniedCount, rootEnumerationComplete: result.rootEnumerationComplete)
        }
        // Resolve direct recipe claims once, not once per cache child. A 10k
        // folder review must not multiply path normalization by every recipe.
        let ordinaryCacheRoot = root.standardizedFileURL.path
        let cacheRecipeTargets: Set<String> = Set(recipes.compactMap { recipe in
            guard let leaf = recipe.leaf, recipe.parent.standardizedFileURL.path == ordinaryCacheRoot else { return nil }
            return recipe.parent.appendingPathComponent(leaf).standardizedFileURL.path
        })
        let existingFoldedCacheTargets = Set(cacheRecipeTargets.filter { FileManager.default.fileExists(atPath: $0) }.map { $0.lowercased() })
        func managedCacheIdentity(_ url: URL) -> String? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return "\(info.st_dev):\(info.st_ino)"
        }
        let managedCacheIdentities = Set(recipes.filter { $0.managedInventory && $0.parent.standardizedFileURL.path == ordinaryCacheRoot }
            .compactMap { recipe in recipe.leaf.flatMap { managedCacheIdentity(recipe.parent.appendingPathComponent($0)) } })
        func measureOrdinary(_ location: PersonalReviewLocation, budget: PersonalCacheScanBudget,
                             onlyEntry: String? = nil, replacingIDs: Set<String> = []) throws -> PersonalCacheScan {
            let locationRoot = location.root(relativeTo: root)
            let result = try PersonalCacheStore(root: locationRoot, readOnlyReview: location == .systemCaches, modelProtection: modelProtection).scanWithTotals(
                    measureProtectedForDisplay: true,
                    including: { name in
                        if location == .caches {
                            let candidate = locationRoot.appendingPathComponent(name).standardizedFileURL
                            if !managedCacheIdentities.isEmpty, let identity = managedCacheIdentity(candidate), managedCacheIdentities.contains(identity) { return false }
                            return !cacheRecipeTargets.contains(candidate.path)
                                && !(existingFoldedCacheTargets.contains(candidate.path.lowercased())
                                    && PersonalCacheToolManagement.cleanupIssue(for: candidate) != nil)
                        }
                        return true
                    }, onlyEntry: onlyEntry, includeLooseFileRows: true, scanBudget: budget,
                    includeRootFilesInProgress: false, progress: progressForLocation(location, replacingIDs: replacingIDs))
            let mapped = result.folders.map { folder in
                    var copy = folder
                    copy.location = location
                    if location == .caches { copy.displayName = PersonalCacheDisplayNames.name(for: copy.name) }
                    let containsApp = activityPaths.containsRunningApp(in: locationRoot.appendingPathComponent(copy.name))
                    if activity.blocks(copy.name) || containsApp {
                        copy.isProtectedForActivity(unverified: activity.activityUnavailable(for: copy.name),
                            reviewable: !containsApp)
                    }
                    return copy
                }

            return PersonalCacheScan(folders: mapped, rootFileBytes: result.rootFileBytes,
                measurementComplete: result.measurementComplete, accessDeniedCount: result.accessDeniedCount,
                rootEnumerationComplete: result.rootEnumerationComplete)
        }
        var readableLocations: Set<PersonalReviewLocation> = []
        // Ordinary cache/log cleanup and direct Support leaves precede expensive
        // browser/build trees. Protected display uses a local share of this budget.
        let locations: [PersonalReviewLocation] = [.caches, .systemCaches, .logs, .applicationSupportCaches,
            .containerCaches, .developer, .browserProfiles, .communicationCaches, .orphans, .ollama, .movies]
        // Saved plans add optional project trees. Measure the shared Mac locations
        // first, with the same per-recipe shares regardless of the saved plan set.
        // A large node_modules tree must not consume another profile's pnpm/cache
        // coverage; project measurement still uses the remaining aggregate budget.
        let passes = locations.map { (location: $0, projects: false, additional: false) }
            + [(location: PersonalReviewLocation.developer, projects: true, additional: false)]
            + [PersonalReviewLocation.developer, .systemUpdates, .quickLook].map { (location: $0, projects: false, additional: true) }
            + [(location: PersonalReviewLocation.developer, projects: true, additional: true)]
        let recipeWork = passes.map { pass in
            recipes.filter { recipe in
                recipe.location == pass.location && recipe.additionalLocation == pass.additional
                    && (recipe.projectRoot != nil) == pass.projects
                    && existsOrNeedsAccessCheck(recipe.leaf.map { recipe.parent.appendingPathComponent($0) } ?? recipe.parent)
            }.enumerated().sorted { left, right in
                let leftShared = left.element.appID == "pnpm"
                let rightShared = right.element.appID == "pnpm"
                return leftShared == rightShared ? left.offset < right.offset : !leftShared
            }.map(\.element)
        }
        func laterEstablishedTargets(after index: Int) -> Int {
            passes.indices.dropFirst(index + 1).reduce(0) { count, next in
                let pass = passes[next]
                // Optional plan trees/additive discovery must not reduce the
                // established locations' first-pass shares.
                guard !pass.projects && !pass.additional else { return count }
                if pass.location.usesRecipes { return count + recipeWork[next].count }
                if pass.location == .orphans {
                    return count + (catalog.complete ? PersonalReviewLocation.orphanRoots(relativeTo: root)
                        .filter { $0.lastPathComponent != "Group Containers" && existsOrNeedsAccessCheck($0) }.count : 0)
                }
                return count + (existsOrNeedsAccessCheck(pass.location.root(relativeTo: root)) ? 1 : 0)
            }
        }
        for (passIndex, pass) in passes.enumerated() {
            let location = pass.location
            if excludingCacheRoot && location == .caches { continue }
            defer { publishProgress(force: true) }
            try Task.checkCancellation()
            do {
                try scanBudget.checkNewTarget()
            }
            catch is PersonalCacheScanLimitReached {
                complete = false
                if location.usesRecipes {
                    for recipe in recipeWork[passIndex] {
                        let target = recipe.leaf.map { recipe.parent.appendingPathComponent($0) } ?? recipe.parent
                        var row = PersonalCacheFolder(name: target.lastPathComponent, inode: 0, device: 0, bytes: 0,
                            issue: "Scan limit reached before this location was measured. Scan again.",
                            isProtected: true, measurementComplete: false, location: location,
                            sourceRoot: target.deletingLastPathComponent(), displayName: recipe.title, isLocationStatus: true)
                        row.measurementLimited = true; folders.append(row)
                    }
                } else if existsOrNeedsAccessCheck(location.root(relativeTo: root)) {
                    folders.append(PersonalCacheFolder(name: location.rawValue, inode: 0, device: 0, bytes: 0,
                        issue: "Scan limit reached before this location was measured. Scan again.",
                        isProtected: true, measurementComplete: false, location: location, isLocationStatus: true))
                }
                continue
            }
            if location.usesRecipes {
                let existing = recipeWork[passIndex]
                let laterTargets = laterEstablishedTargets(after: passIndex)
                for (index, recipe) in existing.enumerated() {
                    defer { publishProgress() }
                    try Task.checkCancellation()
                    do {
                        try scanBudget.checkNewTarget()
                    }
                    catch is PersonalCacheScanLimitReached {
                        complete = false
                        for pending in existing[index...] {
                            let target = pending.leaf.map { pending.parent.appendingPathComponent($0) } ?? pending.parent
                            var row = PersonalCacheFolder(name: target.lastPathComponent, inode: 0, device: 0, bytes: 0,
                                issue: "Scan limit reached before this location was measured. Scan again.",
                                isProtected: true, measurementComplete: false, location: location,
                                sourceRoot: target.deletingLastPathComponent(), displayName: pending.title, isLocationStatus: true)
                            row.measurementLimited = true; folders.append(row)
                        }
                        break
                    }
                    let target = recipe.leaf.map { recipe.parent.appendingPathComponent($0) } ?? recipe.parent
                    guard existsOrNeedsAccessCheck(target) else { continue }
                    do {
                        let result = try measureRecipe(recipe, budget: scanBudget.recipeBudget(
                            remainingTargets: existing.count - index + laterTargets))
                        if !result.isUnavailable { readableLocations.insert(location) }
                        folders += result.folders
                        // Recipes may select loose files under ~/.cache as well
                        // as directories. Include those bytes once for inspection.
                        loose = PersonalCacheReviewAccounting.total([loose, result.rootFileBytes])
                        looseByLocation[location] = PersonalCacheReviewAccounting.total([looseByLocation[location] ?? 0, result.rootFileBytes])
                        // Cleanup protection does not prohibit measuring a folder.
                        // A protected child must not prevent a mixed recipe (such
                        // as DerivedData) from using its remaining scan allowance.
                        let retryable = !result.measurementComplete && !scanBudget.exhausted
                            && (!result.rootEnumerationComplete || result.folders.contains { $0.measurementLimited })
                        if retryable { deferredRecipes.append((recipe, result.rootFileBytes)) }
                        else { complete = complete && result.measurementComplete }
                    } catch {
                        scanBudget.recordAccessError(error)
                        try Task.checkCancellation()
                        folders.append(PersonalCacheFolder(name: recipe.leaf ?? recipe.title, inode: 0,
                            device: 0, bytes: 0, issue: error.localizedDescription, isProtected: true,
                            measurementComplete: false, location: location, sourceRoot: recipe.parent, isLocationStatus: true,
                            measurementIssue: .from(error, operation: "inspect cache recipe", entry: target.path)))
                        complete = false
                    }
                }
                continue
            }
            if location == .orphans {
                if !catalog.complete {
                    complete = false
                    folders.append(PersonalCacheFolder(name: location.rawValue, inode: 0, device: 0, bytes: 0,
                        issue: catalog.ownershipBlockReason,
                        isProtected: true, measurementComplete: false, location: location, isLocationStatus: true,
                        locationStatusKind: .ownership))
                }
                for supportRoot in PersonalReviewLocation.orphanRoots(relativeTo: root) {
                    try Task.checkCancellation()
                    // Group identifiers need not match an installed app's bundle identifier.
                    // Unknown ownership must never make shared application data eligible.
                    if supportRoot.lastPathComponent == "Group Containers" { continue }
                    guard FileManager.default.fileExists(atPath: supportRoot.path) else { continue }
                    do {
                        let result = try PersonalCacheStore(root: supportRoot, modelProtection: modelProtection).scanWithTotals(including: { name in
                                let candidate = supportRoot.appendingPathComponent(name)
                                return !catalog.owns(name)
                                    && PossibleOrphanApp.matches(name, isInstalled: isAppInstalled)
                                    && !containsCacheRecipe(candidate, recipes: recipes)
                            }, scanBudget: scanBudget, includeRootFilesInProgress: false,
                            progress: progressForLocation(location)
                        )
                        if !result.isUnavailable { readableLocations.insert(location) }
                        folders += result.folders.map { folder in
                            var copy = folder
                            copy.location = .orphans
                            copy.sourceRoot = supportRoot
                            if catalog.complete {
                                copy.requiringExplicitReview("App support or saved state left by an uninstalled app. This is not a cache; inspect documents and settings before removal.")
                            } else {
                                copy.requiresReview = true
                                copy.canDeleteAfterReview = false
                                copy.cleanupAccessIssue = copy.cleanupAccessIssue.map { $0 + " " + catalog.ownershipBlockReason }
                                    ?? catalog.ownershipBlockReason
                            }
                            if activity.blocks(copy.name)
                                || activityPaths.containsRunningApp(in: supportRoot.appendingPathComponent(copy.name)) {
                                copy.isProtectedForActivity()
                            }
                            return copy
                        }
                        complete = complete && result.measurementComplete
                    } catch {
                        scanBudget.recordAccessError(error)
                        try Task.checkCancellation()
                        folders.append(PersonalCacheFolder(name: supportRoot.lastPathComponent,
                            inode: 0, device: 0, bytes: 0, issue: error.localizedDescription,
                            isProtected: true, measurementComplete: false,
                            location: .orphans, sourceRoot: supportRoot, isLocationStatus: true,
                            measurementIssue: .from(error, operation: "inspect app data location", entry: supportRoot.path)))
                        complete = false
                    }
                }
                continue
            }
            guard existsOrNeedsAccessCheck(location.root(relativeTo: root)) else { continue }
            do {
                let result = try measureOrdinary(location, budget: scanBudget.recipeBudget(
                    remainingTargets: 1 + laterEstablishedTargets(after: passIndex), minimumEntries: 2))
                if !result.isUnavailable { readableLocations.insert(location) }
                folders += result.folders
                let retryable = result.folders.filter { $0.measurementLimited }
                if !scanBudget.exhausted {
                    if !result.rootEnumerationComplete { deferredOrdinaryRoots.append((location, result.rootFileBytes)) }
                    else { deferredOrdinary += retryable }
                }
                loose += result.rootFileBytes
                looseByLocation[location] = PersonalCacheReviewAccounting.total([looseByLocation[location] ?? 0, result.rootFileBytes])
                if !result.measurementComplete && (scanBudget.exhausted || result.accessDeniedCount > 0
                    || (result.rootEnumerationComplete && result.folders.isEmpty)
                    || result.folders.contains(where: { !$0.measurementComplete && !$0.measurementLimited })) { complete = false }
            } catch {
                scanBudget.recordAccessError(error)
                try Task.checkCancellation()
                folders.append(PersonalCacheFolder(name: location.rawValue, inode: 0, device: 0,
                    bytes: 0, issue: error.localizedDescription, isProtected: true,
                    measurementComplete: false, location: location, isLocationStatus: true,
                    measurementIssue: .from(error, operation: "inspect location", entry: location.root(relativeTo: root).path)))
                complete = false
            }
        }
        // A root listing can itself exhaust its first-pass share before every
        // child is discovered. Retrying only known children would silently omit
        // the undiscovered suffix even with aggregate capacity left.
        for (location, previousLoose) in deferredOrdinaryRoots {
            do {
                try scanBudget.check()
                let previous = folders.filter { $0.location == location && $0.sourceRoot == nil }
                let result = try measureOrdinary(location, budget: scanBudget.recipeBudget(remainingTargets: 1),
                    replacingIDs: Set(previous.map(folderID)))
                let byID = Dictionary(previous.map { (folderID($0), $0) }, uniquingKeysWith: { first, _ in first })
                let replacements = result.folders.map { current -> PersonalCacheFolder in
                    if !current.measurementComplete, let old = byID[folderID(current)],
                       old.inode == current.inode, old.device == current.device, old.bytes > current.bytes { return old }
                    return current
                }
                let replaced = Set(replacements.map(folderID))
                let oldIDs = Set(previous.map(folderID))
                folders.removeAll { oldIDs.contains(folderID($0)) }
                folders += replacements + (result.rootEnumerationComplete ? [] : previous.filter { !replaced.contains(folderID($0)) })
                loose = PersonalCacheReviewAccounting.total([max(0, loose - previousLoose), result.rootFileBytes])
                complete = complete && result.measurementComplete
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
            publishProgress()
        }
        // Ordinary cache/log children need the same opportunity to use leftover
        // aggregate work as exact recipe leaves. Every independent target has
        // already had its reserved pass; retries can now use the remaining work.
        for previous in deferredOrdinary {
            try Task.checkCancellation()
            guard let location = previous.location else { complete = false; continue }
            do {
                try scanBudget.check()
                let result = try measureOrdinary(location, budget: scanBudget.recipeBudget(
                    remainingTargets: 1, minimumEntries: 2),
                    onlyEntry: previous.name, replacingIDs: [folderID(previous)])
                if let current = result.folders.first(where: { folderID($0) == folderID(previous) }),
                   current.measurementComplete || current.bytes >= previous.bytes {
                    let previousID = folderID(previous)
                    folders.removeAll { folderID($0) == previousID }; folders.append(current)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
            publishProgress()
        }
        for pending in deferredRecipes {
            let recipe = pending.recipe
            try Task.checkCancellation()
            do {
                try scanBudget.check()
                let previous = folders.filter { $0.sourceRoot == recipe.parent && (recipe.leaf == nil || $0.name == recipe.leaf) }
                let result = try measureRecipe(recipe, budget: scanBudget.recipeBudget(remainingTargets: 1), replacingIDs: Set(previous.map(folderID)))
                // Keep the earlier measurement if the retry cannot reach it.
                let retryBytes = PersonalCacheReviewAccounting.total(result.folders.map(\.bytes))
                let previousBytes = PersonalCacheReviewAccounting.total(previous.map(\.bytes))
                if !result.folders.isEmpty && (result.measurementComplete || retryBytes > previousBytes
                    || (retryBytes == previousBytes && result.folders.count >= previous.count)) {
                    // A partial retry can improve one child without reaching its
                    // siblings. Replace by identity, preserving discovered rows.
                    let previousByID = Dictionary(uniqueKeysWithValues: previous.map { (folderID($0), $0) })
                    let replacements = result.folders.map { current -> PersonalCacheFolder in
                        guard !current.measurementComplete, let old = previousByID[folderID(current)],
                              old.inode == current.inode, old.device == current.device,
                              old.measurementComplete || old.bytes > current.bytes else { return current }
                        return old
                    }
                    let currentIDs = Set(replacements.map(folderID))
                    let retained = result.measurementComplete ? [] : previous.filter { !currentIDs.contains(folderID($0)) }
                    let previousIDs = Set(previous.map(folderID))
                    folders.removeAll { previousIDs.contains(folderID($0)) }
                    folders += replacements + retained
                    loose = PersonalCacheReviewAccounting.total([max(0, loose - pending.looseBytes), result.rootFileBytes])
                    looseByLocation[recipe.location] = PersonalCacheReviewAccounting.total([
                        max(0, (looseByLocation[recipe.location] ?? 0) - pending.looseBytes), result.rootFileBytes])
                }
                complete = complete && result.measurementComplete
            } catch is CancellationError { throw CancellationError() }
            catch { complete = false }
            publishProgress()
        }
        // Downloads is an independent, explicitly filtered whole-entry scope.
        // It never becomes an ordinary cache root or a directory-emptying recipe.
        do {
            let downloads = try unfinishedDownloadReview.scan(budget: scanBudget)
            folders += downloads.folders
            readableLocations.formUnion(downloads.readableLocations)
            complete = complete && downloads.measurementComplete
        } catch is CancellationError { throw CancellationError() }
        catch {
            scanBudget.recordAccessError(error); complete = false
            folders.append(.init(name: "Unfinished Downloads", inode: 0, device: 0, bytes: 0,
                issue: error.localizedDescription, isProtected: true, measurementComplete: false,
                location: .unfinishedDownloads, requiresReview: true, cleanupAccessIssue: error.localizedDescription, isLocationStatus: true,
                measurementIssue: .from(error, operation: "inspect unfinished download location")))
        }
        try Task.checkCancellation()
        publishProgress(force: true)
        var result = PersonalCacheScan(folders: folders, rootFileBytes: loose,
                                 measurementComplete: complete && !scanBudget.exhausted && folders.allSatisfy(\.measurementComplete),
                                 readableLocations: readableLocations, accessDeniedCount: scanBudget.accessDeniedCount)
        if excludingCacheRoot { return result }
        result.managedInventory = PersonalCacheManagedInventory.capture(home: PersonalReviewLocation.home(relativeTo: root),
            projectRoots: projectRoots, dockerInstalled: catalog.apps.contains { $0.bundleIdentifier == "com.docker.docker" })
        try Task.checkCancellation()
        // Explicit local opt-in for diagnosing real Development scans. This runs
        // after measurement; it never opens or changes a scanned payload.
        if DevelopmentSchedules.enabled {
            DevelopmentCacheDiagnostics.record {
                let rows: [[String: Any]] = folders.map { folder in
                    ["id": folder.id, "name": folder.displayName ?? folder.name, "bytes": folder.bytes,
                     "inode": folder.inode, "device": folder.device,
                     "complete": folder.measurementComplete, "limited": folder.measurementLimited,
                     "visible": folder.isVisibleForCleanup, "ready": folder.canClean,
                     "reviewEligible": folder.canReviewForCleanup,
                     "issue": folder.issue ?? "", "cleanupIssue": folder.cleanupAccessIssue ?? ""]
                }
                let receipt: [String: Any] = ["date": Date().timeIntervalSince1970, "root": root.path,
                    "measuredBytes": result.measuredBytes, "complete": result.measurementComplete,
                    "budget": scanBudget.diagnosticStatus, "folders": rows]
                return try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
            }
        }
        return result
    }

    func preparingCleanupConfirmation(_ selected: [PersonalCacheFolder], reviewedIDs: Set<String> = [],
                                      remeasureContents: Bool = true) throws -> PersonalCacheCleanupPreparation {
        var eligible: [PersonalCacheFolder] = [], blocked: [PersonalCacheFolder] = []
        var seen: Set<String> = []
        var phaseARecipes: [PersonalCacheRecipe]?
        var confirmationCatalog: PersonalCacheInstalledApp.Catalog?
        var confirmationActivity: PersonalCacheActivity?
        func currentActivity() -> PersonalCacheActivity {
            if let activityOverride { return activityOverride }
            if let activityProvider { return activityProvider() }
            if let confirmationActivity { return confirmationActivity }
            // This phase only prepares a read-only confirmation/measurement.
            // Actual movement still requires fresh activity for every child.
            let captured = systemActivityCapture?() ?? PersonalCacheActivity.capture(for: root)
            confirmationActivity = captured
            return captured
        }
        func currentCatalog() -> PersonalCacheInstalledApp.Catalog {
            if let confirmationCatalog { return confirmationCatalog }
            let catalog = installedAppsOverride.map { PersonalCacheInstalledApp.Catalog(apps: $0,
                complete: installedAppsCompleteOverride, supportOwnershipComplete: installedSupportOwnershipCompleteOverride,
                issues: installedCatalogIssuesOverride, issueCount: installedCatalogIssueCountOverride ?? installedCatalogIssuesOverride.count) }
                ?? PersonalCacheInstalledApp.catalog(relativeTo: root)
            confirmationCatalog = catalog
            return catalog
        }
        func currentRecipes() -> [PersonalCacheRecipe] {
            if let phaseARecipes { return phaseARecipes }
            let catalog = currentCatalog()
            let recipes = PersonalCacheRecipe.discover(relativeTo: root, projectRoots: projectRoots,
                installedApps: catalog.apps, installedAppsComplete: catalog.complete,
                supportOwnershipComplete: catalog.supportOwnershipComplete, includeActivityMetadata: false)
            phaseARecipes = recipes
            return recipes
        }
        func phaseARecipe(for entry: PersonalCacheFolder, location: PersonalReviewLocation) throws -> PersonalCacheRecipe? {
            guard entry.needsPhaseARecipeValidation || location == .developer || location == .applicationSupportCaches else { return nil }
            guard let captured = entry.sourceRoot, captured.isFileURL,
                  captured.host == nil || captured.host == "" || captured.host == "localhost",
                  let recipe = currentRecipes().first(where: {
                      $0.location == location && $0.parent.path == captured.path
                          && ($0.leaf == nil || $0.leaf == entry.name)
                          && $0.appID == entry.appBundleIdentifier && $0.identity == entry.recipeIdentity
                  }), recipe.inspectionOnlyReason == nil else {
                throw PersonalCacheCleanupAccessError(reason: "The selected cache no longer matches its verified recipe. Scan again before review.")
            }
            if !remeasureContents, recipe.projectRoot != nil {
                let prefix = captured.appendingPathComponent(entry.name, isDirectory: true).path
                if currentRecipes().contains(where: {
                    $0.isPythonEnvironment && ($0.parent.path == prefix || $0.parent.path.hasPrefix(prefix + "/"))
                }) {
                    throw PersonalCacheCleanupAccessError(reason: PersonalCacheToolManagement.environmentReason)
                }
            }
            return recipe
        }
        for entry in selected {
            try Task.checkCancellation()
            guard seen.insert(entry.id).inserted else { continue }
            do {
                guard let location = entry.location, location != .all, !entry.name.contains("/"), entry.name != ".", entry.name != ".." else {
                    throw PersonalCacheCleanupAccessError(reason: "Invalid selected location. Scan again before cleanup.")
                }
                guard !entry.isLocationStatus else { throw PersonalCacheCleanupAccessError(reason: "A location status is not a physical cleanup item.") }
                guard entry.unfinishedDownloadSnapshot == nil || location == .unfinishedDownloads else {
                    throw PersonalCacheCleanupAccessError(reason: "The unfinished-download identity does not match its selected location. Scan again.")
                }
                if location == .unfinishedDownloads {
                    eligible.append(try unfinishedDownloadReview.refreshingForConfirmation(entry, reviewed: reviewedIDs.contains(entry.id)))
                    continue
                }
                let selectedRoot: URL
                if !location.usesRecipes && location != .orphans {
                    selectedRoot = try ordinaryRoot(for: entry, location: location)
                } else { selectedRoot = entry.sourceRoot ?? location.root(relativeTo: root) }
                if location == .orphans {
                    let catalog = currentCatalog()
                    guard catalog.complete else { throw PersonalCacheCleanupAccessError(reason: catalog.ownershipBlockReason) }
                    guard let captured = entry.sourceRoot, captured.isFileURL,
                          captured.host == nil || captured.host == "" || captured.host == "localhost",
                          captured.lastPathComponent != "Group Containers",
                          PersonalReviewLocation.orphanRoots(relativeTo: root).contains(where: { $0.path == captured.path }),
                          !catalog.owns(entry.name), PossibleOrphanApp.matches(entry.name, isInstalled: isAppInstalled),
                          !containsCacheRecipe(captured.appendingPathComponent(entry.name), recipes: currentRecipes()) else {
                        throw PersonalCacheCleanupAccessError(reason: "This app data may belong to an installed app or shared owner; cleanup is disabled.")
                    }
                }
                let recipe = try phaseARecipe(for: entry, location: location)
                let activity = currentActivity()
                guard !activity.blocksCleanup(entry, in: selectedRoot, reviewed: reviewedIDs.contains(entry.id),
                    project: recipe?.projectRoot, owners: recipe?.ownerBundlePaths ?? [],
                        requiresClosedOwner: recipe?.requiresClosedOwner == true) else {
                    throw PersonalCacheCleanupAccessError(reason: "Related app or developer tool is running. Close it and scan again.")
                }
                let current = try PersonalCacheStore(root: selectedRoot, readOnlyReview: location == .systemCaches,
                    modelProtection: modelProtection, sharedXcodeIdle: { activity.sharedXcodeCachesIdle })
                    .refreshingForConfirmation(entry, reviewed: reviewedIDs.contains(entry.id), remeasureContents: remeasureContents)
                eligible.append(current)
            } catch is CancellationError { throw CancellationError() }
            catch {
                var current = entry
                current.cleanupAccessIssue = error.localizedDescription
                blocked.append(current)
            }
        }
        return PersonalCacheCleanupPreparation(folders: eligible, blockedFolders: blocked)
    }

    func refreshingForConfirmation(_ selected: [PersonalCacheFolder], reviewedIDs: Set<String> = []) throws -> [PersonalCacheFolder] {
        let result = try preparingCleanupConfirmation(selected, reviewedIDs: reviewedIDs)
        guard !result.folders.isEmpty || selected.isEmpty else {
            throw PersonalCacheCleanupAccessError(reason: result.problems.joined(separator: "\n"))
        }
        return result.folders
    }

    func refreshingAfterCleanup(_ selected: [PersonalCacheFolder], reviewedIDs: Set<String> = [],
                                movedUnfinishedDownloadIDs: Set<String> = []) -> [PersonalCacheFolder] {
        // Share one current catalog/recipe discovery across selected roots. The
        // previous per-root confirmation recreated both after every Trash move.
        let remaining = selected.filter { !movedUnfinishedDownloadIDs.contains($0.id) }
        let refreshed = try? preparingCleanupConfirmation(remaining, reviewedIDs: reviewedIDs)
        let current = Dictionary((refreshed?.folders ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let blocked = Dictionary((refreshed?.blockedFolders ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return selected.map { entry in
            if movedUnfinishedDownloadIDs.contains(entry.id), unfinishedDownloadReview.isMissingAfterCleanup(entry) {
                return PersonalCacheFolder(name: entry.name, inode: entry.inode, device: entry.device,
                    bytes: 0, issue: nil, isProtected: false, measurementComplete: true,
                    location: entry.location, sourceRoot: entry.sourceRoot, requiresReview: true,
                    modifiedAt: entry.modifiedAt, isLooseFile: entry.isLooseFile, isLocationStatus: entry.isLocationStatus,
                    locationStatusKind: entry.locationStatusKind, measurementIssue: entry.measurementIssue)
            }
            if let folder = current[entry.id] { return folder }
                return PersonalCacheFolder(name: entry.name, inode: entry.inode, device: entry.device,
                    bytes: entry.bytes, issue: entry.issue, isProtected: entry.isProtected, measurementComplete: false,
                    location: entry.location, sourceRoot: entry.sourceRoot, canDeleteAfterReview: entry.canDeleteAfterReview,
                    appBundleIdentifier: entry.appBundleIdentifier, displayName: entry.displayName,
                    requiresReview: entry.requiresReview, modifiedAt: entry.modifiedAt, recipeIdentity: entry.recipeIdentity,
                    cleanupAccessIssue: blocked[entry.id]?.cleanupAccessIssue ?? "Current contents could not be verified. Scan again.", isLooseFile: entry.isLooseFile,
                    unfinishedDownloadSnapshot: entry.unfinishedDownloadSnapshot, isLocationStatus: entry.isLocationStatus,
                    locationStatusKind: entry.locationStatusKind, measurementIssue: entry.measurementIssue)
        }
    }

    func clean(_ selected: [PersonalCacheFolder], reviewedIDs: Set<String> = [],
               protectionOverrides: Set<String> = [],
               progress: (@Sendable (Int, Int) -> Void)? = nil,
               movedBytes: (@Sendable (Int64) -> Void)? = nil) -> PersonalCacheCleanResult {
        guard allLocations else {
            let result = PersonalCacheStore(root: root, beforeTrash: {
                let current = activityOverride ?? activityProvider?() ?? systemActivityCapture?() ?? PersonalCacheActivity.capture(for: root)
                for entry in selected where current.blocksCleanup(entry, in: root, reviewed: reviewedIDs.contains(entry.id)) {
                    throw PersonalCacheCleanupAccessError(reason: "Related app or developer tool activity needs a fresh review. Scan again.")
                }
            }, modelProtection: modelProtection).clean(selected, reviewedIDs: reviewedIDs, protectionOverrides: protectionOverrides, movedBytes: movedBytes)
            movedBytes?(result.cleanedBytes); progress?(selected.count, selected.count)
            return result
        }
        var cleaned = 0
        var cleanedBytes: Int64 = 0
        var didMoveToTrash = false
        var movedUnfinishedDownloadIDs: Set<String> = []
        var sizeComplete = true
        var problems: [String] = []
        var details: [PersonalCacheCleanupDetail] = []
        func skip(_ entry: PersonalCacheFolder, _ reason: String, running: Bool = false) {
            problems.append("\(entry.displayName ?? entry.name): \(reason)")
            details.append(.init(folder: entry, reason: reason, disposition: .skipped, runningApp: running))
        }
        // Resolve only dependencies needed by the selected locations. Direct protected
        // containers/caches do not need an installed-app catalog or process probes.
        var savedCatalog: PersonalCacheInstalledApp.Catalog?
        func catalog() -> PersonalCacheInstalledApp.Catalog {
            if let savedCatalog { return savedCatalog }
            let value = installedAppsOverride.map {
                PersonalCacheInstalledApp.Catalog(apps: $0, complete: installedAppsCompleteOverride,
                    supportOwnershipComplete: installedSupportOwnershipCompleteOverride,
                issues: installedCatalogIssuesOverride, issueCount: installedCatalogIssueCountOverride ?? installedCatalogIssuesOverride.count)
            } ?? PersonalCacheInstalledApp.catalog(relativeTo: root)
            savedCatalog = value
            return value
        }
        var savedRecipes: [PersonalCacheRecipe]?
        func recipes() -> [PersonalCacheRecipe] {
            if let savedRecipes { return savedRecipes }
            let apps = catalog()
            let value = PersonalCacheRecipe.discover(relativeTo: root, projectRoots: projectRoots,
                installedApps: apps.apps, installedAppsComplete: apps.complete,
                supportOwnershipComplete: apps.supportOwnershipComplete, includeActivityMetadata: false)
            savedRecipes = value
            return value
        }
        // Once a build or uncertain process snapshot is observed, the rest
        // of this batch cannot resume shared-cache cleanup on a later idle sample.
        let sharedXcodeStopped = OSAllocatedUnfairLock(initialState: false)
        @Sendable func freshActivity() -> PersonalCacheActivity {
            var current = activityOverride ?? activityProvider?() ?? systemActivityCapture?() ?? PersonalCacheActivity.capture(for: root)
            let idle = current.sharedXcodeCachesIdle
            let stopped = sharedXcodeStopped.withLock { stopped in
                if !idle { stopped = true }
                return stopped
            }
            if stopped { current.xcodeBuildToolRunning = true }
            return current
        }
        var initialActivity: PersonalCacheActivity?
        func activity() -> PersonalCacheActivity {
            if activityOverride != nil || activityProvider != nil { return freshActivity() }
            if let initialActivity { return initialActivity }
            // Eligibility is a preflight hint. Each move still samples activity.
            let captured = freshActivity()
            initialActivity = captured
            return captured
        }
        var seen: Set<String> = []
        var processed = 0
        let total = Set(selected.map(\.id)).count
        var skipped = 0
        for entry in selected {
            guard seen.insert(entry.id).inserted else { continue }
            defer { processed += 1; movedBytes?(cleanedBytes); progress?(processed, total) }
            guard !entry.isLocationStatus else {
                skip(entry, "A location status is not a physical cleanup item."); skipped += 1; continue
            }
            guard let location = entry.location, location != .all else {
                skip(entry, "Missing review location; scan again")
                skipped += 1
                continue
            }
            guard entry.unfinishedDownloadSnapshot == nil || location == .unfinishedDownloads else {
                skip(entry, "The unfinished-download identity does not match its selected location. Scan again.")
                skipped += 1
                continue
            }
            if location == .unfinishedDownloads {
                do {
                    let bytes = try unfinishedDownloadReview.clean(entry, reviewed: reviewedIDs.contains(entry.id))
                    cleaned += 1
                    movedUnfinishedDownloadIDs.insert(entry.id)
                    didMoveToTrash = true
                    let (sum, overflow) = cleanedBytes.addingReportingOverflow(bytes)
                    cleanedBytes = overflow ? Int64.max : sum; sizeComplete = sizeComplete && !overflow
                } catch { skip(entry, error.localizedDescription); skipped += 1 }
                continue
            }
            guard ![PersonalReviewLocation.containers, .ollama, .movies, .systemUpdates, .quickLook].contains(location) else {
                skip(entry, entry.cleanupBlockReason ?? "Inspection only; cleanup is disabled")
                skipped += 1
                continue
            }
            let override = protectionOverrides.contains(entry.id) && reviewedIDs.contains(entry.id) && entry.canReviewForCleanup
            guard location != .systemCaches || override else {
                skip(entry, "System-wide caches are read-only in Cache Review")
                skipped += 1
                continue
            }
            let selectedRoot: URL
            if location.usesRecipes {
                guard let captured = entry.sourceRoot, let recipe = recipes().first(where: {
                    $0.location == location && $0.parent.standardizedFileURL == captured.standardizedFileURL
                        && ($0.leaf == nil || $0.leaf == entry.name)
                }), entry.appBundleIdentifier == recipe.appID, entry.recipeIdentity == recipe.identity else {
                    skip(entry, "Unknown cache recipe; scan again.")
                    skipped += 1
                    continue
                }
                guard recipe.inspectionOnlyReason == nil else {
                    skip(entry, recipe.inspectionOnlyReason!); skipped += 1; continue
                }
                guard !activity().blocksCleanup(entry, in: captured, reviewed: reviewedIDs.contains(entry.id),
                    project: recipe.projectRoot, owners: recipe.ownerBundlePaths, requiresClosedOwner: recipe.requiresClosedOwner) else {
                    skip(entry, "Related app or developer tool is running. Close it and scan again.", running: true)
                    skipped += 1
                    continue
                }
                guard !recipe.review || reviewedIDs.contains(entry.id) else {
                    skip(entry, "This cache needs explicit Review Only selection.")
                    skipped += 1
                    continue
                }
                selectedRoot = captured
            } else if location == .orphans {
                guard let sourceRoot = entry.sourceRoot,
                      PersonalReviewLocation.orphanRoots(relativeTo: root).contains(where: {
                          $0.standardizedFileURL == sourceRoot.standardizedFileURL
                      }) else {
                    skip(entry, "Unknown orphan-app location; scan again")
                    skipped += 1
                    continue
                }
                selectedRoot = sourceRoot
                guard (catalog().complete && !catalog().owns(entry.name)
                      && !containsCacheRecipe(selectedRoot.appendingPathComponent(entry.name), recipes: recipes())
                      && selectedRoot.lastPathComponent != "Group Containers"
                      && PossibleOrphanApp.matches(entry.name, isInstalled: isAppInstalled)) else {
                    skip(entry, "This folder may belong to an installed app or shared app group; cleanup is disabled")
                    skipped += 1
                    continue
                }
            } else {
                do { selectedRoot = try ordinaryRoot(for: entry, location: location) }
                catch { skip(entry, error.localizedDescription); skipped += 1; continue }
            }
            guard !activity().blocksCleanup(entry, in: selectedRoot, reviewed: reviewedIDs.contains(entry.id)) else {
                skip(entry, "Related app is running. Close it and scan again.", running: true)
                skipped += 1
                continue
            }
            let completedBefore = cleanedBytes
            let recipe = location.usesRecipes ? recipes().first { $0.parent.standardizedFileURL == selectedRoot.standardizedFileURL && ($0.leaf == nil || $0.leaf == entry.name) } : nil
            let sharedXcode = PersonalCacheToolManagement.isSharedXcodeCache(selectedRoot.appendingPathComponent(entry.name))
            @Sendable func canMoveNow() -> Bool {
                !freshActivity().blocksCleanup(entry, in: selectedRoot, reviewed: reviewedIDs.contains(entry.id),
                    project: recipe?.projectRoot, owners: recipe?.ownerBundlePaths ?? [],
                    requiresClosedOwner: recipe?.requiresClosedOwner == true)
            }
            let result = PersonalCacheStore(root: selectedRoot, readOnlyReview: location == .systemCaches || location == .systemUpdates,
                beforeTrash: {
                    // Shared Xcode caches use the dedicated per-item activity
                    // sample before the final post-activity descendant checks.
                    guard sharedXcode || canMoveNow() else {
                        throw PersonalCacheCleanupAccessError(reason: "Related app or developer tool is running. Close it and scan again.")
                    }
                }, modelProtection: modelProtection, sharedXcodeIdle: canMoveNow)
                .clean([entry], reviewedIDs: reviewedIDs, protectionOverrides: override ? [entry.id] : [],
                    movedBytes: { partial in movedBytes?(PersonalCacheReviewAccounting.total([completedBefore, partial])) })
            cleaned += result.cleanedFolders
            didMoveToTrash = didMoveToTrash || result.didMoveToTrash
            let (sum, overflow) = cleanedBytes.addingReportingOverflow(result.cleanedBytes)
            cleanedBytes = overflow ? Int64.max : sum
            sizeComplete = sizeComplete && result.cleanedSizeComplete && !overflow
            problems += result.problems.map { location.displayTitle + ": " + $0 }
            details += result.details
        }
        return PersonalCacheCleanResult(cleanedFolders: cleaned, problems: problems, skippedFolders: skipped, cleanedBytes: cleanedBytes, cleanedSizeComplete: sizeComplete,
            requestedBytes: PersonalCacheReviewAccounting.total(Array(Dictionary(selected.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first }).values)), details: details,
            includedUnfinishedDownloads: selected.contains { $0.location == .unfinishedDownloads },
            movedUnfinishedDownloadIDs: movedUnfinishedDownloadIDs, didMoveToTrash: didMoveToTrash)
    }
}

enum StorageReadFailure {
    nonisolated static func isPermissionFailure(_ error: Error) -> Bool {
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(failure.code) { return true }
        if failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.fileReadNoPermission.rawValue { return true }
        return (failure.userInfo[NSUnderlyingErrorKey] as? NSError).map { isPermissionFailure($0) } ?? false
    }
}

/// Trash operations are separate from cache eligibility. Tests always use a disposable Trash.
enum CacheTrashService {
    struct Node: Sendable {
        let url: URL
        let device: UInt64
        let inode: UInt64
    }
    struct Snapshot: Sendable {
        let root: Node
        let items: [Node]
        let bytes: Int64
        let complete: Bool
        var accessDenied = false
        var exceedsEmptyingBudget = false
    }
    static let emptyingInspectionLimit = 1_250_000
    // Measure farther than the deletion budget, so a large complete total
    // can still offer an honest size with a safe Finder handoff.
    private static let measurementEntryLimit = 1_500_000
    nonisolated static func root() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil {
            let base = environment["ELEPHANTO_UI_TEST_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("Elephanto-TestTrash-\(getpid())")
            let root = base.appendingPathComponent("DisposableTrash", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }
        return try FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: false)
    }
    nonisolated static func move(_ url: URL) throws {
        let disposable = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let metrics = PersonalCacheCleanupMetrics.activeMoves
        let started = metrics == nil ? 0 : ProcessInfo.processInfo.systemUptime
        var succeeded = false
        defer {
            if let metrics {
                let ended = ProcessInfo.processInfo.systemUptime
                metrics.withLock { [succeeded] in
                    $0.record(disposable: disposable, succeeded: succeeded, started: started, ended: ended)
                }
            }
        }
        if disposable {
            let destination = try root().appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
        } else {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        succeeded = true
    }
    nonisolated private static func node(_ url: URL) throws -> Node {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard info.st_uid == getuid() else { throw CocoaError(.fileReadUnknown) }
        return Node(url: url, device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }
    nonisolated private static func isRootMetadata(_ url: URL, root: URL, info: stat) -> Bool {
        info.st_uid == getuid() && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            && url.lastPathComponent == ".DS_Store"
            && url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }

    nonisolated static func measure(at location: URL? = nil,
                                    onProgress: @Sendable (Int64) -> Void = { _ in }) throws -> Snapshot {
        let location = try location ?? root()
        let identity = try node(location)
        let values = try location.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        var items: [Node] = [], bytes: Int64 = 0, complete = true, visited = 0, nested = 0
        var readFailure = false, accessDenied = false
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + 35
        var lastProgress = started
        guard let enumerator = FileManager.default.enumerator(at: location, includingPropertiesForKeys: nil,
            options: [], errorHandler: { _, error in
                readFailure = true
                accessDenied = accessDenied || StorageReadFailure.isPermissionFailure(error)
                return false
            }) else { throw CocoaError(accessDenied ? .fileReadNoPermission : .fileReadUnknown) }

        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            visited += 1
            if visited > measurementEntryLimit { complete = false; break }
            if visited.isMultiple(of: 64) {
                let now = ProcessInfo.processInfo.systemUptime
                if now >= deadline { complete = false; break }
                if now - lastProgress >= 0.25 { onProgress(bytes); lastProgress = now }
            }
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                let code = errno
                accessDenied = accessDenied || code == EACCES || code == EPERM
                complete = false; continue
            }
            guard info.st_uid == getuid() else {
                if enumerator.level == 1 { throw CocoaError(.fileReadUnknown) }
                complete = false; continue
            }
            if isRootMetadata(url, root: location, info: info) { continue }
            if enumerator.level == 1 {
                guard items.count < 10_000 else { complete = false; break }
                items.append(Node(url: url, device: UInt64(info.st_dev), inode: UInt64(info.st_ino)))
            } else {
                nested += 1
            }
            let kind = info.st_mode & mode_t(S_IFMT)
            // Foundation does not descend into symbolic links. Do not skip a sibling.
            if kind == mode_t(S_IFDIR) { continue }
            guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFLNK), info.st_blocks >= 0 else {
                complete = false; continue
            }
            let (amount, sizeOverflow) = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
            guard !sizeOverflow else { complete = false; continue }
            let (sum, overflow) = bytes.addingReportingOverflow(amount)
            bytes = overflow ? Int64.max : sum
            if overflow { complete = false }
        }
        try Task.checkCancellation()
        let verified = try node(location)
        guard verified.device == identity.device, verified.inode == identity.inode else {
            throw CocoaError(.fileReadUnknown)
        }
        return Snapshot(root: identity, items: items, bytes: bytes, complete: complete && !readFailure,
            accessDenied: accessDenied, exceedsEmptyingBudget: nested > emptyingInspectionLimit)
    }

    // Completion needs only a same-root, top-level emptiness proof. Do not
    // recursively size the rest of the Trash before showing the receipt.
    nonisolated static func isEmptyAfterRemoval(_ identity: Node) -> Bool {
        let root = identity.url
        func stillSameRoot() -> Bool {
            var info = stat()
            return lstat(root.path, &info) == 0 && info.st_uid == getuid() &&
                info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) &&
                UInt64(info.st_dev) == identity.device && UInt64(info.st_ino) == identity.inode
        }
        guard stillSameRoot() else { return false }
        var failed = false
        guard let children = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants], errorHandler: { _, _ in failed = true; return false })
        else { return false }
        for case let child as URL in children {
            if child.lastPathComponent != ".DS_Store" { return false }
            var info = stat()
            guard lstat(child.path, &info) == 0, isRootMetadata(child, root: root, info: info) else { return false }
        }
        return !failed && stillSameRoot()
    }
    struct EmptyProgress: Sendable, Equatable {
        let completed: Int
        let total: Int
        var removedNodes = 0
        var elapsedSeconds: TimeInterval = 0
        var currentEntry: String? = nil
        var inspecting = false
    }
    struct EmptyFailure: Error {
        let completed: Int
        let underlying: Error
        var removedNodes = 0
        var elapsedSeconds: TimeInterval = 0
    }
    /// Invoked only after a separate permanent-deletion confirmation. New top-level items stay untouched.
    @discardableResult nonisolated static func empty(_ snapshot: Snapshot,
        beforeRemoval: @Sendable (URL) throws -> Void = { _ in },
        onProgress: @Sendable (EmptyProgress) -> Void = { _ in }) throws -> EmptyProgress {
        var completed = 0, removedNodes = 0, inspected = 0
        let started = ProcessInfo.processInfo.systemUptime
        var reported = -Double.infinity
        var currentEntry: String?
        func report(inspecting: Bool = false, force: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now - reported >= 0.1 else { return }
            reported = now
            onProgress(.init(completed: completed, total: snapshot.items.count, removedNodes: removedNodes,
                elapsedSeconds: max(0, now - started), currentEntry: currentEntry, inspecting: inspecting))
        }
        func metadata(_ name: String, parent: Int32) throws -> stat {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            guard info.st_uid == getuid(), UInt64(info.st_dev) == snapshot.root.device else { throw CocoaError(.fileWriteNoPermission) }
            return info
        }
        func same(_ current: stat, _ expected: stat) -> Bool {
            current.st_dev == expected.st_dev && current.st_ino == expected.st_ino
                && current.st_mode == expected.st_mode && current.st_uid == expected.st_uid
        }
        func remove(_ name: String, parent: Int32, expected: stat, path: URL, depth: Int,
                    validateParent: () throws -> Void) throws {
            try Task.checkCancellation()
            guard depth < 128 else { throw POSIXError(.ELOOP) }
            try validateParent()
            guard same(try metadata(name, parent: parent), expected) else { throw CocoaError(.fileWriteUnknown) }
            let directory = expected.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            if directory {
                let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                defer { close(fd) }
                func validateDirectory() throws {
                    try validateParent()
                    var opened = stat()
                    guard fstat(fd, &opened) == 0, same(opened, expected),
                          same(try metadata(name, parent: parent), expected) else { throw CocoaError(.fileWriteUnknown) }
                }
                try validateDirectory()
                let copy = dup(fd)
                guard copy >= 0 else { throw POSIXError(.EIO) }
                guard let stream = fdopendir(copy) else { close(copy); throw POSIXError(.EIO) }
                var entries: [(String, stat)] = []
                do {
                    defer { closedir(stream) }
                    while true {
                        try Task.checkCancellation()
                        report(inspecting: true)
                        errno = 0
                        guard let entry = readdir(stream) else {
                            guard errno == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                            break
                        }
                        let child = try StorageDirectoryEntryName.read(entry)
                        if child == "." || child == ".." { continue }
                        inspected += 1
                        guard inspected <= emptyingInspectionLimit else { throw POSIXError(.E2BIG) }
                        entries.append((child, try metadata(child, parent: fd)))
                    }
                }
                // This directory's current membership is captured once. New
                // arrivals are not swept by a retry; rmdir reports ENOTEMPTY.
                for (child, info) in entries {
                    try remove(child, parent: fd, expected: info, path: path.appendingPathComponent(child),
                        depth: depth + 1, validateParent: validateDirectory)
                }
            } else {
                let kind = expected.st_mode & mode_t(S_IFMT)
                guard kind == mode_t(S_IFREG) || kind == mode_t(S_IFLNK) else { throw CocoaError(.fileWriteNoPermission) }
            }
            try Task.checkCancellation()
            report()
            try beforeRemoval(path)
            try Task.checkCancellation()
            try validateParent()
            guard same(try metadata(name, parent: parent), expected) else { throw CocoaError(.fileWriteUnknown) }
            guard unlinkat(parent, name, directory ? AT_REMOVEDIR : 0) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            removedNodes += 1
            report()
        }
        do {
            guard snapshot.complete else { throw CocoaError(.fileReadUnknown) }
            guard !snapshot.exceedsEmptyingBudget else { throw POSIXError(.E2BIG) }
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                guard snapshot.root.url.standardizedFileURL == (try root()).standardizedFileURL else { throw CocoaError(.fileWriteNoPermission) }
            }
            guard Set(snapshot.items.map { $0.url.standardizedFileURL.path }).count == snapshot.items.count else { throw CocoaError(.fileWriteUnknown) }
            let rootFD = open(snapshot.root.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard rootFD >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            defer { close(rootFD) }
            func validateRoot() throws {
                let current = try node(snapshot.root.url)
                var opened = stat()
                guard current.device == snapshot.root.device, current.inode == snapshot.root.inode,
                      fstat(rootFD, &opened) == 0, UInt64(opened.st_dev) == current.device,
                      UInt64(opened.st_ino) == current.inode, opened.st_uid == getuid() else { throw CocoaError(.fileWriteUnknown) }
            }
            try validateRoot()
            report(force: true)
            for item in snapshot.items {
                try Task.checkCancellation()
                try validateRoot()
                let name = item.url.lastPathComponent
                let current = try metadata(name, parent: rootFD)
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
                      UInt64(current.st_dev) == item.device, UInt64(current.st_ino) == item.inode,
                      item.url.deletingLastPathComponent().standardizedFileURL.path == snapshot.root.url.standardizedFileURL.path else { throw CocoaError(.fileWriteUnknown) }
                currentEntry = name
                report(inspecting: true, force: true)
                try remove(name, parent: rootFD, expected: current, path: item.url, depth: 0, validateParent: validateRoot)
                completed += 1
                report(force: true)
            }
            return .init(completed: completed, total: snapshot.items.count, removedNodes: removedNodes,
                elapsedSeconds: max(0, ProcessInfo.processInfo.systemUptime - started))
        } catch {
            report(force: true)
            throw EmptyFailure(completed: completed, underlying: error, removedNodes: removedNodes,
                elapsedSeconds: max(0, ProcessInfo.processInfo.systemUptime - started))
        }
    }
}
