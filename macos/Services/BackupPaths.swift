import Foundation
import CryptoKit
import Darwin

// The existing configuration, logs, and launch-agent locations.

// MARK: - Application file locations

/// Centralizes every on-disk location used by the app, worker, logs, and launch agents.
enum DevelopmentSchedules {
    static func isEnabled(bundleIdentifier: String?, environment: [String: String]) -> Bool {
        bundleIdentifier == "com.harishchandu.elephanto.debug"
            && environment["XCTestConfigurationFilePath"] == nil
            && environment["ELEPHANTO_UI_TEST_HOME"] == nil
    }
    static var enabled: Bool {
        isEnabled(bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment)
    }
    static let label = "com.elephanto.development.scheduler"
    static func home(in userHome: URL) -> URL {
        userHome.appendingPathComponent("Library/Application Support/Elephanto Development/Home", isDirectory: true)
    }
}

/// Re-signing a fixture isolates preferences, but its filesystem profile must
/// also remain isolated when opened outside XCTest (without environment overrides).
enum QAProfiles {
    static func isEnabled(bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.hasPrefix("com.harishchandu.elephanto.qa.") == true
    }
    static var enabled: Bool { isEnabled(bundleIdentifier: Bundle.main.bundleIdentifier) }

    static func home(bundleIdentifier: String) -> URL {
        // The app and its embedded worker share one profile. Hash the identity
        // rather than trusting arbitrary identifier characters as path components.
        let identity = bundleIdentifier.hasSuffix(".worker.debug")
            ? String(bundleIdentifier.dropLast(".worker.debug".count)) + ".debug" : bundleIdentifier
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        // macOS may return /var or /tmp aliases. Cache traversal deliberately
        // refuses symlink components, so resolve the trusted temporary base.
        let temporary = FileManager.default.temporaryDirectory
        let physicalBase: URL
        if let path = realpath(temporary.path, nil) {
            defer { free(path) }
            physicalBase = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        } else {
            physicalBase = temporary
        }
        return physicalBase
            .appendingPathComponent("ElephantoQAProfiles", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
            .appendingPathComponent("Home", isDirectory: true)
    }
}

/// Persisted identity survives a folder rename; a path alone cannot authorize retention.
struct BackupArchiveLineage: Codable, Equatable, Sendable {
    struct FolderIdentity: Codable, Equatable, Sendable {
        let volume: String
        let inode: UInt64
        static func read(_ path: String) -> Self? {
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]),
                  let volume = values.volumeUUIDString else { return nil }
            // Mirroring timestamps can change directory birth time on APFS.
            // Volume UUID and file ID remain stable across those writes and renames.
            return Self(volume: volume, inode: UInt64(info.st_ino))
        }
    }
    struct Location: Codable, Equatable, Sendable {
        let root: String
        let identity: String
        var volume: String? = nil
    }
    let folder: FolderIdentity?
    let identity: String
    var locations: [Location]
    var retiredLocations: [Location]? = nil
    var writeRoot: String? = nil
    var writeVolume: String? = nil

    /// Unknown identity never carries archives from a different path into cleanup.
    static func updating(_ saved: [String: Self]?, existing: [String], proposed: [String], planID: String? = nil,
                         storageFolder: String? = nil, storageFolders: [String: String]? = nil) -> [String: Self] {
        var result = saved ?? [:]
        for path in existing where result[path] == nil {
            let token = BackupPaths.destinationIdentity(path)
            result[path] = Self(folder: FolderIdentity.read(path), identity: token,
                locations: [.init(root: BackupPaths.archiveRoot(target: path).path, identity: token, volume: FolderIdentity.read(path)?.volume)])
        }
        for path in proposed {
            let folder = FolderIdentity.read(path)
            if let prior = result[path], prior.folder == folder, folder != nil {
                result[path] = assigningPlanRoot(mergingAliases(prior, in: result), target: path, planID: planID, storageFolder: storageFolders?[path] ?? storageFolder)
                continue
            }
            // Prefer the currently configured destination over historical aliases.
            // Dictionary order must not decide which retention group survives a move.
            let matching = folder.flatMap { identity in
                (existing + result.keys.sorted()).compactMap { result[$0] }.first { $0.folder == identity }
            }
            if var matching {
                matching = mergingAliases(matching, in: result)
                let location = Location(root: BackupPaths.archiveRoot(target: path).path, identity: matching.identity, volume: folder?.volume)
                if !matching.locations.contains(location) { matching.locations.append(location) }
                result[path] = assigningPlanRoot(matching, target: path, planID: planID, storageFolder: storageFolders?[path] ?? storageFolder)
            } else {
                let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let retired = (result[path]?.locations ?? []) + (result[path]?.retiredLocations ?? [])
                result[path] = Self(folder: folder, identity: token,
                    locations: [.init(root: BackupPaths.archiveRoot(target: path).path, identity: token, volume: folder?.volume)],
                    retiredLocations: retired.isEmpty ? nil : retired)
                result[path] = assigningPlanRoot(result[path]!, target: path, planID: planID, storageFolder: storageFolders?[path] ?? storageFolder)
            }
        }
        return result
    }

    private static func mergingAliases(_ value: Self, in saved: [String: Self]) -> Self {
        guard value.folder != nil else { return value }
        var copy = value
        for key in saved.keys.sorted() {
            guard let alias = saved[key], alias.folder == value.folder,
                  alias.identity == value.identity else { continue }
            for location in alias.locations where !copy.locations.contains(location) {
                copy.locations.append(location)
            }
            // Replaced folders remain browsable but never enter active retention.
            for location in alias.retiredLocations ?? [] where !(copy.retiredLocations ?? []).contains(location) {
                if copy.retiredLocations == nil { copy.retiredLocations = [] }
                copy.retiredLocations?.append(location)
            }
        }
        return copy
    }

    private static func assigningPlanRoot(_ value: Self, target: String, planID: String?, storageFolder: String?) -> Self {
        guard let planID, !planID.isEmpty else { return value }
        var copy = value
        // Only a safe single component is accepted from the stored Elephanto ID.
        let safeID = planID.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            ? planID : BackupPaths.destinationIdentity(planID)
        let base = storageFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? BackupPaths.archiveStorageRoot(target: target)
        let root = base.appendingPathComponent(safeID).path
        copy.writeRoot = root
        let volume = (try? base.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? copy.folder?.volume
        copy.writeVolume = volume
        let location = Location(root: root, identity: copy.identity, volume: volume)
        if !copy.locations.contains(location) { copy.locations.append(location) }
        return copy
    }
}

enum BackupPaths {
    enum DestinationActivity: String {
        case checking, syncing, archiving, refreshing
        case liveCopying = "live-copying"
        var isTransferring: Bool { self != .checking }
    }

    /// Observe the existing kernel guard without acquiring a transfer slot.
    /// Phase bytes are UI evidence only and must match this lock generation.
    static func destinationActivity(_ target: String, lockDirectory: URL? = nil) -> DestinationActivity? {
        let directory = destinationActivityDirectory(lockDirectory: lockDirectory)
        let guardURL = directory.appendingPathComponent("com.elephanto.worker.\(destinationIdentity(target)).lock.guard")
        guard let descriptor = openHeldActivityGuard(guardURL.path) else { return nil }
        defer { close(descriptor) }
        // Darwin reports -1 rather than a PID for flock owners. Match the
        // worker's existing per-acquisition generation instead of guessing an owner.
        let lockURL = guardURL.deletingPathExtension()
        let lockFD = open(lockURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard lockFD >= 0 else { return .checking }
        defer { close(lockFD) }
        var lockInfo = stat()
        guard fstat(lockFD, &lockInfo) == 0, lockInfo.st_uid == geteuid() else { return .checking }
        let generationFD = openat(lockFD, "generation", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard generationFD >= 0 else { return .checking }
        defer { close(generationFD) }
        var generationInfo = stat()
        guard fstat(generationFD, &generationInfo) == 0,
              (generationInfo.st_mode & S_IFMT) == S_IFREG, generationInfo.st_uid == geteuid(),
              generationInfo.st_nlink == 1, generationInfo.st_size == 36 else { return .checking }
        var generationBytes = [UInt8](repeating: 0, count: 36)
        guard pread(generationFD, &generationBytes, 36, 0) == 36 else { return .checking }
        let generation = String(decoding: generationBytes, as: UTF8.self)
        guard UUID(uuidString: generation) != nil else { return .checking }
        // Only the guardian that launched the actual copy can prove Live file movement.
        if let transfer = openHeldActivityGuard(lockURL.path + ".transfer-guard") {
            defer { close(transfer) }
            if readActivity(transfer, generation: generation) == .liveCopying,
               activityGuardIsHeld(transfer), activityGuardIsHeld(descriptor) { return .liveCopying }
        }
        // Older workers may hold the lock without publishing a phase.
        let phase = readActivity(descriptor, generation: generation)
        return phase == .liveCopying ? .checking : phase ?? .checking
    }

    private static func destinationActivityDirectory(lockDirectory: URL?) -> URL {
        lockDirectory
            ?? ProcessInfo.processInfo.environment["ELEPHANTO_LOCK_DIRECTORY"].map { URL(fileURLWithPath: $0) }
            ?? (DevelopmentSchedules.enabled ? home.appendingPathComponent("Locks") : nil)
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    static func destinationActivityObservationURLs(_ targets: [String], lockDirectory: URL? = nil) -> [URL] {
        let directory = destinationActivityDirectory(lockDirectory: lockDirectory)
        return [directory] + targets.flatMap { target in
            let lock = directory.appendingPathComponent("com.elephanto.worker.\(destinationIdentity(target)).lock")
            return [lock, lock.appendingPathComponent("generation"),
                    URL(fileURLWithPath: lock.path + ".guard"), URL(fileURLWithPath: lock.path + ".transfer-guard")]
        }
    }

    private static func openHeldActivityGuard(_ path: String) -> Int32? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, activityGuardIsHeld(descriptor) else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private static func activityGuardIsHeld(_ descriptor: Int32) -> Bool {
        var query = Darwin.flock(l_start: 0, l_len: 0, l_pid: 0,
                                l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        return fcntl(descriptor, F_GETLK, &query) == 0 && query.l_type != F_UNLCK
    }

    private static func readActivity(_ descriptor: Int32, generation: String) -> DestinationActivity? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > 0, info.st_size <= 64 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count > 0 else { return nil }
        let parts = String(decoding: bytes.prefix(count), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 3, parts[0] == "activity-v1", parts[1] == generation else { return nil }
        return DestinationActivity(rawValue: String(parts[2]))
    }

    static func destinationIsBusy(_ target: String, lockDirectory: URL? = nil) -> Bool {
        destinationActivity(target, lockDirectory: lockDirectory) != nil
    }

    static func destinationIdentity(_ target: String) -> String {
        var ancestor = URL(fileURLWithPath: target).standardizedFileURL
        var missing: [String] = []
        // Foundation can preserve /private/tmp for an absent leaf but rewrite
        // that same existing leaf to /tmp. Resolve an existing ancestor, then
        // append the absent tail without another existence-sensitive rewrite.
        // Existing destinations retain precisely their former canonical hash.
        while ancestor.path != "/" {
            var info = stat()
            if lstat(ancestor.path, &info) == 0 { break }
            // Only absence permits changing how the tail is resolved. A denied
            // or unreadable existing path keeps the previous identity formula.
            guard errno == ENOENT else { break }
            missing.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        var path = missing.isEmpty ? ancestor.resolvingSymlinksInPath().path
            : ancestor.standardizedFileURL.resolvingSymlinksInPath().path
        for component in missing.reversed() {
            path = (path as NSString).appendingPathComponent(component)
        }
        return SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Primary logs stay in their historical location. Additional destinations use
    /// an identity folder so last-run, activity, and verification records never mix.
    static func destinationLogs(base: URL, target: String, isPrimary: Bool) -> URL {
        guard !isPrimary else { return base }
        return base.appendingPathComponent("Destinations", isDirectory: true)
            .appendingPathComponent(String(destinationIdentity(target).prefix(16)), isDirectory: true)
    }

    static func archiveDirectory(target: String) -> URL {
        archiveDirectories(target: target).last ?? legacyArchiveDirectory(target: target)
    }

    /// Archive history stays protected even when archival is disabled or a
    /// destination/location has been replaced. Never use existence as authority:
    /// an offline archive drive can return after a plan has been saved.
    static func protectedArchiveRoots(in config: BackupConfig) -> [String] {
        var roots = (config.archiveStorageFolder.map { [$0] } ?? []) + Array((config.archiveStorageFolders ?? [:]).values)
        for lineage in config.archiveDestinations?.values ?? Dictionary<String, BackupArchiveLineage>().values {
            roots += lineage.writeRoot.map { [$0] } ?? []
            roots += lineage.locations.map(\.root)
            roots += (lineage.retiredLocations ?? []).map(\.root)
        }
        // Legacy configurations have no lineage. Reserve their conventional
        // storage even if archival is now off: old restore points may remain.
        for target in [config.target] + (config.secondaryTarget.map { [$0] } ?? []) {
            roots += [archiveRoot(target: target).path, archiveStorageRoot(target: target).path]
        }
        return Array(Set(roots)).sorted()
    }

    static func archiveConflict(destination: String, plans: [BackupConfig]) -> BackupConfig? {
        plans.first { plan in
            protectedArchiveRoots(in: plan).contains {
                !BackupSafety.pathsAreSafelySeparated(source: destination, target: $0)
            }
        }
    }

    /// A writable destination or retention root must never overlap any saved
    /// source, including stopped plans and canonical aliases of those folders.
    static func sourceConflict(destination: String, plans: [BackupConfig]) -> BackupConfig? {
        plans.first { !BackupSafety.pathsAreSafelySeparated(source: $0.source, target: destination) }
    }

    static func legacyArchiveDirectory(target: String) -> URL {
        archiveRoot(target: target)
            .appendingPathComponent(destinationIdentity(target), isDirectory: true)
    }

    static func archiveRoot(target: String) -> URL {
        URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("Elephanto Archives", isDirectory: true)
    }

    /// External archives live at the device level, outside the renameable backup folder.
    static func archiveStorageRoot(target: String) -> URL {
        let url = URL(fileURLWithPath: target).standardizedFileURL.resolvingSymlinksInPath()
        // A new destination may not exist during plan validation. Its existing
        // parent already identifies the device; do not change archive roots only
        // after installation creates that folder.
        var ancestor = url
        while !fm.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { break }
            ancestor = parent
        }
        if let values = try? ancestor.resourceValues(forKeys: [.volumeURLKey, .volumeIsInternalKey]),
           let volume = values.volume,
           values.volumeIsInternal == false || volume.path.hasPrefix("/Volumes/") {
            return volume.appendingPathComponent("Elephanto Archives", isDirectory: true)
        }
        return archiveRoot(target: target)
    }

    static func archiveWriteRoot(target: String, lineage: BackupArchiveLineage?) -> URL {
        lineage?.writeRoot.map { URL(fileURLWithPath: $0) } ?? archiveRoot(target: target)
    }

    /// Read availability independently of the current backup destination. A
    /// missing folder on a connected known volume can legitimately contain no
    /// archives; an offline/replacement volume or denied folder is unknown.
    static func archiveLocationIsAvailable(_ location: BackupArchiveLineage.Location) -> Bool {
        let root = URL(fileURLWithPath: location.root)
        guard savedVolumeIsPresent(root.path),
              root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { return false }
        var ancestor = root
        while !fm.fileExists(atPath: ancestor.path), ancestor.path != "/" { ancestor.deleteLastPathComponent() }
        if let expected = location.volume,
           (try? ancestor.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) != expected { return false }
        return fm.isReadableFile(atPath: ancestor.path) && fm.isExecutableFile(atPath: ancestor.path)
    }

    private static func savedVolumeIsPresent(_ path: String) -> Bool { BackupSafety.savedVolumeIsMounted(for: path) }

    /// Check every writable/retained location before migration, staging cleanup,
    /// or rotation. Destination separation alone does not protect the source:
    /// its sibling named Elephanto Archives may itself be the selected source.
    static func archivesAreSeparatedFromSource(source: String, target: String,
                                               lineage: BackupArchiveLineage?, destinations: [String] = []) -> Bool {
        guard lineage?.writeRoot.map({ $0.hasPrefix("/") }) ?? true else { return false }
        let roots = [archiveRoot(target: target).path, archiveStorageRoot(target: target).path,
                     archiveWriteRoot(target: target, lineage: lineage).path]
            + (lineage?.locations.map(\.root) ?? [])
        // A mirror may delete files inside its destination. Never put the active
        // archive tree there, or let its retention tree enclose the backup.
        let writeRoot = archiveWriteRoot(target: target, lineage: lineage).path
        return ([target] + destinations).allSatisfy { BackupSafety.pathsAreSafelySeparated(source: $0, target: writeRoot) }
            && roots.allSatisfy { BackupSafety.pathsAreSafelySeparated(source: source, target: $0) }
    }

    /// Legacy/default archives remain on the destination device.
    static func archiveRootIsOnDestinationVolume(_ root: URL, target: String) -> Bool {
        archiveRootIsAvailable(root, target: target, lineage: nil)
    }

    /// Refuse redirected or replacement devices. Explicit archive storage is
    /// pinned independently; missing custom storage never falls back to the Mac.
    static func archiveRootIsAvailable(_ root: URL, target: String, lineage: BackupArchiveLineage?) -> Bool {
        guard BackupSafety.savedVolumeIsMounted(for: target),
              root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { return false }
        // Explicit saved archive locations are pinned to their own device.
        // An unavailable custom drive must never fall back to the Mac or a replacement device.
        let path = root.standardizedFileURL.path
        // Foundation can canonicalize an existing /private/tmp URL to /tmp.
        // Compare both sides with the same normalization, or a saved device pin
        // can disappear from the comparison once the archive directory exists.
        let registered = lineage?.locations.map {
            (root: URL(fileURLWithPath: $0.root).standardizedFileURL.path, volume: $0.volume)
        }.filter({ path == $0.root || path.hasPrefix($0.root + "/") })
            .max(by: { $0.root.count < $1.root.count })?.volume
        let writing = lineage?.writeRoot.map {
            let saved = URL(fileURLWithPath: $0).standardizedFileURL.path
            return path == saved || path.hasPrefix(saved + "/")
        } == true
        if let expected = writing ? lineage?.writeVolume ?? registered : registered {
            var ancestor = root
            while !fm.fileExists(atPath: ancestor.path) {
                let parent = ancestor.deletingLastPathComponent()
                guard parent.path != ancestor.path else { return false }
                ancestor = parent
            }
            return (try? ancestor.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == expected
        }
        var destination = stat()
        guard stat(target, &destination) == 0 else { return false }
        var ancestor = root
        var info = stat()
        while stat(ancestor.path, &info) != 0 {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return false }
            ancestor = parent
        }
        return info.st_dev == destination.st_dev
    }

    /// New archives are grouped by source and day. The identity suffix prevents
    /// two plans with the same source name from sharing a retention group.
    static func datedArchiveDirectory(target: String, source: String, date: Date = Date(), lineage: BackupArchiveLineage? = nil) -> URL {
        let safeName = archiveSourceName(source)
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let identity = String((lineage?.identity ?? destinationIdentity(target)).prefix(12))
        return archiveWriteRoot(target: target, lineage: lineage).appendingPathComponent(
            "Elephanto_\(safeName)_\(day.string(from: date))_\(identity)",
            isDirectory: true)
    }

    static func archiveFileName(source: String, frequency: String, date: Date) -> String {
        let cycle = frequency.lowercased() == "monthly" ? "Monthly" : frequency.lowercased() == "days" ? "Days" : "Weekly"
        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyy-MM-dd_HHmmss_SSS"
        return "Elephanto_\(cycle)_\(archiveSourceName(source))_\(timestamp.string(from: date)).tar.gz"
    }

    private static func archiveSourceName(_ source: String) -> String {
        let rawName = URL(fileURLWithPath: source).lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let safeName = String(rawName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
            .prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
        return safeName.isEmpty ? "Folder" : safeName
    }

    /// Include the old hash folder so previously saved restore points stay visible.
    static func archiveDirectories(target: String, lineage: BackupArchiveLineage? = nil, includeRetired: Bool = false) -> [URL] {
        let locations = (lineage?.locations ?? [.init(root: archiveRoot(target: target).path,
                                                    identity: destinationIdentity(target))])
            + (includeRetired ? lineage?.retiredLocations ?? [] : [])
        var seen = Set<String>()
        return locations.flatMap { location -> [URL] in
            let root = URL(fileURLWithPath: location.root)
            if let expected = location.volume,
               (try? root.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) != expected { return [] }
            return archiveDirectories(root: root, identity: location.identity)
        }
            // A legacy location may be recorded through multiple macOS aliases.
            // It must contribute each restore point only once to retention.
            .filter { seen.insert(BackupSafety.canonicalPath($0.path)).inserted }
    }

    private static func archiveDirectories(root: URL, identity: String) -> [URL] {
        guard root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { return [] }
        let suffix = "_" + String(identity.prefix(12))
        let named = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey,
            .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []).filter { url in
            guard url.lastPathComponent.hasPrefix("Elephanto_"),
                  url.lastPathComponent.hasSuffix(suffix),
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let legacy = root.appendingPathComponent(identity)
        let legacyValues = try? legacy.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let existingLegacy = legacyValues?.isDirectory == true && legacyValues?.isSymbolicLink != true
        return (existingLegacy ? [legacy] : []) + named
    }

    /// Retention may leave empty source/day containers after deleting their last
    /// verified payload and sidecar. Never recurse or remove the storage/plan
    /// root: unlinkat(AT_REMOVEDIR) succeeds only for an actually empty directory.
    @discardableResult
    static func removeEmptyDatedArchiveDirectories(target: String, lineage: BackupArchiveLineage? = nil,
                                                   mayRemove: (URL) -> Bool = { _ in true },
                                                   checkCancellation: () -> Void = {}) -> Int {
        var removed = 0
        for directory in archiveDirectories(target: target, lineage: lineage) {
            checkCancellation()
            guard mayRemove(directory) else { continue }
            let name = directory.lastPathComponent
            guard name.range(of: #"^Elephanto_.+_[0-9]{4}-[0-9]{2}-[0-9]{2}_[^/]+$"#,
                             options: .regularExpression) != nil else { continue }
            let root = directory.deletingLastPathComponent()
            var before = stat()
            guard lstat(root.path, &before) == 0, before.st_mode & S_IFMT == S_IFDIR else { continue }
            let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var opened = stat(), current = stat(), child = stat()
            guard fstat(fd, &opened) == 0,
                  opened.st_dev == before.st_dev, opened.st_ino == before.st_ino,
                  root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path,
                  lstat(root.path, &current) == 0,
                  current.st_dev == opened.st_dev, current.st_ino == opened.st_ino,
                  fstatat(fd, name, &child, AT_SYMLINK_NOFOLLOW) == 0,
                  child.st_mode & S_IFMT == S_IFDIR, child.st_uid == geteuid() else { continue }
            // A new file, sidecar or staging item makes removal fail safely.
            // A substituted symlink is never followed by AT_REMOVEDIR.
            if unlinkat(fd, name, AT_REMOVEDIR) == 0 { removed += 1 }
        }
        return removed
    }

    static func defaultDestination(for source: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let elephantoFolder = home.appendingPathComponent("ElephantoApp", isDirectory: true)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return elephantoFolder.path
        }
        let name = URL(fileURLWithPath: source).standardizedFileURL.lastPathComponent
        guard !name.isEmpty, name != "/" else { return elephantoFolder.path }
        return elephantoFolder.appendingPathComponent(name, isDirectory: true).path
    }

    static let fm = FileManager.default
    static func profileHome(userHome: URL, environment: [String: String], development: Bool,
                            bundleIdentifier: String? = nil) -> URL {
        if let isolated = environment["ELEPHANTO_UI_TEST_HOME"], isolated.hasPrefix("/"), isolated != "/" {
            return URL(fileURLWithPath: isolated, isDirectory: true)
        }
        if let bundleIdentifier, QAProfiles.isEnabled(bundleIdentifier: bundleIdentifier) {
            return QAProfiles.home(bundleIdentifier: bundleIdentifier)
        }
        return development ? DevelopmentSchedules.home(in: userHome) : userHome
    }
    static let home = profileHome(userHome: fm.homeDirectoryForCurrentUser,
                                  environment: ProcessInfo.processInfo.environment,
                                  development: DevelopmentSchedules.enabled,
                                  bundleIdentifier: Bundle.main.bundleIdentifier)
    static let support = home
        .appendingPathComponent("Library/Application Support/Elephanto", isDirectory: true)
    static let config = support.appendingPathComponent("config.json")
    static let schedules = support.appendingPathComponent("Schedules", isDirectory: true)
    static let legacyConfig = home
        .appendingPathComponent("Library/Application Support/BackupSync/config.json")
    static let logs = home
        .appendingPathComponent("Library/Logs/Elephanto", isDirectory: true)
    static let agents = home
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    static let jobs = support.appendingPathComponent("ScheduleJobs", isDirectory: true)
    static var dailyAgent: URL { installedAgent(label: "com.elephanto.daily") }
    static var refreshAgent: URL { installedAgent(label: "com.elephanto.refresh") }
    static func scheduleConfig(id: String) -> URL {
        schedules.appendingPathComponent("\(id).json")
    }

    /// The non-JSON extension prevents runtime controls from being discovered as plans.
    static func runtimeControl(forConfigURL configURL: URL) -> URL {
        configURL.deletingPathExtension().appendingPathExtension("runtime")
    }

    static func destinationRuntimeControl(primary: URL, target: String) -> URL {
        let identity = String(destinationIdentity(target).prefix(16))
        return primary.deletingPathExtension()
            .appendingPathExtension("destination.\(identity)")
            .appendingPathExtension("runtime")
    }

    static func scheduleRuntimeControl(id: String) -> URL {
        runtimeControl(forConfigURL: scheduleConfig(id: id))
    }

    static func scheduleLogs(id: String) -> URL {
        logs.appendingPathComponent(id, isDirectory: true)
    }

    static func dailyAgent(id: String) -> URL {
        installedAgent(label: agentLabel(id: id, mode: "daily"))
    }

    static func refreshAgent(id: String) -> URL {
        installedAgent(label: agentLabel(id: id, mode: "refresh"))
    }

    /// Until migration succeeds, the legacy registration remains authoritative.
    static func installedAgent(label: String) -> URL {
        let legacy = agents.appendingPathComponent(label + ".plist")
        return fm.fileExists(atPath: legacy.path) ? legacy : managedAgent(label: label)
    }

    static func managedAgent(label: String) -> URL {
        jobs.appendingPathComponent(label + ".plist")
    }

    static func agentLabel(id: String, mode: String) -> String {
        "com.elephanto.schedule.\(id).\(mode)"
    }

    static func temporaryManualConfig() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("elephanto-manual-\(UUID().uuidString).json")
    }
}
