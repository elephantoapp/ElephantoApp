import ServiceManagement
import Security
import SwiftUI
import AppKit
import Foundation
import Darwin
import CryptoKit
import Combine

// Owns backup/scheduling validation, execution, persistence, and status.

// MARK: - Backup controller

struct ArchivalStatusPresentation: Equatable, Sendable {
    enum Phase: Sendable { case disabled, stopped, checking, scheduled, onHold, failed, running }
    let phase: Phase
    let title: String
    let detail: String
    var isScheduleControlsFailure = false
    var needsNotice: Bool { [.onHold, .failed, .running].contains(phase) }
}

/// A preference for the next draft, not a live reference from saved plans.
struct PrimaryBackupFolderDefaults: Equatable {
    static let enabledKey = "useDefaultPrimaryBackupFolder"
    static let folderKey = "defaultPrimaryBackupFolder"

    var enabled: Bool
    var customFolder: String?

    init(_ defaults: UserDefaults?) {
        enabled = defaults?.object(forKey: Self.enabledKey) as? Bool ?? true
        customFolder = defaults?.string(forKey: Self.folderKey).flatMap {
            $0.hasPrefix("/") && $0 != "/" ? $0 : nil
        }
    }

    func store(in defaults: UserDefaults?) {
        defaults?.set(enabled, forKey: Self.enabledKey)
        defaults?.set(customFolder, forKey: Self.folderKey)
    }

    func baseFolder(home: URL) -> URL {
        customFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("ElephantoApp", isDirectory: true)
    }

    static func destination(for source: String, in base: URL) -> String {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let name = URL(fileURLWithPath: source).standardizedFileURL.lastPathComponent
        guard !name.isEmpty, name != "/" else { return "" }
        return base.appendingPathComponent(name, isDirectory: true).path
    }
}

/// Compare whole path components without opening a folder. The preflight worker
/// runs this same check again on resolved paths before any device access check.
struct PlanFolderCheck: Equatable, Sendable {
    enum Issue: Equatable, Sendable {
        case missing, invalid, root, sameAsSource, insideSource, containsSource, overlappingDestinations
        case duplicate(String), savedSource, savedDestination, archiveDestination, unavailable, access, rejectedRoot
    }
    var source: Issue?
    var primary: Issue?
    var secondary: Issue?
    var ready: Bool { source == nil && primary == nil && secondary == nil }

    var guidance: String? {
        if source != nil { return "Choose a source folder to continue." }
        if let primary, [.missing, .invalid, .root].contains(primary) {
            return "Choose a primary backup folder to continue."
        }
        if let secondary, [.missing, .invalid, .root].contains(secondary) {
            return "Choose a Secondary Elephanto folder or turn it off."
        }
        return ready ? nil : "Choose separate source and destination folders."
    }

    static func evaluate(source: String, primary: String, secondary: String?) -> Self {
        var result = Self()
        func path(_ value: String, destination: Bool, issue: inout Issue?) -> String? {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                issue = .missing; return nil
            }
            guard value.hasPrefix("/"), !value.contains("\0") else { issue = .invalid; return nil }
            let url = URL(fileURLWithPath: value, isDirectory: true).standardized
            let parts = url.path.split(separator: "/")
            if url.path == "/" || (destination && parts.first == "Volumes" && parts.count <= 2) {
                issue = .root; return nil
            }
            return url.path
        }
        let origin = path(source, destination: false, issue: &result.source)
        func destination(_ value: String, issue: inout Issue?) -> String? {
            guard let folder = path(value, destination: true, issue: &issue) else { return nil }
            if let origin {
                if origin == folder { issue = .sameAsSource }
                else if folder.hasPrefix(origin + "/") { issue = .insideSource }
                else if origin.hasPrefix(folder + "/") { issue = .containsSource }
            }
            return folder
        }
        let first = destination(primary, issue: &result.primary)
        if let secondary, let second = destination(secondary, issue: &result.secondary), let first,
           first == second || first.hasPrefix(second + "/") || second.hasPrefix(first + "/") {
            if result.primary == nil { result.primary = .overlappingDestinations }
            if result.secondary == nil { result.secondary = .overlappingDestinations }
        }
        return result
    }
}

struct PlanSetupNotice: Equatable {
    let title: String
    let guidance: String
    var isError = true
}

enum PlanRejectedPick: Equatable {
    case destination(secondary: Bool), archive(Int)
}

/// Field completeness is presentation state. Filesystem access and service checks
/// remain in the guarded submission path, never in a SwiftUI body evaluation.
struct PlanSetupCompletion: Equatable, Sendable {
    let foldersComplete: Bool
    let scheduleComplete: Bool
    let archivalComplete: Bool
    let guidance: String?
    var isComplete: Bool { foldersComplete && scheduleComplete && archivalComplete }

    static func evaluate(source: String, target: String, secondary: String?,
        start: Date, stop: Date?, now: Date, archivesEnabled: Bool,
        archiveTime: Date, frequency: String, weekday: Int, monthDay: Int,
        everyDays: Int, retention: Int, archiveSelectionIncomplete: Bool) -> Self {
        let check = PlanFolderCheck.evaluate(source: source, primary: target, secondary: secondary)
        let folders = check.ready
        var guidance = check.guidance
        let schedule = start.timeIntervalSinceReferenceDate.isFinite
            && now.timeIntervalSinceReferenceDate.isFinite
            && (stop.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 > start && $0 > now } ?? true)
        if !schedule && guidance == nil { guidance = "Choose a future stop date after the start date." }
        let cycleValid = frequency == "weekly" ? (1...7).contains(weekday)
            : frequency == "monthly" ? (1...31).contains(monthDay)
            : frequency == "days" && (1...365).contains(everyDays)
        let archival = !archivesEnabled || (!archiveSelectionIncomplete && cycleValid
            && archiveTime.timeIntervalSinceReferenceDate.isFinite
            && (1...(frequency == "monthly" ? 2 : 8)).contains(retention))
        if !archival && guidance == nil { guidance = "Complete Archival Refresh settings or turn it off." }
        return Self(foldersComplete: folders, scheduleComplete: schedule,
            archivalComplete: archival, guidance: guidance)
    }
}

/// Progress records deliberate review separately from whether a draft is valid to install.
struct PlanSetupProgress: Equatable, Sendable {
    let foldersComplete: Bool
    let scheduleComplete: Bool
    let archivalComplete: Bool

    init(completion: PlanSetupCompletion, reviewedSteps: Set<Int>, archivesEnabled: Bool) {
        foldersComplete = completion.foldersComplete
        scheduleComplete = completion.foldersComplete && completion.scheduleComplete && reviewedSteps.contains(2)
        archivalComplete = completion.isComplete && scheduleComplete && archivesEnabled && reviewedSteps.contains(3)
    }

    func isStepComplete(_ step: Int) -> Bool {
        switch step {
        case 1: foldersComplete
        case 2: scheduleComplete
        case 3: archivalComplete
        default: false
        }
    }
}

/// Transient editor evidence. A modified plan needs an initial-copy estimate
/// only for new source/destination pairs, never for a retained copy.
enum NewPlanExternalPreflight {
    struct Saved: Equatable, Sendable {
        let id: String?
        let source: String
        let primary: String
        let secondary: String?
    }
    enum ArchiveIssue: Equatable, Sendable {
        case unsafe(Int), source(Int)
    }
    struct Request: Equatable, Sendable {
        let source: String
        let primary: String
        let secondary: String?
        var saved: Saved? = nil
        var revision = 0
        var retainedRoles: Set<Int> = []
        var verifySavedAccess = false
        var changed: Bool {
            guard let saved else { return true }
            return source != saved.source || primary != saved.primary || secondary != saved.secondary || verifySavedAccess
        }
        var destinations: [(role: Int, path: String)] {
            let endpoints = [(0, primary)] + (secondary.map { [(1, $0)] } ?? [])
            let proposed = endpoints.filter { !retainedRoles.contains($0.0) }
            guard let saved, saved.source == source else { return proposed }
            return proposed.filter { $0.1 != saved.primary && $0.1 != saved.secondary }
        }
        var folderCheck: PlanFolderCheck {
            .evaluate(source: source, primary: primary, secondary: secondary)
        }

        /// Run on the existing isolated worker only. Check both paths even when
        /// one retained destination is excluded from the capacity calculation.
        func inspectFolders(proposal: BackupConfig, plans: [InstalledSchedule], then inspect: (Request) -> Result) -> Result {
            let origin = BackupSafety.canonicalPath(source)
            let first = BackupSafety.canonicalPath(primary)
            let second = secondary.map(BackupSafety.canonicalPath)
            var check = PlanFolderCheck.evaluate(source: origin, primary: first, secondary: second)
            if check.primary == nil, BackupSafety.destinationIsVolumeRoot(first) { check.primary = .root }
            if let second, check.secondary == nil, BackupSafety.destinationIsVolumeRoot(second) { check.secondary = .root }
            guard check.ready, !Task.isCancelled else {
                return .init(request: self, source: nil, rows: [], folderCheck: check)
            }
            let endpoints = proposal.destinationTargets
            let others = plans.filter { $0.id != saved?.id }
            let savedConfigs = plans.map(\.config)
            // A newly chosen custom location can be corrected in Archival
            // Refresh. Saved archives remain protected even when turned off.
            var defaults = proposal
            defaults.archiveStorageFolder = nil
            defaults.archiveStorageFolders = nil
            let retained = saved.flatMap { selected in plans.first { $0.id == selected.id }?.config }
            func conflict(_ path: String) -> PlanFolderCheck.Issue? {
                if BackupPaths.archiveConflict(destination: path, plans: savedConfigs + [defaults]) != nil {
                    return .archiveDestination
                }
                if let duplicate = others.first(where: {
                    BackupSafety.canonicalPath($0.config.source) == origin &&
                        $0.config.destinationTargets.contains { BackupSafety.canonicalPath($0) == path }
                }) { return .duplicate(duplicate.id) }
                if BackupPaths.sourceConflict(destination: path, plans: others.map(\.config)) != nil {
                    return .savedSource
                }
                if others.contains(where: { plan in
                    plan.config.destinationTargets.contains { !BackupSafety.pathsAreSafelySeparated(source: path, target: $0) }
                }) { return .savedDestination }
                return nil
            }
            check.primary = conflict(first)
            if let second { check.secondary = conflict(second) }
            if others.contains(where: { plan in
                plan.config.destinationTargets.contains { !BackupSafety.pathsAreSafelySeparated(source: origin, target: $0) }
            }) { check.source = .savedDestination }
            guard check.ready, !Task.isCancelled else {
                return .init(request: self, source: nil, rows: [], folderCheck: check)
            }

            // Check both the saved and proposed lineage, including aliases retained
            // after a move. Never persist these provisional identities.
            let lineage = BackupArchiveLineage.updating(retained?.archiveDestinations,
                existing: retained?.destinationTargets ?? [], proposed: endpoints, planID: saved?.id,
                storageFolder: proposal.archiveStorageFolder, storageFolders: proposal.archiveStorageFolders)
            var archiveIssue: ArchiveIssue?
            for (role, destination) in endpoints.enumerated() {
                guard !Task.isCancelled else { break }
                if let folder = proposal.customArchiveStorageFolder(for: destination),
                   !BackupController.archiveStorageFolderIsSafe(folder, source: source,
                        destinations: endpoints + savedConfigs.flatMap { [$0.source] + $0.destinationTargets }) {
                    archiveIssue = .unsafe(role)
                    break
                }
                if !BackupPaths.archivesAreSeparatedFromSource(source: source, target: destination,
                        lineage: retained?.archiveDestinations?[destination], destinations: endpoints)
                    || !BackupPaths.archivesAreSeparatedFromSource(source: source, target: destination,
                        lineage: lineage[destination], destinations: endpoints) {
                    archiveIssue = .source(role)
                    break
                }
            }
            if case .unsafe = archiveIssue {
                return .init(request: self, source: nil, rows: [], archiveIssue: archiveIssue)
            }
            // An alias or a promoted Secondary can refer to an existing copy.
            var proposed = self
            if let saved {
                let sameSource = saved.source == source || BackupSafety.canonicalPath(saved.source) == origin
                if sameSource, !destinations.isEmpty {
                    let retained = [saved.primary, saved.secondary].compactMap { $0 }.map(BackupSafety.canonicalPath)
                    if retained.contains(first) { proposed.retainedRoles.insert(0) }
                    if let second, retained.contains(second) { proposed.retainedRoles.insert(1) }
                }
            }
            let result = inspect(proposed)
            guard result.request == proposed else {
                return .init(request: self, source: nil, rows: proposed.destinations.map {
                    Row(role: $0.role, path: $0.path, issues: ["The destination changed; check again"])
                })
            }
            return .init(request: self, source: result.source, rows: result.rows, folderCheck: result.folderCheck,
                archiveIssue: archiveIssue, pendingEstimate: result.pendingEstimate, archiveRows: result.archiveRows)
        }
    }
    struct Stamp: Equatable, Sendable {
        let path: String
        let device: UInt64
        let inode: UInt64
        let modified: Int64
        let nanoseconds: Int64
    }
    struct Source: Equatable, Sendable {
        let stamp: Stamp
        let bytes: Int64
    }
    struct Pool: Equatable, Sendable {
        let id: String
        let free: Int64
    }
    struct Volume: Equatable, Sendable {
        let selected: String
        let resolved: String
        let ancestor: String
        let mount: String
        let mountSource: String
        let fsid: String
        let uuid: String
        let device: UInt64
        let inode: UInt64
        let format: String
        let readOnly: Bool
        let available: Int64?
        enum Kind: Sendable { case external, internalDisk, network }
        var kind: Kind = .external
        var volumeID: String { uuid + "|" + fsid }
        var proof: String {
            [selected, resolved, ancestor, mount, mountSource, fsid, uuid, String(describing: kind),
             String(device), String(inode), format, String(readOnly)].joined(separator: "\0")
        }
    }
    struct Row: Equatable, Sendable {
        let role: Int
        let path: String
        var volume: Volume?
        var required: Int64?
        var pool: Pool?
        var accessVerified = false
        var issues: [String] = []
        var ready: Bool { volume != nil && required != nil && accessVerified && issues.isEmpty }
        var advisory: Bool {
            guard let volume else { return false }
            return volume.kind != .external && !volume.readOnly && accessVerified
        }
        var formatName: String {
            switch volume?.format {
            case "apfs": "APFS"
            case "hfs": "Mac OS Extended"
            case "msdos": "MS-DOS (FAT)"
            case "exfat": "ExFAT"
            default: volume?.format.uppercased() ?? "External storage"
            }
        }
        var status: String { ready ? formatName + " · Read/write verified" : formatName + " · " + (issues.first ?? "Check this destination") }
        var capacityText: String {
            func size(_ bytes: Int64) -> String { bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
            return (volume?.available.map { size($0) + " free" } ?? "Free space not verified")
                + " · " + (required.map { "~" + size($0) + " needed for initial copy" } ?? "Initial copy not verified")
        }
        var help: String {
            ([formatName, capacityText] + issues
                + ["Initial-copy estimate includes headroom. Later archive and runtime checks still apply."]
                + (volume?.format == "msdos" ? ["FAT32 has a 4 GB per-file limit; format support does not guarantee every source file or metadata feature can be copied."] : []))
                .joined(separator: "\n")
        }
    }
    struct Result: Equatable, Sendable {
        let request: Request
        let source: Source?
        var rows: [Row]
        var folderCheck = PlanFolderCheck()
        var archiveIssue: ArchiveIssue?
        var pendingEstimate = false
        var archiveRows: [Row]?
        var ready: Bool { folderCheck.ready && rows.allSatisfy { $0.ready || $0.advisory } }
    }
    static let nativeFormats: Set<String> = ["apfs", "hfs", "msdos", "exfat"]

    /// This pure accounting routine is also used with injected volume snapshots
    /// in QA. It never probes a device or changes the source's measured amount.
    static func assess(_ initial: [Row], source: Source?, archivesEnabled: Bool = false) -> [Row] {
        var rows = initial
        let required = source.flatMap { source -> Int64? in
            guard source.bytes >= 0, source.bytes <= Int64.max - source.bytes / 10 else { return nil }
            return BackupSpaceAssessment.requiredBytes(sourceBytes: source.bytes, archivesEnabled: false)
        }
        for index in rows.indices {
            rows[index].required = required
            if let volume = rows[index].volume {
                if volume.kind != .external && archivesEnabled {
                    rows[index].required = source.map { BackupSpaceAssessment.requiredBytes(sourceBytes: $0.bytes, archivesEnabled: true) }
                }
                if volume.kind == .external && volume.uuid.isEmpty { rows[index].issues.append("Volume identity could not be verified") }
                if volume.kind == .external && !nativeFormats.contains(volume.format) { rows[index].issues.append("Choose a format with native macOS read/write support") }
                else if volume.readOnly { rows[index].issues.append("This destination is read-only") }
                else if !rows[index].accessVerified && rows[index].issues.isEmpty { rows[index].issues.append("Read/write access could not be verified") }
            }
            if required == nil { rows[index].issues.append("Initial-copy size could not be verified") }
            if rows[index].volume?.available == nil { rows[index].issues.append("Free space could not be verified") }
        }
        let groups = Dictionary(grouping: rows.indices.filter { rows[$0].volume != nil }, by: { rows[$0].volume!.volumeID })
        func total(_ indices: [Int]) -> Int64? {
            var bytes: Int64 = 0
            for index in indices {
                guard let needed = rows[index].required else { return nil }
                let next = bytes.addingReportingOverflow(needed)
                guard !next.overflow else { return nil }
                bytes = next.partialValue
            }
            return bytes
        }
        for indices in groups.values {
            guard let needed = total(indices) else {
                if required != nil { for index in indices { rows[index].issues.append("Combined space requirement could not be verified") } }
                continue
            }
            let available = indices.compactMap { rows[$0].volume?.available }.min()
            if let available, available < needed {
                for index in indices { rows[index].issues.append(indices.count > 1 ? "Not enough space for both copies on this volume" : "Not enough space for the initial copy") }
            }
        }
        let apfs = rows.indices.filter { rows[$0].volume?.kind == .external && rows[$0].volume?.format == "apfs" }
        if Set(apfs.compactMap { rows[$0].volume?.volumeID }).count > 1 {
            if apfs.contains(where: { rows[$0].pool == nil }) {
                for index in apfs { rows[index].issues.append("Shared APFS storage could not be verified") }
            } else {
                let pools = Dictionary(grouping: apfs, by: { rows[$0].pool!.id })
                for indices in pools.values {
                    guard let needed = total(indices) else {
                        for index in indices { rows[index].issues.append("Combined space requirement could not be verified") }
                        continue
                    }
                    // Volume quota and container pool are separate constraints.
                    // Never use one volume's quota-limited free amount as pool free.
                    if let free = indices.compactMap({ rows[$0].pool?.free }).min(), free < needed {
                        for index in indices { rows[index].issues.append("Not enough shared APFS space for both copies") }
                    }
                }
            }
        }
        return rows
    }

    private static func cString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    private static func stamp(_ path: String) -> Stamp? {
        guard BackupSafety.savedVolumeIsMounted(for: path) else { return nil }
        let resolved = BackupSafety.canonicalPath(path)
        guard BackupSafety.savedVolumeIsMounted(for: resolved) else { return nil }
        var info = stat()
        guard lstat(resolved, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return Stamp(path: resolved, device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino),
            modified: Int64(info.st_mtimespec.tv_sec), nanoseconds: Int64(info.st_mtimespec.tv_nsec))
    }
    private static func isWithin(_ path: String, _ root: String) -> Bool {
        root == "/" || path == root || path.hasPrefix(root + "/")
    }
    /// Keep internal and network capacity advisory. Only external devices
    /// require native format checks, a volume UUID and the write/read probe.
    static func volume(_ selected: String) throws -> Volume {
        guard !Task.isCancelled else { throw CancellationError() }
        guard selected.hasPrefix("/"), !selected.contains("\0"), BackupSafety.savedVolumeIsMounted(for: selected) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let resolved = BackupSafety.canonicalPath(selected)
        guard BackupSafety.savedVolumeIsMounted(for: resolved) else { throw CocoaError(.fileNoSuchFile) }
        var ancestor = resolved, info = stat()
        for _ in 0..<256 {
            if lstat(ancestor, &info) == 0 { break }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let parent = (ancestor as NSString).deletingLastPathComponent
            guard parent != ancestor else { throw CocoaError(.fileNoSuchFile) }
            ancestor = parent
        }
        guard lstat(ancestor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw CocoaError(.fileReadUnknown) }
        var fs = statfs()
        guard statfs(ancestor, &fs) == 0 else { throw POSIXError(.EIO) }
        let mountedAt = cString(fs.f_mntonname)
        let selectedParts = URL(fileURLWithPath: selected).standardizedFileURL.pathComponents
        if selectedParts.count >= 3, selectedParts[1] == "Volumes" {
            guard mountedAt == "/Volumes/" + selectedParts[2] else { throw CocoaError(.fileNoSuchFile) }
        }
        func unchanged() -> Bool {
            var currentInfo = stat(), currentFS = statfs()
            return lstat(ancestor, &currentInfo) == 0 && statfs(ancestor, &currentFS) == 0
                && currentInfo.st_dev == info.st_dev && currentInfo.st_ino == info.st_ino
                && cString(currentFS.f_mntonname) == mountedAt && cString(currentFS.f_mntfromname) == cString(fs.f_mntfromname)
                && currentFS.f_fsid.val.0 == fs.f_fsid.val.0 && currentFS.f_fsid.val.1 == fs.f_fsid.val.1
                && currentFS.f_flags & UInt32(MNT_RDONLY) == fs.f_flags & UInt32(MNT_RDONLY)
        }
        let url = URL(fileURLWithPath: ancestor, isDirectory: true)
        let kind: Volume.Kind
        let available: Int64?
        var uuid = ""
        if fs.f_flags & UInt32(MNT_LOCAL) == 0 {
            kind = .network
            available = BackupSafety.availableCapacity(at: url)
        } else {
            let values = try url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeUUIDStringKey,
                .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            guard let internalDisk = values.volumeIsInternal else { throw CocoaError(.fileReadUnknown) }
            kind = internalDisk ? .internalDisk : .external
            uuid = values.volumeUUIDString ?? ""
            if internalDisk {
                available = BackupSafety.availableCapacityForBackup(important: values.volumeAvailableCapacityForImportantUsage,
                    ordinary: values.volumeAvailableCapacity)
            } else {
                guard isWithin(resolved, mountedAt), isWithin(ancestor, mountedAt) else { throw CocoaError(.fileReadUnknown) }
                // External copies may not rely solely on purgeable capacity.
                available = values.volumeAvailableCapacity.flatMap { ordinary in
                    ordinary >= 0 ? BackupSafety.availableCapacityForBackup(important: values.volumeAvailableCapacityForImportantUsage, ordinary: ordinary) : nil
                }
            }
        }
        guard unchanged() else { throw CocoaError(.fileNoSuchFile) }
        let format = cString(fs.f_fstypename).lowercased()
        return Volume(selected: selected, resolved: resolved, ancestor: ancestor, mount: mountedAt,
            mountSource: cString(fs.f_mntfromname), fsid: "\(fs.f_fsid.val.0):\(fs.f_fsid.val.1)", uuid: uuid,
            device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino), format: format,
            readOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0, available: available, kind: kind)
    }

    private static func accessIssue(_ volume: Volume) -> String? {
        guard !Task.isCancelled else { return "Check cancelled" }
        let directory = open(volume.ancestor, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return "Read/write access could not be verified" }
        defer { close(directory) }
        var directoryInfo = stat(), mounted = statfs()
        guard fstat(directory, &directoryInfo) == 0, fstatfs(directory, &mounted) == 0,
              UInt64(UInt32(bitPattern: directoryInfo.st_dev)) == volume.device,
              UInt64(directoryInfo.st_ino) == volume.inode,
              cString(mounted.f_mntonname) == volume.mount, cString(mounted.f_mntfromname) == volume.mountSource,
              "\(mounted.f_fsid.val.0):\(mounted.f_fsid.val.1)" == volume.fsid,
              cString(mounted.f_fstypename).lowercased() == volume.format,
              mounted.f_flags & UInt32(MNT_RDONLY) == 0 else { return "The destination changed; check again" }
        let listing = dup(directory)
        guard listing >= 0, let stream = fdopendir(listing) else {
            if listing >= 0 { close(listing) }; return "Folder read access could not be verified"
        }
        errno = 0; _ = readdir(stream); let listError = errno; closedir(stream)
        guard listError == 0 else { return "Folder read access could not be verified" }
        guard !Task.isCancelled else { return "Check cancelled" }
        let name = ".elephanto-access-" + UUID().uuidString
        let file = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return "Read/write access could not be verified" }
        var fileInfo = stat()
        guard fstat(file, &fileInfo) == 0 else {
            // No successful stat means no safe identity to authorize removal.
            // Keep the failure explicit; never unlink an unverified replacement.
            close(file); return "Read/write check could not be completed"
        }
        var removed = false
        defer {
            if !removed {
                var current = stat()
                if fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_dev == fileInfo.st_dev, current.st_ino == fileInfo.st_ino { _ = unlinkat(directory, name, 0) }
            }
            close(file)
        }
        let payload = Array(UUID().uuidString.utf8)
        var readback = [UInt8](repeating: 0, count: payload.count)
        guard !Task.isCancelled, fileInfo.st_dev == dev_t(truncatingIfNeeded: volume.device),
              fileInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), fileInfo.st_nlink == 1, fileInfo.st_uid == geteuid(),
              write(file, payload, payload.count) == payload.count, lseek(file, 0, SEEK_SET) == 0,
              read(file, &readback, readback.count) == readback.count, readback == payload else {
            return "Read/write check failed"
        }
        var current = stat()
        guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == fileInfo.st_dev, current.st_ino == fileInfo.st_ino,
              unlinkat(directory, name, 0) == 0 else { return "Read/write check could not be cleared" }
        removed = true
        return nil
    }

    private static func plist(_ arguments: [String]) -> [String: Any]? {
        guard !Task.isCancelled else { return nil }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        // Existing owned runner: two-second deadline, 1MiB output bound,
        // cancellation and retirement limited to this exact child process.
        let result = BackupController.readCommandResult(process, startProcess: AppInstanceLifetime.runOwnedProcess)
        guard result.status == 0, let data = result.output.data(using: .utf8), data.count < 1_048_576,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return object as? [String: Any]
    }
    private static func containerReference(_ information: [String: Any]) -> String? {
        guard let reference = information["APFSContainerReference"] as? String,
              !reference.isEmpty, reference.count <= 128, !reference.contains("/"),
              !reference.contains("\0") else { return nil }
        return reference
    }
    /// Parse the fixed Apple tool's typed plist fields. A reference is an opaque
    /// current-container token; never derive it from a volume's BSD spelling.
    static func poolMetadata(information: [String: Any], listing: [String: Any], expectedVolumeUUID: String) -> Pool? {
        guard let expected = UUID(uuidString: expectedVolumeUUID),
              let recorded = information["VolumeUUID"] as? String, UUID(uuidString: recorded) == expected,
              let reference = containerReference(information),
              let containers = listing["Containers"] as? [[String: Any]],
              let container = containers.first(where: { ($0["ContainerReference"] as? String) == reference }),
              let id = container["APFSContainerUUID"] as? String, UUID(uuidString: id) != nil,
              let volumes = container["Volumes"] as? [[String: Any]],
              volumes.contains(where: { volume in
                  guard let value = volume["APFSVolumeUUID"] as? String else { return false }
                  return UUID(uuidString: value) == expected
              }),
              let number = container["CapacityFree"] as? NSNumber,
              ["q", "Q", "i", "I", "l", "L"].contains(String(cString: number.objCType)),
              let free = Int64(number.stringValue), free >= 0 else { return nil }
        return Pool(id: id.lowercased(), free: free)
    }
    private static func pool(for volume: Volume) -> Pool? {
        guard let information = plist(["info", "-plist", volume.mount]),
              let reference = containerReference(information),
              let listing = plist(["apfs", "list", "-plist", reference]) else { return nil }
        return poolMetadata(information: information, listing: listing, expectedVolumeUUID: volume.uuid)
    }

    private static func folderIssue(_ path: String, writable: Bool) -> PlanFolderCheck.Issue? {
        guard BackupSafety.savedVolumeIsMounted(for: path) else { return .unavailable }
        let fd = open(path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return errno == EACCES || errno == EPERM ? .access : .unavailable }
        guard let stream = fdopendir(fd) else { close(fd); return .access }
        defer { closedir(stream) }
        errno = 0
        _ = readdir(stream)
        guard errno == 0, faccessat(fd, ".", writable ? R_OK | W_OK | X_OK : R_OK | X_OK, 0) == 0 else { return .access }
        return nil
    }

    static func inspect(_ request: Request, cachedSource: Source?, forceSource: Bool) -> Result {
        if let issue = folderIssue(BackupSafety.canonicalPath(request.source), writable: false) {
            return .init(request: request, source: nil, rows: [], folderCheck: .init(source: issue))
        }
        if request.saved != nil {
            let proposed = Set(request.destinations.map(\.role))
            var check = PlanFolderCheck()
            if !proposed.contains(0) {
                check.primary = folderIssue(BackupSafety.canonicalPath(request.primary), writable: true)
            }
            if let secondary = request.secondary, !proposed.contains(1) {
                check.secondary = folderIssue(BackupSafety.canonicalPath(secondary), writable: true)
            }
            if !check.ready { return .init(request: request, source: nil, rows: [], folderCheck: check) }
        }
        var rows: [Row] = []
        for endpoint in request.destinations where !endpoint.path.isEmpty {
            guard !Task.isCancelled else { return .init(request: request, source: nil, rows: [.init(role: endpoint.role, path: endpoint.path, issues: ["Check cancelled"])]) }
            do {
                let value = try volume(endpoint.path)
                let verified = value.kind != .external && !value.readOnly && folderIssue(value.ancestor, writable: true) == nil
                rows.append(.init(role: endpoint.role, path: endpoint.path, volume: value, accessVerified: verified))
            } catch {
                rows.append(.init(role: endpoint.role, path: endpoint.path, issues: ["Reconnect this destination, then check again"]))
            }
        }
        let external = rows.contains { $0.volume?.kind == .external }
        if !external && (rows.isEmpty || !rows.allSatisfy(\.advisory)) {
            return .init(request: request, source: nil, rows: rows.filter { !$0.advisory })
        }
        // Initial access is decisive. A local/network estimate can follow it
        // without holding the editor closed during a large directory walk.
        if !external && (forceSource || cachedSource == nil || cachedSource?.stamp != stamp(request.source)) {
            return .init(request: request, source: nil, rows: rows, pendingEstimate: true)
        }
        return measure(request, rows: rows, cachedSource: cachedSource, forceSource: forceSource)
    }

    static func measure(_ request: Request, rows initial: [Row], cachedSource: Source?, forceSource: Bool) -> Result {
        var rows = initial
        let before = stamp(request.source)
        var measured: Source?
        if let before, !forceSource, cachedSource?.stamp == before { measured = cachedSource }
        else if let before, let bytes = BackupFolderSizeCalculator.directorySize(at: URL(fileURLWithPath: before.path)),
                bytes >= 0, stamp(request.source) == before, !Task.isCancelled {
            measured = Source(stamp: before, bytes: bytes)
        }
        for index in rows.indices {
            guard let first = rows[index].volume else { continue }
            do {
                let current = try volume(first.selected)
                guard current.proof == first.proof else { throw CocoaError(.fileReadUnknown) }
                rows[index].volume = current // capacity refreshed after measuring Source
                if current.kind != .external {
                    rows[index].accessVerified = !current.readOnly && folderIssue(current.ancestor, writable: true) == nil
                } else if nativeFormats.contains(current.format), !current.readOnly, !current.uuid.isEmpty {
                    if !BackupSafety.pathsAreSafelySeparated(source: request.source, target: current.resolved) {
                        rows[index].issues.append("Choose a destination outside the source")
                    } else if let issue = accessIssue(current) { rows[index].issues.append(issue) }
                    else { rows[index].accessVerified = true }
                }
            } catch {
                rows[index].accessVerified = false
                rows[index].issues.append("The destination changed; check again")
            }
        }
        let apfs = rows.indices.filter { rows[$0].volume?.kind == .external && rows[$0].volume?.format == "apfs" }
        if Set(apfs.compactMap { rows[$0].volume?.volumeID }).count > 1 {
            for index in apfs { if let value = rows[index].volume { rows[index].pool = pool(for: value) } }
        }
        for index in rows.indices {
            guard let expected = rows[index].volume else { continue }
            if !Task.isCancelled, let current = try? volume(expected.selected), current.proof == expected.proof {
                rows[index].volume = current
            } else {
                rows[index].accessVerified = false
                rows[index].issues.append("The destination changed; check again")
            }
        }
        if rows.count > 1 {
            for first in rows.indices { for second in rows.indices where first < second {
                if let left = rows[first].volume?.resolved, let right = rows[second].volume?.resolved,
                   !BackupSafety.pathsAreSafelySeparated(source: left, target: right) {
                    rows[first].issues.append("Choose separate destination folders")
                    rows[second].issues.append("Choose separate destination folders")
                }
            } }
        }
        if measured?.stamp != stamp(request.source) { measured = nil }
        if measured == nil, let issue = folderIssue(BackupSafety.canonicalPath(request.source), writable: false) {
            return .init(request: request, source: nil, rows: [], folderCheck: .init(source: issue))
        }
        let archiveRows = rows.contains(where: \.advisory) ? assess(rows, source: measured, archivesEnabled: true) : nil
        return .init(request: request, source: measured, rows: assess(rows, source: measured), archiveRows: archiveRows)
    }
}

@MainActor
final class BackupController: ObservableObject {
    struct ArchivalChangePresentation: Equatable {
        let kind: ElephantoActivityEvent.Kind
        let title: String
        let detail: String
    }

    struct CompletedBackupRun: Equatable {
        let title: String
        let date: Date
    }

    struct DestinationBackupState: Identifiable, Equatable {
        let target: String
        let lastRun: Date?
        let lastChangedSync: Date?
        let lastArchive: Date?
        let lastArchiveIsProtected: Bool?
        let lastArchivePath: String?
        let retiredAt: Date?
        var verification: String
        let archiveCount: Int
        let totalArchiveSize: String
        let lastArchiveSize: String
        var role: String = ""
        var isCurrent: Bool = true
        var failureReason: BackupFailureReason?
        var archiveFailureReason: BackupFailureReason?
        /// One current plan-wide Source incident, independent of destination errors.
        var sourceAccessFailure: BackupFailureReason?
        var recoveryFailure: BackupFailureReason? {
            // A saved hold supersedes an archive diagnostic, but must not hide
            // a separate backup/access failure that needs its own recovery.
            if let hold = archiveFailureReason, hold.kind == .archiveVerification,
               failureReason == nil || failureReason?.operation == .archive { return hold }
            if failureReason?.kind == .backupInProgress, let sourceAccessFailure { return sourceAccessFailure }
            return failureReason ?? archiveFailureReason ?? sourceAccessFailure
        }
        var showsHealthyPulse: Bool {
            isCurrent && recoveryFailure == nil && verification.hasPrefix("Last successful backup")
        }
        let id: String
        init(target: String, lastRun: Date?, lastArchive: Date?, verification: String,
             archiveCount: Int, totalArchiveSize: String, lastArchiveSize: String,
             role: String = "", isCurrent: Bool = true, failureReason: BackupFailureReason? = nil,
             lastChangedSync: Date? = nil, lastArchiveIsProtected: Bool? = nil, lastArchivePath: String? = nil, retiredAt: Date? = nil,
             archiveFailureReason: BackupFailureReason? = nil, sourceAccessFailure: BackupFailureReason? = nil) {
            self.target = target; self.lastRun = lastRun; self.lastArchive = lastArchive
            self.lastChangedSync = lastChangedSync
            self.lastArchivePath = lastArchivePath
            self.retiredAt = retiredAt
            self.lastArchiveIsProtected = lastArchive != nil ? lastArchiveIsProtected : nil
            self.verification = verification; self.archiveCount = archiveCount
            self.totalArchiveSize = totalArchiveSize; self.lastArchiveSize = lastArchiveSize
            self.role = role; self.isCurrent = isCurrent
            self.failureReason = failureReason
            self.archiveFailureReason = archiveFailureReason
            self.sourceAccessFailure = sourceAccessFailure
            // Resolve identity once at discovery, rather than on every rendered row.
            id = BackupPaths.destinationIdentity(target)
        }
    }

    struct CalendarDestinationActivity: Identifiable, Equatable {
        let target: String
        let label: String
        let events: [ElephantoActivityEvent]
        var eventDestinations: [String: String] = [:]
        var introducedAt: Date = .distantPast
        var retiredAt: Date? = nil
        var activeIntervals: [ElephantoDestinationHistoryRecord.Interval] = []
        let id: String
        init(target: String, label: String, events: [ElephantoActivityEvent],
             introducedAt: Date = .distantPast, retiredAt: Date? = nil,
             activeIntervals: [ElephantoDestinationHistoryRecord.Interval] = []) {
            self.target = target; self.label = label; self.events = events
            self.introducedAt = introducedAt; self.retiredAt = retiredAt
            self.activeIntervals = activeIntervals
            id = BackupPaths.destinationIdentity(target)
        }
        var isSecondary: Bool { ElephantoDestinationLabel.isSecondaryLabel(label) }

        var intervals: [ElephantoDestinationHistoryRecord.Interval] {
            activeIntervals.isEmpty ? [.init(start: introducedAt, end: retiredAt)] : activeIntervals
        }
    }

    private struct ManualDestinationRun {
        let config: BackupConfig
        let configURL: URL
        let logDirectory: URL?
        let runtimeControlURL: URL?
        var syncResultURL: URL { configURL.appendingPathExtension("sync-result.json") }
    }

    private struct ManualDestinationResult {
        let run: ManualDestinationRun
        let exitCode: Int32
        let unavailableFolder: ManualPreparationIssue?
        let failureReason: BackupFailureReason?
        var archiveOutcome: ElephantoSyncResult.ArchiveOutcome? = nil
    }

    // User-editable backup plan.
    @Published var source: String {
        didSet {
            if source != oldValue { planFoldersChanged() }
            if useDefaultDestination { target = suggestedPrimaryDestination }
        }
    }
    @Published var useDefaultDestination = false { didSet { if useDefaultDestination != oldValue { planFoldersChanged() } } }
    private var customDestination = ""
    private var draftPrimaryBackupDefaults: PrimaryBackupFolderDefaults?
    @Published private(set) var primaryBackupFolderDefaults: PrimaryBackupFolderDefaults
    private let primaryBackupPreferences: UserDefaults?

    var primaryBackupBaseFolder: String { primaryBackupFolderDefaults.baseFolder(home: homeDirectory).path }

    private var suggestedPrimaryDestination: String {
        if let draftPrimaryBackupDefaults {
            return PrimaryBackupFolderDefaults.destination(for: source, in: draftPrimaryBackupDefaults.baseFolder(home: homeDirectory))
        }
        return BackupPaths.defaultDestination(for: source, home: homeDirectory)
    }
    @Published var target: String { didSet { if target != oldValue { planFoldersChanged() } } }
    @Published var secondaryDestinationEnabled = false { didSet { if secondaryDestinationEnabled != oldValue { planFoldersChanged() } } }
    @Published var secondaryTarget = "" { didSet { if secondaryTarget != oldValue { planFoldersChanged() } } }
    @Published var dailyTime: Date
    @Published var dailyStartDate: Date {
        didSet { if dailyStartDateWasExplicitlySelected && dailyStartDate != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } }
    }
    @Published var dailyStopDate: Date? { didSet { if dailyStopDate != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var refreshTime: Date { didSet { if refreshTime != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var refreshEnabled = true {
        didSet {
            if !refreshEnabled, case .archive = rejectedPlanPick { rejectedPlanPick = nil }
        }
    }
    @Published var archiveSecurityKeyID: String? { didSet { if archiveSecurityKeyID != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    let archiveSecurity: ArchiveSecurityModel
    private var archiveProtectionObservation: AnyCancellable?
    private var newPlanArchiveProtectionDefaultKeyID: String?
    @Published var syncMode = BackupSyncMode.snapshot
    @Published var archiveFrequency = "weekly" { didSet { if archiveFrequency != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var weeklyWeekday = 1 { didSet { if weeklyWeekday != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var monthlyDay = 1 { didSet { if monthlyDay != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var archiveEveryDays = 1 { didSet { if archiveEveryDays != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var archiveStorageFolder: String? {
        didSet {
            if archiveStorageFolder != oldValue { planFoldersChanged() }
            if archiveStorageSelectionPending { archiveStorageSelectionPending = false }
        }
    }
    @Published var archiveStorageFolders: [String: String] = [:] {
        didSet {
            if archiveStorageFolders != oldValue { planFoldersChanged() }
            if !archiveStorageFolders.isEmpty { archiveStorageSelectionPending = false }
        }
    }
    /// A partially chosen two-destination custom location cannot silently save
    /// the remaining destination back to Default.
    var archiveStorageSelectionIncomplete: Bool {
        let destinations = [target, secondaryDestinationEnabled ? secondaryTarget : nil].compactMap { $0 }
        let hasActiveCustomFolder = destinations.contains { archiveStorageFolders[$0] != nil }
        return archiveStorageSelectionPending || (hasActiveCustomFolder &&
            destinations.contains { archiveStorageFolders[$0] == nil && archiveStorageFolder == nil })
    }
    /// Transient editor state; never persisted into the backup configuration.
    @Published var archiveStorageSelectionPending = false {
        didSet {
            if archiveStorageSelectionPending != oldValue {
                invalidateNewPlanArchiveSettingsConfirmation()
                if case .archive = rejectedPlanPick { rejectedPlanPick = nil }
            }
        }
    }
    @Published var retention = 1 { didSet { if retention != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    @Published var notificationsEnabled = true
    @Published var requiresACPower = false { didSet { if requiresACPower != oldValue { invalidateNewPlanArchiveSettingsConfirmation() } } }
    private struct BackupExclusionValues: Equatable {
        var settings: BackupExclusionSettings
        var excludeFilesLargerThan: Bool
        var maximumFileSizeMB: Int

        init(_ settings: BackupExclusionSettings = .disabled) {
            self.settings = settings
            let maximum = settings.maximumFileSizeBytes ?? 0
            excludeFilesLargerThan = maximum > 0
            maximumFileSizeMB = maximum > 0 ? max(1, Int(maximum / 1_000_000)) : 500
        }
    }
    @Published private var backupExclusionValues = BackupExclusionValues()
    private var savedBackupExclusionValues = BackupExclusionValues()
    @Published private(set) var backupExclusionSaveFailure = 0

    var excludedFolderPaths: [String] {
        get { backupExclusionValues.settings.selectedFolderPaths }
        set { backupExclusionValues.settings.selectedFolderPaths = newValue }
    }
    var excludedFileExtensions: [String] {
        get { backupExclusionValues.settings.fileExtensions }
        set { backupExclusionValues.settings.fileExtensions = newValue }
    }
    var excludeHiddenFiles: Bool {
        get { backupExclusionValues.settings.excludeHiddenFiles }
        set { backupExclusionValues.settings.excludeHiddenFiles = newValue }
    }
    var excludeCacheFolders: Bool {
        get { backupExclusionValues.settings.excludeCacheFolders }
        set { backupExclusionValues.settings.excludeCacheFolders = newValue }
    }
    var excludeFilesLargerThan: Bool {
        get { backupExclusionValues.excludeFilesLargerThan }
        set { backupExclusionValues.excludeFilesLargerThan = newValue }
    }
    var maximumExcludedFileSizeMB: Int {
        get { backupExclusionValues.maximumFileSizeMB }
        set { backupExclusionValues.maximumFileSizeMB = newValue }
    }
    @Published private(set) var folderAccessMessage: String?
    @Published private(set) var folderAccessTitle = "Folder Access Required"
    @Published private(set) var protectedFolderAccessHolds: [ProtectedFolderAccessStore.Block] = []
    @Published private(set) var folderAccessEndpoint: FolderAccess.Endpoint?
    @Published private(set) var folderAccessPath: String?
    @Published private(set) var backupFailureReason: BackupFailureReason?
    @Published private(set) var hasFailedBackupDestination = false
    @Published private(set) var backupFailureDestinationTarget: String?
    struct FolderCheckFeedback: Equatable, Sendable {
        let scheduleID: String
        let target: String?
        let isChecking: Bool
        let hasUnavailableFolders: Bool
        let message: String
        var action: BackupRecoveryAction = .checkFolders
    }
    @Published private(set) var folderCheckFeedback: FolderCheckFeedback?
    private var folderCheckTask: Task<Void, Never>?
    @Published private(set) var installedSchedules: [InstalledSchedule] = [] {
        didSet { planFolderRevision &+= 1 }
    }
    @Published var selectedScheduleID: String? {
        didSet {
            invalidateDestinationHistoryCache()
            if oldValue != selectedScheduleID {
                scheduleSaveCheckAfterAlert = nil
                scheduleSavedCheck = nil
                folderCheckTask?.cancel()
                folderCheckTask = nil
                folderCheckFeedback = nil
            }
        }
    }
    @Published private(set) var isNewElephantoPlan = true
    @Published private(set) var newPlanExternalResult: NewPlanExternalPreflight.Result?
    @Published private(set) var newPlanExternalChecking = false
    private var newPlanExternalVisible = false
    private var newPlanExternalGeneration = UUID()
    private var newPlanExternalSource: NewPlanExternalPreflight.Source?
    private var newPlanExternalTask: Task<Void, Never>?
    private var newPlanExternalWorker: Task<NewPlanExternalPreflight.Result, Never>?
    private let newPlanExternalChecker: @Sendable (NewPlanExternalPreflight.Request, NewPlanExternalPreflight.Source?, Bool) -> NewPlanExternalPreflight.Result
    @Published private(set) var selectedScheduleRuntimeControl = ScheduleRuntimeControl.active
    @Published private(set) var allBackupsPaused = false
    @Published private(set) var globalBackupControlIssue: String?
    private var runtimeControlIssue: String?
    @Published private var savedEditorConfig: BackupConfig?
    private var planFolderRevision = 0
    private var pendingPlanFolderEdit = false
    @Published private(set) var planWarningEvent: UUID?
    @Published private(set) var rejectedPlanPick: PlanRejectedPick?

    func signalPlanSettingsError() {
        if newPlanExternalVisible { planWarningEvent = UUID() }
    }

    func reportRejectedPlanPick(_ pick: PlanRejectedPick) {
        guard newPlanExternalVisible else { return }
        rejectedPlanPick = pick
        planWarningEvent = UUID()
    }
    private var dailyStartDateWasExplicitlySelected = false

    var hasScheduleChanges: Bool {
        guard !isNewElephantoPlan, let saved = savedEditorConfig else { return false }
        return (config.archivesEnabled && archiveStorageSelectionIncomplete)
            || !Self.scheduleSettingsMatch(saved: saved, proposed: config,
                                           refreshAgentExists: saved.hasSeparateArchivalJob)
    }

    /// Includes both edits to an installed plan and changes made to a new-plan draft.
    var hasUnsavedScheduleChanges: Bool {
        guard let saved = savedEditorConfig else { return false }
        if config.archivesEnabled && archiveStorageSelectionIncomplete { return true }
        if !isNewElephantoPlan { return hasScheduleChanges }
        let proposed = config
        return !Self.scheduleSettingsMatch(
            saved: saved,
            proposed: proposed,
            refreshAgentExists: proposed.hasSeparateArchivalJob
        )
    }

    var scheduleActionTitle: String {
        isNewElephantoPlan ? "Install Schedule" : (hasScheduleChanges ? "Save Changes" : "Schedule Installed")
    }

    @Published private(set) var planSetupReviewedSteps: Set<Int> = []
    @Published private(set) var hasVisitedNewPlanScheduleInfo = false
    @Published private(set) var hasChosenNewPlanSyncMode = false
    /// Optional Live/Snapshot intent is separate from Archive Only's required archives.
    private var newPlanOptionalArchiveIntent = false
    @Published private var confirmedNewPlanArchiveSettings: Data?

    private func invalidateNewPlanArchiveSettingsConfirmation() {
        if confirmedNewPlanArchiveSettings != nil { confirmedNewPlanArchiveSettings = nil }
    }

    var newPlanArchiveSettingsRequired: Bool {
        isNewElephantoPlan && hasChosenNewPlanSyncMode && syncMode == .archiveOnly
    }

    /// Pure editor state: never reads folders or includes the advancing clock.
    private var newPlanArchiveSettingsFingerprint: Data? {
        var settings = config
        if !dailyStartDateWasExplicitlySelected {
            settings.dailyStartDate = nil
            settings.dailyHour = 0; settings.dailyMinute = 0
        }
        settings.notificationsEnabled = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(settings)
    }

    var hasConfirmedNewPlanArchiveSettings: Bool {
        newPlanArchiveSettingsRequired && planSetupCompletion.isComplete
            && confirmedNewPlanArchiveSettings != nil
            && confirmedNewPlanArchiveSettings == newPlanArchiveSettingsFingerprint
    }

    var canConfirmNewPlanArchiveSettings: Bool {
        newPlanArchiveSettingsRequired && !isWorking && canEditPlanArchivalRefresh
            && planSetupCompletion.isComplete
    }

    @discardableResult
    func confirmNewPlanArchiveSettings() -> Bool {
        guard canConfirmNewPlanArchiveSettings,
              let fingerprint = newPlanArchiveSettingsFingerprint else { return false }
        confirmedNewPlanArchiveSettings = fingerprint
        planSetupReviewedSteps.insert(3)
        return true
    }

    /// Nil belongs only to the form presentation, never to the worker configuration.
    var presentedSyncMode: BackupSyncMode? {
        isNewElephantoPlan && !hasChosenNewPlanSyncMode ? nil : syncMode
    }

    private func planFoldersChanged() {
        if rejectedPlanPick != nil { rejectedPlanPick = nil }
        invalidateNewPlanArchiveSettingsConfirmation()
        // A → B → A can coalesce into one SwiftUI update. Never reuse A's
        // evidence, even if the intermediate selection was never painted.
        planFolderRevision &+= 1
        pendingPlanFolderEdit = newPlanExternalVisible
        clearNewPlanExternalEvidence(keepMeasurement: true)
    }

    var newPlanExternalRequest: NewPlanExternalPreflight.Request {
        let saved: NewPlanExternalPreflight.Saved? = isNewElephantoPlan ? nil : savedEditorConfig.map {
            .init(id: selectedScheduleID, source: $0.source, primary: $0.target, secondary: $0.secondaryTarget)
        }
        // Request identity is read during layout. Compare only editor fields,
        // never canonical paths or on-disk folder identities here.
        let verifySavedAccess = !isNewElephantoPlan && newPlanExternalVisible && savedEditorConfig.map {
            !Self.scheduleSettingsMatch(saved: $0, proposed: config,
                refreshAgentExists: $0.hasSeparateArchivalJob, resolveFolders: false)
        } == true
        return .init(source: source, primary: target,
            secondary: secondaryDestinationEnabled ? secondaryTarget : nil, saved: saved, revision: planFolderRevision,
            verifySavedAccess: verifySavedAccess)
    }
    private var editorFolderCheck: PlanFolderCheck {
        let request = newPlanExternalRequest
        if let result = newPlanExternalResult, result.request == request { return result.folderCheck }
        return request.folderCheck
    }
    func planFolderConflict(secondary: Bool?) -> PlanFolderCheck.Issue? {
        let check = editorFolderCheck
        guard let secondary else {
            return isNewElephantoPlan && check.source == .missing ? nil : check.source
        }
        if rejectedPlanPick == .destination(secondary: secondary) { return .rejectedRoot }
        if !secondary, isNewElephantoPlan, check.source == .missing, check.primary == .missing { return nil }
        return secondary ? check.secondary : check.primary
    }
    private var newPlanExternalGateReady: Bool {
        let request = newPlanExternalRequest
        if !request.changed { return request.folderCheck.ready }
        if newPlanExternalChecking { return false }
        if let result = newPlanExternalResult, result.request == request { return result.ready }
        return false // Unknown paths, including external aliases, are never certified by spelling.
    }
    private var newPlanExternalGuidance: String {
        if let guidance = editorFolderCheck.guidance { return guidance }
        if newPlanExternalChecking { return "Checking destinations…" }
        if let result = newPlanExternalResult, result.request == newPlanExternalRequest,
           let row = result.rows.first(where: { !$0.ready && !$0.advisory }) {
            return (row.role == 0 ? "Primary Elephanto: " : "Secondary Elephanto: ") + row.status
        }
        return "Check destinations before continuing."
    }
    private var currentPlanCheck: NewPlanExternalPreflight.Result? {
        guard let result = newPlanExternalResult, result.request == newPlanExternalRequest else { return nil }
        return result
    }
    var planStorageRows: [NewPlanExternalPreflight.Row] {
        guard let result = currentPlanCheck else { return [] }
        return (refreshEnabled || syncMode == .archiveOnly) ? (result.archiveRows ?? result.rows) : result.rows
    }
    func newPlanExternalRow(secondary: Bool) -> NewPlanExternalPreflight.Row? {
        guard currentPlanCheck?.pendingEstimate != true,
              let row = planStorageRows.first(where: { $0.role == (secondary ? 1 : 0) }),
              !row.advisory || !row.ready else { return nil }
        return row
    }

    func proposedFolderNeedsCreation(secondary: Bool) -> Bool {
        guard secondary || !useDefaultDestination,
              let row = planStorageRows.first(where: { $0.role == (secondary ? 1 : 0) }),
              row.accessVerified, let volume = row.volume else { return false }
        return volume.ancestor != volume.resolved
    }
    func updateNewPlanExternalVisibility(_ visible: Bool) {
        guard visible != newPlanExternalVisible else { return }
        newPlanExternalVisible = visible
        pendingPlanFolderEdit = false
        if !visible { rejectedPlanPick = nil; clearNewPlanExternalEvidence() }
    }
    private func clearNewPlanExternalEvidence(keepMeasurement: Bool = false) {
        newPlanExternalGeneration = UUID()
        newPlanExternalTask?.cancel(); newPlanExternalTask = nil
        newPlanExternalWorker?.cancel(); newPlanExternalWorker = nil
        if newPlanExternalChecking { newPlanExternalChecking = false }
        if newPlanExternalResult != nil { newPlanExternalResult = nil }
        // Root metadata is an as-of estimate, not a subtree change journal.
        // Never carry it into another visible page/draft session.
        if !keepMeasurement { newPlanExternalSource = nil }
    }
    /// No view getter performs filesystem work. Only the visible editor,
    /// its explicit retry/Next actions and mount notifications start a check.
    func refreshNewPlanExternalStorage(forceSource: Bool = false, onReady: (() -> Void)? = nil) {
        guard newPlanExternalVisible else { return }
        // An edit or explicit retry owns one rejection event, even if both
        // destinations fail. Passive refreshes and page returns are silent.
        let notifyOnFailure = pendingPlanFolderEdit || forceSource || onReady != nil
        pendingPlanFolderEdit = false
        let request = newPlanExternalRequest
        guard request.changed else { clearNewPlanExternalEvidence(); return }
        newPlanExternalTask?.cancel(); newPlanExternalWorker?.cancel()
        let generation = UUID(); newPlanExternalGeneration = generation
        let direct = request.folderCheck
        guard direct.ready else {
            newPlanExternalChecking = false
            newPlanExternalResult = .init(request: request, source: nil, rows: [], folderCheck: direct)
            if notifyOnFailure, [nil, false, true].contains(where: { planFolderConflict(secondary: $0) != nil }) {
                planWarningEvent = generation
            }
            return
        }
        let cached = newPlanExternalSource
        let checker = newPlanExternalChecker
        let proposal = config, plans = installedSchedules
        newPlanExternalResult = nil; newPlanExternalChecking = true
        newPlanExternalTask = Task { [weak self] in
            // Coalesce the paired source/default-target and secondary/enabled
            // publications without launching multiple source measurements.
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .utility) {
                request.inspectFolders(proposal: proposal, plans: plans) { checker($0, cached, forceSource) }
            }
            guard let self, self.newPlanExternalGeneration == generation else { work.cancel(); return }
            self.newPlanExternalWorker = work
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, !work.isCancelled, self.newPlanExternalVisible,
                  self.newPlanExternalGeneration == generation, self.newPlanExternalRequest == request,
                  result.request == request else { return }
            self.newPlanExternalChecking = false
            self.newPlanExternalResult = result
            if let source = result.source { self.newPlanExternalSource = source }
            self.newPlanExternalWorker = nil
            if result.ready { onReady?() }
            if notifyOnFailure && (!result.ready || self.activeArchiveIssue != nil) { self.planWarningEvent = generation }
            guard result.pendingEstimate, self.newPlanExternalGeneration == generation else {
                if self.newPlanExternalGeneration == generation { self.newPlanExternalTask = nil }
                return
            }
            let estimate = Task.detached(priority: .utility) {
                var measured = NewPlanExternalPreflight.measure(request, rows: result.rows, cachedSource: cached, forceSource: forceSource)
                measured.archiveIssue = result.archiveIssue
                return measured
            }
            self.newPlanExternalWorker = estimate
            let measured = await withTaskCancellationHandler { await estimate.value } onCancel: { estimate.cancel() }
            guard !Task.isCancelled, !estimate.isCancelled, self.newPlanExternalVisible,
                  self.newPlanExternalGeneration == generation, self.newPlanExternalRequest == request else { return }
            self.newPlanExternalResult = measured
            if let source = measured.source { self.newPlanExternalSource = source }
            self.newPlanExternalWorker = nil; self.newPlanExternalTask = nil
            if notifyOnFailure && !measured.ready && self.activeArchiveIssue == nil { self.planWarningEvent = generation }
        }
    }
    func openNewPlanScheduleInfoWhenReady(_ open: @escaping () -> Void) {
        guard isNewElephantoPlan else { open(); return }
        guard canEditPlanScheduleInfo else { return }
        refreshNewPlanExternalStorage { [weak self] in
            guard let self, self.canEditPlanScheduleInfo else { return }
            self.visitNewPlanScheduleInfo()
            open()
        }
    }

    var canEditPlanScheduleInfo: Bool {
        !isNewElephantoPlan || planSetupCompletion.foldersComplete
    }

    /// Step 3 is available only after the new draft has verified folders and
    /// an explicitly reviewed, valid schedule. Saved plans retain their controls.
    var canEditPlanArchivalRefresh: Bool {
        !isNewElephantoPlan || (hasVisitedNewPlanScheduleInfo && hasChosenNewPlanSyncMode
            && planSetupProgress.isStepComplete(2))
    }

    /// Records the user opening Schedule Info separately from explicit mode choice.
    /// A visit alone does not mark its settings reviewed or complete its progress indicator.
    func visitNewPlanScheduleInfo() {
        guard isNewElephantoPlan, canEditPlanScheduleInfo else { return }
        hasVisitedNewPlanScheduleInfo = true
    }

    var newPlanInstallationGuidance: String? {
        if let guidance = planSetupCompletion.guidance { return guidance }
        if !hasVisitedNewPlanScheduleInfo { return "Open Schedule Info to review the schedule." }
        if !hasChosenNewPlanSyncMode { return "Choose a sync mode to continue." }
        if newPlanArchiveSettingsRequired && !hasConfirmedNewPlanArchiveSettings {
            return "Configure and confirm the required archive settings in step 3."
        }
        return nil
    }

    var newPlanFooterGuidance: String? {
        if !planSetupCompletion.foldersComplete { return "Step 1 of 3 · Choose what to back up" }
        if !hasVisitedNewPlanScheduleInfo || !hasChosenNewPlanSyncMode || !planSetupProgress.scheduleComplete {
            return "Step 2 of 3 · Select Schedule Info to back up"
        }
        if newPlanArchiveSettingsRequired && !hasConfirmedNewPlanArchiveSettings {
            return "Step 3 of 3 · Configure and confirm archives"
        }
        if !planSetupCompletion.archivalComplete { return "Step 3 of 3 · Complete archive settings" }
        return isNewElephantoPlan && syncMode != .archiveOnly && !refreshEnabled ? "Ready to install with Archival Optional Off" : "Ready to install"
    }

    /// Called only by an explicit editor interaction, never by initialization or view resets.
    func recordPlanSetupReview(step: Int) {
        guard isNewElephantoPlan, step == 2 || step == 3 else { return }
        if step == 2 && !canEditPlanScheduleInfo { return }
        if step == 3 {
            guard canEditPlanArchivalRefresh else { return }
            if newPlanArchiveSettingsRequired { confirmedNewPlanArchiveSettings = nil }
        }
        planSetupReviewedSteps.insert(step)
    }

    var planSetupProgress: PlanSetupProgress {
        var reviewed = isNewElephantoPlan && !hasChosenNewPlanSyncMode
            ? planSetupReviewedSteps.subtracting([2, 3]) : planSetupReviewedSteps
        if newPlanArchiveSettingsRequired && !hasConfirmedNewPlanArchiveSettings { reviewed.remove(3) }
        return .init(completion: planSetupCompletion, reviewedSteps: reviewed,
            archivesEnabled: syncMode == .archiveOnly || refreshEnabled)
    }

    private var activeArchiveIssue: NewPlanExternalPreflight.ArchiveIssue? {
        guard let issue = currentPlanCheck?.archiveIssue else { return nil }
        if case .unsafe = issue { return issue }
        return refreshEnabled || syncMode == .archiveOnly ? issue : nil
    }

    var planScheduleNotice: PlanSetupNotice? {
        if !planSetupCompletion.scheduleComplete {
            return .init(title: "Check the schedule dates",
                guidance: "Choose a future stop date after the start date, or turn off the stop date.")
        }
        // The selector, tooltip and step guidance already explain the required choice.
        return nil
    }

    var planArchiveNotice: PlanSetupNotice? {
        if case .archive(let index) = rejectedPlanPick {
            return .init(title: ElephantoDestinationLabel.title(index: index) + " archive folder was not changed",
                guidance: "Choose a writable folder outside all sources and backups. Avoid links and drive roots.")
        }
        switch activeArchiveIssue {
        case .unsafe(let index):
            return .init(title: "Choose separate " + ElephantoDestinationLabel.title(index: index) + " archive storage",
                guidance: "Choose an available, writable folder outside all sources and backups, or use the default location.")
        case .source(let index):
            return .init(title: ElephantoDestinationLabel.title(index: index) + " archive storage overlaps the source",
                guidance: "Choose a source outside current and previous archive locations, or change the backup destination.")
        case nil: break
        }
        guard refreshEnabled || syncMode == .archiveOnly else { return nil }
        if archiveStorageSelectionIncomplete {
            return .init(title: "Choose an archive folder",
                guidance: "Choose a custom location for each destination or turn on Use Default.")
        }
        if !planSetupCompletion.archivalComplete {
            return .init(title: "Check the archive schedule", guidance: "Choose a valid archive cycle, time, and retention count.")
        }
        if newPlanArchiveSettingsRequired && !hasConfirmedNewPlanArchiveSettings {
            return .init(title: "Archive Only requires a schedule", guidance: "Review and confirm the archive settings before installing.", isError: false)
        }
        return nil
    }

    var planSetupCompletion: PlanSetupCompletion {
        let value = PlanSetupCompletion.evaluate(source: source, target: target,
            secondary: secondaryDestinationEnabled ? secondaryTarget : nil,
            start: dailyStartDate, stop: dailyStopDate, now: currentDateProvider(),
            archivesEnabled: syncMode == .archiveOnly || refreshEnabled,
            archiveTime: refreshTime, frequency: archiveFrequency, weekday: weeklyWeekday,
            monthDay: monthlyDay, everyDays: archiveEveryDays, retention: retention,
            archiveSelectionIncomplete: archiveStorageSelectionIncomplete)
        let checkingFolders = isNewElephantoPlan && value.foldersComplete && !newPlanExternalGateReady
        let invalidArchive = activeArchiveIssue != nil
        guard checkingFolders || invalidArchive else { return value }
        return PlanSetupCompletion(foldersComplete: value.foldersComplete && !checkingFolders, scheduleComplete: value.scheduleComplete,
            archivalComplete: value.archivalComplete && !invalidArchive,
            guidance: checkingFolders ? newPlanExternalGuidance : value.guidance ?? "Choose separate archive storage.")
    }

    var canSubmitSchedule: Bool {
        !isWorking && scheduleInstallationIssue == nil && planSetupCompletion.isComplete
            && (isNewElephantoPlan || (hasScheduleChanges && newPlanExternalGateReady))
            && (!isNewElephantoPlan || (hasVisitedNewPlanScheduleInfo && hasChosenNewPlanSyncMode
                && (!newPlanArchiveSettingsRequired || hasConfirmedNewPlanArchiveSettings)))
    }

    // Read-only presentation state shown throughout the interface.
    @Published var status = "Choose folders, then install the schedule."
    @Published var scheduleSummary = "No schedule installed"
    @Published var lastRunSummary = "No completed backup recorded"
    @Published private(set) var latestCompletedRun: CompletedBackupRun?
    @Published private(set) var completedRuns: [CompletedBackupRun] = []
    @Published private(set) var activityEvents: [ElephantoActivityEvent] = []
    @Published private(set) var dashboardDataRevision: UInt64 = 0
    private var cachedHistoryDestinationStates: [DestinationBackupState]?
    private var cachedCalendarDestinationActivities: [CalendarDestinationActivity]?
    private var cachedArchivalPresentations: [String: ArchivalStatusPresentation] = [:]
    private var cachedArchivalReadiness: [String: ArchivalStatusPresentation] = [:]
    private var automaticArchivalScheduleInstalled = false
    private var completedArchivalReadiness: Set<String> = []
    private var pendingArchivalReadiness: Set<String> = []
    private var archivalReadinessPlanID: String?
    private var archivalReadinessConfiguration: Data?
    @Published private(set) var lastDailyRunSummary = "No run recorded"
    @Published private(set) var lastArchiveRunSummary = "No run recorded"
    @Published private(set) var pauseSummary: String?
    @Published var nextRunSummary = "Install a schedule to see the next run"
    @Published private(set) var scheduledNextRunSummary = "Install a schedule to see the next run"
    @Published var isWorking = false
    @Published private(set) var manualBackupScheduleID: String?
    @Published private(set) var manualBackupSource: String?
    @Published private(set) var manualBackupIsRetry = false
    @Published private(set) var manualBackupDestinationTarget: String?
    private var manualBackupProgressURL: URL?
    @Published private(set) var manualBackupIsArchiveRetry = false
    private var manualArchiveDestinationTarget: String?
    @Published private(set) var manualBackupProgressPhase: String?
    @Published private(set) var isCancellingManualBackup = false
    @Published private(set) var manualBackupDestinationIndex = 0
    @Published private(set) var manualBackupDestinationCount = 0
    @Published private(set) var manualBackupDestinationRole: String?
    private var manualBackupCancellationURL: URL?
    private var logsPreparationTask: Task<Void, Never>?

    /// Show actual execution state without guessing transfer totals or a completion time.
    var manualBackupProgressTitle: String {
        if isCancellingManualBackup { return manualBackupIsArchiveRetry ? "Cancelling archive…" : "Cancelling backup…" }
        if manualBackupIsArchiveRetry {
            switch manualBackupProgressPhase {
            case "waiting": return "Waiting for current backup…"
            case "checking": return "Checking archive folders…"
            case "archiving": return "Creating safety archive…"
            case "refreshing", "syncing": return "Refreshing destination…"
            default: return manualBackupDestinationIndex == 0 ? "Preparing archive…" : manualBackupIsRetry ? "Retrying archive…" : "Creating archive…"
            }
        }
        switch manualBackupProgressPhase {
        case "waiting": return "Waiting for current backup…"
        case "checking": return "Checking files…"
        case "syncing": return "Syncing files…"
        default: return manualBackupDestinationIndex == 0 ? "Preparing backup…" : "Waiting for worker status…"
        }
    }

    /// Operation ownership is the saved plan plus exact destination, including
    /// preparation. The shared working lock remains plan-wide for mutation safety.
    func manualBackupIsWorking(forPlanID planID: String?, target: String?) -> Bool {
        guard isWorking, let planID, manualBackupScheduleID == planID,
              let target, let active = manualBackupDestinationTarget else { return false }
        return URL(fileURLWithPath: target).standardizedFileURL.path
            == URL(fileURLWithPath: active).standardizedFileURL.path
    }

    var manualBackupStatusTitle: String {
        if isCancellingManualBackup { return "Cancelling" }
        switch manualBackupProgressPhase {
        case "waiting": return "Waiting"
        case "checking": return "Checking"
        case "syncing", "refreshing": return "Syncing"
        case "archiving": return "Archiving"
        default: return manualBackupDestinationIndex == 0 ? "Preparing" : "Working"
        }
    }

    func manualBackupProgressTitle(forPlanID planID: String?, target: String?) -> String? {
        guard manualBackupIsWorking(forPlanID: planID, target: target) else { return nil }
        let role = manualBackupDestinationRole ?? "Destination"
        return role + " · " + manualBackupProgressTitle
    }

    /// Hide only the prior storage headline for the exact operation being
    /// rechecked. Independent archive/access failures remain actionable.
    func manualBackupOwnsStorageFailure(_ reason: BackupFailureReason, forPlanID planID: String?, target: String) -> Bool {
        guard reason.kind == .storage, reason.operation == (manualBackupIsArchiveRetry ? .archive : .backup),
              let path = reason.path, manualBackupIsWorking(forPlanID: planID, target: target) else { return false }
        return URL(fileURLWithPath: path).standardizedFileURL.path == URL(fileURLWithPath: target).standardizedFileURL.path
    }

    func presentingManualBackupState(_ state: DestinationBackupState, forPlanID planID: String?) -> DestinationBackupState {
        guard manualBackupIsWorking(forPlanID: planID, target: state.target) else { return state }
        var result = state
        if let reason = result.failureReason, manualBackupOwnsStorageFailure(reason, forPlanID: planID, target: state.target) {
            result.failureReason = nil
        }
        if let reason = result.archiveFailureReason, manualBackupOwnsStorageFailure(reason, forPlanID: planID, target: state.target) {
            result.archiveFailureReason = nil
        }
        if result.recoveryFailure == nil { result.verification = manualBackupProgressTitle }
        return result
    }

    func manualArchiveProgressTitle(forPlanID planID: String?, target: String?) -> String? {
        guard isWorking, manualBackupIsArchiveRetry, let planID, let target,
              manualBackupScheduleID == planID, manualArchiveDestinationTarget == target else { return nil }
        return manualBackupProgressTitle
    }

    var manualBackupProgressDetail: String {
        if isCancellingManualBackup { return "Stopping this backup attempt. Files already copied are kept." }
        if manualBackupIsArchiveRetry, manualBackupProgressPhase == "waiting" {
            return "The current backup continues. This archive will run next; you can cancel this retry."
        }
        guard manualBackupDestinationIndex > 0, manualBackupDestinationCount > 0 else {
            return manualBackupIsArchiveRetry ? "Checking folders before creating an archive." : "Checking folders before copying files."
        }
        let role = manualBackupDestinationRole ?? ElephantoDestinationLabel.title(index: manualBackupDestinationIndex - 1)
        return manualBackupDestinationCount == 1 ? role
            : "\(role) · Destination \(manualBackupDestinationIndex) of \(manualBackupDestinationCount)"
    }

    /// Running presentation belongs to the initiating plan, even after selection changes.
    var selectedPlanIsWorking: Bool {
        guard isWorking else { return false }
        if let manualBackupScheduleID { return manualBackupScheduleID == selectedScheduleID }
        if let manualBackupSource { return manualBackupSource == source }
        return true // Supports presentation-only fixtures without a launched worker.
    }

    var canCancelManualBackup: Bool {
        selectedPlanIsWorking && manualBackupCancellationURL != nil && !isCancellingManualBackup
    }

    func cancelManualBackup() {
        guard canCancelManualBackup, let url = manualBackupCancellationURL else { return }
        do {
            try Data("cancel\n".utf8).write(to: url, options: .atomic)
            isCancellingManualBackup = true
        status = manualBackupIsArchiveRetry ? "Cancelling archive…" : "Cancelling backup…"
        } catch {
            alertMessage = ElephantoAlert(title: "Could Not Cancel Backup", message: error.localizedDescription, badge: .failure)
        }
    }
    @Published var fullDiskAccessGranted = false
    @Published var fullDiskAccessDenied = false
    private let fullDiskAccessOverride: Bool?
    private var fullDiskAccessRefreshTask: Task<Void, Never>?
    @Published private(set) var fullDiskAccessRefreshInProgress = false
    @Published private(set) var fullDiskAccessLastManualRefresh: Date?
    @Published private(set) var fullDiskAccessLastManualRefreshChanged = false
    private var fullDiskAccessStatusMeasured = false
    private var fullDiskAccessManualRefreshRequested = false
    private var scheduleSaveCheckAfterAlert: (planID: String, alertID: UUID)?
    private(set) var scheduleSavedCheck: ElephantoCheckmarkCue?
    @Published var alertMessage: ElephantoAlert? {
        didSet {
            if let pending = scheduleSaveCheckAfterAlert, oldValue?.id == pending.alertID {
                scheduleSaveCheckAfterAlert = nil
                if alertMessage == nil, selectedScheduleID == pending.planID,
                   !selectedScheduleIsPaused, !selectedScheduleIsStopped, !backupAutomationIsBlocked {
                    scheduleSavedCheck = ElephantoCheckmarkCue()
                }
            }
        }
    }
    @Published var syncState: BackupSyncState = .notScheduled
    @Published var lastBackupArchiveSize = "No archive recorded"
    @Published var totalBackupArchiveSize = "0 bytes"
    @Published var retainedArchiveCount = 0

    typealias ArchiveSizeSummary = (count: Int, totalSize: String, newestSize: String,
        newestIsProtected: Bool?, newestPath: String?)
    private struct ArchiveSummaryRequest: Equatable {
        let target: String
        let lineage: BackupArchiveLineage?
    }
    private let archiveSizeSummaryLoader: @Sendable (String, BackupArchiveLineage?) -> ArchiveSizeSummary
    private var archiveSummarySelection: ArchiveSummaryRequest?
    private var archiveSummaryReads: [String: (request: ArchiveSummaryRequest, token: UUID)] = [:]

    private let calendar: Calendar
    private let now: Date
    private let currentDateProvider: () -> Date
    private let homeDirectory: URL
    private let personalStorageHome: URL
    private let backupExclusionsURL: URL
    private let globalBackupControlURL: URL
    private let runtimeControlURLProvider: (InstalledSchedule) -> URL
    private let logDirectoryProvider: (InstalledSchedule) -> URL
    private let dailyAgentURLProvider: (InstalledSchedule) -> URL
    private let refreshAgentURLProvider: (InstalledSchedule) -> URL
    private let notificationPoster: (String) -> Void
    private let initialBackupStarter: ((BackupController) -> Void)?
    private let manualBackupTemporaryConfig: @Sendable () -> URL
    private let manualBackupExecutor: (@Sendable (String, [String]) -> Int32)?
    private let folderAvailabilityProbe: @Sendable ([String]) -> [String: Bool]
    private let folderAccessProbe: (String, FolderAccess.Endpoint) -> FolderAccess.Denial?
    private let backgroundServiceRunningOverride: (() -> Bool)?
    private let backgroundServicePreparer: (() throws -> Void)?
    @Published private(set) var scheduleInstallationIssue: String?
    @Published private(set) var isRecoveringInstalledSchedules = false
    private let installedScheduleLoader: @Sendable () throws -> [InstalledSchedule]
    private var scheduleRegistryGeneration = UUID()
    private var scheduleRecoveryTask: Task<Void, Never>?

    /// A native decision provider for isolated confirmation fixtures.
    var scheduleSelectionConfirmation: ((NSAlert) -> NSApplication.ModalResponse)?
    var scheduleSaveCheck: (@escaping ScheduleSaveCheck.Work) -> ScheduleSaveCheck.Result? = {
        ScheduleSaveCheck().run($0)
    }
    var scheduleSaveInstallation: (() -> Bool)?
    private var resolvingPlanSave = false
    @Published private(set) var planSaveRecoveryRequest: UUID?

    /// Stable, injectable reference date for calendar-style presentation.
    var presentationDate: Date { currentDateProvider() }
    var selectedCalendarConfig: BackupConfig? { selectedSchedule?.config }

    init(
        schedules suppliedSchedules: [InstalledSchedule]? = nil,
        installedScheduleLoader suppliedInstalledScheduleLoader: (@Sendable () throws -> [InstalledSchedule])? = nil,
        fullDiskAccessOverride: Bool? = nil,
        homeDirectoryOverride: URL? = nil,
        primaryBackupPreferencesOverride: UserDefaults? = nil,
        nowOverride: Date? = nil,
        currentDateProvider suppliedCurrentDateProvider: (() -> Date)? = nil,
        runtimeControlURLProvider suppliedRuntimeControlURLProvider: ((InstalledSchedule) -> URL)? = nil,
        logDirectoryProvider suppliedLogDirectoryProvider: ((InstalledSchedule) -> URL)? = nil,
        dailyAgentURLProvider suppliedDailyAgentURLProvider: ((InstalledSchedule) -> URL)? = nil,
        refreshAgentURLProvider suppliedRefreshAgentURLProvider: ((InstalledSchedule) -> URL)? = nil,
        notificationPoster: @escaping (String) -> Void = NotificationBridge.postSilently,
        initialBackupStarter: ((BackupController) -> Void)? = nil,
        manualBackupTemporaryConfig: @escaping @Sendable () -> URL = { BackupPaths.temporaryManualConfig() },
        manualBackupExecutor: (@Sendable (String, [String]) -> Int32)? = nil,
        backgroundServiceRunningOverride: (() -> Bool)? = nil,
        backgroundServicePreparer: (() throws -> Void)? = nil,
        globalBackupControlURLOverride: URL? = nil,
        folderAvailabilityProbe: @escaping @Sendable ([String]) -> [String: Bool] = { paths in
            Dictionary(uniqueKeysWithValues: Set(paths).map { path in
                var directory: ObjCBool = false
                return (path, FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue)
            })
        },
        folderAccessProbe: @escaping (String, FolderAccess.Endpoint) -> FolderAccess.Denial? = {
            FolderAccess.denial(at: $0, endpoint: $1)
        },
        archiveSizeSummaryLoader: @escaping @Sendable (String, BackupArchiveLineage?) -> ArchiveSizeSummary = {
            BackupController.archiveSizeSummary(target: $0, lineage: $1)
        },
        newPlanExternalChecker: @escaping @Sendable (NewPlanExternalPreflight.Request, NewPlanExternalPreflight.Source?, Bool) -> NewPlanExternalPreflight.Result = { NewPlanExternalPreflight.inspect($0, cachedSource: $1, forceSource: $2) }
    ) {
        self.fullDiskAccessOverride = fullDiskAccessOverride
        installedScheduleLoader = suppliedInstalledScheduleLoader ?? { try BackupController.loadInstalledSchedules() }
        calendar = Calendar.current
        if let nowOverride {
            now = nowOverride
            currentDateProvider = { nowOverride }
        } else if let suppliedCurrentDateProvider {
            let initialNow = suppliedCurrentDateProvider()
            now = initialNow
            currentDateProvider = suppliedCurrentDateProvider
        } else {
            now = Date()
            currentDateProvider = Date.init
        }
        homeDirectory = homeDirectoryOverride ?? BackupPaths.home
        let primaryBackupPreferences = primaryBackupPreferencesOverride
            ?? (homeDirectoryOverride == nil && !QAProfiles.enabled
                && ProcessInfo.processInfo.environment["ELEPHANTO_UI_TEST_HOME"] == nil ? UserDefaults.standard : nil)
        self.primaryBackupPreferences = primaryBackupPreferences
        primaryBackupFolderDefaults = PrimaryBackupFolderDefaults(primaryBackupPreferences)
        // Development schedules use an isolated home; personal storage review
        // still describes this Mac. Explicit QA homes isolate both operations.
        personalStorageHome = homeDirectoryOverride
            ?? (QAProfiles.enabled ? homeDirectory : FileManager.default.homeDirectoryForCurrentUser)
        archiveSecurity = ArchiveSecurityModel(support: homeDirectory.appendingPathComponent("Library/Application Support/Elephanto", isDirectory: true))
        backupExclusionsURL = homeDirectory
            .appendingPathComponent("Library/Application Support/Elephanto", isDirectory: true)
            .appendingPathComponent("backup-exclusions.json")
        globalBackupControlURL = globalBackupControlURLOverride ?? GlobalBackupControlStore.url(home: homeDirectory)
        do { allBackupsPaused = try GlobalBackupControlStore.read(at: globalBackupControlURL)?.isPaused == true }
        catch { globalBackupControlIssue = "Backup pause settings could not be read. Resume Elephanto to repair this preference. \(error.localizedDescription)" }
        protectedFolderAccessHolds = (try? ProtectedFolderAccessStore.read(at: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL))) ?? []
        runtimeControlURLProvider = suppliedRuntimeControlURLProvider ?? Self.defaultRuntimeControlURL
        logDirectoryProvider = suppliedLogDirectoryProvider ?? { schedule in
            schedule.usesLegacyAgents ? BackupPaths.logs : BackupPaths.scheduleLogs(id: schedule.id)
        }
        dailyAgentURLProvider = suppliedDailyAgentURLProvider ?? { schedule in
            schedule.usesLegacyAgents ? BackupPaths.dailyAgent : BackupPaths.dailyAgent(id: schedule.id)
        }
        refreshAgentURLProvider = suppliedRefreshAgentURLProvider ?? { schedule in
            schedule.usesLegacyAgents ? BackupPaths.refreshAgent : BackupPaths.refreshAgent(id: schedule.id)
        }
        self.notificationPoster = notificationPoster
        self.initialBackupStarter = initialBackupStarter
        self.manualBackupTemporaryConfig = manualBackupTemporaryConfig
        self.manualBackupExecutor = manualBackupExecutor
        self.folderAvailabilityProbe = folderAvailabilityProbe
        self.folderAccessProbe = folderAccessProbe
        self.newPlanExternalChecker = newPlanExternalChecker
        self.archiveSizeSummaryLoader = archiveSizeSummaryLoader
        self.backgroundServiceRunningOverride = backgroundServiceRunningOverride
        self.backgroundServicePreparer = backgroundServicePreparer
        let storedExclusions = BackupExclusionValues(Self.loadBackupExclusions(from: backupExclusionsURL))
        backupExclusionValues = storedExclusions
        savedBackupExclusionValues = storedExclusions
        // Step 1: Build safe defaults for a first launch.
        let home = homeDirectory
        let fallback = BackupConfig(
            source: home.appendingPathComponent("Documents").path,
            target: home.appendingPathComponent("Elephanto Backup").path,
            dailyHour: 23,
            dailyMinute: 0,
            weeklyWeekday: 1,
            weeklyHour: 8,
            weeklyMinute: 0,
            archiveRetention: 1,
            refreshEnabled: true,
            archiveFrequency: "weekly",
            monthlyDay: 1,
            notificationsEnabled: true,
            dailyStartDate: nil,
            dailyStopDate: nil
        )
        // Step 2: Load every independently installed plan, including the legacy single plan.
        let schedules: [InstalledSchedule]
        var installationIssue: String?
        if let suppliedSchedules { schedules = suppliedSchedules }
        else {
            do { schedules = try installedScheduleLoader() }
            catch { schedules = []; installationIssue = error.localizedDescription }
        }
        let selectedSchedule = schedules.first
        let loaded = selectedSchedule?.config ?? fallback
        let loadedFrequency = loaded.archiveFrequency ?? "weekly"

        // Step 3: Publish loaded values while clamping ranges accepted by the UI.
        // Folder paths only represent an active plan while its daily launch agent exists.
        let hasActiveSchedule = selectedSchedule != nil
        source = hasActiveSchedule ? loaded.source : ""
        target = hasActiveSchedule ? loaded.target : ""
        secondaryTarget = loaded.secondaryTarget ?? ""
        secondaryDestinationEnabled = !(loaded.secondaryTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        refreshEnabled = hasActiveSchedule ? loaded.archivesEnabled : false
        newPlanArchiveProtectionDefaultKeyID = hasActiveSchedule ? nil : archiveSecurity.defaultNewPlanKeyID
        archiveSecurityKeyID = hasActiveSchedule ? loaded.archiveSecurityKeyID : newPlanArchiveProtectionDefaultKeyID
        syncMode = loaded.resolvedSyncMode
        archiveFrequency = loadedFrequency
        weeklyWeekday = min(max(1, loaded.weeklyWeekday), 7)
        monthlyDay = min(max(1, loaded.monthlyDay ?? 1), 31)
        archiveStorageFolder = loaded.archiveStorageFolder
        archiveStorageFolders = loaded.archiveStorageFolders ?? [:]
        archiveEveryDays = min(max(1, loaded.archiveEveryDays ?? 1), 365)
        retention = min(max(1, loaded.archiveRetention), loadedFrequency == "monthly" ? 2 : 8)
        notificationsEnabled = loaded.notificationsEnabled ?? true
        requiresACPower = loaded.requiresACPower ?? false
        let legacyDailyTime = Self.time(hour: loaded.dailyHour, minute: loaded.dailyMinute,
                                        baseDate: now, calendar: calendar)
        dailyTime = legacyDailyTime
        dailyStartDate = loaded.dailyStartDate ?? legacyDailyTime
        dailyStopDate = loaded.dailyStopDate
        refreshTime = Self.time(hour: loaded.weeklyHour, minute: loaded.weeklyMinute,
                                baseDate: now, calendar: calendar)
        useDefaultDestination = hasActiveSchedule ? (loaded.useDefaultDestination ?? false) : primaryBackupFolderDefaults.enabled
        customDestination = loaded.customDestination ?? (hasActiveSchedule ? loaded.target : "")
        draftPrimaryBackupDefaults = hasActiveSchedule ? nil : primaryBackupFolderDefaults
        installedSchedules = schedules
        selectedScheduleID = selectedSchedule?.id
        isNewElephantoPlan = selectedSchedule == nil
        savedEditorConfig = config
        scheduleInstallationIssue = installationIssue
        if let installationIssue {
            alertMessage = ElephantoAlert(title: "Schedules Need Recovery",
                message: installationIssue + " Existing plans were kept. Restore access or free space, then reopen Elephanto to retry recovery.", badge: .recovery)
        }
        if suppliedSchedules == nil, installationIssue == nil,
           canMaintainScheduleService {
            repairInstalledAgentsIfNeeded(schedules)
            removeOrphanedScheduleAgents(knownSchedules: schedules)
        }
        // Step 4: Derive installed/next/last status from launch-agent and log files.
        refreshScheduleStatus()
        if let fullDiskAccessOverride {
            // UI snapshots and previews must not depend on the host's TCC database.
            fullDiskAccessGranted = fullDiskAccessOverride
            fullDiskAccessDenied = !fullDiskAccessOverride
            fullDiskAccessStatusMeasured = true
        } else {
            refreshFullDiskAccessStatus()
        }
        archiveProtectionObservation = archiveSecurity.$settings.dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                self.adoptNewPlanArchiveProtectionDefaultIfUntouched()
                self.invalidateDestinationHistoryCache()
                self.refreshScheduleStatus()
            }
        if archiveSecurity.settings.envelopes.contains(where: { $0.encryptionPublicKey == nil }) {
            Task { [weak self] in await self?.archiveSecurity.prepareLegacyProtection() }
        }
    }

    /// Converts stored hour/minute integers into the Date value required by DatePicker.
    private func time(hour: Int, minute: Int) -> Date {
        Self.time(hour: hour, minute: minute, baseDate: now, calendar: calendar)
    }

    private static func time(hour: Int, minute: Int, baseDate: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: baseDate) ?? baseDate
    }

    /// Loads the current config first, then tries the pre-Elephanto legacy location.
    private static func loadConfig() -> BackupConfig? {
        guard let data = (try? Data(contentsOf: BackupPaths.config))
                ?? (try? Data(contentsOf: BackupPaths.legacyConfig)) else { return nil }
        return try? JSONDecoder().decode(BackupConfig.self, from: data)
    }

    private static func loadBackupExclusions(from url: URL) -> BackupExclusionSettings {
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(BackupExclusionSettings.self, from: data)
        else { return .disabled }
        return settings
    }

    /// Discovers installed per-plan configurations and preserves the pre-migration plan.
    nonisolated private static func loadInstalledSchedules() throws -> [InstalledSchedule] {
        try ScheduleInstallationStore.read(jobs: BackupPaths.jobs) { try loadInstalledSchedulesUnlocked() }
    }

    nonisolated private static func loadInstalledSchedulesUnlocked() throws -> [InstalledSchedule] {
        var schedules = try readInstalledSchedules(at: BackupPaths.schedules) { id in
            try installedAgentExists(label: BackupPaths.agentLabel(id: id, mode: "daily"))
                || installedAgentExists(label: BackupPaths.agentLabel(id: id, mode: "refresh"))
        }
        let hasLegacyAgent = try installedAgentExists(label: "com.elephanto.daily")
            || installedAgentExists(label: "com.elephanto.refresh")
        if hasLegacyAgent {
            // A legacy installation without readable configuration is unavailable,
            // never a fresh empty profile or a reason to remove its jobs.
            let file = try scheduleAgentExists(BackupPaths.config) ? BackupPaths.config : BackupPaths.legacyConfig
            let config = try JSONDecoder().decode(BackupConfig.self, from: Data(contentsOf: file))
            schedules.append(InstalledSchedule(id: "legacy", config: config, usesLegacyAgents: true))
        }
        return schedules.sorted { $0.config.source.localizedStandardCompare($1.config.source) == .orderedAscending }
    }

    nonisolated private static func installedAgentExists(label: String) throws -> Bool {
        // Check both exact locations; fileExists would turn a denied legacy
        // lookup into a missing job and could silently omit an installed plan.
        try scheduleAgentExists(BackupPaths.agents.appendingPathComponent(label + ".plist"))
            || scheduleAgentExists(BackupPaths.managedAgent(label: label))
    }

    nonisolated private static func scheduleAgentExists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        let code = errno
        guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        return false
    }

    /// Publish only complete discoveries. A failed peer must never disappear
    /// from the saved-plan registry while other records remain readable.
    nonisolated static func readInstalledSchedules(at directory: URL,
                                      hasAgent: (String) throws -> Bool) throws -> [InstalledSchedule] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            // Only a genuinely absent registry is a first-use empty profile.
            // A file, denied access or corrupt directory must propagate.
            var info = stat()
            if lstat(directory.path, &info) != 0, errno == ENOENT { return [] }
            throw error
        }
        return try files.filter { $0.pathExtension == "json" }.map { file in
            let id = file.deletingPathExtension().lastPathComponent
            return (file, id)
        }.filter { try hasAgent($0.1) }.map { file, id in
            let config = try JSONDecoder().decode(BackupConfig.self, from: Data(contentsOf: file))
            return InstalledSchedule(id: id, config: config, usesLegacyAgents: false)
        }.sorted { $0.config.source.localizedStandardCompare($1.config.source) == .orderedAscending }
    }

    /// Creates a serializable snapshot from the current published UI state.
    var defaultArchiveStorageLocations: [String] {
        config.destinationTargets.filter { !$0.isEmpty }.map { BackupPaths.archiveStorageRoot(target: $0).path }
    }

    var customArchiveStorageLocations: [String?] {
        config.destinationTargets.map { config.customArchiveStorageFolder(for: $0) }
    }

    func resetArchiveStorageFolders() {
        rejectedPlanPick = nil
        archiveStorageFolder = nil
        archiveStorageFolders = [:]
        archiveStorageSelectionPending = false
    }

    private var config: BackupConfig {
        let daily = calendar.dateComponents([.hour, .minute], from: dailyStartDate)
        let refresh = calendar.dateComponents([.hour, .minute], from: refreshTime)
        return BackupConfig(
            source: source,
            target: target,
            secondaryTarget: secondaryDestinationEnabled ? secondaryTarget : nil,
            dailyHour: daily.hour ?? 23,
            dailyMinute: daily.minute ?? 0,
            weeklyWeekday: weeklyWeekday,
            weeklyHour: refresh.hour ?? 8,
            weeklyMinute: refresh.minute ?? 0,
            archiveRetention: min(max(1, retention), retentionLimit),
            refreshEnabled: syncMode == .archiveOnly ? true : refreshEnabled,
            archiveFrequency: archiveFrequency,
            monthlyDay: monthlyDay,
            notificationsEnabled: notificationsEnabled,
            requiresACPower: requiresACPower,
            dailyStartDate: dailyStartDate,
            dailyStopDate: dailyStopDate,
            // Save a concrete folder. The Advanced preference never redirects a saved plan.
            useDefaultDestination: useDefaultDestination && draftPrimaryBackupDefaults == nil,
            customDestination: useDefaultDestination && draftPrimaryBackupDefaults == nil ? customDestination : target,
            syncMode: syncMode,
            archiveSecurityKeyID: archiveSecurityKeyID,
            archiveEveryDays: min(max(archiveEveryDays, 1), 365),
            archiveStorageFolder: archiveStorageFolder,
            archiveStorageFolders: archiveStorageFolders.isEmpty ? nil : archiveStorageFolders.filter { key, _ in
                key == target || (secondaryDestinationEnabled && key == secondaryTarget)
            }
        )
    }

    /// Monthly archives are intentionally capped more tightly because each copy is larger-lived.
    var retentionLimit: Int { archiveFrequency == "monthly" ? 2 : 8 }

    var selectedScheduleSyncMode: BackupSyncMode {
        selectedSchedule?.config.resolvedSyncMode ?? syncMode
    }

    var selectedSchedulePrimaryHistoryLabel: String {
        "Elephanto \(selectedScheduleSyncMode.title)"
    }

    var cleanupSavingsURL: URL { CacheCleanupSavingsLedger.url(home: homeDirectory) }

    var personalCacheRoot: URL {
        personalStorageHome.appendingPathComponent("Library/Caches", isDirectory: true)
    }

    var selectedScheduleArchiveHistoryLabel: String {
        selectedScheduleSyncMode == .archiveOnly ? "Elephanto Archive Only" : "\(selectedScheduleSyncMode.title) archival"
    }

    /// Keeps the managed destination visible even though its row is read-only.
    var displayedDestination: String {
        target
    }

    /// Dashboard paths describe installed plans, not draft Elephanto Plan values.
    var activeBackupSource: String {
        selectedSchedule?.config.source ?? ""
    }

    var activeBackupDestination: String {
        selectedSchedule?.config.target ?? ""
    }

    var activeBackupDestinations: [String] {
        selectedSchedule?.config.destinationTargets ?? []
    }

    private var selectedSchedule: InstalledSchedule? {
        guard let selectedScheduleID else { return nil }
        return installedSchedules.first { $0.id == selectedScheduleID }
    }

    var selectedScheduleSource: String {
        selectedSchedule?.config.source ?? "Source unavailable"
    }

    var selectedScheduleDestination: String {
        selectedSchedule?.config.target ?? ""
    }

    var selectedScheduleDestinations: [String] {
        selectedSchedule?.config.destinationTargets ?? []
    }

    var unavailableDestinationRole: String? {
        for (index, path) in selectedScheduleDestinations.enumerated() {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                || !isDirectory.boolValue {
                return index == 0 ? "Primary" : "Secondary"
            }
        }
        return nil
    }

    var destinationAvailabilitySummary: String? {
        switch syncState {
        case .destinationUnavailable, .active, .scheduled: break
        default: return nil
        }
        guard let role = unavailableDestinationRole else { return nil }
        return "\(ElephantoDestinationLabel.title(role: role)) is unavailable. Reconnect its drive or choose the folder again to resume."
    }

    func nextRunSummary(for destination: DestinationBackupState?) -> String {
        guard let destination else { return nextRunSummary }
        guard destination.isCurrent else { return "No scheduled runs for this former destination" }
        if syncState == .sourceUnavailable || (syncState == .accessRequired && folderAccessEndpoint == .source)
            || selectedScheduleIsPaused || selectedScheduleIsStopped {
            return nextRunSummary
        }
        if let reason = destination.failureReason {
            if reason.kind == .storage { return "Waiting for enough destination storage." }
            if reason.kind == .missingFolder && reason.path == destination.target {
                return "Waiting for destination folder."
            }
            return "\(reason.title). \(reason.recovery)"
        }
        return scheduledNextRunSummary
    }

    /// Uses the saved plan and selected destination, independent of draft edits
    /// and the Live watcher summary shown below the status cards.
    func nextArchiveRunSummary(for destination: DestinationBackupState, hourFormat: String) -> String {
        guard selectedScheduleUsesArchives else { return "Not enabled" }
        guard destination.isCurrent else { return "Destination removed" }
        if selectedScheduleIsStopped { return "Stopped" }
        if selectedScheduleIsPaused { return "Paused" }
        let status = archivalStatus(for: destination)
        guard status.phase == .scheduled else { return status.title }
        guard let date = selectedScheduleNextArchiveDate else { return "No run scheduled" }
        let value = BackupTimeDisplay.dateTime(date, format: hourFormat)
        return selectedScheduleHasPendingSkip && selectedScheduleSyncMode != .snapshot
            ? value + " · Skipped" : value
    }

    func archivalStatus(for destination: DestinationBackupState? = nil) -> ArchivalStatusPresentation {
        guard let schedule = selectedSchedule else {
            return .init(phase: .disabled, title: "Archival not enabled", detail: "")
        }
        let target = destination?.target ?? schedule.config.target
        let reason = destination?.archiveFailureReason ?? destination?.failureReason
        let key = [target, reason?.title ?? "", reason?.detail ?? "", String(destination?.isCurrent ?? true),
                   String(selectedPlanIsWorking), String(manualBackupIsArchiveRetry),
                   String(automaticArchivalScheduleInstalled)].joined(separator: "\u{1F}")
        if let cached = cachedArchivalPresentations[key] { return cached }
        let value = makeArchivalStatus(schedule: schedule, destination: destination, target: target)
        cachedArchivalPresentations[key] = value
        return value
    }

    private func makeArchivalStatus(schedule: InstalledSchedule, destination: DestinationBackupState?, target: String) -> ArchivalStatusPresentation {
        let config = schedule.config.configured(forDestination: target)
        guard config.archivesEnabled else { return .init(phase: .disabled, title: "Archival not enabled", detail: "") }
        if destination?.isCurrent == false || selectedScheduleIsStopped {
            return .init(phase: .stopped, title: "Archival stopped", detail: "No automatic archives are scheduled for this destination.")
        }
        func hold(_ detail: String) -> ArchivalStatusPresentation {
            .init(phase: .onHold, title: "Archival on hold", detail: detail)
        }
        if backupAutomationIsBlocked { return hold(globalBackupControlIssue ?? "Elephanto is paused. Resume it to allow automatic archival.") }
        if let reason = destination?.archiveFailureReason, reason.kind == .archiveVerification {
            return .init(phase: .onHold, title: reason.title, detail: reason.message)
        }
        let readiness = archivalReadiness(schedule: schedule, target: target)
        guard readiness.phase == .scheduled else { return readiness }
        if selectedPlanIsWorking && manualBackupIsArchiveRetry {
            return .init(phase: .running, title: "Archival retrying", detail: "Completion is not yet confirmed.")
        }
        if let reason = destination?.archiveFailureReason ?? destination?.failureReason, reason.operation == .archive {
            let advice = automaticArchivalScheduleInstalled
                ? "Automatic retry is pending; repeated failures retry less frequently."
                : "No automatic archive is scheduled. Choose Retry archive to retry manually."
            return .init(phase: .failed, title: "Archival failed",
                detail: reason.title + ". " + advice + " Existing archives are kept.")
        }
        return .init(phase: .scheduled, title: "Archival scheduled", detail: "")
    }

    /// SwiftUI only reads an in-memory snapshot. Control locks, disconnected
    /// drives, capacity and power probes must never run inside a view getter.
    private func archivalReadiness(schedule: InstalledSchedule, target: String) -> ArchivalStatusPresentation {
        if !completedArchivalReadiness.contains(target), pendingArchivalReadiness.insert(target).inserted {
            let revision = dashboardDataRevision
            let primary = runtimeControlURLProvider(schedule)
            let runtime = target == schedule.config.target ? primary : BackupPaths.destinationRuntimeControl(primary: primary, target: target)
            let config = schedule.config.configured(forDestination: target)
            let date = currentDateProvider()
            let automaticRetryScheduled = automaticArchivalScheduleInstalled
            Task { [weak self] in
                let value = await Task.detached(priority: .utility) {
                    Self.readArchivalReadiness(config: config, runtime: runtime, at: date,
                        automaticRetryScheduled: automaticRetryScheduled)
                }.value
                guard let self, self.dashboardDataRevision == revision,
                      self.selectedScheduleID == schedule.id else { return }
                self.objectWillChange.send()
                self.cachedArchivalReadiness[target] = value
                self.completedArchivalReadiness.insert(target)
                self.pendingArchivalReadiness.remove(target)
                self.cachedArchivalPresentations.removeAll()
            }
        }
        // Retain a matching last observation during routine refreshes so a fast
        // probe cannot repeatedly collapse and reinsert a visible hold notice.
        return cachedArchivalReadiness[target]
            ?? .init(phase: .checking, title: "Checking archival status…", detail: "")
    }

    nonisolated private static func readArchivalReadiness(config: BackupConfig, runtime: URL, at date: Date,
                                                        automaticRetryScheduled: Bool) -> ArchivalStatusPresentation {
        func hold(_ cause: String, retryAdvice: String? = nil) -> ArchivalStatusPresentation {
            let advice = automaticRetryScheduled ? (retryAdvice ?? "")
                : "No automatic archive is scheduled. Activate this plan to enable automatic archival."
            return .init(phase: .onHold, title: "Archival on hold",
                detail: cause + (advice.isEmpty ? "" : " " + advice))
        }
        let control: ScheduleRuntimeControl
        do {
            control = try RuntimeControlStore.read(from: runtime).map { try JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
        } catch {
            return .init(phase: .onHold, title: "Schedule controls need attention",
                detail: "Automatic archival waits until this plan’s controls can be read safely.",
                isScheduleControlsFailure: true)
        }
        if control.isPaused, control.pausedUntil.map({ date < $0 }) ?? true { return hold(ManagedScheduleDelayReason.planPaused.archiveDetail) }
        var directory: ObjCBool = false
        if !BackupSafety.savedVolumeIsMounted(for: config.target) || !FileManager.default.fileExists(atPath: config.target, isDirectory: &directory) || !directory.boolValue {
            return hold(ManagedScheduleDelayReason.destinationUnavailable.archiveDetail, retryAdvice: "The pending archive retries automatically when it returns.")
        }
        if config.requiresACPower == true && !ManagedScheduleReadiness.onACPower() {
            return hold("Waiting for a power adapter.", retryAdvice: "The pending archive retries automatically when connected.")
        }
        if let delay = ManagedScheduleReadiness.archivalDelay(config: config, control: control) {
            if delay == .archiveVerification {
                return .init(phase: .onHold, title: "Archive verification needs attention", detail: delay.archiveDetail)
            }
            return hold(delay.archiveDetail, retryAdvice: "The pending archive retries automatically when this condition clears.")
        }
        return .init(phase: .scheduled, title: "Archival scheduled", detail: "")
    }

    /// Connectivity recovery clears its own warning; only a completed backup clears a backup failure.
    nonisolated private static func destinationVerification(
        events: [ElephantoActivityEvent], lastRun: Date?, lastArchive: Date?, currentTarget: String? = nil,
        source: String = ""
    ) -> String {
        let lastSuccess = [lastRun, lastArchive].compactMap { $0 }.max()
        let cancelledArchive = events.filter { $0.kind == .archiveRetryCancelled }.map(\.date).max()
        let archiveValidation = events.filter(\.resolvesArchiveOperationFailure).map(\.date).max()
        let unresolvedFailures = events.filter { $0.kind == .backupFailed }.contains { event in
            if BackupFailureReason.diagnostic(event.detail, source: "", target: "").kind == .backupInProgress { return false }
            if FolderAccess.isResolvedRootDiagnostic(event.detail, at: event.date,
                source: source, target: currentTarget ?? "", events: events) { return false }
            let archive = BackupFailureReason.operation(in: event.title) == .archive
            let cutoff = archive ? [archiveValidation, cancelledArchive].compactMap { $0 }.max() : lastSuccess
            return cutoff.map { event.date > $0 } ?? true
        }
        let lastUnavailable = events.filter { $0.kind == .destinationUnavailable }.map(\.date).max()
        let lastRecovered = events.filter { $0.kind == .destinationRecovered }.map(\.date).max()
        let lastAccessDenied = events.filter { $0.kind == .destinationAccessDenied }.map(\.date).max()
        let lastAccessRestored = events.filter { $0.kind == .destinationAccessRestored }.map(\.date).max()
        let unresolvedBackupFailure = unresolvedFailures
        let unresolvedUnavailable = lastUnavailable.map { unavailable in
            [lastSuccess, lastRecovered].compactMap { $0 }.max().map { unavailable > $0 } ?? true
        } ?? false
        let unresolvedAccessDenial = lastAccessDenied.map { denied in
            [lastSuccess, lastAccessRestored].compactMap { $0 }.max().map { denied > $0 } ?? true
        } ?? false
        if unresolvedBackupFailure || unresolvedUnavailable || unresolvedAccessDenial {
            return "Needs attention"
        }
        if let lastSuccess {
            return "Last successful backup · " + BackupTimeDisplay.dateTime(lastSuccess, format: "12")
        }
        if let currentTarget {
            var isDirectory: ObjCBool = false
            let connected = FileManager.default.fileExists(atPath: currentTarget, isDirectory: &isDirectory)
                && isDirectory.boolValue
            return connected ? "Connected · awaiting backup" : "Needs attention"
        }
        return "No backup recorded"
    }

    var selectedDestinationBackupStates: [DestinationBackupState] {
        guard let schedule = selectedSchedule else { return [] }
        return Self.destinationBackupStates(for: schedule, base: logDirectory(for: schedule), automaticArchiveKeyIDs: automaticArchiveKeyIDs,
            runtimeControlURLs: runtimeControlURLs(for: schedule),
            accessHoldsURL: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL))
    }

    /// Use only current paths and failures newer than a completed backup. This
    /// reader is also used by Dashboard's background discovery, per destination.
    nonisolated static func recordedFailureReason(config: BackupConfig, logs: URL,
        events: [ElephantoActivityEvent], since: Date? = nil, automaticArchiveKeyIDs: Set<String> = [], onlyArchive: Bool = false,
        includeTransientAttempts: Bool = true, checkCurrentFolders: Bool = true, mountedVolumes: [String]? = nil,
        historicalSourceAccessThrough: Date? = nil) -> BackupFailureReason? {
        if checkCurrentFolders && !onlyArchive {
            for (path, endpoint) in [(config.source, FolderAccess.Endpoint.source), (config.target, .destination)] {
                if let offline = BackupFailureReason.unavailableVolume(path: path, endpoint: endpoint, mountedVolumes: mountedVolumes) { return offline }
            }
        }
        // A denied parent can make stat/fileExists fail too. Explicit access
        // evidence must not be relabeled as a moved or deleted folder.
        if !onlyArchive, let denial = FolderAccess.latestOutstandingForPresentation(in:
            events.filter { event in
                !(event.kind == .sourceAccessDenied && historicalSourceAccessThrough.map { event.date <= $0 } == true
                    && FolderAccess.isSourceRootDiagnostic(event.detail, source: config.source))
            }), since.map({ denial.date >= $0 }) ?? true {
            return .diagnostic(denial.detail, source: config.source, target: config.target)
        }
        // Discovery alone is not a failed operation. Current filesystem checks
        // explain a recorded outage or a just-failed manual run.
        let hasRecordedOutage = events.contains {
            [.sourceUnavailable, .destinationUnavailable, .backupFailed].contains($0.kind)
        }
        for (path, endpoint) in [(config.source, FolderAccess.Endpoint.source), (config.target, .destination)] where checkCurrentFolders && !onlyArchive && (since != nil || hasRecordedOutage) {
            var directory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || !directory.boolValue {
                return .missingFolder(path: path, endpoint: endpoint)
            }
        }
        let backupSuccess = events.filter {
            [.manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded].contains($0.kind)
        }.map(\.date).max()
        let archiveSuccess = events.filter(\.resolvesArchiveOperationFailure).map(\.date).max()
        let cancelledArchive = events.filter { $0.kind == .archiveRetryCancelled }.map(\.date).max()
        func unresolved(_ date: Date, operation: BackupFailureReason.Operation) -> Bool {
            let archiveCutoff = [archiveSuccess, cancelledArchive].compactMap { $0 }.max()
            // An immediate failure can share the start's serialized millisecond.
            // Completed outcomes still use a strict cutoff.
            if let since, date < Date(timeIntervalSince1970: floor(since.timeIntervalSince1970 * 1000) / 1000) { return false }
            let cutoff = operation == .archive ? archiveCutoff : backupSuccess
            return cutoff.map { date > $0 } ?? true
        }
        let excludeDeferredAttempts = since == nil || !includeTransientAttempts
        var candidates: [(Date, String, BackupFailureReason.Operation)] = events.compactMap { event in
            guard event.kind == .backupFailed else { return nil }
            if historicalSourceAccessThrough.map({ event.date <= $0 }) == true && FolderAccess.isSourceRootDiagnostic(event.detail, source: config.source) { return nil }
            if FolderAccess.isResolvedRootDiagnostic(event.detail, at: event.date,
                source: config.source, target: config.target, events: events) { return nil }
            if excludeDeferredAttempts, BackupFailureReason.isBackupInProgressDiagnostic(event.detail) { return nil }
            let operation = BackupFailureReason.operation(in: event.title)
            if onlyArchive && operation != .archive { return nil }
            return unresolved(event.date, operation: operation) ? (event.date, event.detail, operation) : nil
        }
        for name in ["daily-error.log", "live-error.log", "refresh-error.log", "archive-error.log", "manual-error.log"] {
            let url = logs.appendingPathComponent(name)
            // Filter before choosing the newest record. A deferred attempt must
            // not hide an unresolved genuine failure in the same log channel.
            guard let record = ElephantoDiagnosticLog.recentRecord(at: url, since: since, accepting: { text in
                !excludeDeferredAttempts || !BackupFailureReason.isBackupInProgressDiagnostic(text)
            }) else { continue }
            let date = record.date, message = record.message
            if historicalSourceAccessThrough.map({ date <= $0 }) == true && FolderAccess.isSourceRootDiagnostic(message, source: config.source) { continue }
            if FolderAccess.isResolvedRootDiagnostic(message, at: date,
                source: config.source, target: config.target, events: events) { continue }
            let operation: BackupFailureReason.Operation = ["refresh-error.log", "archive-error.log"].contains(name) ? .archive : .backup
            if onlyArchive && operation != .archive { continue }
            if unresolved(date, operation: operation) { candidates.append((date, message, operation)) }
        }
        guard let candidate = candidates.max(by: { $0.0 < $1.0 }) else { return nil }
        var reason = BackupFailureReason.diagnostic(candidate.1, source: config.source, target: config.target)
        if config.isLive, candidate.2 == .backup, reason.kind != .backupInProgress,
           BackupPaths.destinationIsBusy(config.target) {
            return BackupFailureReason(kind: .backupInProgress, title: "Backup recovery in progress",
                detail: "Elephanto Live is checking file contents or transferring changes after a failed backup. Checking large folders can take time before any files are copied. The earlier failure stays in History until a backup succeeds.",
                recovery: "Let this attempt finish. Open Logs for details. Retry becomes available when this operation releases the destination.",
                path: config.target)
        }
        reason.operation = candidate.2
        return reason.resolvingAutomaticArchiveProtection(isReady: config.archiveSecurityKeyID.map(automaticArchiveKeyIDs.contains) ?? false)
    }

    /// Only positive evidence of transferred source changes advances the sync date.
    /// Older Snapshot completion events did not distinguish unchanged checks.
    nonisolated static func lastChangedSync(in events: [ElephantoActivityEvent]) -> Date? {
        events.filter(\.recordsChangedSourceSync).map(\.date).max()
    }

    nonisolated static func defaultRuntimeControlURL(for schedule: InstalledSchedule) -> URL {
        if schedule.usesLegacyAgents {
            let config = FileManager.default.fileExists(atPath: BackupPaths.config.path) ? BackupPaths.config : BackupPaths.legacyConfig
            return BackupPaths.runtimeControl(forConfigURL: config)
        }
        return BackupPaths.scheduleRuntimeControl(id: schedule.id)
    }

    nonisolated static func defaultRuntimeControlURLs(for schedule: InstalledSchedule) -> [URL] {
        let primary = defaultRuntimeControlURL(for: schedule)
        return schedule.config.destinationTargets.map { $0 == schedule.config.target
            ? primary : BackupPaths.destinationRuntimeControl(primary: primary, target: $0) }
    }

    /// Persistent controls, rather than old log text, establish this hold. A
    /// successful Live transfer does not prove that archival may resume.
    nonisolated static func archiveVerificationFailure(config: BackupConfig, control: ScheduleRuntimeControl?) -> BackupFailureReason? {
        let storage = BackupPaths.archiveWriteRoot(target: config.target, lineage: config.archiveDestinations?[config.target])
        guard config.archivesEnabled, let wait = control?.archiveVerificationWait,
              wait.matches(source: config.source, target: config.target, storagePath: storage.path,
                keyID: config.archiveSecurityKeyID) else { return nil }
        return BackupFailureReason(kind: .archiveVerification, title: "Archive verification needs attention",
            detail: wait.reason.isEmpty ? "The archive could not be verified. Existing archives were kept." : String(wait.reason.prefix(4096)),
            recovery: "Automatic archives are on hold for this destination. Open Logs to review the recorded error, then choose Retry archive."
                + (config.isLive ? " Live mirroring can continue." : ""), path: config.target, operation: .archive)
    }

    /// A current lane's persisted capacity gate is not a permission failure or
    /// a successful backup. Match source, destination and storage before use.
    nonisolated static func capacityFailure(config: BackupConfig, control: ScheduleRuntimeControl?, archive: Bool,
        capacity: (URL) -> Int64? = BackupSafety.availableCapacity) -> BackupFailureReason? {
        guard !archive || config.archivesEnabled,
              let wait = archive ? control?.archiveCapacityWait : control?.syncCapacityWait else { return nil }
        let storage = archive ? BackupPaths.archiveWriteRoot(target: config.target,
            lineage: config.archiveDestinations?[config.target]) : URL(fileURLWithPath: config.target)
        guard BackupSafety.savedVolumeIsMounted(for: storage.path),
              wait.source == config.source, wait.target == config.target, wait.requiredBytes > 0,
              wait.storagePath.map({ BackupSafety.canonicalPath($0) == BackupSafety.canonicalPath(storage.path) }) ?? true else { return nil }
        let available = capacity(storage)
        guard wait.isWaiting(source: config.source, target: config.target, available: available, storagePath: storage.path) else { return nil }
        return .capacityWait(required: wait.requiredBytes, available: available, target: config.target, archive: archive)
    }

    /// Resolve the event’s original endpoint from its retained typed journal
    /// record. Current editor text or a later context cannot rename that path.
    nonisolated private static func recordedAccessPath(_ event: ElephantoActivityEvent, at log: URL) -> String? {
        guard [.sourceAccessDenied, .destinationAccessDenied].contains(event.kind),
              ElephantoPlanHistory.hasContext(log),
              let records = try? ElephantoPlanHistory.records(in: ElephantoPlanHistory.root(for: log)) else { return nil }
        let paths = Set(records.filter { $0.event.id == event.id }.map {
            event.kind == .sourceAccessDenied ? $0.source : $0.destination
        }.filter { !$0.isEmpty })
        return paths.count == 1 ? paths.first : nil
    }

    nonisolated private static func sourceAccessReason(path: String, title: String, message: String) -> BackupFailureReason {
        let canonical = FolderAccess.Denial(path: path, endpoint: .source)
        let permission = BackupFailureReason.diagnostic(canonical.detail, source: path, target: "")
        let detail = FolderAccess.isSourceRootDiagnostic(message, source: path)
            ? "macOS denied reading the saved Source folder." : message
        return .init(kind: .permission, title: title, detail: detail, recovery: permission.recovery, path: path)
    }

    /// Shared disk reader; Restore calls it from its discovery task, never its view body.
    nonisolated static func destinationBackupStates(for schedule: InstalledSchedule,
                                                    base: URL, automaticArchiveKeyIDs: Set<String> = [],
                                                    includeArchiveMetadata: Bool = true,
                                                    runtimeControlURLs: [URL]? = nil,
                                                    accessHoldsURL: URL? = nil,
                                                    capacity: (URL) -> Int64? = BackupSafety.availableCapacity) -> [DestinationBackupState] {
        let urls = runtimeControlURLs ?? defaultRuntimeControlURLs(for: schedule)
        let payloads = (try? RuntimeControlStore.readAll(from: urls)) ?? []
        let controls = payloads.map { data in data.flatMap { try? JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } }
        let holdURL = accessHoldsURL ?? ProtectedFolderAccessStore.url(globalControlURL: GlobalBackupControlStore.url(home: BackupPaths.home))
        let recordedHolds = try? ProtectedFolderAccessStore.readRecorded(at: holdURL)
        let activeHolds = try? ProtectedFolderAccessStore.read(at: holdURL)
        let controlPairs = Array(zip(urls, controls))
        let primaryEvents = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: base))
        let typedSourceDenial = FolderAccess.outstanding(in: primaryEvents.filter {
            [.sourceAccessDenied, .sourceAccessRestored].contains($0.kind)
        })
        let typedSourcePath = typedSourceDenial.flatMap { event in
            recordedAccessPath(event, at: ElephantoActivityHistory.file(in: base))
                ?? (FolderAccess.isSourceRootDiagnostic(event.detail, source: schedule.config.source)
                    ? schedule.config.source : nil)
        }
        let sourceIncidents = primaryEvents.filter {
            [.sourceAccessDenied, .sourceAccessRestored, .sourceUnavailable, .sourceRecovered].contains($0.kind)
        }
        let historicalSourceDate: Date? = urls.count == schedule.config.destinationTargets.count
            && recordedHolds != nil && activeHolds != nil
            ? FolderAccess.sourceRetryHistoricalDate(source: schedule.config.source,
                denial: FolderAccess.outstanding(in: primaryEvents.filter {
                    [.sourceAccessDenied, .sourceAccessRestored].contains($0.kind)
                }), controls: controlPairs, recordedHolds: recordedHolds ?? [], activeHolds: activeHolds ?? []) : nil
        return schedule.config.destinationTargets.enumerated().map { index, destination in
            let directory = BackupPaths.destinationLogs(base: base, target: destination, isPrimary: index == 0)
            let events = index == 0 ? primaryEvents : ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: directory))
            let runKinds: Set<ElephantoActivityEvent.Kind> = [.manualBackupSucceeded, .dailySyncSucceeded]
            let lastRun = events.filter { runKinds.contains($0.kind) }.map(\.date).max()
            let lastArchive = events.filter { $0.kind == .backupRefreshSucceeded }.map(\.date).max()
            let verificationEvents = events.filter { event in
                !(event.kind == .backupFailed && historicalSourceDate.map { event.date <= $0 } == true
                    && FolderAccess.isSourceRootDiagnostic(event.detail, source: schedule.config.source))
            }
            let verification = Self.destinationVerification(
                events: verificationEvents, lastRun: lastRun, lastArchive: lastArchive,
                currentTarget: destination, source: schedule.config.source
            )
            let archiveSummary = includeArchiveMetadata
                ? Self.archiveSizeSummary(target: destination, lineage: schedule.config.archiveDestinations?[destination])
                : (count: 0, totalSize: "Not measured", newestSize: "Not measured", newestIsProtected: Bool?.none, newestPath: String?.none)
            let combinedEvents = (events + (index == 0 ? [] : sourceIncidents)).sorted { $0.date > $1.date }
            let laneConfig = schedule.config.configured(forDestination: destination)
            var failureReason = Self.recordedFailureReason(
                config: laneConfig, logs: directory, events: combinedEvents, automaticArchiveKeyIDs: automaticArchiveKeyIDs,
                historicalSourceAccessThrough: historicalSourceDate)
            var sourceFailure: BackupFailureReason?
            let sourceIsOffline = failureReason?.kind == .unavailableVolume
                && failureReason?.path.map(BackupPaths.destinationIdentity) == BackupPaths.destinationIdentity(laneConfig.source)
            if let denial = typedSourceDenial, let deniedPath = typedSourcePath,
               BackupPaths.destinationIdentity(deniedPath) == BackupPaths.destinationIdentity(laneConfig.source),
               historicalSourceDate.map({ denial.date > $0 }) ?? true, !sourceIsOffline {
                sourceFailure = sourceAccessReason(path: deniedPath, title: "Source access required", message: denial.detail)
            }
            if sourceFailure == nil, !sourceIsOffline,
               let hold = activeHolds?.first(where: { $0.source && $0.contains(laneConfig.source) }) {
                sourceFailure = sourceAccessReason(path: laneConfig.source, title: "Source access required", message: hold.detail)
            }
            // Source access has one plan owner. Keep real destination errors
            // available even while that shared Source incident is unresolved.
            func isSourceReason(_ reason: BackupFailureReason?) -> Bool {
                reason?.kind == .permission
                    && reason?.path.map(BackupPaths.destinationIdentity) == BackupPaths.destinationIdentity(laneConfig.source)
            }
            let destinationEvents = sourceFailure == nil ? combinedEvents : combinedEvents.filter {
                ![.sourceAccessDenied, .sourceAccessRestored].contains($0.kind)
                    && !($0.kind == .backupFailed && FolderAccess.isSourceRootDiagnostic($0.detail, source: laneConfig.source))
            }
            if sourceFailure != nil, failureReason?.kind != .unavailableVolume {
                failureReason = Self.recordedFailureReason(config: laneConfig, logs: directory, events: destinationEvents,
                    automaticArchiveKeyIDs: automaticArchiveKeyIDs, checkCurrentFolders: false,
                    historicalSourceAccessThrough: historicalSourceDate)
                if isSourceReason(failureReason) { failureReason = nil }
            }
            // Missing Secondary controls are unknown, never inherited Primary
            // retry/capacity evidence.
            let control = controls.indices.contains(index) ? controls[index] : nil
            if let reason = failureReason, reason.kind == .permission, reason.path == laneConfig.source {
                failureReason = .init(kind: reason.kind, title: "Source access required", detail: reason.detail,
                    recovery: reason.recovery, path: reason.path, operation: reason.operation)
            } else if failureReason == nil || (historicalSourceDate != nil && failureReason?.kind == .storage) {
                failureReason = Self.capacityFailure(config: laneConfig, control: control, archive: false, capacity: capacity)
                    ?? failureReason
            }
            var archiveFailure = archiveVerificationFailure(config: laneConfig, control: control)
                ?? Self.capacityFailure(config: laneConfig, control: control, archive: true, capacity: capacity)
                ?? Self.recordedFailureReason(config: laneConfig, logs: directory,
                    events: sourceFailure == nil ? events : destinationEvents,
                    automaticArchiveKeyIDs: automaticArchiveKeyIDs, onlyArchive: true,
                    historicalSourceAccessThrough: historicalSourceDate)
            if sourceFailure != nil, isSourceReason(archiveFailure) { archiveFailure = nil }
            return DestinationBackupState(target: destination, lastRun: lastRun,
                                          lastArchive: lastArchive, verification: failureReason?.kind == .backupInProgress
                                            ? "Checking and syncing saved folder" : failureReason == nil && archiveFailure == nil && sourceFailure == nil ? verification : "Needs attention",
                                          archiveCount: archiveSummary.count,
                                          totalArchiveSize: archiveSummary.totalSize,
                                          lastArchiveSize: archiveSummary.newestSize,
                                          failureReason: failureReason, lastChangedSync: Self.lastChangedSync(in: events),
                                          lastArchiveIsProtected: archiveSummary.newestIsProtected,
                                          lastArchivePath: archiveSummary.newestPath,
                                          archiveFailureReason: archiveFailure, sourceAccessFailure: sourceFailure)
        }
    }

    /// History also exposes destinations removed from the current plan. Their logs
    /// remain keyed by destination identity after edits and primary promotion.
    var selectedHistoryDestinationBackupStates: [DestinationBackupState] {
        guard selectedSchedule != nil else { return [] }
        if let cachedHistoryDestinationStates { return cachedHistoryDestinationStates }
        let current = selectedDestinationBackupStates
        let states = Self.historyDestinationBackupStates(
            current: current, activities: selectedCalendarDestinationActivities, archiveDestinations: selectedSchedule?.config.archiveDestinations
        )
        cachedHistoryDestinationStates = states
        return states
    }

    nonisolated static func historyDestinationBackupStates(
        current: [DestinationBackupState], activities: [CalendarDestinationActivity],
        archiveDestinations: [String: BackupArchiveLineage]? = nil
    ) -> [DestinationBackupState] {
        let retired = activities.filter { lane in
            !current.contains { $0.id == lane.id }
        }.map { lane -> DestinationBackupState in
            let events = lane.events
            let lastRun = events.filter { [.manualBackupSucceeded, .dailySyncSucceeded].contains($0.kind) }
                .map(\.date).max()
            let lastArchive = events.filter { $0.kind == .backupRefreshSucceeded }.map(\.date).max()
            let verification = Self.destinationVerification(
                events: events, lastRun: lastRun, lastArchive: lastArchive
            )
            let archiveSummary = Self.archiveSizeSummary(target: lane.target, lineage: archiveDestinations?[lane.target])
            return DestinationBackupState(target: lane.target, lastRun: lastRun,
                                          lastArchive: lastArchive, verification: verification,
                                          archiveCount: archiveSummary.count,
                                          totalArchiveSize: archiveSummary.totalSize,
                                          lastArchiveSize: archiveSummary.newestSize,
                                          role: lane.label.components(separatedBy: " · ").first ?? "Former",
                                          isCurrent: false, lastChangedSync: Self.lastChangedSync(in: events),
                                          lastArchiveIsProtected: archiveSummary.newestIsProtected,
                                          lastArchivePath: archiveSummary.newestPath, retiredAt: lane.retiredAt)
        }
        return current + retired
    }

    var selectedCalendarDestinationActivities: [CalendarDestinationActivity] {
        guard let schedule = selectedSchedule else { return [] }
        if let cachedCalendarDestinationActivities { return cachedCalendarDestinationActivities }
        let base = logDirectory(for: schedule)
        let activities = Self.calendarDestinationActivities(for: schedule, base: base)
        cachedCalendarDestinationActivities = activities
        return activities
    }

    nonisolated static func calendarDestinationActivities(for schedule: InstalledSchedule,
                                                          base: URL) -> [CalendarDestinationActivity] {
        let destinations = schedule.config.destinationTargets
        guard !destinations.isEmpty else { return [] }
        let records = ElephantoDestinationHistory.known(in: base, current: destinations)
        let orderedRecords = destinations.compactMap { destination in
            records.first { $0.id == BackupPaths.destinationIdentity(destination) }
        } + records.filter { record in
            !destinations.contains { BackupPaths.destinationIdentity($0) == record.id }
        }.sorted { ($0.retiredAt ?? .distantPast) > ($1.retiredAt ?? .distantPast) }
        let journal = ElephantoPlanHistory.hasContext(ElephantoActivityHistory.file(in: base))
            ? try? ElephantoPlanHistory.records(in: base) : nil
        let primaryEvents = journal.map { $0.filter { $0.role == "Primary" }.map(\.event) }
            ?? ElephantoActivityHistory.loadTimeline(from: ElephantoActivityHistory.file(in: base))
        let sharedKinds: Set<ElephantoActivityEvent.Kind> = [
            .scheduleCreated, .scheduleModified, .schedulePaused, .scheduleResumed,
            .scheduleAutoResumed, .scheduleStopped, .scheduleAutoStopped,
            .scheduleRemoved, .scheduleReactivated
        ]
        let sharedEvents = primaryEvents.filter { sharedKinds.contains($0.kind) }
        var previousPrimary = 0
        var previousSecondary = 0
        let activities = orderedRecords.map { record in
            let destination = record.target
            let index = destinations.firstIndex { BackupPaths.destinationIdentity($0) == record.id }
            let directory = BackupPaths.destinationLogs(
                base: base, target: destination, isPrimary: index == 0
            )
            let recordedRole = index.map { $0 == 0 ? "Primary" : "Secondary" } ?? record.originalRole
            // A path may serve different roles over time. Current role timelines
            // project immutable journal roles, while status reads stay path-scoped.
            let roleRecords = journal?.filter {
                $0.role == recordedRole && (index != nil || $0.destination == destination)
            }
            let roleTimeline = roleRecords.map { entries in
                Dictionary(grouping: entries, by: \.destination).values.flatMap {
                    ElephantoActivityHistory.timeline($0.map(\.event))
                }
            }
            var events = roleTimeline ?? ElephantoActivityHistory.loadTimeline(
                from: ElephantoActivityHistory.file(in: directory)
            )
            if index != 0 {
                events.append(contentsOf: index == nil ? sharedEvents.filter { event in
                    record.intervals.contains { $0.contains(event.date) }
                } : sharedEvents)
            }
            let name = URL(fileURLWithPath: destination).lastPathComponent
            let role: String
            if let index { role = index == 0 ? "Primary" : "Secondary" }
            else if record.originalRole == "Secondary" {
                previousSecondary += 1
                role = "Last Secondary Elephanto {\(previousSecondary)}"
            } else {
                previousPrimary += 1
                role = "Last Primary Elephanto {\(previousPrimary)}"
            }
            var activity = CalendarDestinationActivity(
                target: destination,
                label: name.isEmpty ? ElephantoDestinationLabel.title(role: role)
                    : "\(ElephantoDestinationLabel.title(role: role)) · \(name)",
                events: events.sorted { $0.date > $1.date },
                introducedAt: record.introducedAt,
                retiredAt: record.retiredAt,
                activeIntervals: record.intervals
            )
            for entry in roleRecords ?? [] {
                activity.eventDestinations[entry.event.id] = entry.destination
            }
            return activity
        }
        return activities
    }

    var automaticArchiveKeyIDs: Set<String> {
        Set(archiveSecurity.settings.envelopes.filter { $0.encryptionPublicKey != nil }.map(\.id))
    }

    /// Dashboard captures a request without enumerating logs or archives in its view body.
    var dashboardDataRequest: DashboardDataStore.Request? {
        guard let schedule = selectedSchedule else { return nil }
        return DashboardDataStore.Request(schedule: schedule, logDirectory: logDirectory(for: schedule),
                                          revision: dashboardDataRevision, automaticArchiveKeyIDs: automaticArchiveKeyIDs,
                                          runtimeControlURLs: runtimeControlURLs(for: schedule),
                                          accessHoldsURL: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL))
    }

    /// Capture only identities/paths here. The overview reads disk state on its
    /// utility task, without switching the editor or touching another plan.
    var dashboardInputs: [DashboardInput] {
        installedSchedules.map { schedule in
            DashboardInput(request: DashboardDataStore.Request(schedule: schedule,
                logDirectory: logDirectory(for: schedule), revision: dashboardDataRevision,
                automaticArchiveKeyIDs: automaticArchiveKeyIDs, runtimeControlURLs: runtimeControlURLs(for: schedule),
                accessHoldsURL: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL)),
                runtimeURLs: runtimeControlURLs(for: schedule), dailyJob: dailyAgentURL(for: schedule),
                archiveJob: schedule.config.isArchiveOnly ? dailyAgentURL(for: schedule) : refreshAgentURL(for: schedule))
        }
    }

    private func invalidateDestinationHistoryCache() {
        dashboardDataRevision &+= 1
        cachedHistoryDestinationStates = nil
        cachedCalendarDestinationActivities = nil
        cachedArchivalPresentations = [:]
        completedArchivalReadiness.removeAll()
        pendingArchivalReadiness.removeAll()
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let configuration = selectedSchedule.flatMap { try? encoder.encode($0.config) }
        if configuration == nil || archivalReadinessPlanID != selectedScheduleID || archivalReadinessConfiguration != configuration {
            cachedArchivalReadiness.removeAll()
        }
        archivalReadinessPlanID = selectedScheduleID
        archivalReadinessConfiguration = configuration
    }

    var selectedScheduleUsesArchives: Bool {
        selectedSchedule.map { $0.config.archivesEnabled } ?? false
    }

    /// The saved plan file supplies a truthful date even for schedules created
    /// before Activity Timeline began recording configuration changes.
    var selectedScheduleConfigurationDate: Date? {
        guard let schedule = selectedSchedule else { return nil }
        let url: URL
        if schedule.usesLegacyAgents {
            url = FileManager.default.fileExists(atPath: BackupPaths.config.path)
                ? BackupPaths.config : BackupPaths.legacyConfig
        } else {
            url = BackupPaths.scheduleConfig(id: schedule.id)
        }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
    }

    var selectedScheduleNextArchiveDate: Date? {
        guard let schedule = selectedSchedule, selectedScheduleUsesArchives else { return nil }
        let config = schedule.config
        let now = currentDateProvider()
        guard config.dailyStopDate.map({ now < $0 }) ?? true else { return nil }
        let control = selectedScheduleRuntimeControl.normalized(at: now)
        guard !control.isPaused || control.pausedUntil != nil else { return nil }
        let reference = control.isPaused ? (control.pausedUntil ?? now) : now
        let start = config.dailyStartDate
            ?? time(hour: config.dailyHour, minute: config.dailyMinute)
        return Self.upcomingScheduledRuns(
            after: reference,
            config: config,
            dailyStart: start,
            dailyStop: config.dailyStopDate,
            dailyInstalled: FileManager.default.fileExists(atPath: dailyAgentURL(for: schedule).path),
            refreshInstalled: FileManager.default.fileExists(atPath: refreshAgentURL(for: schedule).path),
            calendar: calendar
        ).first(where: { $0.1 == "Archival" })?.0
    }

    /// Snapshot can skip its next automatic operation. Live can only skip archival,
    /// because continuous source mirroring must remain live.
    var selectedScheduleCanSkipNextRun: Bool {
        guard let saved = selectedSchedule?.config else { return false }
        let savedPlanCanSkip = saved.resolvedSyncMode == .snapshot || (saved.archivesEnabled)
        let editedPlanCanSkip = syncMode == .snapshot || refreshEnabled
        return savedPlanCanSkip && editedPlanCanSkip
    }

    var selectedScheduleSkipIsArchiveOnly: Bool {
        selectedSchedule.map { $0.config.resolvedSyncMode != .snapshot } ?? false
    }

    var selectedScheduleArchiveSkipMessage: String {
        "Only the next scheduled archive will be skipped." + (selectedScheduleSyncMode == .live
            ? " Elephanto Live will continue mirroring source changes." : "")
    }

    var selectedScheduleIsPaused: Bool {
        selectedScheduleRuntimeControl.normalized(at: currentDateProvider()).isPaused
    }

    var selectedScheduleHasPendingSkip: Bool {
        selectedScheduleRuntimeControl.skipNextRun
    }

    var selectedScheduleIsStopped: Bool {
        guard let stopDate = selectedSchedule?.config.dailyStopDate else { return false }
        return currentDateProvider() >= stopDate
    }

    var selectedScheduleControlIsAvailable: Bool {
        selectedSchedule != nil && !selectedScheduleIsStopped
    }

    var selectedScheduleCanRunManually: Bool {
        selectedSchedule != nil && !selectedScheduleIsStopped && !selectedScheduleIsPaused && !backupAutomationIsBlocked
    }

    var shouldShowDiscardScheduleAction: Bool {
        isNewElephantoPlan || !selectedScheduleIsPaused
    }

    var canDiscardScheduleChanges: Bool { !isWorking && hasUnsavedScheduleChanges }

    /// Uses the controller's injected profile, including every destination lane.
    var historyHomeDirectory: URL { homeDirectory }
    var syncHistoryLogDirectories: [URL] { installedSchedules.map { logDirectory(for: $0) } }

    var backupAutomationIsBlocked: Bool { allBackupsPaused || globalBackupControlIssue != nil }

    func refreshGlobalBackupControl() {
        do {
            allBackupsPaused = try GlobalBackupControlStore.read(at: globalBackupControlURL)?.isPaused == true
            globalBackupControlIssue = nil
            do { protectedFolderAccessHolds = try ProtectedFolderAccessStore.read(at: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL)) }
            catch { globalBackupControlIssue = "Folder access holds could not be read. Automatic work is waiting. " + error.localizedDescription }
        } catch {
            globalBackupControlIssue = "Backup pause settings could not be read. Resume Elephanto to repair this preference. \(error.localizedDescription)"
        }
    }

    func protectedFolderAccessHold(for config: BackupConfig, target: String? = nil) -> ProtectedFolderAccessStore.Block? {
        protectedFolderAccessHolds.first { block in
            block.contains(config.source) || (target.map { block.contains($0) } ?? config.destinationTargets.contains(where: block.contains))
        }
    }

    /// Never rewrites individual plan controls or reactivates a stopped plan.
    func setAllBackupsPaused(_ paused: Bool) {
        do {
            let transition = try GlobalBackupControlStore.updatePaused(paused, at: globalBackupControlURL, now: currentDateProvider())
            allBackupsPaused = paused
            globalBackupControlIssue = nil
            var historyFailures = 0
            var globalHistoryIssue: String?
            if transition.changed {
                var event = ElephantoActivityEvent(date: transition.state.changedAt,
                    kind: paused ? .elephantoPaused : .elephantoResumed,
                    title: paused ? "Elephanto Paused" : "Elephanto Resumed",
                    detail: paused ? "Automatic backups paused across Elephanto. Current work is stopping safely. Individual plan settings are unchanged."
                        : "Global backup pause lifted. Individually paused and stopped plans keep their settings.")
                event.globalControlTransitionID = transition.state.transitionID
                do { try SyncHistoryStore.recordGlobalControl(event, home: homeDirectory) }
                catch { globalHistoryIssue = error.localizedDescription }
                for schedule in installedSchedules {
                    let base = logDirectory(for: schedule)
                    for destination in schedule.config.destinationTargets {
                        let lane = BackupPaths.destinationLogs(base: base, target: destination, isPrimary: destination == schedule.config.target)
                        do {
                            try ElephantoLogContext.configure(schedule.config.configured(forDestination: destination), in: lane)
                            try ElephantoActivityHistory.append(event, to: ElephantoActivityHistory.file(in: lane))
                        } catch { historyFailures += 1 }
                    }
                }
            }
            // The owned manual worker uses its existing cancellation path, which
            // keeps transferred files and discards only an unverified archive.
            var cancellationIssue: String?
            if paused, let url = manualBackupCancellationURL, !isCancellingManualBackup {
                do {
                    try Data("cancel\n".utf8).write(to: url, options: .atomic)
                    isCancellingManualBackup = true
                } catch { cancellationIssue = error.localizedDescription }
            }
            refreshScheduleStatus()
            status = paused ? (cancellationIssue == nil ? "Elephanto paused. Current work is stopping safely."
                : "Elephanto paused. Current work needs attention.")
                : "Elephanto resumed. Paused and stopped plans keep their own settings."
            if let cancellationIssue {
                let historyDetail = (historyFailures > 0 ? " \(historyFailures) destination history record(s) also could not be saved." : "")
                    + (globalHistoryIssue.map { " The app-wide notification could not be saved. " + $0 } ?? "")
                alertMessage = ElephantoAlert(title: "Elephanto Paused; Current Work Needs Attention",
                    message: "Automatic backups are paused, but Elephanto could not save the request to stop the current manual operation. Check its progress and try Pause again. " + cancellationIssue + historyDetail, badge: .warning)
            } else if historyFailures > 0 || globalHistoryIssue != nil {
                let details = [globalHistoryIssue.map { "The app-wide notification could not be saved. " + $0 },
                    historyFailures > 0 ? "\(historyFailures) destination history record(s) could not be written." : nil].compactMap { $0 }.joined(separator: " ")
                alertMessage = ElephantoAlert(title: "Backup Control History Could Not Be Saved",
                    message: "Elephanto is \(paused ? "paused" : "resumed"). " + details + " Check access and free space in the profile history folder.", badge: .warning)
            }
        } catch {
            refreshGlobalBackupControl()
            alertMessage = ElephantoAlert(title: "Could Not Change Backup Pause", message: error.localizedDescription, badge: .failure)
        }
    }

    private func globalBackupWorkCanStart() -> Bool {
        refreshGlobalBackupControl()
        guard !backupAutomationIsBlocked else {
            alertMessage = ElephantoAlert(title: allBackupsPaused ? "Elephanto Is Paused" : "Elephanto Pause Needs Attention",
                message: globalBackupControlIssue ?? "Resume Elephanto in Settings before starting a backup. Restore, Storage Explorer and Cache Review remain available.", badge: allBackupsPaused && globalBackupControlIssue == nil ? .pause : .recovery)
            return false
        }
        return true
    }

    @discardableResult
    func manualBackupCanStart() -> Bool {
        guard globalBackupWorkCanStart() else { return false }
        guard selectedSchedule != nil else {
            alertMessage = ElephantoAlert(
                title: "No Elephanto Plans Available",
                message: "Create an Elephanto Plan before running Elephanto Now.", badge: .information
            )
            return false
        }
        guard !selectedScheduleIsStopped else {
            alertMessage = ElephantoAlert(
                title: "Schedule Is Stopped",
                message: "Activate this Elephanto Plan before running Elephanto Now.", badge: .stop
            )
            return false
        }
        guard !selectedScheduleIsPaused else {
            alertMessage = ElephantoAlert(
                title: "Schedule Is Paused",
                message: "Resume this Elephanto Plan before running Elephanto Now.", badge: .pause
            )
            return false
        }
        return !isWorking
    }

    var selectedScheduleLogsURL: URL? {
        guard let schedule = selectedSchedule else { return nil }
        return logDirectory(for: schedule)
    }

    @discardableResult
    private func recordActivity(
        _ kind: ElephantoActivityEvent.Kind,
        title: String,
        detail: String,
        for schedule: InstalledSchedule,
        at date: Date? = nil
    ) -> Bool {
        let directory = logDirectory(for: schedule)
        do {
            try ElephantoLogContext.configure(schedule.config, in: directory)
            try ElephantoActivityHistory.append(
                ElephantoActivityEvent(
                    date: date ?? currentDateProvider(),
                    kind: kind,
                    title: title,
                    detail: detail
                ),
                to: ElephantoActivityHistory.file(in: directory)
            )
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    private func recordFolderAvailabilityTransition(
        isAvailable: Bool,
        unavailableKind: ElephantoActivityEvent.Kind,
        recoveredKind: ElephantoActivityEvent.Kind,
        unavailableTitle: String,
        unavailableDetail: String,
        recoveredTitle: String,
        recoveredDetail: String,
        schedule: InstalledSchedule,
        logDirectoryOverride: URL? = nil,
        configOverride: BackupConfig? = nil
    ) -> Bool {
        let kind = isAvailable ? recoveredKind : unavailableKind
        let event = ElephantoActivityEvent(
            date: currentDateProvider(), kind: kind,
            title: isAvailable ? recoveredTitle : unavailableTitle,
            detail: isAvailable ? recoveredDetail : unavailableDetail
        )
        do {
            let directory = logDirectoryOverride ?? logDirectory(for: schedule)
            try ElephantoLogContext.configure(configOverride ?? schedule.config, in: directory)
            return try ElephantoActivityHistory.appendIfLatestRelatedKind(
                event,
                to: ElephantoActivityHistory.file(in: directory),
                relatedKinds: [unavailableKind, recoveredKind]
            ) { latest in
                isAvailable ? latest == unavailableKind : latest != unavailableKind
            }
        } catch {
            return false
        }
    }

    /// Closing, switching and Add New all need a decision before the caller
    /// continues. A hidden Plan has no live editor evidence. Inspect the exact
    /// draft again instead of trusting the last visible page or skipping checks.
    func saveBeforeLeavingPlan() -> Bool {
        guard !resolvingPlanSave else { return false }
        resolvingPlanSave = true
        defer { resolvingPlanSave = false }
        func recover(_ reason: String) -> Bool {
            planSaveRecoveryRequest = UUID()
            alertMessage = ElephantoAlert(title: "Plan Changes Not Saved", message: reason, badge: .warning)
            return false
        }
        guard !isWorking else { return recover("Wait for the current operation to finish, then save again.") }
        if let scheduleInstallationIssue { return recover(scheduleInstallationIssue) }
        let request = newPlanExternalRequest, proposal = config, plans = installedSchedules
        let planID = selectedScheduleID, generation = newPlanExternalGeneration
        let checker = newPlanExternalChecker
        guard request.folderCheck.ready else {
            return recover(request.folderCheck.guidance ?? "Review the plan folders and try again.")
        }
        let inspect: ScheduleSaveCheck.Work = {
            var result = request.inspectFolders(proposal: proposal, plans: plans) { checker($0, nil, true) }
            if result.pendingEstimate && !Task.isCancelled {
                let issue = result.archiveIssue
                result = NewPlanExternalPreflight.measure(request, rows: result.rows, cachedSource: nil, forceSource: true)
                result.archiveIssue = issue
            }
            guard !Task.isCancelled, result.ready else { return (result, []) }
            let warnings = BackupSpaceAssessment.warnings(source: request.source,
                destinations: proposal.destinationTargets, archivesEnabled: proposal.archivesEnabled,
                measuredBytes: result.source?.bytes)
            return (result, warnings)
        }
        guard var checked = scheduleSaveCheck(inspect) else { return false }
        func stillCurrent() -> Bool {
            generation == newPlanExternalGeneration && selectedScheduleID == planID
                && checked.preflight.request == request && newPlanExternalRequest == request
                && config == proposal && installedSchedules == plans && !isWorking
        }
        let changed = "The plan or its folders changed during the check. Review the current settings and save again."
        guard stillCurrent() else { return recover(changed) }
        if !checked.warnings.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Storage Warning"
            alert.informativeText = checked.warnings.joined(separator: "\n") + "\nSave the plan anyway?"
            alert.addButton(withTitle: "Save Changes")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            ScheduleConfirmationWindow.configureSaveButton(alert.buttons[0])
            let response = scheduleSelectionConfirmation?(alert) ?? ScheduleConfirmationWindow.runCentered(alert)
            guard response == .alertFirstButtonReturn else { return false }
            guard stillCurrent() else { return recover(changed) }
            // A mounted volume can disappear while the user reads a warning.
            guard let verified = scheduleSaveCheck(inspect) else { return false }
            guard verified.warnings.allSatisfy(checked.warnings.contains) else { return recover(changed) }
            checked = verified
            guard stillCurrent() else { return recover(changed) }
        }
        // The fresh result is valid only for this decision. The visible
        // editor owns any subsequent retries or background estimates.
        clearNewPlanExternalEvidence()
        newPlanExternalResult = checked.preflight
        defer { if !newPlanExternalVisible { clearNewPlanExternalEvidence() } }
        if !checked.preflight.ready {
            let reason = checked.preflight.rows.first { !$0.ready && !$0.advisory }?.status
            return recover(reason ?? "Check the highlighted source and destination folders, then save again.")
        }
        guard canSubmitSchedule else {
            return recover(planArchiveNotice?.guidance ?? planScheduleNotice?.guidance
                ?? (isNewElephantoPlan ? newPlanInstallationGuidance : nil)
                ?? "Review the plan settings and try again.")
        }
        guard scheduleSaveInstallation?() ?? installSchedule() else {
            if alertMessage == nil { return recover("Review the plan settings and try again.") }
            planSaveRecoveryRequest = UUID()
            return false
        }
        return true
    }

    @discardableResult
    func selectSchedule(id: String, discardingDraft: Bool = false) -> Bool {
        guard let schedule = installedSchedules.first(where: { $0.id == id }) else { return false }
        let leavingDraft = isNewElephantoPlan && !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let leavingSavedPlan = !isNewElephantoPlan && selectedScheduleID != id
            && installedSchedules.contains(where: { $0.id == selectedScheduleID })
        if !discardingDraft, hasUnsavedScheduleChanges, leavingDraft || leavingSavedPlan {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Unsaved Plan Changes"
            alert.informativeText = "This plan has unsaved changes. Save them before switching, discard them, or cancel to keep editing."
            alert.addButton(withTitle: "Save Changes")
            alert.addButton(withTitle: "Discard Changes")
            alert.addButton(withTitle: "Cancel")
            ScheduleConfirmationWindow.configureSaveButton(alert.buttons[0])
            ScheduleConfirmationWindow.configureDiscardButton(alert.buttons[1])
            alert.buttons[2].keyEquivalent = "\u{1b}"
            let response = scheduleSelectionConfirmation?(alert) ?? ScheduleConfirmationWindow.runCentered(alert)
            guard ScheduleConfirmationWindow.resolveUnsavedChanges(response,
                save: { saveBeforeLeavingPlan() },
                discard: { discardScheduleChanges() }) else { return false }
        }
        // Schedule navigation and Modify reselect the current plan. Reloading its
        // saved configuration here would silently discard the editor's changes.
        if !discardingDraft, !isNewElephantoPlan, selectedScheduleID == id, hasUnsavedScheduleChanges {
            refreshScheduleStatus()
            return true
        }
        selectedScheduleID = id
        isNewElephantoPlan = false
        apply(schedule.config)
        refreshScheduleStatus()
        return true
    }

    /// Restores the selected plan exactly as it is currently saved on disk.
    func discardScheduleChanges() {
        rejectedPlanPick = nil
        guard let saved = savedEditorConfig else { return }
        clearNewPlanExternalEvidence()
        if isNewElephantoPlan {
            apply(saved, preservingDraftDefault: true)
            planSetupReviewedSteps = []
            hasVisitedNewPlanScheduleInfo = false
            hasChosenNewPlanSyncMode = false
            newPlanOptionalArchiveIntent = false
            confirmedNewPlanArchiveSettings = nil
            isNewElephantoPlan = true
        } else if let id = selectedScheduleID {
            selectSchedule(id: id, discardingDraft: true)
        }
        status = "Unsaved schedule changes were discarded."
    }

    /// Applies a user-selected sync mode to either a new or an installed plan.
    /// Keeping this transition on the controller makes edit detection identical for both paths.
    func setSyncMode(_ mode: BackupSyncMode) {
        if isNewElephantoPlan {
            guard canEditPlanScheduleInfo else { return }
            hasChosenNewPlanSyncMode = true
            recordPlanSetupReview(step: 2)
            // Capture only optional modes. The required Archive Only ON state
            // must never overwrite the user's prior Live/Snapshot preference.
            if syncMode != .archiveOnly { newPlanOptionalArchiveIntent = refreshEnabled }
            guard syncMode != mode else { return }
            confirmedNewPlanArchiveSettings = nil
            syncMode = mode
            refreshEnabled = mode == .archiveOnly || newPlanOptionalArchiveIntent
            return
        }
        guard syncMode != mode else { return }
        syncMode = mode
        if mode == .archiveOnly { refreshEnabled = true }
    }

    /// Records a date chosen in the editor so an intentional future start is not
    /// replaced by the clock advancing while the plan remains open.
    func setDailyStartDate(_ date: Date) {
        dailyStartDateWasExplicitlySelected = true
        dailyStartDate = date
        dailyTime = date
    }

    /// Skips one automatic Daily Sync or Backup Refresh run. Manual runs remain available.
    func setSkipNextRun(_ enabled: Bool) {
        guard let schedule = selectedSchedule else { return }
        guard !selectedScheduleIsStopped else {
            alertMessage = stoppedScheduleControlAlert
            return
        }
        guard selectedScheduleCanSkipNextRun else {
            alertMessage = ElephantoAlert(
                title: "No Archive Scheduled",
                message: "Elephanto Live mirrors continuously. Enable Backup Refresh/Archival before choosing Skip Next Archive.", badge: .information
            )
            return
        }
        let now = currentDateProvider()
        let current = loadRuntimeControl(for: schedule).normalized(at: now)
        guard !current.isPaused || !enabled else {
            alertMessage = ElephantoAlert(
                title: "Schedule Is Paused",
                message: "Resume this schedule before choosing Skip Next Run.", badge: .pause
            )
            return
        }
        guard let control = updateRuntimeControls(for: schedule, change: {
            $0 = $0.normalized(at: now)
            $0.skipNextRun = enabled
        }) else { return }
        selectedScheduleRuntimeControl = control
        let mode = schedule.config.resolvedSyncMode
        let archiveOnly = mode != .snapshot
        let skippedWork = archiveOnly ? "next scheduled archive" : "next Elephanto Snapshot or archival run"
        let liveDetail = mode == .live ? " Elephanto Live will continue mirroring source changes." : ""
        let enabledMessage = archiveOnly
            ? "The next scheduled archive will be skipped." + liveDetail
            : "The next Elephanto Snapshot or archival run will be skipped."
        let activityDetail: String
        if enabled {
            activityDetail = archiveOnly
                ? "The next scheduled archive will be skipped." + liveDetail
                : "The \(skippedWork) will be skipped."
        } else {
            activityDetail = archiveOnly
                ? "The next scheduled archive will run normally." + liveDetail
                : "The next Elephanto Snapshot or archival run will proceed as scheduled."
        }
        recordActivity(
            enabled ? .skipScheduled : .skipCancelled,
            title: enabled
                ? (archiveOnly ? "Elephanto \(mode.title) Archive Skip Requested" : "Elephanto Snapshot Skip Requested")
                : (archiveOnly ? "Elephanto \(mode.title) Archive Skip Cancelled" : "Elephanto Snapshot Skip Cancelled"),
            detail: activityDetail,
            for: schedule
        )
        refreshScheduleStatus()
        alertMessage = ElephantoAlert(
            title: enabled ? (archiveOnly ? "Next Archive Will Be Skipped" : "Next Run Will Be Skipped") : "Skip Cancelled",
            message: enabled
                ? enabledMessage
                : "The next automatic run will proceed as scheduled.",
            tone: .success, badge: enabled ? .skip : .resume
        )
    }

    /// Pauses every automatic run either indefinitely or for a bounded calendar duration.
    func proposedPauseEndDate(count: Int, unit: SchedulePauseDurationUnit) -> Date? {
        Self.pauseEndDate(
            from: currentDateProvider(),
            count: count,
            unit: unit,
            calendar: calendar
        )
    }

    static func pauseEndDate(
        from startDate: Date,
        count: Int,
        unit: SchedulePauseDurationUnit,
        calendar: Calendar
    ) -> Date? {
        let boundedCount = min(max(1, count), unit.maximumCount)
        return calendar.date(byAdding: unit.calendarComponent, value: boundedCount, to: startDate)
    }

    func pauseSelectedSchedule(
        indefinitely: Bool,
        count: Int = 1,
        unit: SchedulePauseDurationUnit = .days
    ) {
        guard let schedule = selectedSchedule else { return }
        guard !selectedScheduleIsStopped else {
            alertMessage = stoppedScheduleControlAlert
            return
        }
        let currentDate = currentDateProvider()
        let pausedUntil: Date?
        if indefinitely {
            pausedUntil = nil
        } else {
            pausedUntil = Self.pauseEndDate(
                from: currentDate,
                count: count,
                unit: unit,
                calendar: calendar
            )
        }
        guard indefinitely || pausedUntil != nil else {
            alertMessage = ElephantoAlert(
                title: "Schedule Could Not Be Paused",
                message: "Choose a valid pause duration and try again.", badge: .warning
            )
            return
        }
        guard let control = updateRuntimeControls(for: schedule, change: {
            $0.skipNextRun = false
            $0.isPaused = true
            $0.pausedUntil = pausedUntil
        }) else { return }
        selectedScheduleRuntimeControl = control
        let modeName = "Elephanto \(schedule.config.resolvedSyncMode.title)"
        let automaticWork = (schedule.config.archivesEnabled)
            ? "\(modeName) and archival operations"
            : modeName
        recordActivity(
            .schedulePaused,
            title: "\(modeName) Paused",
            detail: pausedUntil.map {
                "\(automaticWork) paused until \(BackupTimeDisplay.dateTime($0, format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"))."
            } ?? "\(automaticWork) paused until the user resumes the plan.",
            for: schedule,
            at: currentDate
        )
        refreshScheduleStatus()
        alertMessage = ElephantoAlert(
            title: "Schedule Paused",
            message: pausedUntil.map {
                "Automatic runs are paused until \(BackupTimeDisplay.dateTime($0, format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"))."
            } ?? "Automatic runs are paused until you resume the schedule.",
            tone: .success, badge: .pause
        )
    }

    func resumeSelectedSchedule() {
        guard let schedule = selectedSchedule else { return }
        guard !selectedScheduleIsStopped else {
            alertMessage = stoppedScheduleControlAlert
            return
        }
        guard let control = updateRuntimeControls(for: schedule, change: {
            $0.isPaused = false
            $0.pausedUntil = nil
        }) else { return }
        selectedScheduleRuntimeControl = control
        let modeName = "Elephanto \(schedule.config.resolvedSyncMode.title)"
        let automaticWork = (schedule.config.archivesEnabled)
            ? "\(modeName) and archival operations"
            : modeName
        recordActivity(
            .scheduleResumed,
            title: "\(modeName) Resumed",
            detail: "\(automaticWork) returned to normal operation.",
            for: schedule
        )
        refreshScheduleStatus()
        alertMessage = ElephantoAlert(
            title: "Pause Cancelled",
            message: "Automatic backups have resumed. The next run will start as scheduled.",
            tone: .success, badge: .resume
        )
    }

    /// Restarts an Elephanto whose optional stop date has passed while preserving its plan.
    func reactivateSelectedSchedule() {
        guard let schedule = selectedSchedule, selectedScheduleIsStopped else {
            alertMessage = ElephantoAlert(
                title: "Schedule Is Not Stopped",
                message: "This Elephanto is already following its normal schedule.", badge: .information
            )
            return
        }

        let restarted = Self.reactivatedScheduleConfig(
            schedule.config,
            at: currentDateProvider(),
            calendar: calendar
        )
        guard validate(
            enforceScheduleWindow: false,
            proposed: restarted,
            requireExistingDestination: true
        ) else { return }

        // Dashboard can activate a selected plan while the editor is showing a new draft.
        // Select the installed plan first so the existing jobs are updated in place.
        selectSchedule(id: schedule.id, discardingDraft: true)
        apply(restarted)
        guard installSchedule(activityKindOverride: .scheduleReactivated) else { return }

        guard let reinstalled = selectedSchedule else { return }
        guard persistRuntimeControl(.active, for: reinstalled) else { return }
        selectedScheduleRuntimeControl = .active
        refreshScheduleStatus()
        alertMessage = ElephantoAlert(
            title: "Elephanto Activated",
            message: (reinstalled.config.archivesEnabled)
                ? "Automatic Daily Sync and Backup Refresh runs are active again. The source, destination, timing, archival settings, exclusions, and history were preserved."
                : "Automatic Daily Sync runs are active again. The source, destination, timing, exclusions, and history were preserved.",
            tone: .success, badge: .resume
        )
    }

    private var stoppedScheduleControlAlert: ElephantoAlert {
        ElephantoAlert(
            title: "Schedule Is Stopped",
            message: "Activate this Elephanto before changing Skip Next Run or Pause Schedule.", badge: .stop
        )
    }

    /// Closes the schedule window at the requested time without changing plan settings.
    static func stoppedScheduleConfig(_ saved: BackupConfig, at stopDate: Date) -> BackupConfig {
        var stopped = saved
        stopped.dailyStopDate = stopDate
        return stopped
    }

    /// Opens a new continuous schedule window without changing any other saved setting.
    static func reactivatedScheduleConfig(
        _ saved: BackupConfig,
        at activationDate: Date,
        calendar: Calendar
    ) -> BackupConfig {
        var restarted = saved
        restarted.dailyStartDate = calendar.date(
            bySettingHour: saved.dailyHour,
            minute: saved.dailyMinute,
            second: 0,
            of: activationDate
        ) ?? activationDate
        restarted.dailyStopDate = nil
        return restarted
    }

    private func loadRuntimeControl(for schedule: InstalledSchedule) -> ScheduleRuntimeControl {
        runtimeControlIssue = nil
        do {
            let data = try RuntimeControlStore.readAll(from: runtimeControlURLs(for: schedule))
            let decoder = JSONDecoder()
            let primary = try data[0].map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
            // Missing destination controls inherit the primary when the scheduler seeds them.
            let controls = try data.map { try $0.map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? primary }
            let currentDate = currentDateProvider()
            let normalized = controls.map { $0.normalized(at: currentDate) }
            var aggregate = primary
            // A consumed primary skip must not hide a secondary skip still pending.
            aggregate.skipNextRun = controls.contains(where: \.skipNextRun)
            guard normalized.allSatisfy({ $0.isPaused == normalized[0].isPaused && (!$0.isPaused || $0.pausedUntil == normalized[0].pausedUntil) }) else {
                runtimeControlIssue = "Pause settings differ between destinations. Resume the plan or set its pause again to bring them into agreement."
                aggregate.isPaused = normalized.allSatisfy(\.isPaused)
                aggregate.pausedUntil = aggregate.isPaused ? normalized.compactMap(\.pausedUntil).min() : nil
                return aggregate
            }
            return aggregate
        } catch {
            runtimeControlIssue = "Schedule controls could not be read. Automatic work cannot start until recovery succeeds. \(error.localizedDescription)"
            return .active
        }
    }

    private func runtimeControlURLs(for schedule: InstalledSchedule) -> [URL] {
        let primary = runtimeControlURLProvider(schedule)
        guard let secondary = schedule.config.secondaryTarget,
              !secondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [primary] }
        return [primary, BackupPaths.destinationRuntimeControl(primary: primary, target: secondary)]
    }

    @discardableResult
    private func persistRuntimeControl(
        _ control: ScheduleRuntimeControl,
        for schedule: InstalledSchedule
    ) -> Bool {
        do {
            let data = try JSONEncoder().encode(control)
            try RuntimeControlStore.write(data, to: runtimeControlURLs(for: schedule))
            return true
        } catch {
            alertMessage = ElephantoAlert(
                title: "Could Not Update Schedule",
                message: error.localizedDescription, badge: .failure
            )
            return false
        }
    }

    /// Plan-wide actions update their own fields, retaining each worker's local state.
    private func updateRuntimeControls(
        for schedule: InstalledSchedule,
        primaryOnly: Bool = false,
        destination: String? = nil,
        change: (inout ScheduleRuntimeControl) -> Void
    ) -> ScheduleRuntimeControl? {
        do {
            let decoder = JSONDecoder()
            let updated = try RuntimeControlStore.updateAll(at: runtimeControlURLs(for: schedule)) { data in
                let primary = try data[0].map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? .active
                return try data.enumerated().map { index, payload in
                    var control = try payload.map { try decoder.decode(ScheduleRuntimeControl.self, from: $0) } ?? primary
                    if (!primaryOnly || index == 0) && (destination == nil || (index == 0 ? schedule.config.target : schedule.config.secondaryTarget) == destination) { change(&control) }
                    return try JSONEncoder().encode(control)
                }
            }
            return try decoder.decode(ScheduleRuntimeControl.self, from: updated[0])
        } catch {
            alertMessage = ElephantoAlert(title: "Could Not Update Schedule", message: error.localizedDescription, badge: .failure)
            return nil
        }
    }

    func setNewElephantoPlan(_ isNew: Bool) {
        guard !isWorking else { return }
        if !isNew && !hasInstalledSchedule {
            isNewElephantoPlan = true
            alertMessage = ElephantoAlert(title: "No Elephanto Plans Available", message: "Create an Elephanto Plan before choosing Modify Existing.", badge: .information)
            return
        }
        guard isNew != isNewElephantoPlan else {
            if isNew { refreshNewPlanStartDateIfNeeded() }
            return
        }
        if !isNew {
            guard let id = selectedScheduleID ?? installedSchedules.first?.id else { return }
            selectSchedule(id: id)
            return
        }
        _ = requestNewPlanDraft()
    }

    /// Starts the form reached from an empty-state action with a fresh baseline.
    /// The empty editor can retain hidden default changes while the welcome and
    /// agreement screens are open; those changes must not trigger a close warning.
    func beginNewPlanDraft() {
        resetNewPlanDraft()
    }

    /// A populated overview can be opened while an existing editor has changes.
    /// Resolve those edits before its Add New action replaces the draft.
    @discardableResult
    func requestNewPlanDraft() -> Bool {
        guard !isWorking else { return false }
        if hasUnsavedScheduleChanges,
           !isNewElephantoPlan || !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Unsaved Plan Changes"
            alert.informativeText = "This plan has unsaved changes. Save them before creating a new plan, discard them, or cancel to keep editing."
            alert.addButton(withTitle: "Save Changes")
            alert.addButton(withTitle: "Discard Changes")
            alert.addButton(withTitle: "Cancel")
            ScheduleConfirmationWindow.configureSaveButton(alert.buttons[0])
            ScheduleConfirmationWindow.configureDiscardButton(alert.buttons[1])
            alert.buttons[2].keyEquivalent = "\u{1b}"
            let response = scheduleSelectionConfirmation?(alert) ?? ScheduleConfirmationWindow.runCentered(alert)
            guard ScheduleConfirmationWindow.resolveUnsavedChanges(response,
                save: { saveBeforeLeavingPlan() },
                discard: { discardScheduleChanges() }) else { return false }
        }
        beginNewPlanDraft()
        return true
    }

    private func resetNewPlanDraft() {
        rejectedPlanPick = nil
        clearNewPlanExternalEvidence()
        planSetupReviewedSteps = []
        hasVisitedNewPlanScheduleInfo = false
        hasChosenNewPlanSyncMode = false
        newPlanOptionalArchiveIntent = false
        confirmedNewPlanArchiveSettings = nil
        isNewElephantoPlan = true
        draftPrimaryBackupDefaults = primaryBackupFolderDefaults
        useDefaultDestination = primaryBackupFolderDefaults.enabled
        customDestination = ""
        source = ""
        target = ""
        secondaryTarget = ""
        secondaryDestinationEnabled = false
        dailyStartDate = currentDateProvider()
        dailyTime = dailyStartDate
        dailyStartDateWasExplicitlySelected = false
        dailyStopDate = nil
        syncMode = .snapshot
        refreshEnabled = false
        newPlanArchiveProtectionDefaultKeyID = archiveSecurity.defaultNewPlanKeyID
        archiveSecurityKeyID = newPlanArchiveProtectionDefaultKeyID
        requiresACPower = false
        archiveFrequency = "weekly"
        weeklyWeekday = 1
        monthlyDay = 1
        archiveEveryDays = 1
        archiveStorageFolder = nil
        archiveStorageFolders = [:]
        retention = 1
        refreshTime = time(hour: 8, minute: 0)
        savedEditorConfig = config
    }

    /// A password setup completed while this draft is open becomes its default.
    /// A deliberate opt-out and every saved plan retain their own choice.
    private func adoptNewPlanArchiveProtectionDefaultIfUntouched() {
        guard isNewElephantoPlan,
              archiveSecurityKeyID == newPlanArchiveProtectionDefaultKeyID,
              let readyKeyID = archiveSecurity.defaultNewPlanKeyID else { return }
        let previousDefault = newPlanArchiveProtectionDefaultKeyID
        newPlanArchiveProtectionDefaultKeyID = readyKeyID
        archiveSecurityKeyID = readyKeyID
        if var baseline = savedEditorConfig, baseline.archiveSecurityKeyID == previousDefault {
            baseline.archiveSecurityKeyID = readyKeyID
            savedEditorConfig = baseline
        }
    }

    /// Clears the deleted plan selection and records a clean, empty editor baseline.
    /// Keeping this transition explicit prevents the close guard from comparing the
    /// empty screen against the last removed plan.
    func resetEditorAfterRemovingLastSchedule() {
        selectedScheduleID = nil
        selectedScheduleRuntimeControl = .active
        resetNewPlanDraft()
    }

    /// An untouched new-plan draft must reflect the current system time whenever it is opened.
    func refreshNewPlanStartDateIfNeeded() {
        guard isNewElephantoPlan else { return }
        // Preserve a date the user intentionally selected while editing the draft.
        guard !dailyStartDateWasExplicitlySelected else { return }
        let currentDate = currentDateProvider()
        guard !Self.datesMatchToMinute(dailyStartDate, currentDate) else { return }
        dailyStartDate = currentDate
        dailyTime = currentDate
        if let stop = dailyStopDate, stop <= currentDate {
            dailyStopDate = calendar.date(byAdding: .day, value: 1, to: currentDate)
        }
        // Move only the untouched time baseline. Folder and schedule edits must
        // remain dirty when the app clock advances to a new minute or day.
        if var baseline = savedEditorConfig {
            let components = calendar.dateComponents([.hour, .minute], from: currentDate)
            baseline.dailyHour = components.hour ?? baseline.dailyHour
            baseline.dailyMinute = components.minute ?? baseline.dailyMinute
            baseline.dailyStartDate = currentDate
            savedEditorConfig = baseline
        }
    }

    /// Reconciles an untouched start field with the system clock immediately
    /// before persistence. This covers a plan editor left open across midnight.
    /// Live always begins now; Snapshot preserves an explicitly selected date.
    func refreshScheduleStartDateForSaveIfNeeded() {
        let currentDate = currentDateProvider()
        let shouldTrackCurrentTime = syncMode == .live
            || (isNewElephantoPlan
                && !dailyStartDateWasExplicitlySelected
                && dailyStartDate < currentDate)
        guard shouldTrackCurrentTime,
              !Self.datesMatchToMinute(dailyStartDate, currentDate) else { return }
        dailyStartDate = currentDate
        dailyTime = currentDate
        if let stop = dailyStopDate, stop <= currentDate {
            dailyStopDate = calendar.date(byAdding: .day, value: 1, to: currentDate)
        }
    }

    func reviewDuplicatePlan(_ id: String) {
        guard !isWorking, [editorFolderCheck.primary, editorFolderCheck.secondary].contains(.duplicate(id)),
              let duplicate = installedSchedules.first(where: { $0.id == id }) else { return }
        showDuplicatePlan(duplicate)
    }

    private func showDuplicatePlan(_ duplicate: InstalledSchedule) {
        alertMessage = ElephantoAlert(title: "Schedule Already Exists",
            message: "A plan already uses these source and destination folders. Choose Modify Existing to review that saved plan. Your draft is kept unless you choose to modify it.",
            tone: .none, existingPlan: .init(scheduleID: duplicate.id, sourcePath: duplicate.config.source,
                destinationPaths: duplicate.config.destinationTargets), badge: .information)
    }

    /// Resolves the edit identity before any files or launch agents are changed.
    func scheduleCanBeSaved() -> Bool {
        if config.archivesEnabled && archiveStorageSelectionIncomplete {
            alertMessage = ElephantoAlert(title: "Choose an Archive Folder",
                message: "Choose a custom archive folder for each destination, or turn on Use Default before saving this plan.", badge: .information)
            return false
        }
        if !isNewElephantoPlan && selectedSchedule == nil {
            alertMessage = ElephantoAlert(title: "Choose an Existing Elephanto", message: "Select a plan to modify, or choose Create New Elephanto.", badge: .information)
            return false
        }
        let proposedDestinations = config.destinationTargets
        // Include the saved version of the edited plan: changing its settings
        // must not make its former archive locations available for mirroring.
        for destination in proposedDestinations {
            if let owner = BackupPaths.archiveConflict(destination: destination,
                plans: installedSchedules.map(\.config) + [config]) {
                let name = URL(fileURLWithPath: owner.source).lastPathComponent
                alertMessage = ElephantoAlert(title: "This folder contains saved archives",
                    message: "This destination overlaps an archive location used by ‘\(name)’. Mirroring could delete those archives. Choose a separate destination folder.", badge: .warning)
                return false
            }
        }
        let duplicate = installedSchedules.first { schedule in
            (isNewElephantoPlan || schedule.id != selectedScheduleID)
                && BackupSafety.canonicalPath(schedule.config.source) == BackupSafety.canonicalPath(source)
                && schedule.config.destinationTargets.contains { existingDestination in
                    proposedDestinations.contains {
                        BackupSafety.canonicalPath(existingDestination) == BackupSafety.canonicalPath($0)
                    }
                }
        }
        if let duplicate {
            showDuplicatePlan(duplicate)
            return false
        }
        let peers = installedSchedules.filter { isNewElephantoPlan || $0.id != selectedScheduleID }.map(\.config)
        if proposedDestinations.contains(where: { BackupPaths.sourceConflict(destination: $0, plans: peers) != nil })
            || peers.contains(where: { plan in
                plan.destinationTargets.contains { !BackupSafety.pathsAreSafelySeparated(source: source, target: $0) }
            }) {
            alertMessage = ElephantoAlert(title: "Overlapping Backup Folders",
                message: "Keep each source separate from other plans’ backup destinations.", badge: .warning)
            return false
        }
        if installedSchedules.contains(where: { schedule in
            (isNewElephantoPlan || schedule.id != selectedScheduleID)
                && schedule.config.destinationTargets.contains { existingDestination in
                    proposedDestinations.contains {
                        !BackupSafety.pathsAreSafelySeparated(source: existingDestination, target: $0)
                    }
                }
        }) {
            alertMessage = ElephantoAlert(title: "Overlapping Backup Destination", message: "An existing backup uses this destination or a parent/child folder. Choose a separate destination or modify the existing backup.", badge: .warning)
            return false
        }
        return true
    }

    private func apply(_ loaded: BackupConfig, preservingDraftDefault: Bool = false) {
        rejectedPlanPick = nil
        if !preservingDraftDefault { draftPrimaryBackupDefaults = nil }
        useDefaultDestination = draftPrimaryBackupDefaults?.enabled ?? loaded.useDefaultDestination ?? false
        source = loaded.source
        target = loaded.target
        secondaryTarget = loaded.secondaryTarget ?? ""
        secondaryDestinationEnabled = !(loaded.secondaryTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        customDestination = loaded.customDestination ?? loaded.target
        syncMode = loaded.resolvedSyncMode
        refreshEnabled = loaded.archivesEnabled
        archiveSecurityKeyID = loaded.archiveSecurityKeyID
        archiveFrequency = loaded.archiveFrequency ?? "weekly"
        weeklyWeekday = min(max(1, loaded.weeklyWeekday), 7)
        monthlyDay = min(max(1, loaded.monthlyDay ?? 1), 31)
        archiveStorageFolder = loaded.archiveStorageFolder
        archiveStorageFolders = loaded.archiveStorageFolders ?? [:]
        archiveEveryDays = min(max(1, loaded.archiveEveryDays ?? 1), 365)
        retention = min(max(1, loaded.archiveRetention), archiveFrequency == "monthly" ? 2 : 8)
        notificationsEnabled = loaded.notificationsEnabled ?? true
        requiresACPower = loaded.requiresACPower ?? false
        let legacyDailyTime = time(hour: loaded.dailyHour, minute: loaded.dailyMinute)
        dailyTime = legacyDailyTime
        dailyStartDate = loaded.dailyStartDate ?? legacyDailyTime
        dailyStopDate = loaded.dailyStopDate
        refreshTime = time(hour: loaded.weeklyHour, minute: loaded.weeklyMinute)
        dailyStartDateWasExplicitlySelected = false
        savedEditorConfig = config
    }

    func refreshInstalledSchedules(selecting id: String? = nil) {
        scheduleRegistryGeneration = UUID()
        publishInstalledSchedules(Result { try installedScheduleLoader() }, selecting: id)
    }

    /// The timer and Retry button share one bounded lock read. Keep publication
    /// on the main actor and discard a retry overtaken by a registry refresh.
    func recoverInstalledSchedules() async {
        guard !Task.isCancelled, scheduleInstallationIssue != nil else { return }
        if let task = scheduleRecoveryTask {
            await task.value
            return
        }
        let generation = scheduleRegistryGeneration, loader = installedScheduleLoader
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Result { try loader() } }.value
            guard let self else { return }
            self.scheduleRecoveryTask = nil
            self.isRecoveringInstalledSchedules = false
            guard !Task.isCancelled, self.scheduleRegistryGeneration == generation else { return }
            self.publishInstalledSchedules(result, selecting: nil)
        }
        scheduleRecoveryTask = task
        isRecoveringInstalledSchedules = true
        await task.value
    }

    private func publishInstalledSchedules(_ result: Result<[InstalledSchedule], Error>, selecting id: String?) {
        let previousIssue = scheduleInstallationIssue
        let recoveringEmptyRegistry = scheduleInstallationIssue != nil && installedSchedules.isEmpty
        let previousSelection = selectedScheduleID
        let wasNewPlan = isNewElephantoPlan
        let hadUnsavedChanges = hasUnsavedScheduleChanges
        switch result {
        case .success(let schedules):
            installedSchedules = schedules
            scheduleInstallationIssue = nil
        case .failure(let error):
            scheduleInstallationIssue = error.localizedDescription
            if previousIssue == nil {
                alertMessage = ElephantoAlert(title: "Schedules Need Recovery",
                    message: error.localizedDescription + " Existing plans were kept. Restore access or free space, then retry loading plans.", badge: .recovery)
            }
            return
        }
        if previousIssue != nil, id == nil {
            let previous = installedSchedules.first { $0.id == previousSelection }
            if !wasNewPlan, let previous {
                // A valid same-plan draft retains its edits. An untouched editor
                // follows the recovered saved configuration for that same ID.
                selectedScheduleID = previous.id
                if !hadUnsavedChanges { apply(previous.config) }
            } else if hadUnsavedChanges || (wasNewPlan && !recoveringEmptyRegistry) {
                // Never pair a removed plan's draft with a replacement ID.
                // Saving this preserved draft can only create a new plan.
                selectedScheduleID = nil
                isNewElephantoPlan = true
                selectedScheduleRuntimeControl = .active
                if !wasNewPlan {
                    status = "The previously edited plan is no longer saved. Your changes are kept as a new-plan draft."
                }
            } else if let recovered = installedSchedules.first {
                selectedScheduleID = recovered.id
                isNewElephantoPlan = false
                apply(recovered.config)
            } else {
                resetEditorAfterRemovingLastSchedule()
            }
            if alertMessage?.title == "Schedules Need Recovery" { alertMessage = nil }
            return
        }
        if let id, installedSchedules.contains(where: { $0.id == id }) {
            selectedScheduleID = id
        } else if !installedSchedules.contains(where: { $0.id == selectedScheduleID }) {
            selectedScheduleID = installedSchedules.first?.id
        }
        if recoveringEmptyRegistry, let schedule = selectedSchedule {
            isNewElephantoPlan = false
            apply(schedule.config)
        }
        if previousIssue != nil, alertMessage?.title == "Schedules Need Recovery" { alertMessage = nil }
    }

    /// Keeps retention valid when the user switches between weekly and monthly schedules.
    func clampRetention() {
        retention = min(max(1, retention), retentionLimit)
    }

    // MARK: Folder selection

    func chooseSource() { chooseFolder(current: source) { self.source = $0 } }
    func setDefaultDestination(_ enabled: Bool) {
        guard enabled != useDefaultDestination else { return }
        if enabled { customDestination = target }
        useDefaultDestination = enabled
        target = enabled ? suggestedPrimaryDestination : customDestination
    }

    func chooseTarget() {
        chooseFolder(current: target, destination: true, secondaryDraft: false,
                     destinationTitle: "Choose a primary backup folder") {
            self.useDefaultDestination = false
            self.target = $0
            self.customDestination = $0
        }
    }

    func setPrimaryBackupDefaultEnabled(_ enabled: Bool) {
        primaryBackupFolderDefaults.enabled = enabled
        primaryBackupFolderDefaults.store(in: primaryBackupPreferences)
    }

    func setPrimaryBackupDefaultFolder(_ folder: String?) {
        primaryBackupFolderDefaults.customFolder = folder
        primaryBackupFolderDefaults.store(in: primaryBackupPreferences)
    }

    func choosePrimaryBackupDefaultFolder() {
        chooseFolder(current: primaryBackupBaseFolder, destination: true,
                     destinationTitle: "Choose a default backup location") { [weak self] folder in
            self?.setPrimaryBackupDefaultFolder(folder)
        }
    }

    func setSecondaryDestinationEnabled(_ enabled: Bool) {
        secondaryDestinationEnabled = enabled
        if !enabled { secondaryTarget = "" }
    }

    /// Removes only the secondary lane from the editable plan. Existing backup files remain untouched.
    func removeSecondaryDestination() {
        secondaryTarget = ""
        secondaryDestinationEnabled = false
    }

    /// Removes the current primary lane and promotes the secondary destination without deleting either backup.
    func removePrimaryAndPromoteSecondary() {
        let promoted = secondaryTarget
        guard !promoted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        useDefaultDestination = false
        customDestination = promoted
        target = promoted
        secondaryTarget = ""
        secondaryDestinationEnabled = false
    }

    func chooseSecondaryTarget() {
        chooseFolder(current: secondaryTarget, destination: true, secondaryDraft: true) {
            self.secondaryTarget = $0
            self.secondaryDestinationEnabled = true
        }
    }

    var savedSourceAccessIncident: SavedSourceAccessIncident? {
        guard !isNewElephantoPlan, let saved = selectedSchedule,
              folderAccessEndpoint == .source, let message = folderAccessMessage else { return nil }
        let sourceID = BackupPaths.destinationIdentity(saved.config.source)
        let explicitSource = folderAccessPath.map(BackupPaths.destinationIdentity) == sourceID
        let heldSource = protectedFolderAccessHolds.contains {
            $0.source && $0.supersededByRetry != true && $0.contains(saved.config.source)
        }
        guard explicitSource || heldSource else { return nil }
        return .init(planID: saved.id, sourcePath: saved.config.source,
            title: folderAccessTitle, message: message)
    }

    /// Re-authorize the saved denied Source without replacing an unsaved draft.
    func chooseSavedSourceAccessAgain() {
        guard let incident = savedSourceAccessIncident else { return }
        chooseFolder(current: incident.sourcePath) { [weak self] path in
            guard let self, self.savedSourceAccessIncident?.planID == incident.planID,
                  self.savedSourceAccessIncident?.sourcePath == incident.sourcePath else { return }
            guard BackupPaths.destinationIdentity(path) == BackupPaths.destinationIdentity(incident.sourcePath) else {
                self.alertMessage = ElephantoAlert(title: "Choose the Saved Source Folder",
                    message: "To restore this permission, choose the saved Source folder: " + incident.sourcePath
                        + ". Your unsaved folder edits have not changed. Save those edits separately if you want to replace the Source.", badge: .information)
                return
            }
            self.retryFolderAccess()
        }
    }

    /// Explicit recheck of local saved-plan controls; never launches backup work.
    func checkScheduleControls() { refreshScheduleStatus(deferServiceCheck: true) }

    /// Native folder selection lets macOS grant this app access to a folder again.
    /// A separately running worker may still require its own Files and Folders permission.
    func chooseDeniedFolderAgain() {
        guard let endpoint = folderAccessEndpoint else { return }
        let current = endpoint == .source ? source : target
        chooseFolder(current: current, destination: endpoint == .destination) { path in
            if endpoint == .source {
                self.source = path
            } else {
                self.useDefaultDestination = false
                self.target = path
                self.customDestination = path
            }
            self.status = "Folder selected. Save the Elephanto plan to use it for automatic backups."
        }
    }

    /// Explicit availability check, with feedback even when the result is unchanged.
    /// Metadata reads run away from the UI thread; this never copies or creates folders.
    func checkFolders(target: String? = nil) {
        guard let schedule = selectedSchedule, !isWorking,
              folderCheckFeedback?.isChecking != true else { return }
        let paths = [schedule.config.source] + schedule.config.destinationTargets
        if let target, !schedule.config.destinationTargets.contains(target) { return }
        folderCheckTask?.cancel()
        folderCheckFeedback = .init(scheduleID: schedule.id, target: target, isChecking: true,
            hasUnavailableFolders: false, message: "Checking folders…")
        let probe = folderAvailabilityProbe
        folderCheckTask = Task { [weak self] in
            let began = ContinuousClock.now
            let availability = await Task.detached(priority: .userInitiated) { probe(paths) }.value
            // Let a fast local check render one readable activity state as well.
            try? await Task.sleep(until: began.advanced(by: .milliseconds(350)), clock: .continuous)
            guard let self, !Task.isCancelled, self.selectedScheduleID == schedule.id else { return }
            guard self.selectedSchedule.map({ [$0.config.source] + $0.config.destinationTargets }) == paths else {
                self.folderCheckFeedback = nil
                self.folderCheckTask = nil
                return
            }
            self.refreshScheduleStatus(folderAvailability: availability)
            let checked = [schedule.config.source] + (target.map { [$0] } ?? schedule.config.destinationTargets)
            let sourceMissing = availability[schedule.config.source] != true
            let destinationMissing = checked.dropFirst().contains { availability[$0] != true }
            let message: String
            if sourceMissing && destinationMissing { message = "Folders checked · Source and destination still unavailable." }
            else if sourceMissing { message = "Folders checked · Source still unavailable." }
            else if destinationMissing { message = "Folders checked · Destination still unavailable." }
            else { message = "Folders checked · Saved folders are available." }
            self.folderCheckFeedback = .init(scheduleID: schedule.id, target: target, isChecking: false,
                hasUnavailableFolders: sourceMissing || destinationMissing, message: message)
            self.folderCheckTask = nil
        }
    }

    func folderCheckFeedback(for target: String?) -> FolderCheckFeedback? {
        guard let feedback = folderCheckFeedback, feedback.scheduleID == selectedScheduleID,
              feedback.isChecking || feedback.target == nil || target == nil || feedback.target == target else { return nil }
        return feedback
    }

    /// Retry explicitly, keeping app access separate from the worker's confirmation.
    /// A selected Secondary checks its own path, and slow reads never block the UI.
    func retryFolderAccess(target: String? = nil) {
        guard let schedule = selectedSchedule, !isWorking,
              folderCheckFeedback?.isChecking != true else { return }
        let destination = target ?? schedule.config.target
        guard schedule.config.destinationTargets.contains(destination) else { return }
        let paths = [schedule.config.source] + schedule.config.destinationTargets
        let holdURL = ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL)
        let matchingHolds = protectedFolderAccessHolds.filter { hold in paths.contains(where: hold.contains) }
        // One explicit protected-area retry releases all affected saved plans,
        // while preserving every lane's independent pause, skip and capacity state.
        for affected in installedSchedules where affected.id != schedule.id
            && matchingHolds.contains(where: { hold in
                hold.contains(affected.config.source) || affected.config.destinationTargets.contains(where: hold.contains)
            }) {
            guard updateRuntimeControls(for: affected, change: { $0.permissionRetrySequence &+= 1 }) != nil else { return }
        }
        folderCheckTask?.cancel()
        folderCheckFeedback = .init(scheduleID: schedule.id, target: destination, isChecking: true,
            hasUnavailableFolders: false, message: "Checking access…", action: .retryAccess)
        var sequences: [Int] = []
        guard let control = updateRuntimeControls(for: schedule, change: {
            $0.permissionRetrySequence &+= 1
            sequences.append($0.permissionRetrySequence)
        }) else {
            folderCheckFeedback = .init(scheduleID: schedule.id, target: destination, isChecking: false,
                hasUnavailableFolders: true, message: "Access retry could not start. The schedule controls could not be updated. Try again after resolving the reported error.", action: .retryAccess)
            return
        }
        do { try ProtectedFolderAccessStore.clear(paths: paths, at: holdURL) }
        catch {
            globalBackupControlIssue = "Access retry could not release the saved hold. " + error.localizedDescription
            folderCheckFeedback = .init(scheduleID: schedule.id, target: destination, isChecking: false,
                hasUnavailableFolders: true, message: globalBackupControlIssue!, action: .retryAccess)
            return
        }
        selectedScheduleRuntimeControl = control
        let expectedSequences = sequences
        let probe = folderAccessProbe
        let availabilityProbe = folderAvailabilityProbe
        let checkedPaths = [schedule.config.source, destination]
        let selectedIndex = destination == schedule.config.target ? 0 : 1
        folderCheckTask = Task { [weak self] in
            let began = ContinuousClock.now
            let result = await Task.detached(priority: .userInitiated) {
                let sourceDenial = probe(checkedPaths[0], .source)
                let denial = sourceDenial ?? probe(destination, .destination)
                return (denial, availabilityProbe(paths))
            }.value
            try? await Task.sleep(until: began.advanced(by: .milliseconds(500)), clock: .continuous)
            guard let self, !Task.isCancelled, self.selectedScheduleID == schedule.id else { return }
            guard self.selectedSchedule.map({ [$0.config.source] + $0.config.destinationTargets }) == paths else {
                self.folderCheckFeedback = nil; self.folderCheckTask = nil
                return
            }
            let denial = result.0
            let unavailable = checkedPaths.contains { result.1[$0] != true }
            // Preserve lane-local skip/pause state and never overwrite a newer retry.
            // App-readable folders do not clear the worker's recorded incident.
            var index = 0
            let updated = self.updateRuntimeControls(for: schedule,
                destination: denial?.endpoint == .source ? nil : destination) { value in
                let laneIndex = denial?.endpoint == .source ? index : selectedIndex
                index += 1
                guard value.permissionRetrySequence == expectedSequences[laneIndex] else { return }
                if denial != nil { value.permissionDeniedSequence = value.permissionRetrySequence }
                // A foreground-readable root must not erase a denial the worker
                // just published for this retry (including a nested-file failure).
            }
            if let updated { self.selectedScheduleRuntimeControl = updated }
            if let denial {
                // A failed explicit app check must restore the shared hold too.
                // Readable app access still waits for the worker's confirmation.
                let lane = denial.endpoint == .source ? 0 : selectedIndex
                if let previous = matchingHolds.first(where: { $0.contains(denial.path) }),
                   lane < expectedSequences.count {
                    let controls = self.runtimeControlURLs(for: schedule)
                    if lane < controls.count {
                        _ = try? ProtectedFolderAccessStore.block(.init(scope: previous.scope, path: denial.path,
                            source: denial.endpoint == .source, title: denial.title, detail: denial.detail,
                            savedAt: Date(), runtimeControlPath: controls[lane].path,
                            retrySequence: expectedSequences[lane]), at: holdURL)
                    }
                }
                let logs = BackupPaths.destinationLogs(base: self.logDirectory(for: schedule),
                    target: destination, isPrimary: destination == schedule.config.target)
                // Record failure only. Only the worker can record restored access.
                _ = try? FolderAccess.record(denial, restored: false, at: ElephantoActivityHistory.file(in: logs))
            }
            self.refreshScheduleStatus(folderAvailability: result.1)
            let freshURLs = self.runtimeControlURLs(for: schedule)
            let freshControls = (try? RuntimeControlStore.readAll(from: freshURLs))?.map {
                $0.flatMap { try? JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) }
            }
            let controlEvidenceUnavailable = freshControls?.count != freshURLs.count
                || freshControls?.contains(where: { $0 == nil }) != false
            let workerStillDenied = freshControls?.contains {
                $0.map { $0.permissionDeniedSequence == $0.permissionRetrySequence } ?? false
            } ?? false
            let activeHold = (try? ProtectedFolderAccessStore.read(at: holdURL))?.contains {
                $0.contains(schedule.config.source) || $0.contains(destination)
            } ?? true
            let role = denial?.endpoint == .source ? "Source" : selectedIndex == 0 ? "Primary" : "Secondary"
            let message: String
            if updated == nil {
                message = "Access check finished, but the retry could not be updated. Review the schedule error and try again."
            } else if denial != nil {
                message = "Access still blocked · \(role) folder. Allow access in macOS Settings, then retry."
            } else if unavailable {
                message = "Access could not be verified · A saved folder is unavailable. Reconnect it or update its location, then retry."
            } else if controlEvidenceUnavailable {
                message = "Worker verification could not be read. Review the schedule controls and try again."
            } else if workerStillDenied || activeHold {
                message = "Worker access is still blocked. Review the source and destination status."
            } else {
                message = "The app can read these folders."
            }
            self.folderCheckFeedback = .init(scheduleID: schedule.id, target: destination, isChecking: false,
                hasUnavailableFolders: denial != nil || unavailable || updated == nil || controlEvidenceUnavailable || workerStillDenied || activeHold, message: message, action: .retryAccess)
            // Bounded passive refreshes let a worker-confirmed recovery reach the UI.
            self.folderCheckTask = Task { [weak self] in
                for delay in [1.0, 3.0, 6.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self, !Task.isCancelled, self.selectedScheduleID == schedule.id else { return }
                    self.refreshScheduleStatus()
                }
            }
        }
    }

    /// Adds one or more globally excluded folders using the native directory picker.
    @discardableResult
    func chooseExcludedFolders() -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose folders Elephanto should skip in every backup plan."
        guard panel.runModal() == .OK else { return false }
        return addExcludedFolders(panel.urls)
    }

    @discardableResult
    func addExcludedFolders(_ folders: [URL]) -> Bool {
        let additions = folders.filter(\.isFileURL).map { $0.standardizedFileURL.path }
        guard !additions.isEmpty else { return false }
        return updateBackupExclusions {
            $0.settings.selectedFolderPaths = Array(Set($0.settings.selectedFolderPaths + additions))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    @discardableResult
    func removeExcludedFolder(_ path: String) -> Bool {
        updateBackupExclusions { $0.settings.selectedFolderPaths.removeAll { $0 == path } }
    }

    @discardableResult
    func clearExcludedFolders() -> Bool {
        updateBackupExclusions { $0.settings.selectedFolderPaths.removeAll() }
    }

    @discardableResult
    func addExcludedFileExtension(_ value: String) -> Bool {
        guard let normalized = BackupExclusionSettings.normalizedFileExtension(value) else { return false }
        guard !excludedFileExtensions.contains(normalized) else { return true }
        return updateBackupExclusions {
            $0.settings.fileExtensions.append(normalized)
            $0.settings.fileExtensions.sort()
        }
    }

    @discardableResult
    func removeExcludedFileExtension(_ value: String) -> Bool {
        updateBackupExclusions { $0.settings.fileExtensions.removeAll { $0 == value } }
    }

    @discardableResult
    func setBackupExcludeHiddenFiles(_ value: Bool) -> Bool {
        updateBackupExclusions { $0.settings.excludeHiddenFiles = value }
    }

    @discardableResult
    func setBackupExcludeCacheFolders(_ value: Bool) -> Bool {
        updateBackupExclusions { $0.settings.excludeCacheFolders = value }
    }

    @discardableResult
    func setBackupExcludeFilesLargerThan(_ value: Bool) -> Bool {
        updateBackupExclusions { $0.excludeFilesLargerThan = value }
    }

    @discardableResult
    func setMaximumBackupExcludedFileSizeMB(_ value: Int) -> Bool {
        updateBackupExclusions { $0.maximumFileSizeMB = value }
    }

    /// Persists Advanced Settings independently so every installed plan uses them immediately.
    @discardableResult
    func saveBackupExclusions() -> Bool {
        updateBackupExclusions { _ in }
    }

    private func updateBackupExclusions(_ edit: (inout BackupExclusionValues) -> Void) -> Bool {
        var proposed = backupExclusionValues
        edit(&proposed)
        proposed.maximumFileSizeMB = min(max(1, proposed.maximumFileSizeMB), 1_000_000)
        proposed.settings.maximumFileSizeBytes = proposed.excludeFilesLargerThan
            ? Int64(proposed.maximumFileSizeMB) * 1_000_000 : nil
        do {
            try FileManager.default.createDirectory(
                at: backupExclusionsURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(proposed.settings).write(to: backupExclusionsURL, options: .atomic)
            savedBackupExclusionValues = proposed
            if backupExclusionValues != proposed { backupExclusionValues = proposed }
            return true
        } catch {
            // UI setters only publish after a successful write. Restore the last
            // saved snapshot too if a caller edited values before saving them.
            if backupExclusionValues != savedBackupExclusionValues {
                backupExclusionValues = savedBackupExclusionValues
            }
            backupExclusionSaveFailure &+= 1
            alertMessage = ElephantoAlert(
                title: "Could Not Save Backup Exclusions",
                message: "The change wasn’t saved. Settings shows your previous values. " + error.localizedDescription,
                badge: .failure
            )
            return false
        }
    }

    static func destinationIsVolumeRoot(_ url: URL) -> Bool {
        BackupSafety.destinationIsVolumeRoot(url.path)
    }

    nonisolated static func archiveStorageFolderIsSafe(_ folder: String, source: String, destinations: [String]) -> Bool {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        guard folder.hasPrefix("/"), !folder.contains("\0"),
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
              !BackupSafety.destinationIsVolumeRoot(folder),
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeUUIDStringKey]),
              values.isDirectory == true, values.isSymbolicLink != true, values.volumeUUIDString != nil,
              FileManager.default.isWritableFile(atPath: folder) else { return false }
        return ([source] + destinations).allSatisfy { BackupSafety.pathsAreSafelySeparated(source: $0, target: folder) }
    }

    func chooseArchiveStorageFolder(destinationIndex: Int = 0) {
        let destinations = config.destinationTargets
        guard destinations.indices.contains(destinationIndex) else { return }
        let destination = destinations[destinationIndex]
        chooseFolder(current: config.customArchiveStorageFolder(for: destination)
            ?? BackupPaths.archiveStorageRoot(target: destination).path) { folder in
            let endpoints = self.installedSchedules.flatMap { [$0.config.source] + $0.config.destinationTargets }
                + [self.source, self.target] + (self.secondaryDestinationEnabled ? [self.secondaryTarget] : [])
            guard Self.archiveStorageFolderIsSafe(folder, source: self.source, destinations: endpoints.filter { !$0.isEmpty }) else {
                self.reportRejectedPlanPick(.archive(destinationIndex))
                self.alertMessage = ElephantoAlert(title: "Choose Separate Archive Storage",
                    message: "Choose an available folder outside all Elephanto source and backup folders. Existing archives stay where they are.", badge: .warning)
                return
            }
            self.rejectedPlanPick = nil
            self.archiveStorageFolders[destination] = folder
            self.recordPlanSetupReview(step: 3)
        }
    }

    private func chooseFolder(current: String, destination: Bool = false, secondaryDraft: Bool? = nil,
                              destinationTitle: String = "Choose a Backup Folder", assign: @escaping (String) -> Void) {
        // Configure a directory-only native macOS picker.
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if destination {
            panel.title = destinationTitle
            panel.message = "Select a folder for this backup, or use New Folder to create and name one."
            panel.prompt = "Use Folder"
        }
        // Start in the current folder when it still exists.
        if FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        // Apply the selection only after the user confirms the panel.
        while panel.runModal() == .OK, let url = panel.url {
            if destination && Self.destinationIsVolumeRoot(url) {
                if let secondaryDraft { reportRejectedPlanPick(.destination(secondary: secondaryDraft)) }
                let alert = NSAlert()
                alert.messageText = "Choose a folder inside this drive"
                alert.informativeText = "Use New Folder to create and name a backup folder, or select an existing folder."
                alert.addButton(withTitle: "Choose Folder")
                _ = ScheduleConfirmationWindow.runCentered(alert)
                panel.directoryURL = url
                continue
            }
            if secondaryDraft != nil { rejectedPlanPick = nil }
            assign(url.path)
            break
        }
    }

    // MARK: Schedule installation

    /// Saves the plan and its jobs under the single shared background service.
    @discardableResult
    func installSchedule(activityKindOverride: ElephantoActivityEvent.Kind? = nil) -> Bool {
        if let scheduleInstallationIssue {
            alertMessage = ElephantoAlert(title: "Schedules Need Recovery",
                message: scheduleInstallationIssue + " Existing plans were kept. Restore access or free space, then use Retry Loading Plans.", badge: .recovery)
            return false
        }
        if isNewElephantoPlan, !planSetupCompletion.isComplete || !hasVisitedNewPlanScheduleInfo || !hasChosenNewPlanSyncMode
            || (newPlanArchiveSettingsRequired && !hasConfirmedNewPlanArchiveSettings) {
            status = newPlanInstallationGuidance ?? "Complete this Elephanto Plan before installing its schedule."
            return false
        }
        if !isNewElephantoPlan, newPlanExternalRequest.changed, !newPlanExternalGateReady {
            status = newPlanExternalGuidance
            return false
        }
        refreshScheduleStartDateForSaveIfNeeded()
        // Step 1: Reject missing or unsafe folder combinations before touching launchd.
        guard validate() else { return false }
        guard scheduleCanBeSaved() else { return false }
        var proposed = config
        let existing = isNewElephantoPlan ? nil : selectedSchedule
        if let existing,
           Self.scheduleSettingsMatch(
               saved: existing.config,
               proposed: proposed,
               refreshAgentExists: FileManager.default.fileExists(
                   atPath: refreshAgentURL(for: existing).path
               )
           ) {
            alertMessage = ElephantoAlert(
                title: "Schedule Already Exists",
                message: "A schedule already exists with the same source, destination, and schedule settings.",
                tone: .none, dismissalTitle: "Close", badge: .information
            )
            return false
        }

        let id = existing?.usesLegacyAgents == true ? UUID().uuidString.lowercased() : (existing?.id ?? UUID().uuidString.lowercased())
        // Resolve saved aliases before installing services or creating folders.
        // Retention can still reach an older active root after a destination move.
        proposed.archiveDestinations = BackupArchiveLineage.updating(existing?.config.archiveDestinations,
            existing: existing?.config.destinationTargets ?? [], proposed: proposed.destinationTargets, planID: id, storageFolder: proposed.archiveStorageFolder, storageFolders: proposed.archiveStorageFolders)
        guard validate(proposed: proposed) else { return false }
        if proposed.destinationTargets.compactMap({ proposed.customArchiveStorageFolder(for: $0) }).contains(where: {
            !Self.archiveStorageFolderIsSafe($0, source: proposed.source, destinations: proposed.destinationTargets)
        }) {
            alertMessage = ElephantoAlert(title: "Choose Separate Archive Storage",
                message: "Choose an available folder outside the source and backup folders. A linked folder or drive root cannot be used.", badge: .warning)
            return false
        }
        let configURL = BackupPaths.scheduleConfig(id: id)
        let refreshAgent = BackupPaths.refreshAgent(id: id)
        let logs = BackupPaths.scheduleLogs(id: id)
        do {
            try ensureSharedBackgroundService()
            // Each plan has independent configuration, private job descriptions, and logs.
            // Create the destination once during installation. Later runs must find
            // this exact saved folder so a rename cannot silently create a new one.
            for destination in proposed.destinationTargets {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: destination, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
            try FileManager.default.createDirectory(at: BackupPaths.support, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: BackupPaths.logs, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: BackupPaths.jobs, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: BackupPaths.schedules, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            proposed.archiveDestinations = BackupArchiveLineage.updating(existing?.config.archiveDestinations,
                existing: existing?.config.destinationTargets ?? [], proposed: proposed.destinationTargets, planID: id, storageFolder: proposed.archiveStorageFolder, storageFolders: proposed.archiveStorageFolders)
            let primaryMode = proposed.resolvedSyncMode
            let labels = [BackupPaths.agentLabel(id: id, mode: "daily"), BackupPaths.agentLabel(id: id, mode: "refresh")]
            let legacyLabels = labels + (existing?.usesLegacyAgents == true ? ["com.elephanto.daily", "com.elephanto.refresh"] : [])
            let legacyFiles = legacyLabels.map { BackupPaths.agents.appendingPathComponent($0 + ".plist") }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            let runningLegacy = (DevelopmentSchedules.enabled || backgroundServicePreparer != nil) ? [] : legacyFiles.filter {
                serviceCommand(["print", "gui/\(getuid())/" + $0.deletingPathExtension().lastPathComponent]).status == 0
            }
            let installationFiles = [configURL] + labels.flatMap {
                [BackupPaths.managedAgent(label: $0), BackupPaths.jobs.appendingPathComponent($0 + ".cursor")]
            } + legacyFiles
            try ScheduleInstallationStore.transaction(files: installationFiles, jobs: BackupPaths.jobs, runningLegacyServices: runningLegacy) {
                try JSONEncoder().encode(proposed).write(to: configURL, options: .atomic)

                guard let worker = Self.workerExecutableURL(in: Bundle.main)?.path else {
                    throw NSError(domain: "Elephanto", code: 1, userInfo: [NSLocalizedDescriptionKey: "Backup worker is missing."])
                }
                let primaryAgentMode = Self.primaryAgentMode(for: primaryMode)
                let dailyLabel = BackupPaths.agentLabel(id: id, mode: "daily")
                try writeAgent(
                    label: dailyLabel, worker: worker, mode: primaryAgentMode,
                    schedule: Self.primaryAgentInterval(for: proposed),
                    runsContinuously: primaryMode == .live,
                    configURL: configURL, logDirectory: logs
                )
                try retireLegacyAgent(label: dailyLabel)

                let refreshLabel = BackupPaths.agentLabel(id: id, mode: "refresh")
                if proposed.hasSeparateArchivalJob {
                    let refreshSchedule = ManagedScheduleJob.archivalCalendarInterval(for: proposed)
                    try writeAgent(
                        label: refreshLabel, worker: worker, mode: "refresh",
                        schedule: refreshSchedule, configURL: configURL, logDirectory: logs
                    )
                    try retireLegacyAgent(label: refreshLabel)
                    status = primaryMode == .live
                        ? "Elephanto Live and \(archiveFrequency) archival installed."
                        : "Elephanto Snapshot and \(archiveFrequency) archival schedules installed."
                } else {
                    if FileManager.default.fileExists(atPath: refreshAgent.path) {
                        guard removeAgent(label: refreshLabel, plist: refreshAgent) else {
                            throw SharedSchedulerLaunch.failure(alertMessage?.message ?? "Could not remove the previous archival job.")
                        }
                    }
                    status = primaryMode == .archiveOnly
                        ? "Archive Only installed. \(archiveFrequency) source archives; no mirroring or Snapshot copies."
                        : primaryMode == .live ? "Elephanto Live installed. Archival is disabled."
                        : "Elephanto Snapshot installed. Archival is disabled."
                }

                // Converting the original single plan replaces only its fixed legacy agents.
                if existing?.usesLegacyAgents == true {
                    guard removeAgent(label: "com.elephanto.daily", plist: BackupPaths.dailyAgent),
                          removeAgent(label: "com.elephanto.refresh", plist: BackupPaths.refreshAgent) else {
                        throw SharedSchedulerLaunch.failure(alertMessage?.message ?? "Could not retire the previous jobs.")
                    }
                }

            }
            // History is recorded only after the complete plan is installed.
            // A history failure must not tell the user an active saved plan failed.
            var historyWarning: String?
            do {
                if existing?.usesLegacyAgents == true {
                    try Self.copyHistoryFiles(from: BackupPaths.logs, to: logs)
                }
                try ElephantoDestinationHistory.save(
                    existing: existing?.config.destinationTargets ?? [],
                    proposed: proposed.destinationTargets, in: logs,
                    at: currentDateProvider()
                )
                if let existing {
                    try Self.reassignPrimaryHistoryIfNeeded(previous: existing.config, proposed: proposed, in: logs)
                }
            } catch { historyWarning = error.localizedDescription }

            if let existing,
               let previousSecondary = existing.config.secondaryTarget,
               BackupSafety.canonicalPath(previousSecondary) == BackupSafety.canonicalPath(proposed.target),
               BackupSafety.canonicalPath(existing.config.target) != BackupSafety.canonicalPath(proposed.target) {
                let oldSecondaryControl = BackupPaths.destinationRuntimeControl(
                    primary: runtimeControlURLProvider(existing), target: previousSecondary
                )
                try? FileManager.default.removeItem(at: oldSecondaryControl)
            } else if let existing,
                      let previousSecondary = existing.config.secondaryTarget,
                      proposed.secondaryTarget.map(BackupSafety.canonicalPath)
                        != Optional(BackupSafety.canonicalPath(previousSecondary)) {
                let obsoleteControl = BackupPaths.destinationRuntimeControl(
                    primary: runtimeControlURLProvider(existing), target: previousSecondary
                )
                try? FileManager.default.removeItem(at: obsoleteControl)
            }

            refreshInstalledSchedules(selecting: id)
            isNewElephantoPlan = false
            dailyStartDateWasExplicitlySelected = false
            savedEditorConfig = config
            if let installed = selectedSchedule {
                let kind = activityKindOverride ?? (existing == nil ? .scheduleCreated : .scheduleModified)
                let title: String
                let detail: String
                switch kind {
                case .scheduleReactivated:
                    title = "Elephanto \(primaryMode.title) Reactivated"
                    if proposed.archivesEnabled {
                        detail = "Elephanto \(primaryMode.title) and archival operations were activated again."
                    } else {
                        detail = "Elephanto \(primaryMode.title) was activated again."
                    }
                case .scheduleModified:
                    if let previousMode = existing?.config.resolvedSyncMode,
                       previousMode != primaryMode {
                        title = "Sync Mode Changed to Elephanto \(primaryMode.title)"
                        detail = "The plan changed from Elephanto \(previousMode.title) to Elephanto \(primaryMode.title)."
                    } else {
                        title = "Elephanto \(primaryMode.title) Modified"
                        detail = "The Elephanto \(primaryMode.title) plan settings were updated."
                    }
                default:
                    title = "Elephanto \(primaryMode.title) Created"
                    if primaryMode == .live {
                        detail = "Elephanto Live continuous mirroring was created."
                    } else if primaryMode == .archiveOnly {
                        detail = "Archive Only was created. Only scheduled source archives run; destination files are not mirrored or refreshed."
                    } else {
                        let scheduledDate = proposed.dailyStartDate
                            ?? Self.time(hour: proposed.dailyHour, minute: proposed.dailyMinute,
                                         baseDate: currentDateProvider(), calendar: calendar)
                        detail = "Elephanto Snapshot scheduled for \(BackupTimeDisplay.dateTime(scheduledDate, format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"))."
                    }
                }
                recordActivity(kind, title: title, detail: detail, for: installed)
                if let existing,
                   let archivalChange = Self.archivalChangePresentation(
                       previous: existing.config,
                       proposed: proposed
                   ) {
                    recordActivity(
                        archivalChange.kind,
                        title: archivalChange.title,
                        detail: archivalChange.detail,
                        for: installed
                    )
                }
            }
            refreshScheduleStatus()
            handleSuccessfulScheduleSave(
                wasModification: existing != nil,
                notificationsEnabled: proposed.notificationsEnabled ?? true,
                syncMode: primaryMode,
                destinationChanged: existing.map {
                    Self.destinationFoldersChanged(previous: $0.config, proposed: proposed)
                } ?? false,
                checkmarkPlanID: historyWarning == nil && activityKindOverride == nil ? id : nil
            )
            if let historyWarning {
                alertMessage = ElephantoAlert(title: "Schedule Saved; History Needs Attention",
                    message: "The plan and automatic jobs were saved. Some history could not be updated: " + historyWarning,
                    tone: .none, attentionRequired: true, badge: .warning)
            }
            return true
        } catch {
            status = "Install failed: \(error.localizedDescription)"
            alertMessage = ElephantoAlert(
                title: "Could Not Install Schedule",
                message: error.localizedDescription, badge: .failure
            )
            return false
        }
    }

    /// Describes only a persisted archival Yes/No transition. Draft changes and
    /// unrelated schedule edits must not create an archival history entry.
    static func archivalChangePresentation(
        previous: BackupConfig,
        proposed: BackupConfig
    ) -> ArchivalChangePresentation? {
        let wasEnabled = previous.archivesEnabled
        let isEnabled = proposed.archivesEnabled
        guard wasEnabled != isEnabled else { return nil }

        let modeName = "Elephanto \(proposed.resolvedSyncMode.title)"
        return ArchivalChangePresentation(
            kind: isEnabled ? .archivalEnabled : .archivalDisabled,
            title: "\(modeName) Archival \(isEnabled ? "Enabled" : "Disabled")",
            detail: "Backup Refresh/Archival was \(isEnabled ? "enabled" : "disabled") for this \(modeName) plan."
        )
    }

    /// Moves legacy completion logs into the plan-specific folder without replacing newer data.
    nonisolated static func copyHistoryFiles(from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: source.path) else { return }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for file in try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let copy = destination.appendingPathComponent(file.lastPathComponent)
            guard !fileManager.fileExists(atPath: copy.path) else { continue }
            try fileManager.copyItem(at: file, to: copy)
        }
    }

    /// Reassigns the per-destination diagnostic/history directories when the former
    /// secondary becomes primary. Backup contents and archives are never moved.
    nonisolated static func reassignPrimaryHistoryIfNeeded(previous: BackupConfig, proposed: BackupConfig,
                                                         in base: URL) throws {
        guard BackupSafety.canonicalPath(previous.target) != BackupSafety.canonicalPath(proposed.target) else { return }
        // Replacing primary must isolate the former lane just as promotion does.
        // Preserve its original context, then label the newly active lane.
        try ElephantoLogContext.configure(previous.configured(forDestination: previous.target), in: base)
        try promoteDestinationHistory(in: base, previousPrimary: previous.target, promotedTarget: proposed.target)
        try ElephantoLogContext.configure(proposed.configured(forDestination: proposed.target), in: base)
    }

    nonisolated static func promoteDestinationHistory(
        in base: URL,
        previousPrimary: String,
        promotedTarget: String
    ) throws {
        let fileManager = FileManager.default
        // Atomic log writers and their advisory locks are bound to their
        // original paths. Moving either can break an in-flight rename or let
        // a second writer acquire a different lock for the same destination.
        func isWriterArtifact(_ url: URL) -> Bool {
            let name = url.lastPathComponent
            return name.hasPrefix(".") && (name.hasSuffix(".tmp") || name.hasSuffix(".lock"))
        }
        let previousPrimaryLogs = BackupPaths.destinationLogs(
            base: base, target: previousPrimary, isPrimary: false
        )
        let promotedLogs = BackupPaths.destinationLogs(
            base: base, target: promotedTarget, isPrimary: false
        )
        let durableBase = ElephantoActivityHistory.durableFile(for: ElephantoActivityHistory.file(in: base))?
            .deletingLastPathComponent()
        if durableBase != nil {
            for directory in [base, previousPrimaryLogs, promotedLogs] {
                let activity = ElephantoActivityHistory.file(in: directory)
                if fileManager.fileExists(atPath: activity.path) {
                    try ElephantoActivityHistory.normalize(at: activity)
                }
            }
        }
        try fileManager.createDirectory(at: previousPrimaryLogs, withIntermediateDirectories: true)

        let unified = fileManager.fileExists(atPath: ElephantoPlanHistory.file(in: base).path)
        let retainedFiles = Set(["destination-history.json", ElephantoPlanHistory.fileName, "." + ElephantoPlanHistory.fileName + ".lock"]
            + (unified ? [ElephantoActivityHistory.fileName, ElephantoActivityHistory.tableFileName] : []))
        let baseItems = try fileManager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants]
        )
        for item in baseItems {
            guard !isWriterArtifact(item) else { continue }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory != true else { continue }
            guard !retainedFiles.contains(item.lastPathComponent) else { continue }
            let destination = previousPrimaryLogs.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                if item.lastPathComponent == ElephantoActivityHistory.fileName {
                    let existing = ElephantoActivityHistory.load(from: destination)
                    let incoming = ElephantoActivityHistory.load(from: item)
                    for event in incoming.reversed() where !existing.contains(event) {
                        try ElephantoActivityHistory.append(event, to: destination)
                    }
                    try fileManager.removeItem(at: item)
                    continue
                }
                if item.lastPathComponent == ElephantoActivityHistory.tableFileName {
                    try fileManager.removeItem(at: item)
                    continue
                }
                // Keep older diagnostics instead of replacing them on a later
                // primary/secondary rotation. Activity uses the merged log above.
                let preserved = previousPrimaryLogs.appendingPathComponent(
                    "\(item.deletingPathExtension().lastPathComponent)-previous-\(UUID().uuidString).\(item.pathExtension)"
                )
                try fileManager.moveItem(at: destination, to: preserved)
            }
            try fileManager.moveItem(at: item, to: destination)
        }

        // The durable store follows the same lane rotation. Its path is outside
        // Library/Logs, so this recursive call has no further durable counterpart.
        if let durableBase {
            try promoteDestinationHistory(in: durableBase, previousPrimary: previousPrimary,
                                          promotedTarget: promotedTarget)
        }
        guard fileManager.fileExists(atPath: promotedLogs.path) else { return }

        let promotedItems = try fileManager.contentsOfDirectory(
            at: promotedLogs,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants]
        )
        for item in promotedItems {
            guard !isWriterArtifact(item) else { continue }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory != true, !retainedFiles.contains(item.lastPathComponent) else { continue }
            let destination = base.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: item, to: destination)
        }
        if (try? fileManager.contentsOfDirectory(atPath: promotedLogs.path).isEmpty) == true {
            try fileManager.removeItem(at: promotedLogs)
        }
    }

    /// Reports saved changes and starts the initial Snapshot or destination-repair copy.
    nonisolated static func destinationFoldersChanged(previous: BackupConfig, proposed: BackupConfig) -> Bool {
        if BackupSafety.canonicalPath(previous.target) != BackupSafety.canonicalPath(proposed.target) {
            return true
        }
        if let secondary = proposed.secondaryTarget,
           previous.secondaryTarget.map(BackupSafety.canonicalPath) != BackupSafety.canonicalPath(secondary) {
            return true
        }
        // A replacement folder at the same path is a changed destination too.
        // An unavailable folder alone does not turn a schedule-only edit into a copy.
        return proposed.destinationTargets.contains { target in
            guard let expected = previous.archiveDestinations?[target]?.folder,
                  let current = BackupArchiveLineage.FolderIdentity.read(target) else { return false }
            return expected != current
        }
    }

    func handleSuccessfulScheduleSave(
        wasModification: Bool,
        notificationsEnabled: Bool,
        syncMode: BackupSyncMode = .snapshot,
        destinationChanged: Bool = false,
        checkmarkPlanID: String? = nil
    ) {
        refreshGlobalBackupControl()
        if backupAutomationIsBlocked {
            let message = globalBackupControlIssue == nil
                ? "The schedule was saved while all backups are paused. Resume Elephanto in Settings when you are ready. Each plan keeps its own pause and stop settings."
                : "The schedule was saved. Backup pause settings need attention in Settings before backup work can start."
            alertMessage = ElephantoAlert(title: wasModification ? "Schedule Modified" : "Schedule Installed",
                message: message, tone: .success, badge: globalBackupControlIssue == nil ? .pause : .recovery)
            status = globalBackupControlIssue == nil ? "Schedule saved. Elephanto remains paused." : "Schedule saved. Backup pause settings need attention."
            if notificationsEnabled { notificationPoster(message) }
            return
        }
        let badgePlanID = checkmarkPlanID.flatMap { id in
            selectedScheduleID == id && !selectedScheduleIsPaused && !selectedScheduleIsStopped ? id : nil
        }
        let archiveMessage = "Archive Only was \(wasModification ? "updated" : "installed"). Source archives will run on the archival schedule. Use Elephanto Now to create an archive now."
        alertMessage = ElephantoAlert(
            title: wasModification ? "Schedule Modified" : "Schedule Installed",
            message: syncMode == .archiveOnly ? archiveMessage : wasModification
                ? (destinationChanged
                    ? "The destination folder was updated. A backup to the saved destination is starting now."
                    : "The selected backup schedule was updated successfully.")
                : (syncMode == .live
                    ? "Elephanto Live was installed and is now watching for changes."
                    : "A new backup schedule was installed successfully. The first backup is now running."),
            tone: .success, badge: .success, drawsNativeSuccessBadge: badgePlanID == nil
        )
        if let badgePlanID, let alert = alertMessage {
            // This save has one animation: the inline badge after its own popup closes.
            scheduleSaveCheckAfterAlert = (badgePlanID, alert.id)
        }
        if notificationsEnabled {
            notificationPoster(syncMode == .archiveOnly ? archiveMessage : wasModification
                ? "Backup schedule modified successfully."
                : (syncMode == .live
                    ? "Elephanto Live installed and watching for changes."
                    : "Backup schedule installed successfully. The first backup is now running."))
        }
        guard syncMode != .archiveOnly,
              (wasModification && destinationChanged) || (!wasModification && syncMode == .snapshot) else { return }
        if let initialBackupStarter {
            initialBackupStarter(self)
        } else {
            runBackupNow(useSavedSchedule: true, showCompletionAlert: false)
        }
    }

    /// Compares only settings that affect launch-agent behavior for the selected mode.
    static func scheduleSettingsMatch(
        saved: BackupConfig,
        proposed: BackupConfig,
        refreshAgentExists: Bool, resolveFolders: Bool = true
    ) -> Bool {
        let targets = resolveFolders ? saved.destinationTargets : [saved.target, saved.secondaryTarget].compactMap { $0 }
        func path(_ value: String) -> String { resolveFolders ? BackupSafety.canonicalPath(value) : value }
        // Re-selecting a replacement at the same path is a meaningful repair.
        for target in targets where resolveFolders {
            if let expected = saved.archiveDestinations?[target]?.folder,
               BackupArchiveLineage.FolderIdentity.read(target) != expected { return false }
        }
        guard path(saved.source) == path(proposed.source),
              path(saved.target) == path(proposed.target),
              saved.secondaryTarget.map(path) == proposed.secondaryTarget.map(path),
              saved.dailyHour == proposed.dailyHour,
              saved.dailyMinute == proposed.dailyMinute,
              (saved.useDefaultDestination ?? false) == (proposed.useDefaultDestination ?? false),
              datesMatchToMinute(saved.dailyStartDate, proposed.dailyStartDate),
              datesMatchToMinute(saved.dailyStopDate, proposed.dailyStopDate),
              (saved.notificationsEnabled ?? true) == (proposed.notificationsEnabled ?? true),
              (saved.requiresACPower ?? false) == (proposed.requiresACPower ?? false),
              saved.resolvedSyncMode == proposed.resolvedSyncMode,
              saved.archiveSecurityKeyID == proposed.archiveSecurityKeyID,
              targets.allSatisfy({
                  saved.customArchiveStorageFolder(for: $0) == proposed.customArchiveStorageFolder(for: $0)
              }),
              (saved.archivesEnabled) == (proposed.archivesEnabled) else { return false }

        // Archive Only owns one archival primary job, with no separate refresh job.
        guard refreshAgentExists == proposed.hasSeparateArchivalJob else { return false }
        guard proposed.archivesEnabled else { return true }

        let frequency = proposed.archiveFrequency ?? "weekly"
        return (saved.archiveFrequency ?? "weekly") == frequency
            && saved.weeklyHour == proposed.weeklyHour
            && saved.weeklyMinute == proposed.weeklyMinute
            && saved.archiveRetention == proposed.archiveRetention
            && (frequency == "monthly"
                ? (saved.monthlyDay ?? 1) == (proposed.monthlyDay ?? 1)
                : frequency == "days" ? (saved.archiveEveryDays ?? 1) == (proposed.archiveEveryDays ?? 1)
                : saved.weeklyWeekday == proposed.weeklyWeekday)
    }

    /// Date pickers operate at minute precision, so seconds must not create false modifications.
    private static func datesMatchToMinute(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (left?, right?):
            return floor(left.timeIntervalSinceReferenceDate / 60) == floor(right.timeIntervalSinceReferenceDate / 60)
        default: return false
        }
    }

    /// Writes a private job description with its timing and per-plan log paths.
    private func writeAgent(
        label: String,
        worker: String,
        mode: String,
        schedule: [String: Int]?,
        runsContinuously: Bool = false,
        configURL: URL,
        logDirectory: URL
    ) throws {
        let url = BackupPaths.managedAgent(label: label)
        try FileManager.default.createDirectory(at: BackupPaths.jobs, withIntermediateDirectories: true)
        let plist = Self.launchAgentPropertyList(
            label: label,
            worker: worker,
            mode: mode,
            schedule: schedule,
            runsContinuously: runsContinuously,
            configURL: configURL,
            logDirectory: logDirectory,
            associatedBundleIdentifier: Bundle.main.bundleIdentifier
        )
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        if let existingData = try? Data(contentsOf: url),
           let existingPlist = try? PropertyListSerialization.propertyList(from: existingData, format: nil),
           let existingDictionary = existingPlist as? NSDictionary,
           existingDictionary.isEqual(to: plist) {
            return
        }
        try data.write(to: url, options: .atomic)
    }

    /// Preserve the existing job format as private scheduler input. These files
    /// live in Application Support and are never individually registered with launchd.
    nonisolated static func launchAgentPropertyList(
        label: String,
        worker: String,
        mode: String,
        schedule: [String: Int]?,
        runsContinuously: Bool = false,
        configURL: URL,
        logDirectory: URL,
        associatedBundleIdentifier: String?
    ) -> [String: Any] {
        let out = logDirectory.appendingPathComponent("\(mode).log").path
        let err = logDirectory.appendingPathComponent("\(mode)-error.log").path
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": Self.scheduledWorkerArguments(
                worker: worker,
                mode: mode,
                configURL: configURL,
                activityLogURL: ElephantoActivityHistory.file(in: logDirectory)
            ),
            "StandardOutPath": out,
            "StandardErrorPath": err,
            "ProcessType": "Background",
            // Attribute launch-agent entries to the exact Elephanto bundle that installed them.
            // Debug builds use a separate identifier, so a fixed Release identifier makes
            // System Settings fall back to the signing-certificate owner's name.
            "AssociatedBundleIdentifiers": Self.launchAgentAssociatedBundleIdentifiers(
                bundleIdentifier: associatedBundleIdentifier
            )
        ]
        if let revision = workerRevision(at: worker) {
            plist["EnvironmentVariables"] = ["ELEPHANTO_WORKER_REVISION": revision]
        }
        if let schedule {
            plist["StartCalendarInterval"] = schedule
        }
        if runsContinuously {
            plist["RunAtLoad"] = true
            plist["KeepAlive"] = ["SuccessfulExit": false]
            plist["ThrottleInterval"] = 10
        }
        return plist
    }

    /// Prepare every descriptor before registration. Retire old jobs only after
    /// macOS enables the replacement; the scheduler skips any legacy job still present.
    private func repairInstalledAgentsIfNeeded(_ schedules: [InstalledSchedule]) {
        guard canMaintainScheduleService else { return }
        guard !schedules.isEmpty, let worker = Self.workerExecutableURL(in: Bundle.main)?.path else { return }
        do {
            for schedule in schedules {
                let config = schedule.config
                let configURL = schedule.usesLegacyAgents
                    ? (FileManager.default.fileExists(atPath: BackupPaths.config.path) ? BackupPaths.config : BackupPaths.legacyConfig)
                    : BackupPaths.scheduleConfig(id: schedule.id)
                let dailyLabel = schedule.usesLegacyAgents ? "com.elephanto.daily" : BackupPaths.agentLabel(id: schedule.id, mode: "daily")
                let refreshLabel = schedule.usesLegacyAgents ? "com.elephanto.refresh" : BackupPaths.agentLabel(id: schedule.id, mode: "refresh")
                let files = [dailyLabel, refreshLabel].flatMap {
                    [BackupPaths.managedAgent(label: $0), BackupPaths.jobs.appendingPathComponent($0 + ".cursor")]
                }
                try ScheduleInstallationStore.transaction(files: files, jobs: BackupPaths.jobs) {
                    try writeAgent(label: dailyLabel, worker: worker,
                        mode: Self.primaryAgentMode(for: config.resolvedSyncMode),
                        schedule: Self.primaryAgentInterval(for: config),
                        runsContinuously: config.resolvedSyncMode == .live,
                        configURL: configURL, logDirectory: logDirectory(for: schedule))
                    if config.isArchiveOnly, FileManager.default.fileExists(atPath: refreshAgentURL(for: schedule).path) {
                        let obsolete = BackupPaths.managedAgent(label: refreshLabel)
                        if FileManager.default.fileExists(atPath: obsolete.path) { try FileManager.default.removeItem(at: obsolete) }
                        let cursor = BackupPaths.jobs.appendingPathComponent(refreshLabel + ".cursor")
                        if FileManager.default.fileExists(atPath: cursor.path) { try FileManager.default.removeItem(at: cursor) }
                    }
                    if config.hasSeparateArchivalJob,
                       FileManager.default.fileExists(atPath: refreshAgentURL(for: schedule).path) {
                        let interval = ManagedScheduleJob.archivalCalendarInterval(for: config)
                        try writeAgent(label: refreshLabel, worker: worker, mode: "refresh",
                            schedule: interval,
                            configURL: configURL, logDirectory: logDirectory(for: schedule))
                    }
                }
            }
            let labels = schedules.flatMap { schedule in
                ["daily", "refresh"].map { mode in
                    schedule.usesLegacyAgents ? "com.elephanto.\(mode)" : BackupPaths.agentLabel(id: schedule.id, mode: mode)
                }
            }.filter {
                FileManager.default.fileExists(atPath: BackupPaths.managedAgent(label: $0).path)
                    || FileManager.default.fileExists(atPath: BackupPaths.agents.appendingPathComponent($0 + ".plist").path)
            }
            let migratingLabels = Set(labels.filter {
                FileManager.default.fileExists(atPath: BackupPaths.agents.appendingPathComponent($0 + ".plist").path)
            })
            try ManagedScheduleMigration.activate(labels: labels, register: ensureSharedBackgroundService,
                                                   retire: retireLegacyAgent)
            sharedMigrationPending = false
            sharedBackgroundServiceIssue = nil
            sharedServiceStartupDeadline = nil
            passiveServiceStatus.record(true)
            for schedule in schedules {
                let dailyLabel = schedule.usesLegacyAgents ? "com.elephanto.daily" : BackupPaths.agentLabel(id: schedule.id, mode: "daily")
                if migratingLabels.contains(dailyLabel) {
                    recordActivity(.scheduleModified, title: "Background Service Updated",
                        detail: "This plan now uses Elephanto's shared background service. Its settings, backups, and history were kept.", for: schedule)
                }
            }
        } catch {
            sharedMigrationPending = true
            sharedBackgroundServiceIssue = error.localizedDescription
            let failure = error as NSError
            if failure.domain == "ElephantoBackgroundService", failure.code == 3 {
                sharedServiceStartupDeadline = nil
                continueSharedServiceHandoff()
            } else if failure.domain == "ElephantoBackgroundService", failure.code == 2 {
                sharedServiceStartupDeadline = Date().addingTimeInterval(25)
            } else {
                sharedServiceStartupDeadline = nil
            }
            status = (failure.domain == "ElephantoBackgroundService" && failure.code == 3
                ? "Background service updating: " : "Background service needs attention: ") + error.localizedDescription
            for schedule in schedules {
                try? ElephantoDiagnosticLog.prepend(status,
                    to: logDirectory(for: schedule).appendingPathComponent("scheduler-error.log"))
            }
            // Startup maintenance reports through the persistent Status card.
            // A modal on every launch obscures the app without repairing launchd.
        }
    }

    private var sharedMigrationPending = false
    private var sharedBackgroundServiceIssue: String?
    private var sharedServiceStartupDeadline: Date?
    private let sharedServiceHandoff = SharedServiceHandoff()
    var supportBackgroundServiceState: String? {
        if sharedServiceHandoff.isWaiting { return "Updating" }
        if syncState == .backgroundStarting { return "Starting" }
        if syncState == .backgroundUnavailable { return "Unavailable" }
        return nil
    }

    /// Startup initiated the unload. Observe it off the main actor and continue
    /// exactly once after positive absence; never start a second scheduler while
    /// its predecessor still owns work or while launchctl's result is unknown.
    private func continueSharedServiceHandoff() {
        guard !sharedServiceHandoff.isWaiting else { return }
        let target = sharedServiceTarget
        sharedServiceHandoff.start(wait: {
            SharedSchedulerLaunch.waitForUnload(probe: {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                process.arguments = ["print", target]
                let result = Self.readCommandResult(process, startProcess: AppInstanceLifetime.runOwnedProcess)
                if Self.serviceCommandConfirmsUnloaded(result, target: target) { return true }
                return result.status == 0 ? false : nil
            })
        }, completion: { [weak self] unloaded in
            guard let self else { return }
            if unloaded { self.repairInstalledAgentsIfNeeded(self.installedSchedules) }
            else {
                self.sharedBackgroundServiceIssue = "The previous background service could not be confirmed stopped within 65 seconds. Existing schedules were kept. Reopen Elephanto to retry."
                self.status = "Background service needs attention: " + self.sharedBackgroundServiceIssue!
                self.passiveServiceStatus.record(false)
                for schedule in self.installedSchedules {
                    try? ElephantoDiagnosticLog.prepend(self.status,
                        to: self.logDirectory(for: schedule).appendingPathComponent("scheduler-error.log"))
                }
            }
            self.refreshScheduleStatusForPresentation(forceServiceCheck: true)
        })
    }

    private static var sharedBackgroundService: SMAppService {
        SMAppService.agent(plistName: ManagedScheduleJob.serviceName)
    }

    private var canMaintainScheduleService: Bool {
        DevelopmentSchedules.enabled || Self.shouldPerformInstalledScheduleMaintenance(environment: ProcessInfo.processInfo.environment)
    }

    private func ensureSharedBackgroundService() throws {
        if let backgroundServicePreparer { try backgroundServicePreparer(); return }
        if DevelopmentSchedules.enabled {
            try ensureLocalSharedBackgroundService()
            return
        }
        guard ElephantoLaunchLocation.canManageBackgroundSchedules(
            appURL: Bundle.main.bundleURL, bundleIdentifier: Bundle.main.bundleIdentifier
        ) else {
            throw SharedSchedulerLaunch.failure("Automatic backups require the installed Elephanto app. Move the release app to Applications and open that copy before saving a schedule. Development and backup copies cannot take over your background service.")
        }
        // A missing BTM registration record is not evidence of a missing bundle
        // resource. Validate the files directly before asking macOS to register.
        try Self.validateSharedBackgroundServiceBundle(at: Bundle.main.bundleURL)
        if try Self.usesLocalSharedBackgroundService(in: Bundle.main.bundleURL) {
            do { try ensureLocalSharedBackgroundService() }
            catch let error as NSError where error.domain == "ElephantoBackgroundService" && error.code == 2 {
                throw schedulerStartupFailure()
            }
            return
        }
        // A later Apple-signed release must retire the single local registration
        // before registering the same label through SMAppService.
        if FileManager.default.fileExists(atPath: localSharedAgentURL.path) {
            try removeLocalSharedBackgroundService()
        }
        let service = Self.sharedBackgroundService
        let revisionKey = "ElephantoSharedServiceRevision"
        let workerRevision = Self.workerExecutableURL(in: Bundle.main).flatMap { Self.workerRevision(at: $0.path) } ?? "missing"
        let revision = Bundle.main.bundleURL.path + "|" + workerRevision
        let previous = UserDefaults.standard.string(forKey: revisionKey)
        try Self.registerSharedBackgroundService(
            status: { service.status },
            register: { try service.register() },
            unregister: {
                try SharedSchedulerLaunch.waitForUnregistration { completion in
                    service.unregister(completionHandler: completion)
                }
            },
            refreshRegistration: previous.map { $0 != revision } ?? false,
            isLoaded: { self.serviceCommand(["print", self.sharedServiceTarget]).status == 0 }
        )
        guard waitForSharedSchedulerStartup() else {
            throw schedulerStartupFailure()
        }
        UserDefaults.standard.set(revision, forKey: revisionKey)
    }

    /// Inspect the bundle on disk. A failed dynamic self lookup must never be
    /// interpreted as an Apple signature and silently switch service mechanisms.
    nonisolated static func usesLocalSharedBackgroundService(in bundleURL: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw SharedSchedulerLaunch.failure("The app bundle could not be found. Open the complete Elephanto app from Applications.")
        }
        var code: SecStaticCode?
        let create = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code)
        guard create == errSecSuccess, let code else {
            throw SharedSchedulerLaunch.failure("Could not inspect the app signature (macOS status \(create)). Reopen the complete Elephanto app from Applications.")
        }
        var information: CFDictionary?
        let result = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        if result == errSecCSUnsigned { return true }
        guard result == errSecSuccess,
              let info = information as? [String: Any],
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else {
            throw SharedSchedulerLaunch.failure("Could not read the app signature (macOS status \(result)). The background service was not changed.")
        }
        return flags.uint32Value & 0x2 != 0
    }

    private func schedulerStartupFailure() -> NSError {
        let snapshot = serviceCommand(["print", sharedServiceTarget])
        return SharedSchedulerLaunch.startupFailure(status: snapshot.status, output: snapshot.output)
    }

    private var localSharedAgentURL: URL { BackupPaths.agents.appendingPathComponent(serviceLabel + ".plist") }
    private var serviceLabel: String { DevelopmentSchedules.enabled ? DevelopmentSchedules.label : SharedSchedulerLaunch.label }
    private var sharedServiceTarget: String { "gui/\(getuid())/\(serviceLabel)" }

    private func serviceCommand(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        return Self.readCommandResult(process, startProcess: AppInstanceLifetime.runOwnedProcess)
    }

    /// Foundation's waitUntilExit runs the caller's run loop. During StateObject
    /// initialization that can reenter SwiftUI's unfinished graph and abort startup.
    /// Drain output first, then wait for the termination callback without dispatching UI events.
    nonisolated static func readCommandResult(_ process: Process,
        startProcess: (Process) throws -> Void) -> (status: Int32, output: String) {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        defer { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
        do {
            try startProcess(process)
            // launchctl is usually quick, but a stalled service must not hold
            // the main actor forever. Nonblocking reads also bound a child that
            // keeps stdout open. Never pump the UI run loop during startup.
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                process.terminate()
                return (Int32(EIO), "Could not read the background-service command.")
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
            var eof = false
            while true {
                if !eof {
                    let count = Darwin.read(descriptor, &buffer, buffer.count)
                    if count > 0 {
                        // Drain excess output without retaining an unbounded transcript.
                        let retained = min(count, max(0, 1_048_576 - data.count))
                        data.append(contentsOf: buffer.prefix(retained))
                    } else if count == 0 { eof = true }
                    else if errno != EAGAIN && errno != EINTR { eof = true }
                }
                if eof && !process.isRunning {
                    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
                }
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                    // Only the Process started above is eligible for retirement.
                    if process.isRunning { process.terminate() }
                    let grace = ProcessInfo.processInfo.systemUptime + 0.25
                    while process.isRunning && ProcessInfo.processInfo.systemUptime < grace { usleep(5_000) }
                    if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
                    return (Int32(Task.isCancelled ? ECANCELED : ETIMEDOUT),
                        "The background-service command did not finish. Its state could not be confirmed.")
                }
                if eof { usleep(1_000) }
                else {
                    var input = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
                    _ = poll(&input, 1, 10)
                }
            }
        } catch { return (1, error.localizedDescription) }
    }

    private var sharedSchedulerIsRunning: Bool {
        let result = serviceCommand(["print", sharedServiceTarget])
        return result.status == 0 && SharedSchedulerLaunch.isRunning(result.output)
            && SharedSchedulerLaunch.holdsManagerLock(in: BackupPaths.jobs)
    }

    private func waitForSharedSchedulerStartup() -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < deadline {
            if sharedSchedulerIsRunning { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func waitForSharedSchedulerUnload() -> Bool {
        SharedSchedulerLaunch.waitForUnload(timeout: 5, probe: {
            let result = serviceCommand(["print", sharedServiceTarget])
            if Self.serviceCommandConfirmsUnloaded(result, target: sharedServiceTarget) { return true }
            return result.status == 0 ? false : nil
        })
    }

    private func removeLocalSharedBackgroundService() throws {
        guard FileManager.default.fileExists(atPath: localSharedAgentURL.path) else { return }
        _ = serviceCommand(["bootout", sharedServiceTarget])
        guard waitForSharedSchedulerUnload() else {
            throw SharedSchedulerLaunch.failure("The background service could not be stopped. Its registration was kept.")
        }
        try FileManager.default.removeItem(at: localSharedAgentURL)
    }

    private func removeSharedBackgroundService() throws {
        if FileManager.default.fileExists(atPath: localSharedAgentURL.path) {
            try removeLocalSharedBackgroundService()
        } else if !DevelopmentSchedules.enabled { try Self.sharedBackgroundService.unregister() }
    }

    private func ensureLocalSharedBackgroundService() throws {
        guard let worker = Self.workerExecutableURL(in: Bundle.main),
              let revision = Self.workerRevision(at: worker.path) else {
            throw SharedSchedulerLaunch.failure("The background worker could not be read. Replace Elephanto with the complete app from the installer.")
        }
        let disabled = serviceCommand(["print-disabled", "gui/\(getuid())"])
        guard disabled.status == 0 else { throw SharedSchedulerLaunch.failure(disabled.output) }
        let current = serviceCommand(["print", sharedServiceTarget])
        guard current.status == 0 || Self.serviceCommandConfirmsUnloaded(current, target: sharedServiceTarget) else {
            throw SharedSchedulerLaunch.failure("The background service state could not be confirmed (status \(current.status)). Existing schedules were kept.")
        }
        let ownedBySM = current.status == 0 && current.output.contains("managed_by = com.apple.xpc.ServiceManagement")
        let desired = SharedSchedulerLaunch.localPropertyList(worker: worker.path,
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.harishchandu.elephanto", revision: revision,
            developmentHome: DevelopmentSchedules.enabled ? BackupPaths.home : nil)
        let existing = (try? Data(contentsOf: localSharedAgentURL)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? NSDictionary
        }
        let changed = existing?.isEqual(to: desired) != true
        try SharedSchedulerLaunch.activateLocal(needsReplacement: SharedSchedulerLaunch.needsLocalReplacement(
            loaded: current.status == 0, ownedBySM: ownedBySM, configurationChanged: changed, statusOutput: current.output),
            denied: (!DevelopmentSchedules.enabled && Self.sharedBackgroundService.status == .requiresApproval) || SharedSchedulerLaunch.isDisabled(disabled.output, label: serviceLabel),
            unload: {
                if SharedSchedulerLaunch.isStopping(current.output) {
                    throw SharedSchedulerLaunch.failure("The previous background service is already stopping. Startup will continue automatically after it stops.", code: 3)
                }
                if ownedBySM && !DevelopmentSchedules.enabled { try Self.sharedBackgroundService.unregister() }
                else {
                    let result = self.serviceCommand(["bootout", self.sharedServiceTarget])
                    let observed = self.serviceCommand(["print", self.sharedServiceTarget])
                    if Self.serviceCommandConfirmsUnloaded(observed, target: self.sharedServiceTarget) { return }
                    guard result.status == 0 || result.status == Int32(ETIMEDOUT) else {
                        throw SharedSchedulerLaunch.failure("macOS could not stop the previous background service (status \(result.status)). Existing schedules were kept.")
                    }
                }
                throw SharedSchedulerLaunch.failure("Waiting for the previous background service to finish its work. Startup will continue automatically after it stops.", code: 3)
            }, isLoaded: {
                let result = self.serviceCommand(["print", self.sharedServiceTarget])
                return !Self.serviceCommandConfirmsUnloaded(result, target: self.sharedServiceTarget)
            },
            install: {
                try FileManager.default.createDirectory(at: BackupPaths.agents, withIntermediateDirectories: true)
                try PropertyListSerialization.data(fromPropertyList: desired, format: .xml, options: 0)
                    .write(to: self.localSharedAgentURL, options: .atomic)
                let result = self.serviceCommand(["bootstrap", "gui/\(getuid())", self.localSharedAgentURL.path])
                guard result.status == 0 else { throw SharedSchedulerLaunch.failure(result.output) }
            }, waitForStartup: waitForSharedSchedulerStartup)
    }

    nonisolated static func validateSharedBackgroundServiceBundle(at appURL: URL) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Library/LaunchAgents/" + ManagedScheduleJob.serviceName)
        let relativeWorker = "Contents/Library/LoginItems/ElephantoWorker.app/Contents/MacOS/ElephantoWorker"
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["Label"] as? String == "com.elephanto.scheduler",
              plist["BundleProgram"] as? String == relativeWorker,
              plist["ProgramArguments"] as? [String] == ["ElephantoWorker", "--manage-schedules"],
              FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent(relativeWorker).path) else {
            throw NSError(domain: "Elephanto", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "The app's background-service files are missing or damaged. Replace Elephanto in Applications with the complete app from the installer and reopen it."])
        }
    }

    /// On a fresh install macOS can return notFound because no BTM record exists.
    /// Register that state once, just like notRegistered; never bypass denied consent.
    nonisolated static func registerSharedBackgroundService(
        status: () -> SMAppService.Status,
        register: () throws -> Void,
        unregister: () throws -> Void,
        refreshRegistration: Bool,
        isLoaded: () -> Bool = { true }
    ) throws {
        let initialStatus = status()
        if initialStatus == .enabled, refreshRegistration {
            do { try unregister() }
            catch {
                let error = error as NSError
                // An upgrade from the local agent may have already removed the
                // job. Tolerate only Apple's documented missing-job error, with
                // launchd confirming absence; all permission/errors still fail.
                guard Self.isMissingServiceRegistration(error), !isLoaded() else { throw error }
            }
            // Refresh the registration after replacing the bundled executable.
            if status() != .requiresApproval { try register() }
        } else if initialStatus == .notRegistered || initialStatus == .notFound {
            try register()
        }
        switch status() {
        case .enabled:
            return
        case .requiresApproval:
            throw NSError(domain: "Elephanto", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "Enable Elephanto in System Settings → General → Login Items & Extensions → Allow in the Background. Existing schedules are kept until the shared background service is enabled."])
        default:
            throw NSError(domain: "Elephanto", code: 3, userInfo: [NSLocalizedDescriptionKey:
                "macOS could not enable Elephanto's background service after registration. Close and reopen Elephanto, then try saving the schedule again. Existing schedules have been kept."])
        }
    }

    nonisolated static func isMissingServiceRegistration(_ error: NSError) -> Bool {
        if #available(macOS 15.0, *) {
            return error.domain == SMAppServiceErrorDomain && error.code == Int(kSMErrorJobNotFound)
        }
        // Earlier systems do not expose this error-domain contract. Keep their
        // errors intact rather than guessing that authorization can be retried.
        return false
    }

    /// Never delete an old registration unless launchd confirms it has unloaded.
    private func retireLegacyAgent(label: String) throws {
        guard !DevelopmentSchedules.enabled else { return }
        guard ManagedScheduleJob.owns(label: label) else { return }
        let url = BackupPaths.agents.appendingPathComponent(label + ".plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let target = "gui/\(getuid())/\(label)"
        _ = serviceCommand(["bootout", target])
        guard Self.serviceCommandConfirmsUnloaded(serviceCommand(["print", target]), target: target) else {
            throw NSError(domain: "Elephanto", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "An earlier background job is still running. Its registration was kept to avoid interrupting your schedule. Reopen Elephanto to retry migration."])
        }
        try FileManager.default.removeItem(at: url)
    }

    static func agentUsesShell(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any],
              let arguments = dictionary["ProgramArguments"] as? [String]
        else { return false }
        return arguments.first == "/bin/sh"
    }

    /// A legacy LaunchAgent must name the exact running app bundle. Xcode Debug builds
    /// deliberately use a `.debug` identifier, while distributed builds use the release ID.
    nonisolated static func launchAgentAssociatedBundleIdentifiers(
        bundleIdentifier: String?
    ) -> [String] {
        let identifier = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let identifier, !identifier.isEmpty else {
            return ["com.harishchandu.elephanto"]
        }
        return [identifier]
    }

    nonisolated static func agentNeedsAttributionRepair(
        at url: URL,
        expectedBundleIdentifiers: [String]
    ) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any]
        else { return false }
        return dictionary["AssociatedBundleIdentifiers"] as? [String]
            != expectedBundleIdentifiers
    }

    nonisolated static func agentUsesDifferentWorker(
        at url: URL,
        expectedWorker: String
    ) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any],
              let arguments = dictionary["ProgramArguments"] as? [String],
              let worker = arguments.first
        else { return false }
        return worker != expectedWorker
    }

    nonisolated static func agentNeedsWorkerRevisionRepair(
        at url: URL, expectedWorker: String
    ) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any] else { return false }
        // Xcode and app updates replace the binary at the same path. A path match
        // alone leaves the previous long-lived Live monitor running indefinitely.
        guard let revision = workerRevision(at: expectedWorker) else { return false }
        let environment = dictionary["EnvironmentVariables"] as? [String: String]
        return environment?["ELEPHANTO_WORKER_REVISION"] != revision
    }

    nonisolated private static func workerRevision(at path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Background Task Management can display an icon only when the launched helper
    /// is an application bundle. Keep the old direct-executable lookup as a migration
    /// fallback for builds created before the worker gained its own bundle identity.
    nonisolated static func workerExecutableURL(
        in bundle: Bundle,
        fileManager: FileManager = .default
    ) -> URL? {
        let bundledWorker = bundle.bundleURL
            .appendingPathComponent("Contents/Library/LoginItems/ElephantoWorker.app", isDirectory: true)
            .appendingPathComponent("Contents/MacOS/ElephantoWorker")
        if fileManager.isExecutableFile(atPath: bundledWorker.path) {
            return bundledWorker
        }
        guard let legacyWorker = bundle.path(forAuxiliaryExecutable: "ElephantoWorker") else {
            return nil
        }
        return URL(fileURLWithPath: legacyWorker)
    }

    /// Tests can instantiate the app's real controller, but they must never rewrite,
    /// reload, or remove the user's installed LaunchAgents.
    nonisolated static func shouldPerformInstalledScheduleMaintenance(
        environment: [String: String],
        appURL: URL = Bundle.main.bundleURL,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        applicationsDirectories: [URL] = ElephantoLaunchLocation.applicationsDirectories
    ) -> Bool {
        environment["XCTestConfigurationFilePath"] == nil
            && environment["ELEPHANTO_UI_TEST_HOME"] == nil
            && ElephantoLaunchLocation.canManageBackgroundSchedules(
                appURL: appURL, bundleIdentifier: bundleIdentifier,
                applicationsDirectories: applicationsDirectories
            )
    }

    /// Finds stale per-plan jobs whose configuration is no longer discoverable.
    /// These jobs cannot run successfully and otherwise remain visible in Background Activity.
    nonisolated static func orphanedScheduleAgentURLs(
        in agentsDirectory: URL,
        knownAgentURLs: Set<URL>,
        fileManager: FileManager = .default
    ) -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(
            at: agentsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix("com.elephanto.schedule.")
                && name.hasSuffix(".plist")
                && !knownAgentURLs.contains(url.standardizedFileURL)
        }
    }

    /// Unloads and removes only Elephanto-owned per-plan jobs left behind without a valid plan.
    private func removeOrphanedScheduleAgents(knownSchedules: [InstalledSchedule]) {
        let knownAgentURLs = Set(knownSchedules.flatMap { schedule -> [URL] in
            [dailyAgentURL(for: schedule), refreshAgentURL(for: schedule)]
                .map { BackupPaths.agents.appendingPathComponent($0.lastPathComponent).standardizedFileURL }
        })
        for url in Self.orphanedScheduleAgentURLs(
            in: BackupPaths.agents,
            knownAgentURLs: knownAgentURLs
        ) {
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let dictionary = plist as? [String: Any],
                  let label = dictionary["Label"] as? String,
                  label.hasPrefix("com.elephanto.schedule.")
            else { continue }
            removeAgent(label: label, plist: url)
        }
    }

    /// Launch the signed worker directly so macOS attributes background activity to Elephanto.
    nonisolated static func scheduledWorkerArguments(
        worker: String,
        mode: String,
        configURL: URL,
        activityLogURL: URL? = nil
    ) -> [String] {
        var arguments = [
            worker,
            "--\(mode)",
            "--config", configURL.path,
            "--runtime-control", BackupPaths.runtimeControl(forConfigURL: configURL).path,
            "--exclusions", BackupPaths.support.appendingPathComponent("backup-exclusions.json").path
        ]
        if let activityLogURL {
            arguments += ["--activity-log", activityLogURL.path]
        }
        return arguments
    }

    nonisolated static func primaryAgentMode(for syncMode: BackupSyncMode) -> String {
        switch syncMode { case .live: "live"; case .snapshot: "daily"; case .archiveOnly: "archive" }
    }

    nonisolated static func primaryAgentInterval(for config: BackupConfig) -> [String: Int]? {
        switch config.resolvedSyncMode {
        case .live: nil
        case .snapshot: ["Hour": config.dailyHour, "Minute": config.dailyMinute]
        case .archiveOnly: ManagedScheduleJob.archivalCalendarInterval(for: config)
        }
    }

    private func dailyAgentURL(for schedule: InstalledSchedule) -> URL {
        dailyAgentURLProvider(schedule)
    }

    private func refreshAgentURL(for schedule: InstalledSchedule) -> URL {
        refreshAgentURLProvider(schedule)
    }

    private func logDirectory(for schedule: InstalledSchedule) -> URL {
        logDirectoryProvider(schedule)
    }

    @discardableResult
    private func removeAgent(label: String, plist: URL) -> Bool {
        if ManagedScheduleJob.owns(label: label) {
            do {
                try retireLegacyAgent(label: label)
                let jobURL = BackupPaths.managedAgent(label: label)
                if FileManager.default.fileExists(atPath: jobURL.path) { try FileManager.default.removeItem(at: jobURL) }
                try? FileManager.default.removeItem(at: BackupPaths.jobs.appendingPathComponent(label + ".cursor"))
            } catch {
                alertMessage = ElephantoAlert(title: "Could Not Remove Background Job", message: error.localizedDescription, badge: .failure)
                return false
            }
        }
        // Unrelated pre-Elephanto/personal jobs are deliberately left untouched.
        return true
    }

    /// Stopped managed jobs remain discoverable; their saved stop date stops execution.
    private func bootOutAgent(label: String) {
        guard !DevelopmentSchedules.enabled else { return }
        let oldURL = BackupPaths.agents.appendingPathComponent(label + ".plist")
        guard ManagedScheduleJob.owns(label: label), FileManager.default.fileExists(atPath: oldURL.path) else { return }
        _ = runQuietly("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
    }

    // MARK: Manual backup and removal

    /// Runs the daily worker immediately without blocking the SwiftUI main actor.
    func backupConfiguration(useSavedSchedule: Bool) -> BackupConfig? {
        useSavedSchedule ? selectedSchedule?.config : config
    }

    var canShowFailedRetry: Bool {
        selectedSchedule != nil && backupFailureReason?.operation != .archive && (syncState == .failed ||
            ((syncState == .active || syncState == .scheduled) && hasFailedBackupDestination))
    }

    var canCheckUnavailableFolders: Bool {
        selectedSchedule != nil && (syncState == .sourceUnavailable ||
            syncState == .destinationUnavailable || unavailableDestinationRole != nil)
    }

    /// Recheck the saved paths immediately after a drive reconnects. The
    /// background scheduler resumes its pending work when the path is present.
    func checkUnavailableFoldersAgain() {
        guard canCheckUnavailableFolders else { return }
        refreshScheduleStatus()
    }

    /// A user-requested manual attempt using saved configuration, never draft edits.
    func retryFailedBackup() {
        guard canShowFailedRetry, manualBackupCanStart() else { return }
        alertMessage = nil
        // Preparation also performs filesystem reads and log locking. Start the
        // asynchronous operation before any of that work so Retry stays responsive.
        runBackupNow(useSavedSchedule: true, isRetry: true)
    }

    /// Retry only the selected saved destination. Draft edits and retired paths
    /// cannot redirect an action rendered from a destination status.
    func retryBackup(for target: String) {
        guard let schedule = selectedSchedule,
              [schedule.config.target, schedule.config.secondaryTarget].compactMap({ $0 }).contains(target),
              manualBackupCanStart(), !isWorking else { return }
        runBackupNow(useSavedSchedule: true, isRetry: true, destinationTarget: target)
    }

    /// The alert binds one saved identity; a stale choice cannot replace a draft with a different plan.
    @discardableResult
    func modifyExistingPlan(for alert: ElephantoAlert) -> Bool {
        guard !isWorking, let recovery = alert.existingPlan,
              let saved = installedSchedules.first(where: { $0.id == recovery.scheduleID }),
              saved.config.source == recovery.sourcePath,
              saved.config.destinationTargets == recovery.destinationPaths else {
            status = "That saved plan changed or is no longer available. Your draft was kept."
            return false
        }
        selectSchedule(id: saved.id, discardingDraft: true)
        return selectedScheduleID == saved.id && !isNewElephantoPlan
    }

    /// Resolve the action once when opening the dialog, then validate its scope
    /// again before activation. Success dialogs remain simple acknowledgments.
    func recoveryRequest(for alert: ElephantoAlert) -> BackupRecoveryRequest? {
        guard case .failure = alert.tone, let schedule = selectedSchedule else { return nil }
        if let recovery = alert.recovery {
            guard recovery.scheduleID == schedule.id,
                  recovery.target.map({ schedule.config.destinationTargets.contains($0) }) ?? true,
                  recovery.sourcePath.map({ $0 == schedule.config.source }) ?? true else { return nil }
            if let check = alert.accessCheck {
                guard check.verificationInterrupted, recovery.action == .retryAccess,
                      recovery.sourcePath != nil else { return nil }
                switch check.endpoint {
                case .source: guard check.path == schedule.config.source else { return nil }
                case .destination: guard check.path == recovery.target else { return nil }
                }
            }
            return recovery
        }
        // An interrupted draft has no saved plan to retry. Its explicit settings
        // action is handled separately; never bind it to a later selected plan.
        guard !isNewElephantoPlan, alert.accessCheck == nil else { return nil }
        return BackupRecoveryRequest(action: backupFailureReason?.recoveryActions.first ?? .openLogs,
            target: backupFailureDestinationTarget ?? schedule.config.target, scheduleID: schedule.id)
    }

    /// Bind access recovery when the incident is created, not after selection
    /// changes. Target remains a saved destination; Source is never a target.
    func folderAccessFailureAlert(_ denial: FolderAccess.Denial, config: BackupConfig,
                                  schedule: InstalledSchedule?) -> ElephantoAlert {
        guard denial.verificationInterrupted else {
            return ElephantoAlert(title: denial.title, message: denial.detail, badge: .recovery)
        }
        var recovery: BackupRecoveryRequest?
        if let schedule, schedule.config.source == config.source {
            let lane: String?
            switch denial.endpoint {
            case .source:
                lane = denial.path == schedule.config.source && schedule.config.destinationTargets.contains(config.target)
                    ? config.target : nil
            case .destination:
                lane = schedule.config.destinationTargets.contains(denial.path) && config.destinationTargets.contains(denial.path)
                    ? denial.path : nil
            }
            if let lane {
                recovery = .init(action: .retryAccess, target: lane, scheduleID: schedule.id, sourcePath: schedule.config.source)
            }
        }
        let message = recovery != nil ? denial.detail
            : "macOS repeatedly interrupted the access check for \(denial.path). Access could not be verified; no backup changes were made. Open Access settings to review Files and Folders permissions, then choose this folder again."
        return ElephantoAlert(title: denial.title, message: message, recovery: recovery,
            accessCheck: denial, badge: .recovery)
    }

    func retryArchive(for target: String) {
        guard let schedule = selectedSchedule, schedule.config.archivesEnabled,
              [schedule.config.target, schedule.config.secondaryTarget].compactMap({ $0 }).contains(target),
              manualBackupCanStart(), !isWorking else { return }
        runBackupNow(useSavedSchedule: true, isRetry: true, destinationTarget: target, retryArchive: true)
    }

    /// Dismiss this destination's pending retry without creating an archive,
    /// refreshing files, changing future archival settings or claiming success.
    func cancelPendingArchiveRetry(for target: String) {
        guard !isWorking, let schedule = selectedSchedule,
              [schedule.config.target, schedule.config.secondaryTarget].compactMap({ $0 }).contains(target),
              selectedDestinationBackupStates.first(where: { $0.target == target })?.recoveryFailure?.recoveryActions.contains(.cancelArchiveRetry) == true
        else { return }
        let logs = BackupPaths.destinationLogs(base: logDirectory(for: schedule), target: target,
                                              isPrimary: target == schedule.config.target)
        do {
            try ElephantoActivityHistory.append(.init(date: currentDateProvider(), kind: .archiveRetryCancelled,
                title: "Archive Retry Cancelled",
                detail: "The pending archive retry for this destination was cancelled. No archive or destination refresh was performed. Regular backups and future scheduled archives remain enabled."),
                to: ElephantoActivityHistory.file(in: logs))
            invalidateDestinationHistoryCache()
            refreshScheduleStatus()
            status = "Pending archive retry cancelled. Regular backups can continue."
        } catch {
            alertMessage = ElephantoAlert(title: "Could Not Cancel Archive Retry",
                message: "The archive retry could not be cancelled. Open Logs to review the error, then try again. " + error.localizedDescription, badge: .failure)
        }
    }

    private enum ManualPreparationIssue: Error {
        case invalid(title: String, message: String, status: String)
        case denied(FolderAccess.Denial)
        case missing(path: String, endpoint: FolderAccess.Endpoint, reason: BackupFailureReason)
        case cancelled

        var alertBadge: ElephantoAlertBadge {
            switch self {
            case .invalid: return .warning
            case .denied, .missing: return .recovery
            case .cancelled: return .stop
            }
        }

        var presentation: (title: String, message: String, status: String) {
            switch self {
            case let .invalid(title, message, status): return (title, message, status)
            case let .denied(denial): return (denial.title, denial.detail, denial.title)
            case let .missing(path, endpoint, reason):
                let role = endpoint == .source ? "Source" : "Destination"
                return ("\(role) Folder Unavailable", reason.message + "\n\nFolder: " + path,
                        "\(role) folder is unavailable.")
            case .cancelled: return ("Backup Cancelled", "The manual backup was cancelled before copying files.", "Backup cancelled.")
            }
        }
    }

    /// Same endpoint rules as validation, evaluated before any configuration or
    /// destination writes. A rotating destination's blocker stays in its lane.
    private nonisolated static func checkManualFolders(_ config: BackupConfig,
        requireExistingDestination: Bool,
        probe: (String, FolderAccess.Endpoint) -> FolderAccess.Denial?,
        cancelled: () -> Bool) throws -> [String: FolderAccess.Denial] {
        func checkCancellation() throws {
            if cancelled() { throw ManualPreparationIssue.cancelled }
        }
        try checkCancellation()
        let source = config.source
        let target = config.target
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              config.secondaryTarget.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true else {
            throw ManualPreparationIssue.invalid(title: "Choose Source and Destination Folders",
                message: "Choose a source folder and a destination folder before creating a plan or starting a backup.",
                status: "Choose source and destination folders.")
        }
        if BackupSafety.canonicalPath(source) == BackupSafety.canonicalPath(target) {
            throw ManualPreparationIssue.invalid(title: "Source and Destination Are the Same",
                message: "Choose different source and destination folders. A folder cannot back up to itself.",
                status: "Source and destination paths match.")
        }
        guard config.destinationTargets.allSatisfy({ BackupSafety.pathsAreSafelySeparated(source: source, target: $0) }) else {
            throw ManualPreparationIssue.invalid(title: "Overlapping or Invalid Folders",
                message: "Choose source and destination folders that do not contain one another. The filesystem root cannot be used as a backup folder.",
                status: "Source and destination must be absolute, separate, non-nested folders.")
        }
        guard !config.archivesEnabled || config.destinationTargets.allSatisfy({
            BackupPaths.archivesAreSeparatedFromSource(source: source, target: $0,
                lineage: config.archiveDestinations?[$0])
        }) else {
            throw ManualPreparationIssue.invalid(title: "Overlapping Archive Storage",
                message: "Choose a destination whose Elephanto Archives folder and active retention locations are separate from the source.",
                status: "Archive storage overlaps the source folder.")
        }
        if let secondary = config.secondaryTarget,
           !BackupSafety.pathsAreSafelySeparated(source: target, target: secondary) {
            throw ManualPreparationIssue.invalid(title: "Overlapping Backup Destinations",
                message: "Choose two different destination folders that do not contain one another or the source.",
                status: "Backup destinations must be separate, non-nested folders.")
        }
        try checkCancellation()
        let sourceDenial = probe(source, .source)
        try checkCancellation()
        if let sourceDenial { throw ManualPreparationIssue.denied(sourceDenial) }
        var denials: [String: FolderAccess.Denial] = [:]
        for destination in config.destinationTargets {
            try checkCancellation()
            let denial = probe(destination, .destination)
            try checkCancellation()
            if let denial {
                if !requireExistingDestination || config.destinationTargets.count == 1 {
                    throw ManualPreparationIssue.denied(denial)
                }
                denials[destination] = denial
            }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ManualPreparationIssue.missing(path: source, endpoint: .source,
                reason: .missingFolder(path: source, endpoint: .source))
        }
        if requireExistingDestination, config.destinationTargets.count == 1 {
            guard FileManager.default.fileExists(atPath: target, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ManualPreparationIssue.missing(path: target, endpoint: .destination,
                    reason: .missingFolder(path: target, endpoint: .destination))
            }
        }
        return denials
    }

    private nonisolated static func recordManualPreparationIssue(_ issue: ManualPreparationIssue,
        config: BackupConfig, historyBase: URL?, isRetry: Bool,
        recordSyncHistory: Bool = false, archiveRun: Bool = false) {
        guard let historyBase else { return }
        var logs = historyBase
        var failedDestination = config.target
        switch issue {
        case let .denied(denial) where denial.endpoint == .destination:
            failedDestination = denial.path
        case let .missing(path, endpoint, _) where endpoint == .destination:
            failedDestination = path
        default: break
        }
        logs = BackupPaths.destinationLogs(base: historyBase, target: failedDestination,
            isPrimary: failedDestination == config.target)
        if recordSyncHistory {
            switch issue {
            case .cancelled: break
            default:
                // Preparation has no per-file transfer result. Retain the actual
                // plan/mode/destination and an error run summary, never a guessed
                // filename or size. Worker outcomes own their own history rows.
                try? SyncHistoryStore.recordRun(in: logs,
                    planName: URL(fileURLWithPath: config.source).lastPathComponent,
                    mode: archiveRun || config.isArchiveOnly ? .archive : config.isLive ? .live : .snapshot,
                    destination: failedDestination, status: .failed,
                    summary: "Backup could not start. " + issue.presentation.message)
            }
        }
        switch issue {
        case let .denied(denial):
            try? ElephantoLogContext.configure(config.configured(forDestination: denial.endpoint == .source ? config.target : denial.path), in: logs)
            _ = try? FolderAccess.record(denial, restored: false, at: ElephantoActivityHistory.file(in: logs))
        case let .missing(_, endpoint, _):
            try? ElephantoLogContext.configure(config.configured(forDestination: failedDestination), in: logs)
            let event = ElephantoActivityEvent(date: Date(),
                kind: endpoint == .source ? .sourceUnavailable : .destinationUnavailable,
                title: issue.presentation.title, detail: issue.presentation.message)
            _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(event,
                to: ElephantoActivityHistory.file(in: logs),
                relatedKinds: endpoint == .source ? [.sourceUnavailable, .sourceRecovered] : [.destinationUnavailable, .destinationRecovered]) {
                    $0 != event.kind
                }
        case .cancelled:
            try? ElephantoActivityHistory.append(ElephantoActivityEvent(date: Date(),
                kind: .manualBackupCancelled, title: "Elephanto Now Cancelled",
                detail: issue.presentation.message), to: ElephantoActivityHistory.file(in: logs))
        case .invalid:
            guard isRetry else { return }
            try? ElephantoLogContext.configure(config, in: logs)
            try? ElephantoDiagnosticLog.prepend(issue.presentation.message, to: logs.appendingPathComponent("manual-error.log"))
            try? ElephantoActivityHistory.append(ElephantoActivityEvent(date: Date(), kind: .backupFailed,
                title: "Backup Retry Failed", detail: issue.presentation.message), to: ElephantoActivityHistory.file(in: logs))
        }
    }

    private func finishManualPreparationIssue(_ issue: ManualPreparationIssue, config: BackupConfig,
        schedule: InstalledSchedule?, timeline: [ElephantoActivityEvent]?, showAlert: Bool) {
        isWorking = false
        manualBackupScheduleID = nil
        manualBackupSource = nil
        manualBackupDestinationTarget = nil
        manualBackupProgressURL = nil
        manualBackupIsRetry = false
        manualBackupIsArchiveRetry = false
        manualArchiveDestinationTarget = nil
        manualBackupProgressPhase = nil
        manualBackupCancellationURL = nil
        isCancellingManualBackup = false
        manualBackupDestinationIndex = 0
        manualBackupDestinationCount = 0
        manualBackupDestinationRole = nil
        invalidateDestinationHistoryCache()
        guard schedule.map({ selectedScheduleID == $0.id }) ?? (source == config.source) else { return }
        if let timeline { activityEvents = timeline }
        status = issue.presentation.status
        switch issue {
        case let .denied(denial):
            folderAccessTitle = denial.title
            folderAccessMessage = denial.detail
            folderAccessEndpoint = denial.endpoint
            folderAccessPath = denial.path
            syncState = .accessRequired
            backupFailureReason = .diagnostic(denial.detail, source: config.source, target: denial.path)
            nextRunSummary = FolderAccess.waitingForAccessSummary
        case let .missing(_, endpoint, reason):
            guard schedule != nil else { break }
            syncState = endpoint == .source ? .sourceUnavailable : .destinationUnavailable
            backupFailureReason = reason
            nextRunSummary = endpoint == .source
                ? "Source folder is unavailable. Reconnect its drive or choose the folder again to resume."
                : "Destination is unavailable. Reconnect its drive or choose the folder again to resume."
        case .cancelled: return
        case .invalid: break
        }
        if showAlert {
            if case .denied(let denial) = issue {
                alertMessage = folderAccessFailureAlert(denial, config: config, schedule: schedule)
            } else {
                alertMessage = ElephantoAlert(title: issue.presentation.title, message: issue.presentation.message, badge: issue.alertBadge)
            }
        }
    }

    func runBackupNow(useSavedSchedule: Bool = false, showCompletionAlert: Bool = true, isRetry: Bool = false,
                      destinationTarget: String? = nil, retryArchive: Bool = false) {
        guard globalBackupWorkCanStart() else { return }
        guard !isWorking,
              let savedConfig = backupConfiguration(useSavedSchedule: useSavedSchedule) else { return }
        if let destinationTarget,
           ![savedConfig.target, savedConfig.secondaryTarget].compactMap({ $0 }).contains(destinationTarget) { return }
        guard !retryArchive || (useSavedSchedule && (savedConfig.archivesEnabled)) else { return }
        let requestedConfig = destinationTarget.map { savedConfig.configured(forDestination: $0) } ?? savedConfig
        let worker = Self.workerExecutableURL(in: Bundle.main)?.path
        let requiresInstalledFolders = useSavedSchedule
            || (!isNewElephantoPlan && !hasScheduleChanges)
        let historySchedule = useSavedSchedule
            ? selectedSchedule
            : (!isNewElephantoPlan && !hasScheduleChanges ? selectedSchedule : nil)
        let historyBase: URL? = historySchedule.map { schedule in
            let base = logDirectory(for: schedule)
            return destinationTarget.map {
                BackupPaths.destinationLogs(base: base, target: $0, isPrimary: $0 == savedConfig.target)
            } ?? base
        } ?? homeDirectory.appendingPathComponent("Library/Logs/Elephanto/AdHoc", isDirectory: true)
            .appendingPathComponent(SHA256.hash(data: Data(URL(fileURLWithPath: requestedConfig.source)
                .standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
        // Resolve the saved lane before creating a temporary worker config.
        // The worker must persist recovery into the same controls Status reads.
        let historyRuntimePrimary = historySchedule.map { runtimeControlURLProvider($0) }
        let historyMode: BackupSyncMode? = requestedConfig.resolvedSyncMode
        let archiveRun = retryArchive || requestedConfig.isArchiveOnly
        let permitsAutomaticArchiveRetry = historySchedule != nil && savedConfig.archivesEnabled && !selectedScheduleIsStopped
        let execute = manualBackupExecutor
        let archiveSettingsURL = archiveSecurity.url
        let exclusionsURL = archiveSettingsURL.deletingLastPathComponent().appendingPathComponent("backup-exclusions.json")
        let globalControlURL = globalBackupControlURL
        let probe = folderAccessProbe
        let requestedAt = currentDateProvider()
        let temporaryConfig = manualBackupTemporaryConfig
        let cancellationURL = temporaryConfig().appendingPathExtension("cancel")
        isWorking = true
        manualBackupScheduleID = historySchedule?.id
        manualBackupSource = requestedConfig.source
        manualBackupDestinationTarget = destinationTarget
        manualBackupProgressURL = nil
        manualBackupDestinationRole = destinationTarget.map { ElephantoDestinationLabel.title(index: $0 == savedConfig.target ? 0 : 1) }
        manualBackupIsRetry = isRetry
        manualBackupIsArchiveRetry = archiveRun
        manualArchiveDestinationTarget = archiveRun ? destinationTarget : nil
        manualBackupProgressPhase = nil
        isCancellingManualBackup = false
        manualBackupDestinationIndex = 0
        // destinationTargets resolves filesystem aliases. Discover its count in
        // background preparation too, so a busy rotating drive cannot stall Retry.
        manualBackupDestinationCount = 0
        manualBackupCancellationURL = cancellationURL
        status = archiveRun ? "Preparing archive…" : "Preparing backup…"
        let shouldNotify = requestedConfig.notificationsEnabled ?? false
        // Root enumeration on a busy/disconnected drive, path canonicalization,
        // atomic writes and locks shared with Live all belong off the UI thread.
        DispatchQueue.global(qos: .userInitiated).async {
            var preparedManualConfigs: [URL] = []
            defer {
                preparedManualConfigs.forEach {
                    try? FileManager.default.removeItem(at: $0.appendingPathExtension("sync-result.json"))
                    try? FileManager.default.removeItem(at: $0)
                }
                try? FileManager.default.removeItem(at: cancellationURL)
            }
            do {
                guard GlobalBackupControlStore.permitsBackupWork(at: globalControlURL) else { throw ManualPreparationIssue.cancelled }
                if isRetry, let historyBase {
                    try? ElephantoLogContext.configure(requestedConfig, in: historyBase)
                    try? ElephantoActivityHistory.append(
                        ElephantoActivityEvent(date: requestedAt, kind: .backupRetryRequested,
                            title: retryArchive ? "Archive Retry Requested" : "Backup Retry Requested",
                            detail: retryArchive
                                ? "A manual archive retry was requested for this destination using the saved plan."
                                : "A manual backup retry was requested using the saved Elephanto \(requestedConfig.resolvedSyncMode.title) plan."),
                        to: ElephantoActivityHistory.file(in: historyBase))
                }
                if FileManager.default.fileExists(atPath: cancellationURL.path) { throw ManualPreparationIssue.cancelled }
                let destinationDenials = try Self.checkManualFolders(requestedConfig,
                    requireExistingDestination: requiresInstalledFolders, probe: probe,
                    cancelled: { FileManager.default.fileExists(atPath: cancellationURL.path) })
                if FileManager.default.fileExists(atPath: cancellationURL.path) { throw ManualPreparationIssue.cancelled }
                guard let worker else {
                    throw ManualPreparationIssue.invalid(title: "Could Not Start Backup",
                        message: "The bundled backup worker could not be started. Reopen the complete Elephanto app from Applications.",
                        status: "Could not start backup.")
                }
                var destinationRuns: [ManualDestinationRun] = []
                for (index, destination) in requestedConfig.destinationTargets.enumerated() {
                    guard GlobalBackupControlStore.permitsBackupWork(at: globalControlURL) else { throw ManualPreparationIssue.cancelled }
                    if FileManager.default.fileExists(atPath: cancellationURL.path) { throw ManualPreparationIssue.cancelled }
                    if !requiresInstalledFolders {
                        // Drafts can choose new destinations; a missing installed
                        // destination is never silently recreated during Retry.
                        try FileManager.default.createDirectory(
                            at: URL(fileURLWithPath: destination, isDirectory: true),
                            withIntermediateDirectories: true)
                    }
                    let destinationConfig = requestedConfig.configured(forDestination: destination)
                    let configURL = temporaryConfig()
                    preparedManualConfigs.append(configURL)
                    try JSONEncoder().encode(destinationConfig).write(to: configURL, options: .atomic)
                    let logs = historyBase.map {
                        BackupPaths.destinationLogs(base: $0, target: destination, isPrimary: index == 0)
                    }
                    if let logs { try ElephantoLogContext.configure(destinationConfig, in: logs) }
                    destinationRuns.append(ManualDestinationRun(config: destinationConfig,
                        configURL: configURL, logDirectory: logs,
                        runtimeControlURL: historyRuntimePrimary.map { primary in
                            destination == savedConfig.target ? primary
                                : BackupPaths.destinationRuntimeControl(primary: primary, target: destination)
                        }))
                }
                let destinationCount = destinationRuns.count
                var results: [ManualDestinationResult] = []
                for (index, run) in destinationRuns.enumerated() {
                    guard GlobalBackupControlStore.permitsBackupWork(at: globalControlURL) else { throw ManualPreparationIssue.cancelled }
                    let progressURL = run.configURL.appendingPathExtension("progress")
                    defer { try? FileManager.default.removeItem(at: progressURL) }
                    DispatchQueue.main.async {
                        guard self.isWorking, self.manualBackupCancellationURL == cancellationURL else { return }
                        self.manualBackupDestinationTarget = run.config.target
                        self.manualBackupProgressURL = progressURL
                        self.manualBackupProgressPhase = nil
                        self.manualBackupDestinationCount = destinationCount
                        self.manualBackupDestinationIndex = index + 1
                        self.manualBackupDestinationRole = ElephantoDestinationLabel.title(index:
                            run.config.target == savedConfig.secondaryTarget ? 1 : index)
                    }
                    // Manual backups intentionally ignore the optional scheduled date window.
                    var arguments = (retryArchive ? ["--refresh", "--manual-retry"] : ["--manual"])
                        + ["--config", run.configURL.path,
                                     "--manual-cancel-file", cancellationURL.path,
                                     "--sync-result-file", run.syncResultURL.path,
                                     "--exclusions", exclusionsURL.path,
                                     "--archive-settings", archiveSettingsURL.path]
                    if let runtime = run.runtimeControlURL {
                        arguments += ["--runtime-control", runtime.path]
                    }
                    arguments += ["--manual-progress-file", progressURL.path]
                    if let logs = run.logDirectory {
                        arguments += ["--diagnostic-log-directory", logs.path,
                                      "--permission-activity-log", ElephantoActivityHistory.file(in: logs).path]
                    }
                    let runStartedAt = Date()
                    let result: Int32
                    if FileManager.default.fileExists(atPath: cancellationURL.path) { result = 130 }
                    else if let denial = destinationDenials[run.config.target] {
                        if let logs = run.logDirectory {
                            Self.recordManualPreparationIssue(.denied(denial), config: run.config,
                                historyBase: logs, isRetry: false, recordSyncHistory: true, archiveRun: archiveRun)
                            try? ElephantoDiagnosticLog.prepend(denial.detail,
                                to: logs.appendingPathComponent("manual-error.log"))
                        }
                        result = 77
                    } else { result = execute?(worker, arguments) ?? self.run(worker, arguments) }
                    // Recheck this lane after failure: one disconnected rotating
                    // destination must not rewrite another destination's state.
                    let unavailableFolder: ManualPreparationIssue? = result != 0 && result != 77 && result != 130 && historySchedule != nil
                        ? [(run.config.source, FolderAccess.Endpoint.source), (run.config.target, .destination)].compactMap { path, endpoint -> ManualPreparationIssue? in
                            var directory: ObjCBool = false
                            guard !FileManager.default.fileExists(atPath: path, isDirectory: &directory)
                                || !directory.boolValue else { return nil }
                            return ManualPreparationIssue.missing(path: path, endpoint: endpoint,
                                reason: .missingFolder(path: path, endpoint: endpoint))
                        }.first : nil
                    var reason: BackupFailureReason? = result == 0 || result == 130 ? nil :
                        run.logDirectory.flatMap { logs in
                            Self.recordedFailureReason(config: run.config, logs: logs,
                                events: ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: logs)),
                                since: runStartedAt)
                        } ?? .diagnostic(result == 77 ? "macOS denied folder access" : "The worker exited with status \(result).",
                                         source: run.config.source, target: run.config.target)
                    if archiveRun { reason?.operation = .archive }
                    var completedArchiveOutcome: ElephantoSyncResult.ArchiveOutcome?
                    if result == 0, let logs = run.logDirectory {
                        let finishedAt = Date()
                        // Every lane has a fresh UUID configuration/result URL.
                        // Only consume positive success evidence from this run;
                        // older workers or a missing result cannot advance sync time.
                        let syncResult = (try? Data(contentsOf: run.syncResultURL))
                            .flatMap { try? JSONDecoder().decode(ElephantoSyncResult.self, from: $0) }
                            .flatMap { result in
                                result.completedAt >= runStartedAt && result.completedAt <= finishedAt ? result : nil
                            }
                        let completedAt = syncResult?.completedAt ?? finishedAt
                        completedArchiveOutcome = syncResult?.archiveOutcome
                        let archiveDescription: String
                        let archiveKind: ElephantoActivityEvent.Kind
                        let archiveTitle: String
                        switch completedArchiveOutcome {
                        case .created:
                            archiveDescription = requestedConfig.isArchiveOnly
                                ? "The source archive was created and verified. Existing destination files were unchanged."
                                : "The safety archive was created and verified, and the destination refresh completed."
                            archiveKind = .backupRefreshSucceeded
                            archiveTitle = requestedConfig.isArchiveOnly ? "Elephanto Archive Only Succeeded" : "Archive Retry Succeeded"
                        case .unchanged:
                            archiveDescription = "The last archive was verified and its contents still match. No new archive was created or rotated."
                            archiveKind = .archiveUnchanged; archiveTitle = "Archive Unchanged"
                        case .notNeeded:
                            archiveDescription = "There were no existing destination files to protect with a safety archive. The destination refresh completed without creating an archive."
                            archiveKind = .archiveNotNeeded; archiveTitle = "Safety Archive Not Needed"
                        case nil:
                            archiveDescription = "The archive operation completed, but the worker did not report whether a new archive was created."
                            archiveKind = .manualBackupSucceeded; archiveTitle = "Archive Operation Completed"
                        }
                        let completionDescription = archiveRun ? archiveDescription
                            : historyMode.map { "Elephanto Now completed successfully using Elephanto \($0.title)." }
                                ?? "Elephanto Now completed successfully."
                        var completionDetail = archiveRun ? completionDescription : syncResult.map {
                            ElephantoSyncResult.completionDetail(completionDescription, changed: $0.sourceChangesSynced)
                        } ?? completionDescription
                        if archiveRun, completedArchiveOutcome == .created, !requestedConfig.isArchiveOnly, let syncResult {
                            completionDetail = ElephantoSyncResult.completionDetail(completionDescription, changed: syncResult.sourceChangesSynced)
                        }
                        if (!archiveRun || completedArchiveOutcome == .created), run.config.isLive,
                           let files = syncResult?.fileChangesDetail, !files.isEmpty {
                            completionDetail += files.hasPrefix("\n") ? files : "\n" + files
                        }
                        if !archiveRun { try? Self.recordManualBackupCompletion(in: logs, at: completedAt) }
                        try? ElephantoActivityHistory.append(
                            ElephantoActivityEvent(
                                date: completedAt,
                                kind: archiveRun ? archiveKind : .manualBackupSucceeded,
                                title: archiveRun ? archiveTitle : "Elephanto Now Succeeded",
                                detail: completionDetail,
                                syncHistoryRunID: archiveRun ? syncResult?.archiveHistoryRunID : syncResult?.copyHistoryRunID
                            ),
                            to: ElephantoActivityHistory.file(in: logs)
                        )
                        if archiveRun, completedArchiveOutcome == .unchanged || completedArchiveOutcome == .notNeeded,
                           !requestedConfig.isArchiveOnly, let syncResult {
                            // A neutral archive decision and a successful mirror
                            // are separate facts. Keep actual source-change
                            // evidence without inventing another restore point.
                            var refreshDetail = ElephantoSyncResult.completionDetail("The destination refresh completed successfully.", changed: syncResult.sourceChangesSynced)
                            if run.config.isLive, let files = syncResult.fileChangesDetail, !files.isEmpty {
                                refreshDetail += files.hasPrefix("\n") ? files : "\n" + files
                            }
                            try? ElephantoActivityHistory.append(
                                ElephantoActivityEvent(date: completedAt, kind: .manualBackupSucceeded,
                                    title: "Elephanto \(run.config.resolvedSyncMode.title) Refresh Succeeded",
                                    detail: refreshDetail, syncHistoryRunID: syncResult.copyHistoryRunID),
                                to: ElephantoActivityHistory.file(in: logs))
                        }
                    } else if result == 130, let logs = run.logDirectory {
                        try? ElephantoActivityHistory.append(
                            ElephantoActivityEvent(date: Date(), kind: .manualBackupCancelled,
                                title: retryArchive ? "Archive Retry Stopped" : "Elephanto Now Cancelled",
                                detail: retryArchive ? "The running archive retry was stopped. Completed archives and transferred files are retained; automatic schedules are unchanged." : "The manual backup was cancelled. Files already transferred are retained; automatic schedules are unchanged."),
                            to: ElephantoActivityHistory.file(in: logs))
                    } else if let unavailableFolder {
                        Self.recordManualPreparationIssue(unavailableFolder, config: run.config,
                            historyBase: run.logDirectory, isRetry: false)
                    } else if result != 77, reason?.kind != .backupInProgress, let logs = run.logDirectory {
                        try? ElephantoActivityHistory.append(
                            ElephantoActivityEvent(
                                date: Date(),
                                kind: .backupFailed,
                                title: retryArchive ? "Archive Retry Failed" : "Elephanto Now Failed",
                                detail: reason.map { $0.title + ": " + $0.message + ($0.path.map { "\n\nFolder: " + $0 } ?? "") }
                                    ?? "Elephanto Now did not complete. Open the error log for details."
                            ),
                            to: ElephantoActivityHistory.file(in: logs)
                        )
                    }
                    if archiveRun, permitsAutomaticArchiveRetry,
                       result != 0, result != 130, result != 75,
                       reason?.kind != .backupInProgress, let logs = run.logDirectory {
                        do {
                            try ArchiveRetryRequest(source: run.config.source, target: run.config.target,
                                                    requestedAt: Date()).write(in: logs)
                        } catch {
                            try? ElephantoActivityHistory.append(.init(date: Date(), kind: .backupFailed,
                                title: "Automatic Archive Retry Could Not Be Queued",
                                detail: "Open this plan and retry archival. " + error.localizedDescription),
                                to: ElephantoActivityHistory.file(in: logs))
                        }
                    }
                    results.append(ManualDestinationResult(
                        run: run, exitCode: result, unavailableFolder: unavailableFolder, failureReason: reason,
                        archiveOutcome: completedArchiveOutcome
                    ))
                    if result == 130 { break }
                }
                let successCount = results.filter { $0.exitCode == 0 }.count
                let hasAccessDenial = results.contains { $0.exitCode == 77 }
                let accessFailure = results.filter { $0.exitCode == 77 }.compactMap { result in
                    result.run.logDirectory.flatMap {
                        FolderAccess.outstanding(in: ElephantoActivityHistory.load(
                            from: ElephantoActivityHistory.file(in: $0)))
                    }
                }.first
                let wasCancelled = results.contains { $0.exitCode == 130 }
                let unavailableFolder = results.compactMap(\.unavailableFolder).first
                let allSucceeded = successCount == results.count
                let createdArchives = results.filter { $0.archiveOutcome == .created }.count
                let hasArchiveDecisionForEveryDestination = results.allSatisfy { $0.archiveOutcome != nil }
                let archiveCompletion = !hasArchiveDecisionForEveryDestination
                    ? "The archive operation completed. The worker did not report whether a new archive was created."
                    : createdArchives == 0 ? "Archive checks completed. No new archives were created."
                    : createdArchives == results.count ? (results.count > 1 ? "Verified archives were created on both destinations." : "The archive was created and verified.")
                    : "Created \(createdArchives) verified archive. The other destination did not need a new archive."
                let allBusy = !results.isEmpty && results.allSatisfy { $0.failureReason?.kind == .backupInProgress }
                let failureDestinations: [ManualBackupOutcomePresentation.Destination] = results.compactMap { result in
                    guard result.exitCode != 0, let reason = result.failureReason else { return nil }
                    let secondary = savedConfig.secondaryTarget.map {
                        URL(fileURLWithPath: $0).standardizedFileURL.path
                            == URL(fileURLWithPath: result.run.config.target).standardizedFileURL.path
                    } ?? false
                    return .init(role: ElephantoDestinationLabel.title(index: secondary ? 1 : 0),
                        reason: reason, target: result.run.config.target)
                }
                let failureDetails = failureDestinations.map { Self.manualFailureDetail(label: $0.role, reason: $0.reason) }
                    .joined(separator: "\n\n")
                let completionStatus = allSucceeded
                    ? (archiveRun ? archiveCompletion : results.count > 1 ? "Backups completed on both destinations." : "Backup completed successfully.")
                    : (successCount > 0
                        ? "Backup completed on \(successCount) of \(results.count) destinations. Open History for details."
                        : allBusy ? "A backup is already running. This retry did not start another transfer."
                        : (retryArchive ? "Archive retry failed. " : "Backup failed. ") + results.compactMap { $0.failureReason?.title }.joined(separator: "; "))
                let interruptedFailure = results.first { $0.failureReason?.interruptedAccessEndpoint != nil }
                let manualOutcome = ManualBackupOutcomePresentation(destinations: failureDestinations,
                    completedCount: successCount, attemptedCount: results.count, archive: archiveRun, busy: allBusy)
                let timeline = historyBase.map {
                    ElephantoActivityHistory.loadTimeline(from: ElephantoActivityHistory.file(in: $0))
                }
                // Publish the result and refreshed timestamps back on the main queue.
                DispatchQueue.main.async {
                    self.isWorking = false
                    self.manualBackupScheduleID = nil
                    self.manualBackupSource = nil
                    self.manualBackupDestinationTarget = nil
                    self.manualBackupProgressURL = nil
                    self.manualBackupIsRetry = false
                    self.manualBackupIsArchiveRetry = false
                    self.manualArchiveDestinationTarget = nil
                    self.manualBackupProgressPhase = nil
                    self.manualBackupCancellationURL = nil
                    self.isCancellingManualBackup = false
                    self.manualBackupDestinationIndex = 0
                    self.manualBackupDestinationCount = 0
                    self.manualBackupDestinationRole = nil
                    // A completed retry must not replace another plan's visible status or alert.
                    let stillSelected = historySchedule.map { self.selectedScheduleID == $0.id }
                        ?? (self.source == requestedConfig.source)
                    guard stillSelected else {
                        self.refreshScheduleStatus()
                        if shouldNotify && !hasAccessDenial && !wasCancelled {
                            let name = URL(fileURLWithPath: requestedConfig.source).lastPathComponent
                            NotificationBridge.post("\(name): \(allSucceeded ? completionStatus : failureDetails)")
                        }
                        return
                    }
                    if wasCancelled {
                        self.refreshScheduleStatus()
                        if self.allBackupsPaused {
                            self.status = "Elephanto paused. Completed files and archives are kept."
                            return
                        }
                        self.status = retryArchive ? "Archive retry stopped. Regular backups can continue." : successCount > 0
                            ? "Backup cancelled after \(successCount) destination completed."
                            : "Backup cancelled."
                        return
                    }
                    if let unavailableFolder, self.selectedSchedule?.id == historySchedule?.id {
                        self.finishManualPreparationIssue(unavailableFolder, config: requestedConfig,
                            schedule: historySchedule, timeline: timeline, showAlert: showCompletionAlert)
                        if shouldNotify { NotificationBridge.post(failureDetails) }
                        return
                    }
                    self.status = completionStatus
                    if shouldNotify && !hasAccessDenial {
                        NotificationBridge.post(allSucceeded ? self.status : failureDetails)
                    }
                    self.refreshScheduleStatus()
                    let interruptedAlert = interruptedFailure.flatMap { failed -> ElephantoAlert? in
                        guard let reason = failed.failureReason, let endpoint = reason.interruptedAccessEndpoint,
                              let path = reason.path else { return nil }
                        return self.folderAccessFailureAlert(.init(path: path, endpoint: endpoint, verificationInterrupted: true),
                            config: failed.run.config, schedule: historySchedule)
                    }
                    let draftInterruptedMessage = interruptedAlert.flatMap { access -> String? in
                        guard access.recovery == nil else { return nil }
                        let completed = successCount > 0 ? "Backup completed on \(successCount) of \(results.count) destinations.\n\n" : ""
                        return completed + access.message
                    }
                    let visibleManualOutcome = draftInterruptedMessage == nil ? manualOutcome : nil
                    if hasAccessDenial {
                        // Refresh follows the selected destination. A different
                        // failed lane still needs its own permission explanation.
                        if let accessFailure {
                            self.folderAccessTitle = accessFailure.title
                            self.folderAccessMessage = accessFailure.detail
                            self.folderAccessEndpoint = accessFailure.kind == .sourceAccessDenied ? .source : .destination
                            self.folderAccessPath = accessFailure.kind == .sourceAccessDenied ? requestedConfig.source : nil
                        }
                        self.status = successCount > 0 ? completionStatus : self.folderAccessTitle
                        self.syncState = .accessRequired
                        if showCompletionAlert {
                            let accessDetail = self.folderAccessMessage
                                ?? "macOS denied folder access. Allow the relevant access in System Settings → Privacy & Security → Files and Folders, then retry."
                            self.alertMessage = ElephantoAlert(
                                title: successCount > 0 ? "One Destination Needs Attention" : self.folderAccessTitle,
                                message: draftInterruptedMessage ?? (successCount > 0
                                    ? "Backup completed on \(successCount) of \(results.count) destinations.\n\n\(accessDetail)"
                                    : accessDetail), recovery: interruptedAlert?.recovery,
                                manualBackupOutcome: visibleManualOutcome,
                                accessCheck: interruptedAlert?.accessCheck, attentionRequired: successCount > 0, badge: .recovery)
                        }
                    } else if showCompletionAlert {
                        self.alertMessage = allSucceeded
                            ? ElephantoAlert(
                                title: archiveRun ? (createdArchives > 0 ? "Archive Completed" : "Archive Operation Completed") : "Backup Completed",
                                message: archiveRun ? archiveCompletion : results.count > 1
                                    ? "Elephanto Now completed successfully on both destinations."
                                    : "Elephanto Now completed successfully.",
                                tone: .success, badge: .success
                            )
                            : ElephantoAlert(
                                title: allBusy ? "Backup Already Running" : successCount > 0 ? "One Destination Needs Attention" : retryArchive ? "Archive Retry Failed" : "Elephanto Now Failed",
                                message: draftInterruptedMessage ?? ((successCount > 0 ? "Backup completed on \(successCount) of \(results.count) destinations.\n\n" : "") + failureDetails),
                                tone: allBusy ? .none : .failure,
                                recovery: interruptedAlert != nil ? interruptedAlert?.recovery : historySchedule.flatMap { schedule in
                                    results.first(where: { $0.exitCode != 0 }).map { failed in
                                        BackupRecoveryRequest(action: failed.failureReason?.recoveryActions.first ?? .openLogs,
                                            target: failed.run.config.target, scheduleID: schedule.id)
                                    }
                                }, manualBackupOutcome: visibleManualOutcome,
                                accessCheck: interruptedAlert?.accessCheck, attentionRequired: successCount > 0, badge: allBusy ? .run : successCount > 0 ? .warning : .failure
                            )
                    }
                }
            } catch {
                let issue = FileManager.default.fileExists(atPath: cancellationURL.path) ? ManualPreparationIssue.cancelled : error as? ManualPreparationIssue
                    ?? .invalid(title: "Could Not Start Backup", message: error.localizedDescription,
                                status: "Could not start: \(error.localizedDescription)")
                Self.recordManualPreparationIssue(issue, config: requestedConfig,
                    historyBase: historyBase, isRetry: isRetry, recordSyncHistory: true, archiveRun: archiveRun)
                if archiveRun, permitsAutomaticArchiveRetry, let historyBase {
                    let retryable: Bool
                    switch issue { case .missing, .denied: retryable = true; case .invalid, .cancelled: retryable = false }
                    if retryable {
                        for (index, target) in requestedConfig.destinationTargets.enumerated() {
                            let logs = BackupPaths.destinationLogs(base: historyBase, target: target, isPrimary: index == 0)
                            try? ArchiveRetryRequest(source: requestedConfig.source, target: target, requestedAt: Date()).write(in: logs)
                        }
                    }
                }
                let timeline = historyBase.map {
                    ElephantoActivityHistory.loadTimeline(from: ElephantoActivityHistory.file(in: $0))
                }
                DispatchQueue.main.async {
                    self.finishManualPreparationIssue(issue, config: requestedConfig,
                        schedule: historySchedule, timeline: timeline, showAlert: showCompletionAlert)
                }
            }
        }
    }

    /// Validate the action context before confirmation and again before removal.
    func scheduleCanBeRemoved(useSavedSchedule: Bool = false) -> Bool {
        guard selectedSchedule != nil else {
            alertMessage = ElephantoAlert(
                title: "No Schedules to Remove",
                message: "Elephanto could not find an active backup schedule.", badge: .information
            )
            return false
        }
        guard useSavedSchedule || !isNewElephantoPlan else {
            alertMessage = ElephantoAlert(
                title: "No Schedules to Remove",
                message: "This new Elephanto Plan has no schedule to remove. Choose Modify Existing Elephanto to remove a saved plan's schedule.", badge: .information
            )
            return false
        }
        return true
    }

    /// Validates Stop separately from Remove because Stop keeps the installed plan.
    func scheduleCanBeStopped(useSavedSchedule: Bool = false) -> Bool {
        guard selectedSchedule != nil else {
            alertMessage = ElephantoAlert(
                title: "No Elephanto to Stop",
                message: "Elephanto could not find an installed backup schedule.", badge: .information
            )
            return false
        }
        guard useSavedSchedule || !isNewElephantoPlan else {
            alertMessage = ElephantoAlert(
                title: "No Elephanto to Stop",
                message: "This new plan has not been created yet. Choose Modify Existing to stop a saved plan.", badge: .information
            )
            return false
        }
        guard !selectedScheduleIsStopped else {
            alertMessage = ElephantoAlert(
                title: "Elephanto Is Already Stopped",
                message: "Activate this Elephanto before stopping it again.", badge: .stop
            )
            return false
        }
        return true
    }

    /// Stops automatic jobs while preserving the configuration and agent files for activation.
    func stopSelectedSchedule(useSavedSchedule: Bool = false) {
        guard scheduleCanBeStopped(useSavedSchedule: useSavedSchedule),
              let schedule = selectedSchedule else { return }
        let stopped = Self.stoppedScheduleConfig(schedule.config, at: currentDateProvider())
        let configURL: URL
        if schedule.usesLegacyAgents {
            configURL = FileManager.default.fileExists(atPath: BackupPaths.config.path)
                ? BackupPaths.config
                : BackupPaths.legacyConfig
        } else {
            configURL = BackupPaths.scheduleConfig(id: schedule.id)
        }

        do {
            if schedule.usesLegacyAgents { try JSONEncoder().encode(stopped).write(to: configURL, options: .atomic) }
            else {
                try ScheduleInstallationStore.transaction(files: [configURL], jobs: BackupPaths.jobs) {
                    try JSONEncoder().encode(stopped).write(to: configURL, options: .atomic)
                }
            }
        } catch {
            alertMessage = ElephantoAlert(
                title: "Elephanto Could Not Be Stopped",
                message: error.localizedDescription, badge: .failure
            )
            return
        }

        if schedule.usesLegacyAgents {
            bootOutAgent(label: "com.elephanto.daily")
            bootOutAgent(label: "com.elephanto.refresh")
        } else {
            bootOutAgent(label: BackupPaths.agentLabel(id: schedule.id, mode: "daily"))
            bootOutAgent(label: BackupPaths.agentLabel(id: schedule.id, mode: "refresh"))
        }
        for url in runtimeControlURLs(for: schedule) { try? FileManager.default.removeItem(at: url) }

        let modeName = "Elephanto \(schedule.config.resolvedSyncMode.title)"
        recordActivity(
            .scheduleStopped,
            title: "\(modeName) Stopped",
            detail: (schedule.config.archivesEnabled)
                ? "\(modeName) and archival operations were stopped."
                : "\(modeName) was stopped.",
            for: schedule
        )

        refreshInstalledSchedules(selecting: schedule.id)
        selectSchedule(id: schedule.id, discardingDraft: true)
        status = "Elephanto is stopped. Its plan, backups, archives, settings, and history were kept."
        alertMessage = ElephantoAlert(
            title: "Elephanto Stopped",
            message: "Automatic Daily Sync and Backup Refresh runs have stopped. Activate this Elephanto whenever you want to resume its normal schedule.",
            tone: .success, badge: .stop
        )
        if schedule.config.notificationsEnabled ?? true {
            notificationPoster("Elephanto stopped. Its saved plan and backup history were kept.")
        }
    }

    /// Stops automatic jobs while intentionally preserving existing backups and archives.
    func uninstallSchedule(useSavedSchedule: Bool = false) {
        guard scheduleCanBeRemoved(useSavedSchedule: useSavedSchedule),
              let schedule = selectedSchedule else { return }
        let shouldNotify = schedule.config.notificationsEnabled ?? true
        let runtimeControlURLs = runtimeControlURLs(for: schedule)
        let modeName = "Elephanto \(schedule.config.resolvedSyncMode.title)"
        if schedule.usesLegacyAgents {
            guard removeAgent(label: "com.elephanto.daily", plist: BackupPaths.dailyAgent),
                  removeAgent(label: "com.elephanto.refresh", plist: BackupPaths.refreshAgent) else { return }
        } else {
            guard removeAgent(
                label: BackupPaths.agentLabel(id: schedule.id, mode: "daily"),
                plist: BackupPaths.dailyAgent(id: schedule.id)
            ), removeAgent(
                label: BackupPaths.agentLabel(id: schedule.id, mode: "refresh"),
                plist: BackupPaths.refreshAgent(id: schedule.id)
            ) else { return }
            try? FileManager.default.removeItem(at: BackupPaths.scheduleConfig(id: schedule.id))
        }
        recordActivity(
            .scheduleRemoved,
            title: "\(modeName) Removed",
            detail: "The \(modeName) plan was removed. Existing backups and archives were kept.",
            for: schedule
        )
        for url in runtimeControlURLs { try? FileManager.default.removeItem(at: url) }

        refreshInstalledSchedules()
        if installedSchedules.isEmpty,
           canMaintainScheduleService {
            do { try removeSharedBackgroundService() }
            catch {
                alertMessage = ElephantoAlert(title: "Background Service Needs Attention",
                    message: "The plan was removed, but macOS could not unregister the idle background service: \(error.localizedDescription)", badge: .warning)
                return
            }
        }
        if let nextID = selectedScheduleID {
            selectSchedule(id: nextID)
        } else {
            resetEditorAfterRemovingLastSchedule()
            refreshScheduleStatus()
        }
        status = "The selected schedule was removed. Existing backups were not deleted."
        refreshScheduleStatus()
        handleSuccessfulScheduleRemoval(notificationsEnabled: shouldNotify)
    }

    /// Presents the foreground confirmation and records the removal in Notification Center.
    func handleSuccessfulScheduleRemoval(notificationsEnabled: Bool) {
        alertMessage = ElephantoAlert(
            title: "Schedule Removed",
            message: "The selected schedule was removed successfully. Existing backups were kept.",
            tone: .none, completedSuccessfully: true, badge: .remove
        )
        if notificationsEnabled {
            notificationPoster("Backup schedule removed successfully. Existing backups were kept.")
        }
    }

    // MARK: Finder, Settings, and web destinations

    func openSelectedSource() {
        openFolderInFinder(
            path: selectedScheduleSource,
            title: "Folder Unavailable",
            unavailableMessage: "The selected Elephanto source folder was renamed, moved, or removed."
        )
    }

    func openSelectedDestination() {
        openFolderInFinder(
            path: selectedScheduleDestination,
            title: "Destination Folder Unavailable",
            unavailableMessage: "The selected Elephanto destination folder was renamed, moved, or removed."
        )
    }

    func openSourceFolder() {
        openFolderInFinder(
            path: source,
            title: "Source Folder Unavailable",
            unavailableMessage: "The source folder was renamed, moved, or removed."
        )
    }

    func openDestinationFolder() {
        openFolderInFinder(
            path: displayedDestination,
            title: "Primary Elephanto Unavailable",
            unavailableMessage: "Reconnect the primary drive or choose the primary destination folder again."
        )
    }

    func openSecondaryDestinationFolder() {
        openFolderInFinder(
            path: secondaryTarget,
            title: "Secondary Elephanto Unavailable",
            unavailableMessage: "Connect the secondary drive or choose the secondary destination folder again."
        )
    }

    func openActiveBackupSource() {
        openFolderInFinder(
            path: activeBackupSource,
            title: "Source Folder Unavailable",
            unavailableMessage: "The selected Elephanto source folder was renamed, moved, or removed."
        )
    }

    func openActiveBackupDestination() {
        openActiveBackupDestination(at: 0)
    }

    func openActiveBackupDestination(at index: Int) {
        guard activeBackupDestinations.indices.contains(index) else { return }
        openFolderInFinder(
            path: activeBackupDestinations[index],
            title: "Destination Folder Unavailable",
            unavailableMessage: "The selected Elephanto destination folder was renamed, moved, or removed."
        )
    }

    // Presentation is injectable so background QA can activate links without opening Finder.
    var configHistoryPathPresenter: (URL, Bool) -> Void = { url, isDirectory in
        if isDirectory { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func openActivityHistoryPath(_ url: URL) {
        var directory: ObjCBool = false
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else {
            alertMessage = ElephantoAlert(title: "Location Unavailable",
                message: "The recorded location is unavailable. Reconnect its drive or check its current location. Path: " + url.path, badge: .recovery)
            return
        }
        // Open folders, but reveal files instead of launching their contents.
        configHistoryPathPresenter(url, directory.boolValue)
    }

    func openConfigHistoryPath(_ path: String) {
        let url = URL(fileURLWithPath: path)
        var directory: ObjCBool = false
        let regularArchive = ArchiveCrypto.isArchive(url)
            && (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
                .map { $0.isRegularFile == true && $0.isSymbolicLink != true } == true
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &directory),
              directory.boolValue || regularArchive else {
            alertMessage = ElephantoAlert(title: "Location Unavailable",
                message: "The saved location is unavailable. Reconnect its drive or check its current location. Path: " + path, badge: .recovery)
            return
        }
        configHistoryPathPresenter(url, directory.boolValue)
    }

    func openReferencedFolder(path: String, role: String) {
        openFolderInFinder(path: path, title: role + " Unavailable",
            unavailableMessage: "The saved folder is unavailable. Reconnect its drive or choose its current location in Modify. Folder: " + path)
    }

    private func openFolderInFinder(path: String, title: String, unavailableMessage: String) {
        var isDirectory: ObjCBool = false
        guard !path.isEmpty,
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            alertMessage = ElephantoAlert(
                title: title,
                message: unavailableMessage, badge: .recovery
            )
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
    }

    func openLogs(target: String? = nil) {
        guard let base = selectedScheduleLogsURL else {
            alertMessage = ElephantoAlert(
                title: "No Elephantos Created Yet",
                message: "Create an Elephanto Plan before opening logs.", badge: .information
            )
            return
        }
        let logs = target.map { BackupPaths.destinationLogs(base: base, target: $0,
            isPrimary: $0 == selectedSchedule?.config.target) } ?? base
        let planID = selectedSchedule?.id
        let config = selectedSchedule.map { schedule in
            target.map { schedule.config.configured(forDestination: $0) } ?? schedule.config
        }
        logsPreparationTask?.cancel()
        logsPreparationTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Result {
                    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
                    if let config { try ElephantoLogContext.configure(config, in: logs) }
                    try ElephantoDiagnosticLog.prepare(in: logs)
                }
            }.value
            guard !Task.isCancelled, let self, self.selectedSchedule?.id == planID else { return }
            if case .failure(let error) = result {
                self.alertMessage = ElephantoAlert(title: "Could Not Prepare Logs",
                    message: "Existing logs were preserved, but their migration could not finish: \(error.localizedDescription)", badge: .failure)
            }
            NSWorkspace.shared.open(logs)
        }
    }
    func openFolderAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens macOS directly to Privacy & Security > Full Disk Access.
    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Full Disk Access has no public status API. A readable protected database is
    /// evidence of access; an absent/unreadable probe is inconclusive. Some Macs
    /// have only the system database. Open read-only without reading its contents.
    nonisolated static func readFullDiskAccessStatus(protectedDatabases: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
        URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    ]) -> Bool {
        probeFullDiskAccess(protectedDatabases: protectedDatabases) == .granted
    }

    nonisolated static func probeFullDiskAccess(protectedDatabases: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
        URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    ]) -> FullDiskAccessPresentation.Status {
        var denied = false
        for database in protectedDatabases {
            let descriptor = database.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            }
            guard descriptor >= 0 else { denied = denied || errno == EACCES || errno == EPERM; continue }
            var metadata = stat()
            let isRegular = fstat(descriptor, &metadata) == 0 && (metadata.st_mode & S_IFMT) == S_IFREG
            _ = Darwin.close(descriptor)
            if isRegular { return .granted }
        }
        return denied ? .denied : .unverified
    }

    func refreshFullDiskAccessStatus() {
        let status = fullDiskAccessOverride.map { $0 ? FullDiskAccessPresentation.Status.granted : .denied }
            ?? Self.probeFullDiskAccess()
        fullDiskAccessGranted = status == .granted
        fullDiskAccessDenied = status == .denied
        fullDiskAccessStatusMeasured = true
    }

    /// Reuse the launch measurement for passive requests. Only an explicit Refresh
    /// rechecks access, and repeated clicks coalesce into the same background probe.
    func refreshFullDiskAccessStatusInBackground(userInitiated: Bool = false, revalidate: Bool = false, reader: (@Sendable () -> Bool)? = nil) {
        guard userInitiated || revalidate || !fullDiskAccessStatusMeasured else { return }
        if userInitiated { fullDiskAccessManualRefreshRequested = true }
        guard fullDiskAccessRefreshTask == nil else { return }
        fullDiskAccessRefreshInProgress = true
        let override = fullDiskAccessOverride
        let read: @Sendable () -> FullDiskAccessPresentation.Status = {
            if let reader { return reader() ? .granted : .denied }
            if let override { return override ? .granted : .denied }
            return Self.probeFullDiskAccess()
        }
        fullDiskAccessRefreshTask = Task { [weak self] in
            let status = await Task.detached(priority: .utility, operation: read).value
            guard let self else { return }
            let granted = status == .granted, denied = status == .denied
            let changed = self.fullDiskAccessGranted != granted || self.fullDiskAccessDenied != denied
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) {
                if self.fullDiskAccessGranted != granted { self.fullDiskAccessGranted = granted }
                if self.fullDiskAccessDenied != denied { self.fullDiskAccessDenied = denied }
                self.fullDiskAccessStatusMeasured = true
                self.fullDiskAccessRefreshInProgress = false
                if self.fullDiskAccessManualRefreshRequested {
                    self.fullDiskAccessLastManualRefreshChanged = changed
                    self.fullDiskAccessLastManualRefresh = Date()
                    self.fullDiskAccessManualRefreshRequested = false
                }
            }
            self.fullDiskAccessRefreshTask = nil
        }
    }

    func openHelp() { openWebPage(ElephantoHelpLinks.help) }
    func openSupport() { openWebPage(ElephantoHelpLinks.support) }
    func openPolicies() { openWebPage(ElephantoHelpLinks.policies) }

    private func openWebPage(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Validation and derived status

    /// Validates only conditions required before a backup or schedule installation.
    func validate(enforceScheduleWindow: Bool = true, proposed: BackupConfig? = nil,
                  requireExistingDestination: Bool = false,
                  deferDestinationAccessChecks: Bool = false) -> Bool {
        let source = proposed?.source ?? self.source
        let target = proposed?.target ?? self.target
        let secondaryTarget = proposed != nil
            ? proposed?.secondaryTarget
            : (secondaryDestinationEnabled ? self.secondaryTarget : nil)
        let dailyStartDate = proposed?.dailyStartDate ?? self.dailyStartDate
        let stop = proposed == nil ? dailyStopDate : proposed?.dailyStopDate
        // Empty fields receive an in-app explanation before filesystem validation.
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !((proposed?.secondaryTarget != nil || (proposed == nil && secondaryDestinationEnabled))
                && (secondaryTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) else {
            status = "Choose source and destination folders."
            if proposed == nil && isNewElephantoPlan { return false }
            alertMessage = ElephantoAlert(
                title: "Choose Source and Destination Folders",
                message: "Choose a source folder and a destination folder before creating a plan or starting a backup.", badge: .warning
            )
            return false
        }
        let destinationPaths = [target, secondaryTarget].compactMap { value -> String? in
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        // Reject root/relative/nested endpoints before probing protected folders.
        guard destinationPaths.allSatisfy({ !BackupSafety.destinationIsVolumeRoot($0) }) else {
            status = "Choose a backup folder inside the destination drive."
            alertMessage = ElephantoAlert(title: "Choose a folder inside this drive",
                message: "A drive root cannot be a backup destination. Select a folder inside the drive for each destination.", badge: .warning)
            return false
        }
        if BackupSafety.canonicalPath(source) == BackupSafety.canonicalPath(target) {
            status = "Source and destination paths match."
            alertMessage = ElephantoAlert(title: "Source and Destination Are the Same",
                message: "Choose different source and destination folders. A folder cannot back up to itself.", badge: .warning)
            return false
        }
        guard destinationPaths.allSatisfy({ BackupSafety.pathsAreSafelySeparated(source: source, target: $0) }) else {
            status = "Source and destination must be absolute, separate, non-nested folders."
            alertMessage = ElephantoAlert(title: "Overlapping or Invalid Folders",
                message: "Choose source and destination folders that do not contain one another. The filesystem root cannot be used as a backup folder.", badge: .warning)
            return false
        }
        var archivalConfig = proposed ?? config
        if proposed == nil, !isNewElephantoPlan {
            archivalConfig.archiveDestinations = selectedSchedule?.config.archiveDestinations
        }
        guard !archivalConfig.archivesEnabled || destinationPaths.allSatisfy({
            BackupPaths.archivesAreSeparatedFromSource(source: source, target: $0,
                lineage: archivalConfig.archiveDestinations?[$0])
        }) else {
            status = "Archive storage overlaps the source folder."
            alertMessage = ElephantoAlert(title: "Overlapping Archive Storage",
                message: "Choose a destination whose Elephanto Archives folder is separate from the source. Archive storage and retention locations cannot contain the source or be inside it.", badge: .warning)
            return false
        }
        for (path, endpoint) in [(source, FolderAccess.Endpoint.source)]
            + destinationPaths.map({ ($0, FolderAccess.Endpoint.destination) }) {
            // Installed manual runs isolate access failures per worker lane.
            // Source access and all endpoint separation checks still apply.
            if endpoint == .destination && deferDestinationAccessChecks { continue }
            if let denial = folderAccessProbe(path, endpoint) {
                folderAccessTitle = denial.title
                folderAccessMessage = denial.detail
                folderAccessEndpoint = endpoint
                folderAccessPath = denial.path
                status = denial.title
                syncState = .accessRequired
                backupFailureReason = .diagnostic(denial.detail, source: source, target: path)
                alertMessage = folderAccessFailureAlert(denial, config: config, schedule: selectedSchedule)
                if let schedule = selectedSchedule, schedule.config.source == source, schedule.config.target == target {
                    nextRunSummary = FolderAccess.waitingForAccessSummary
                    let base = logDirectory(for: schedule)
                    let destinationIndex = schedule.config.destinationTargets.firstIndex {
                        BackupSafety.canonicalPath($0) == BackupSafety.canonicalPath(path)
                    }
                    let directory = endpoint == .source ? base : BackupPaths.destinationLogs(
                        base: base, target: path, isPrimary: destinationIndex == 0
                    )
                    try? ElephantoLogContext.configure(
                        endpoint == .source ? schedule.config : schedule.config.configured(forDestination: path),
                        in: directory
                    )
                    let log = ElephantoActivityHistory.file(in: directory)
                    _ = try? FolderAccess.record(denial, restored: false, at: log)
                }
                return false
            }
        }
        for (path, isSource) in [(source, true)] + destinationPaths.map({ ($0, false) }) {
            if !isSource && !requireExistingDestination { continue }
            var isDirectory: ObjCBool = false
            guard !FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    || !isDirectory.boolValue else { continue }
            let endpoint = isSource ? "Source" : "Destination"
            let reason = BackupFailureReason.missingFolder(path: path, endpoint: isSource ? .source : .destination)
            let detail = reason.message + "\n\nFolder: " + path
            status = "\(endpoint) folder is unavailable."
            alertMessage = ElephantoAlert(title: "\(endpoint) Folder Unavailable", message: detail, badge: .recovery)
            // A draft validation must not change the saved plan's runtime state or history.
            if requireExistingDestination, let schedule = selectedSchedule,
               schedule.config.source == source, schedule.config.target == target {
                let destinationIndex = schedule.config.destinationTargets.firstIndex {
                    BackupSafety.canonicalPath($0) == BackupSafety.canonicalPath(path)
                }
                syncState = isSource ? .sourceUnavailable : .destinationUnavailable
                backupFailureReason = reason
                nextRunSummary = isSource
                    ? "Source folder is unavailable. Reconnect its drive or choose the folder again to resume."
                    : "\(ElephantoDestinationLabel.title(index: destinationIndex == 0 ? 0 : 1)) is unavailable. Reconnect its drive or choose the folder again to resume."
                let base = logDirectory(for: schedule)
                let affectedLogs = isSource ? base : BackupPaths.destinationLogs(
                    base: base, target: path, isPrimary: destinationIndex == 0
                )
                _ = recordFolderAvailabilityTransition(
                    isAvailable: false,
                    unavailableKind: isSource ? .sourceUnavailable : .destinationUnavailable,
                    recoveredKind: isSource ? .sourceRecovered : .destinationRecovered,
                    unavailableTitle: "\(endpoint) Folder Unavailable", unavailableDetail: detail,
                    recoveredTitle: "\(endpoint) Folder Recovered", recoveredDetail: "",
                    schedule: schedule,
                    logDirectoryOverride: affectedLogs,
                    configOverride: isSource ? schedule.config : schedule.config.configured(forDestination: path))
                activityEvents = ElephantoActivityHistory.loadTimeline(
                    from: ElephantoActivityHistory.file(in: affectedLogs))
            }
            return false
        }
        if let secondaryTarget, !secondaryTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard BackupSafety.canonicalPath(target) != BackupSafety.canonicalPath(secondaryTarget),
                  BackupSafety.pathsAreSafelySeparated(source: source, target: secondaryTarget),
                  BackupSafety.pathsAreSafelySeparated(source: target, target: secondaryTarget) else {
                status = "Backup destinations must be separate, non-nested folders."
                alertMessage = ElephantoAlert(
                    title: "Overlapping Backup Destinations",
                    message: "Choose two different destination folders that do not contain one another or the source.", badge: .warning
                )
                return false
            }
        }
        if enforceScheduleWindow, let stopDate = stop {
            guard stopDate > Date(), stopDate > dailyStartDate else {
                status = "Choose a future stop date after the start date."
                alertMessage = ElephantoAlert(
                    title: "Invalid Daily Sync Stop Date",
                    message: "The optional stop date must be in the future and later than the Daily Sync Start Date.", badge: .warning
                )
                return false
            }
        }
        return true
    }

    /// Passive UI refreshes share a background service read and retain the last
    /// confirmed status while it runs. Schedule mutations use the explicit path.
    func refreshScheduleStatusForPresentation(forceServiceCheck: Bool = false) {
        // The common Check service action must also work while the selected
        // plan is ended, stopped or has a local folder/access blocker.
        if canObserveSharedServiceForPresentation {
            _ = passiveSharedSchedulerStatus(force: forceServiceCheck)
        }
        refreshScheduleStatus(deferServiceCheck: true)
    }

    nonisolated static func serviceCommandConfirmsUnloaded(_ result: (status: Int32, output: String), target: String) -> Bool {
        let label = target.split(separator: "/").last.map(String.init) ?? ""
        return !label.isEmpty && result.status == 113
            && result.output.contains("Could not find service \"" + label + "\"")
    }

    private let passiveServiceStatus = PassiveServiceStatusReader()

    private var canObserveSharedServiceForPresentation: Bool {
        guard !installedSchedules.isEmpty else { return false }
        return backgroundServiceRunningOverride != nil
            || (canMaintainScheduleService && installedSchedules.contains {
                dailyAgentURL(for: $0).deletingLastPathComponent() == BackupPaths.jobs
            })
    }

    /// The scheduler belongs to the app. Only a confirmed absence without a
    /// distinct startup issue is called stopped; unknown status stays uncertain.
    var dashboardBackgroundServiceFailure: BackupFailureReason? {
        guard !installedSchedules.isEmpty, !sharedServiceHandoff.isWaiting,
              sharedBackgroundServiceIssue != nil || passiveServiceStatus.hasCompletedRead,
              sharedBackgroundServiceIssue != nil || passiveServiceStatus.lastKnownValue != true else { return nil }
        if let deadline = sharedServiceStartupDeadline, Date() < deadline { return nil }
        let confirmedStopped = passiveServiceStatus.lastKnownValue == false && sharedBackgroundServiceIssue == nil
        return .backgroundService(sharedBackgroundServiceIssue
            ?? (confirmedStopped ? "Automatic backups are not running." : "Automatic backup status could not be confirmed."),
            title: confirmedStopped ? "Background service stopped" : "Background service needs attention")
    }

    private func passiveSharedSchedulerStatus(force: Bool) -> Bool? {
        let target = sharedServiceTarget, jobs = BackupPaths.jobs
        let override = backgroundServiceRunningOverride
        return passiveServiceStatus.read(force: force, loader: {
            if let override { return override() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["print", target]
            let result = Self.readCommandResult(process, startProcess: AppInstanceLifetime.runOwnedProcess)
            guard result.status == 0 else {
                return Self.serviceCommandConfirmsUnloaded(result, target: target) ? false : nil
            }
            return SharedSchedulerLaunch.isRunning(result.output)
                && SharedSchedulerLaunch.holdsManagerLock(in: jobs)
        }, onUpdate: { [weak self] in
            guard let self else { return }
            if self.passiveServiceStatus.lastKnownValue == true, !self.sharedServiceHandoff.isWaiting {
                self.sharedBackgroundServiceIssue = nil
                self.sharedServiceStartupDeadline = nil
            }
            self.refreshScheduleStatusForPresentation()
        })
    }

    /// Rebuilds installed, next-run, and last-run summaries from authoritative disk state.
    func refreshScheduleStatus(checkFolderAccess: Bool = false, folderAvailability: [String: Bool] = [:],
                               deferServiceCheck: Bool = false, forceServiceCheck: Bool = false) {
        refreshGlobalBackupControl()
        defer {
            if allBackupsPaused || globalBackupControlIssue != nil {
                nextRunSummary = globalBackupControlIssue == nil ? "Elephanto paused in Settings" : "Backup pause settings need attention"
                scheduledNextRunSummary = nextRunSummary
                pauseSummary = globalBackupControlIssue ?? "Resume Elephanto in Settings. Each plan keeps its own pause and stop settings."
                // Pause describes current execution. Keep the actual failure
                // reason and destination notices available below that state.
                if selectedSchedule != nil, !selectedScheduleIsStopped { syncState = .paused }
            }
        }
        invalidateDestinationHistoryCache()
        // Retrying registration mutates schedule files and may wait for launchd.
        // Keep that work in the explicit startup/save/recovery path.
        if !deferServiceCheck, !sharedServiceHandoff.isWaiting, sharedMigrationPending, sharedSchedulerIsRunning {
            sharedMigrationPending = false
            repairInstalledAgentsIfNeeded(installedSchedules)
        }
        pauseSummary = nil
        folderAccessMessage = nil
        folderAccessEndpoint = nil
        folderAccessPath = nil
        var historicalSourceAccessThrough: Date?
        var observedSourceAccessDenial = false
        var unscopedDestinationHold = false
        backupFailureReason = nil
        backupFailureDestinationTarget = nil
        hasFailedBackupDestination = false
        guard let schedule = selectedSchedule else {
            automaticArchivalScheduleInstalled = false
            scheduleSummary = "No schedule installed"
            nextRunSummary = "Install a schedule to see the next run"
            scheduledNextRunSummary = nextRunSummary
            lastRunSummary = "No completed backup recorded"
            latestCompletedRun = nil
            completedRuns = []
            activityEvents = []
            lastDailyRunSummary = "No run recorded"
            lastArchiveRunSummary = "No run recorded"
            selectedScheduleRuntimeControl = .active
            syncState = .notScheduled
            refreshArchiveSizeSummaries(target: "")
            return
        }

        let selectedConfig = schedule.config
        let now = currentDateProvider()
        let scheduleHasEnded = selectedConfig.dailyStopDate.map { now >= $0 } ?? false
        let storedRuntimeControl = loadRuntimeControl(for: schedule)
        let runtimeControl = storedRuntimeControl.normalized(at: now)
        if runtimeControl != storedRuntimeControl {
            if updateRuntimeControls(for: schedule, change: { $0 = $0.normalized(at: now) }) != nil,
               !scheduleHasEnded,
               storedRuntimeControl.isPaused,
               storedRuntimeControl.pausedUntil.map({ $0 <= now }) == true {
                let modeName = "Elephanto \(selectedConfig.resolvedSyncMode.title)"
                _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
                    ElephantoActivityEvent(
                        date: now, kind: .scheduleAutoResumed,
                        title: "\(modeName) Resumed",
                        detail: "The timed pause ended and \(modeName) resumed."
                    ),
                    to: ElephantoActivityHistory.file(in: logDirectory(for: schedule)),
                    relatedKinds: [.schedulePaused, .scheduleResumed,
                                   .scheduleAutoResumed, .scheduleStopped]
                ) { $0 != .scheduleAutoResumed && $0 != .scheduleResumed }
            }
        }
        selectedScheduleRuntimeControl = runtimeControl
        let dailyAgent = dailyAgentURL(for: schedule)
        let refreshAgent = refreshAgentURL(for: schedule)
        let logs = logDirectory(for: schedule)
        let dailyInstalled = FileManager.default.fileExists(atPath: dailyAgent.path)
        let refreshInstalled = selectedConfig.isArchiveOnly ? dailyInstalled : FileManager.default.fileExists(atPath: refreshAgent.path)
        let previousAutomaticArchivalScheduleInstalled = automaticArchivalScheduleInstalled
        automaticArchivalScheduleInstalled = selectedConfig.archivesEnabled && dailyInstalled && refreshInstalled && !scheduleHasEnded
        if previousAutomaticArchivalScheduleInstalled != automaticArchivalScheduleInstalled {
            // Preserve a hold during routine refreshes, but never retain retry
            // advice from an earlier installed/removed scheduler state.
            cachedArchivalReadiness.removeAll()
        }
        let dailyStart = selectedConfig.dailyStartDate
            ?? time(hour: selectedConfig.dailyHour, minute: selectedConfig.dailyMinute)
        let dailyStop = selectedConfig.dailyStopDate
        let frequency = selectedConfig.archiveFrequency ?? "weekly"
        let scheduleEnded = scheduleHasEnded
        scheduleSummary = Self.scheduleInstallationSummary(
            dailyInstalled: dailyInstalled,
            refreshInstalled: refreshInstalled,
            frequency: frequency,
            scheduleEnded: scheduleEnded,
            syncMode: selectedConfig.resolvedSyncMode
        )
        if dailyInstalled, scheduleEnded {
            nextRunSummary = "Daily Sync Stop Date reached"
        } else if runtimeControl.isPaused {
            if let pausedUntil = runtimeControl.pausedUntil {
                let upcoming = Self.upcomingScheduledRuns(
                    after: pausedUntil,
                    config: selectedConfig,
                    dailyStart: dailyStart,
                    dailyStop: dailyStop,
                    dailyInstalled: dailyInstalled,
                    refreshInstalled: refreshInstalled,
                    calendar: calendar
                )
                let pauseStatus = Self.timedPauseStatus(
                    currentDate: now,
                    pausedUntil: pausedUntil,
                    firstRunAfterPause: upcoming.first,
                    refreshInstalled: refreshInstalled,
                    frequency: frequency,
                    syncMode: selectedConfig.resolvedSyncMode,
                    hourFormat: UserDefaults.standard.string(forKey: "hourFormat") ?? "24",
                    calendar: calendar
                )
                pauseSummary = pauseStatus.pauseSummary
                nextRunSummary = pauseStatus.nextRunSummary
            } else {
                let refreshName = frequency.lowercased() == "monthly" ? "Monthly Archival" : frequency.lowercased() == "days" ? "Days Archival" : "Weekly Archival"
                let primaryName = "Elephanto \(selectedConfig.resolvedSyncMode.title)"
                let pausedRuns = selectedConfig.isArchiveOnly ? primaryName : refreshInstalled
                    ? "\(primaryName) and \(refreshName)"
                    : primaryName
                pauseSummary = "\(pausedRuns) will be skipped until you resume the schedule."
                nextRunSummary = "Resume the schedule to calculate the next run"
            }
        } else if dailyInstalled {
            if selectedConfig.resolvedSyncMode == .live {
                let archivalFrequency = frequency.lowercased() == "monthly" ? "monthly" : frequency.lowercased() == "days" ? "days-cycle" : "weekly"
                nextRunSummary = runtimeControl.skipNextRun && refreshInstalled
                    ? "Watching for source changes; next \(archivalFrequency) archive will be skipped"
                    : "Watching for source changes"
            } else {
            let upcoming = Self.upcomingScheduledRuns(
                after: now,
                config: selectedConfig,
                dailyStart: dailyStart,
                dailyStop: dailyStop,
                dailyInstalled: dailyInstalled,
                refreshInstalled: refreshInstalled,
                calendar: calendar
            )
            if let next = upcoming.first {
                let nextDescription = "\(next.1): \(BackupTimeDisplay.dateTime(next.0, format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"))"
                nextRunSummary = runtimeControl.skipNextRun
                    ? "Will skip \(nextDescription)"
                    : nextDescription
            } else {
                nextRunSummary = "No runs remaining before the Daily Sync Stop Date"
            }
            }
        } else {
            nextRunSummary = "Install a schedule to see the next run"
        }

        scheduledNextRunSummary = nextRunSummary

        // Only completion records count; a skipped job also writes stdout but is not a backup.
        let candidates = Self.completedBackupRuns(in: logs)
        completedRuns = candidates
        activityEvents = ElephantoActivityHistory.loadTimeline(
            from: ElephantoActivityHistory.file(in: logs)
        )
        // Primary success must not hide a Retry for a failed secondary. Resolve
        // small diagnostic files here, rather than reading disk in a view body.
        var secondaryFailure: (target: String, reason: BackupFailureReason)?
        latestCompletedRun = candidates.max(by: { $0.date < $1.date })
        if let latestCompletedRun {
            lastRunSummary = "\(latestCompletedRun.title): \(BackupTimeDisplay.dateTime(latestCompletedRun.date, format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"))"
        } else {
            lastRunSummary = "No completed backup recorded"
        }
        let primaryLogName = Self.primaryAgentMode(for: selectedConfig.resolvedSyncMode) + ".log"
        let currentBackupDate = [completedBackupDate(name: primaryLogName, logDirectory: logs),
                                 completedBackupDate(name: "manual.log", logDirectory: logs)]
            .compactMap { $0 }.max()
        if let dailyDate = currentBackupDate {
            lastDailyRunSummary = BackupTimeDisplay.dateTime(
                dailyDate,
                format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"
            )
        } else {
            lastDailyRunSummary = "No run recorded"
        }
        if !(selectedConfig.archivesEnabled) {
            lastArchiveRunSummary = "Not Enabled"
        } else if let archiveDate = selectedConfig.isArchiveOnly
            ? candidates.filter({ $0.title.contains("Archive") }).map(\.date).max()
            : completedBackupDate(name: "refresh.log", logDirectory: logs) {
            lastArchiveRunSummary = BackupTimeDisplay.dateTime(
                archiveDate,
                format: UserDefaults.standard.string(forKey: "hourFormat") ?? "24"
            )
        } else {
            lastArchiveRunSummary = "No run recorded"
        }
        refreshArchiveSizeSummaries(target: selectedConfig.target)

        if let runtimeControlIssue, !scheduleEnded {
            syncState = .failed
            backupFailureReason = .scheduleControls(runtimeControlIssue)
            scheduleSummary = "Schedule controls need attention"
            nextRunSummary = runtimeControlIssue
            scheduledNextRunSummary = nextRunSummary
            pauseSummary = nil
            return
        }

        // Derive health from the active schedule plus the newest success or non-empty error log.
        guard dailyInstalled else {
            syncState = .notScheduled
            return
        }
        guard !scheduleEnded else {
            let boundaryKinds: Set<ElephantoActivityEvent.Kind> = [
                .scheduleAutoStopped, .scheduleReactivated, .scheduleModified, .scheduleCreated
            ]
            let modeName = "Elephanto \(selectedConfig.resolvedSyncMode.title)"
            let recorded = (try? ElephantoActivityHistory.appendIfLatestRelatedKind(
                ElephantoActivityEvent(
                    date: now, kind: .scheduleAutoStopped,
                    title: "\(modeName) Stop Date Reached",
                    detail: "\(modeName) stopped automatically because its configured stop date was reached."
                ),
                to: ElephantoActivityHistory.file(in: logs),
                relatedKinds: boundaryKinds
            ) { $0 != .scheduleAutoStopped }) ?? false
            if recorded {
                activityEvents = ElephantoActivityHistory.loadTimeline(
                    from: ElephantoActivityHistory.file(in: logs)
                )
            }
            syncState = .stopped
            return
        }
        folderAccessMessage = nil
        folderAccessEndpoint = nil
        folderAccessPath = nil
        let accessLog = ElephantoActivityHistory.file(in: logs)
        // Do not let a persisted permission hold hide a currently unmounted drive.
        // Keep the hold on disk so reconnecting still requires genuine recovery.
        var unavailableFolder: (FolderAccess.Endpoint, BackupFailureReason)?
        let offlineChecks: [(String, FolderAccess.Endpoint, URL, BackupConfig)] =
            [(selectedConfig.source, .source, logs, selectedConfig)]
            + selectedConfig.destinationTargets.enumerated().map { index, target in
                (target, .destination, BackupPaths.destinationLogs(base: logs, target: target, isPrimary: index == 0),
                 index == 0 ? selectedConfig : selectedConfig.configured(forDestination: target))
            }
        for (path, endpoint, laneLogs, laneConfig) in offlineChecks {
            if let offline = BackupFailureReason.unavailableVolume(path: path, endpoint: endpoint) {
                // This is an observed current condition, not the time the disk
                // disconnected. Use the same durable transition writer as the
                // ordinary missing-folder path before returning for an offline
                // volume; repeated polls/relaunches must not lose or duplicate it.
                let source = endpoint == .source
                let recorded = recordFolderAvailabilityTransition(isAvailable: false,
                    unavailableKind: source ? .sourceUnavailable : .destinationUnavailable,
                    recoveredKind: source ? .sourceRecovered : .destinationRecovered,
                    unavailableTitle: source ? "Source Folder Unavailable" : "Destination Folder Unavailable",
                    unavailableDetail: offline.message + "\nFolder: " + path,
                    recoveredTitle: source ? "Source Folder Recovered" : "Destination Folder Recovered",
                    recoveredDetail: "", schedule: schedule,
                    logDirectoryOverride: laneLogs, configOverride: laneConfig)
                if recorded, selectedConfig.notificationsEnabled ?? true { notificationPoster(offline.message) }
                if unavailableFolder == nil { unavailableFolder = (endpoint, offline) }
            }
        }
        if let (endpoint, offline) = unavailableFolder {
            syncState = endpoint == .source ? .sourceUnavailable : .destinationUnavailable
            backupFailureReason = offline
            if endpoint == .destination { backupFailureDestinationTarget = offline.path }
            scheduleSummary = offline.title
            nextRunSummary = offline.recovery
            scheduledNextRunSummary = nextRunSummary
            activityEvents = ElephantoActivityHistory.loadTimeline(from: accessLog)
            return
        }
        // Passive launch/activation/timer refreshes read permission incidents from
        // worker history. Enumerating protected folders here can trigger a TCC prompt.
        // Only an explicit Check Again action requests a foreground access probe.
        if checkFolderAccess && runtimeControl.permissionDeniedSequence != runtimeControl.permissionRetrySequence {
            for (path, endpoint) in [(selectedConfig.source, FolderAccess.Endpoint.source), (selectedConfig.target, .destination)] {
                if let denial = folderAccessProbe(path, endpoint) {
                    observedSourceAccessDenial = endpoint == .source
                    _ = updateRuntimeControls(for: schedule, primaryOnly: endpoint == .destination) {
                        $0.permissionDeniedSequence = $0.permissionRetrySequence
                    }
                    if (try? FolderAccess.record(denial, restored: false, at: accessLog, date: now)) == true,
                       selectedConfig.notificationsEnabled ?? true { notificationPoster(denial.title + ". " + denial.detail) }
                    folderAccessTitle = denial.title
                    folderAccessMessage = denial.detail
                    folderAccessEndpoint = endpoint
                    folderAccessPath = denial.path
                    backupFailureDestinationTarget = endpoint == .destination ? path : nil
                    break
                }
            }
            if folderAccessMessage == nil && runtimeControl.permissionDeniedSequence != nil {
                _ = updateRuntimeControls(for: schedule, primaryOnly: true) {
                    $0.permissionDeniedSequence = nil
                }
            }
        }
        if folderAccessMessage == nil, let event = FolderAccess.outstanding(in: ElephantoActivityHistory.load(from: accessLog)) {
            folderAccessTitle = event.title
            folderAccessMessage = event.detail
            folderAccessEndpoint = event.kind == .sourceAccessDenied ? .source : .destination
            folderAccessPath = Self.recordedAccessPath(event, at: accessLog)
                ?? (event.kind == .sourceAccessDenied
                    && FolderAccess.isSourceRootDiagnostic(event.detail, source: selectedConfig.source)
                    ? selectedConfig.source : nil)
        }
        if let hold = protectedFolderAccessHold(for: selectedConfig) {
            folderAccessTitle = hold.title
            folderAccessMessage = hold.detail
            let holdsSource = hold.contains(selectedConfig.source)
            folderAccessEndpoint = holdsSource ? .source : .destination
            folderAccessPath = holdsSource ? selectedConfig.source : hold.path
            backupFailureDestinationTarget = nil
            let targets = selectedConfig.destinationTargets.filter(hold.contains)
            // Holds intentionally cover the protected scope across plans. Even
            // an incident on a peer path has one safe owner when only one
            // current destination is covered and the source is not covered.
            if !holdsSource, targets.count == 1, let target = targets.first {
                backupFailureDestinationTarget = target
            }
            unscopedDestinationHold = !holdsSource && backupFailureDestinationTarget == nil
        }
        if folderAccessMessage != nil {
            syncState = .accessRequired
            let diagnostic = BackupFailureReason.diagnostic(folderAccessMessage ?? "macOS denied folder access",
                source: selectedConfig.source, target: backupFailureDestinationTarget ?? selectedConfig.target)
            if diagnostic.kind == .permission, backupFailureDestinationTarget != nil || unscopedDestinationHold {
                backupFailureReason = .init(kind: diagnostic.kind, title: diagnostic.title,
                    detail: diagnostic.detail, recovery: diagnostic.recovery,
                    path: unscopedDestinationHold ? nil : backupFailureDestinationTarget, operation: diagnostic.operation)
            } else if folderAccessEndpoint == .source, let path = folderAccessPath,
                      BackupPaths.destinationIdentity(path) == BackupPaths.destinationIdentity(selectedConfig.source) {
                backupFailureReason = Self.sourceAccessReason(path: path, title: folderAccessTitle,
                    message: folderAccessMessage ?? diagnostic.detail)
            } else { backupFailureReason = diagnostic }
            if folderAccessEndpoint == .source, !observedSourceAccessDenial, globalBackupControlIssue == nil,
               let retained = try? ProtectedFolderAccessStore.readRecorded(at: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL)) {
                let urls = runtimeControlURLs(for: schedule)
                let payloads = (try? RuntimeControlStore.readAll(from: urls)) ?? []
                let controls = payloads.map { $0.flatMap { try? JSONDecoder().decode(ScheduleRuntimeControl.self, from: $0) } }
                historicalSourceAccessThrough = FolderAccess.sourceRetryHistoricalDate(source: selectedConfig.source,
                    denial: FolderAccess.outstanding(in: ElephantoActivityHistory.load(from: accessLog)),
                    controls: Array(zip(urls, controls)), recordedHolds: retained, activeHolds: protectedFolderAccessHolds)
                if historicalSourceAccessThrough != nil {
                    // Retain the incident and worker gate. It is no longer a
                    // current permission notice after an exact newer retry.
                    folderAccessMessage = nil
                    folderAccessEndpoint = nil
                    folderAccessPath = nil
                    backupFailureReason = nil
                }
            }
            if historicalSourceAccessThrough == nil {
                scheduleSummary = folderAccessTitle
                nextRunSummary = FolderAccess.waitingForAccessSummary
                activityEvents = ElephantoActivityHistory.loadTimeline(from: accessLog)
                return
            }
        }
        for destination in selectedConfig.destinationTargets.dropFirst() {
            let directory = BackupPaths.destinationLogs(base: logDirectory(for: schedule), target: destination, isPrimary: false)
            let events = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: directory))
            if let reason = Self.recordedFailureReason(config: selectedConfig.configured(forDestination: destination),
                                                      logs: directory, events: events, automaticArchiveKeyIDs: automaticArchiveKeyIDs,
                                                      historicalSourceAccessThrough: historicalSourceAccessThrough) {
                if secondaryFailure == nil { secondaryFailure = (destination, reason) }
                if reason.operation != .archive && ![.permission, .missingFolder, .unavailableVolume, .backgroundService, .backupInProgress].contains(reason.kind) {
                    hasFailedBackupDestination = true
                }
            }
        }
        // Keep the access-recovery actions visible even when startup also failed.
        // A successful manual run must not imply that automatic runs are working.
        if (canMaintainScheduleService && dailyAgent.deletingLastPathComponent() == BackupPaths.jobs)
            || backgroundServiceRunningOverride != nil {
            if sharedServiceHandoff.isWaiting {
                syncState = .backgroundStarting
                scheduleSummary = "Updating background service…"
                nextRunSummary = "Waiting for the previous service to stop. Startup will continue automatically."
                scheduledNextRunSummary = nextRunSummary
                return
            }
            let observed = deferServiceCheck ? passiveSharedSchedulerStatus(force: forceServiceCheck)
                : (backgroundServiceRunningOverride?() ?? sharedSchedulerIsRunning)
            guard let serviceRunning = observed else {
                let completed = passiveServiceStatus.hasCompletedRead
                syncState = completed ? .backgroundUnavailable : .backgroundStarting
                scheduleSummary = completed ? "Background service status is unavailable" : "Checking background service…"
                nextRunSummary = completed
                    ? "Automatic backup status could not be confirmed. Check the service again or reopen Elephanto."
                    : "Checking whether automatic backups are available."
                scheduledNextRunSummary = nextRunSummary
                return
            }
            if !deferServiceCheck { passiveServiceStatus.record(serviceRunning) }
            if serviceRunning {
                sharedServiceStartupDeadline = nil
                sharedBackgroundServiceIssue = nil
            }
            if !serviceRunning {
                if backgroundServiceRunningOverride == nil,
                   let deadline = sharedServiceStartupDeadline, Date() < deadline {
                    syncState = .backgroundStarting
                    scheduleSummary = "Starting background service…"
                    nextRunSummary = "Waiting for macOS to finish starting the scheduler."
                    scheduledNextRunSummary = nextRunSummary
                    return
                }
                syncState = .backgroundUnavailable
                scheduleSummary = "Background service is not running"
                nextRunSummary = sharedBackgroundServiceIssue
                    ?? "Automatic backups are not running."
                scheduledNextRunSummary = nextRunSummary
                backupFailureReason = .backgroundService(nextRunSummary)
                return
            }
        }
        var sourceIsDirectory: ObjCBool = false
        let sourceIsAvailable = folderAvailability[selectedConfig.source] ?? (FileManager.default.fileExists(
            atPath: selectedConfig.source,
            isDirectory: &sourceIsDirectory
        ) && sourceIsDirectory.boolValue)
        var targetIsDirectory: ObjCBool = false
        let destinationIsAvailable = folderAvailability[selectedConfig.target] ?? (FileManager.default.fileExists(
            atPath: selectedConfig.target,
            isDirectory: &targetIsDirectory
        ) && targetIsDirectory.boolValue)
        let modeName = "Elephanto \(selectedConfig.resolvedSyncMode.title)"
        let sourceTransitionRecorded = recordFolderAvailabilityTransition(
            isAvailable: sourceIsAvailable,
            unavailableKind: .sourceUnavailable,
            recoveredKind: .sourceRecovered,
            unavailableTitle: "Source Folder Unavailable",
            unavailableDetail: BackupFailureReason.missingFolder(path: selectedConfig.source, endpoint: .source).message
                + "\nFolder: " + selectedConfig.source,
            recoveredTitle: "Source Folder Recovered",
            recoveredDetail: "The saved source folder became available again. \(modeName) can continue.",
            schedule: schedule
        )
        let destinationTransitionRecorded = recordFolderAvailabilityTransition(
            isAvailable: destinationIsAvailable,
            unavailableKind: .destinationUnavailable,
            recoveredKind: .destinationRecovered,
            unavailableTitle: "Destination Folder Unavailable",
            unavailableDetail: BackupFailureReason.missingFolder(path: selectedConfig.target, endpoint: .destination).message
                + "\nFolder: " + selectedConfig.target,
            recoveredTitle: "Destination Folder Recovered",
            recoveredDetail: "The saved destination folder became available again. \(modeName) can continue.",
            schedule: schedule
        )
        if sourceTransitionRecorded || destinationTransitionRecorded {
            activityEvents = ElephantoActivityHistory.loadTimeline(
                from: ElephantoActivityHistory.file(in: logs)
            )
        }
        if selectedConfig.notificationsEnabled ?? true {
            if sourceTransitionRecorded {
                notificationPoster(sourceIsAvailable
                    ? "The source folder is available again. \(modeName) can continue."
                    : BackupFailureReason.missingFolder(path: selectedConfig.source, endpoint: .source).message)
            }
            if destinationTransitionRecorded {
                notificationPoster(destinationIsAvailable
                    ? "The destination folder is available again. \(modeName) can continue."
                    : BackupFailureReason.missingFolder(path: selectedConfig.target, endpoint: .destination).message)
            }
        }
        guard sourceIsAvailable else {
            syncState = .sourceUnavailable
            backupFailureReason = .missingFolder(path: selectedConfig.source, endpoint: .source)
            nextRunSummary = "Waiting for the source folder. Restore or reconnect it, then check the folders again."
            return
        }
        guard destinationIsAvailable else {
            syncState = .destinationUnavailable
            backupFailureReason = .missingFolder(path: selectedConfig.target, endpoint: .destination)
            nextRunSummary = destinationAvailabilitySummary ?? "Destination is unavailable. Reconnect its drive or choose the folder again to resume."
            return
        }
        guard !runtimeControl.isPaused else {
            syncState = .paused
            return
        }
        // Ignore results older than the currently installed plan.
        let installationDate = (try? dailyAgent.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        // Worker completion messages have second precision.
        let installedAt = Date(timeIntervalSince1970: floor(installationDate.timeIntervalSince1970))
        // Activity timestamps retain subsecond precision, so a quick successful
        // retry can supersede an error written within the same wall-clock second.
        let successfulActivityDates = ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: logs))
            .filter { [.sourceRecovered, .destinationRecovered,
                       .sourceAccessRestored, .destinationAccessRestored,
                       .manualBackupSucceeded, .dailySyncSucceeded, .backupRefreshSucceeded].contains($0.kind) }.map(\.date)
        let successDates = (candidates.map(\.date) + successfulActivityDates)
            .filter { $0 >= installedAt }
        let newestSuccess = successDates.max()
        let primaryReason = Self.recordedFailureReason(config: selectedConfig, logs: logs,
            events: ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: logs)),
            since: installedAt, automaticArchiveKeyIDs: automaticArchiveKeyIDs, includeTransientAttempts: false,
            historicalSourceAccessThrough: historicalSourceAccessThrough)
        if let reason = primaryReason ?? secondaryFailure?.reason {
            // A failed secondary retains its own recovery without relabeling
            // the primary's successful operation as failed.
            syncState = primaryReason?.kind == .backupInProgress ? .recovering
                : primaryReason != nil ? .failed : newestSuccess != nil ? .active : .scheduled
            backupFailureReason = reason
            backupFailureDestinationTarget = primaryReason == nil ? secondaryFailure?.target : selectedConfig.target
        } else if newestSuccess != nil {
            syncState = .active
        } else {
            syncState = .scheduled
        }
    }

    /// Separate destination, cause, path and next step in long recovery alerts.
    nonisolated static func manualFailureDetail(label: String, reason: BackupFailureReason) -> String {
        label + "\n" + reason.title + "\n\n" + reason.detail
            + (reason.path.map { "\n\nAffected folder\n" + $0 } ?? "")
            + "\n\nNext step\n" + reason.recovery
    }

    /// Describes the installed jobs without exposing launch-agent terminology in the UI.
    static func scheduleInstallationSummary(dailyInstalled: Bool, refreshInstalled: Bool,
                                            frequency: String, scheduleEnded: Bool,
                                            syncMode: BackupSyncMode = .snapshot) -> String {
        guard dailyInstalled else { return "No schedule installed" }
        guard !scheduleEnded else { return "Schedule stopped" }
        if syncMode == .archiveOnly {
            let cycle = frequency.lowercased() == "monthly" ? "Monthly" : frequency.lowercased() == "days" ? "Days" : "Weekly"
            return "Archive Only · \(cycle) Archival Installed"
        }
        let primary = "Elephanto \(syncMode.title)"
        guard refreshInstalled else { return "\(primary) Installed" }
        let archivalFrequency = frequency.lowercased() == "monthly" ? "Monthly" : frequency.lowercased() == "days" ? "Days" : "Weekly"
        return "\(primary) and \(archivalFrequency) Archival Installed"
    }

    /// Both automatic jobs share the same inclusive start and exclusive stop boundary.
    static func nextScheduledDate(after now: Date, start: Date, stop: Date?,
                                  matching components: DateComponents, calendar: Calendar) -> Date? {
        let reference = max(now, start.addingTimeInterval(-1))
        let next: Date?
        if let day = components.day {
            next = ManagedScheduleJob.nextMonthlyRun(after: reference, day: day,
                hour: components.hour ?? 0, minute: components.minute ?? 0, calendar: calendar)
        } else {
            next = calendar.nextDate(after: reference, matching: components, matchingPolicy: .nextTime)
        }
        guard let next, next >= start, stop.map({ next < $0 }) ?? true else { return nil }
        return next
    }

    /// Returns installed automatic jobs in execution order from the supplied reference date.
    /// A timed pause uses its end date here so the UI never advertises a run during the pause.
    static func upcomingScheduledRuns(
        after referenceDate: Date,
        config: BackupConfig,
        dailyStart: Date,
        dailyStop: Date?,
        dailyInstalled: Bool,
        refreshInstalled: Bool,
        calendar: Calendar
    ) -> [(Date, String)] {
        guard dailyInstalled else { return [] }
        var upcoming: [(Date, String)] = []
        if config.resolvedSyncMode == .snapshot, let nextDaily = nextScheduledDate(
            after: referenceDate,
            start: dailyStart,
            stop: dailyStop,
            matching: DateComponents(hour: config.dailyHour, minute: config.dailyMinute),
            calendar: calendar
        ) {
            upcoming.append((nextDaily, "Elephanto Snapshot"))
        }
        if refreshInstalled || config.isArchiveOnly {
            if config.archiveFrequency == "days" {
                let interval = ManagedScheduleJob.archivalCalendarInterval(for: config, calendar: calendar)
                if let next = ManagedScheduleJob.nextIntervalRun(after: max(referenceDate, dailyStart.addingTimeInterval(-1)),
                    interval: interval, calendar: calendar), next >= dailyStart, dailyStop.map({ next < $0 }) ?? true {
                    upcoming.append((next, "Archival"))
                }
                return upcoming.sorted { $0.0 < $1.0 }
            }
            var components = DateComponents(hour: config.weeklyHour, minute: config.weeklyMinute)
            if (config.archiveFrequency ?? "weekly") == "monthly" {
                components.day = config.monthlyDay ?? 1
            } else {
                components.weekday = config.weeklyWeekday
            }
            if let nextRefresh = nextScheduledDate(
                after: referenceDate,
                start: dailyStart,
                stop: dailyStop,
                matching: components,
                calendar: calendar
            ) {
                upcoming.append((nextRefresh, "Archival"))
            }
        }
        return upcoming.sorted { $0.0 < $1.0 }
    }

    struct TimedPauseStatus: Equatable {
        let pauseSummary: String
        let nextRunSummary: String
    }

    /// Keeps the paused period and the first resumed run as separate display values.
    static func timedPauseStatus(
        currentDate: Date,
        pausedUntil: Date,
        firstRunAfterPause: (Date, String)?,
        refreshInstalled: Bool,
        frequency: String,
        syncMode: BackupSyncMode = .snapshot,
        hourFormat: String,
        calendar: Calendar
    ) -> TimedPauseStatus {
        let currentDay = calendar.startOfDay(for: currentDate)
        let pauseEndDay = calendar.startOfDay(for: pausedUntil)
        let pauseDays = max(
            1,
            calendar.dateComponents([.day], from: currentDay, to: pauseEndDay).day ?? 1
        )
        let primaryName = "Elephanto \(syncMode.title)"
        let refreshName = frequency.lowercased() == "monthly" ? "Monthly Archival" : frequency.lowercased() == "days" ? "Days Archival" : "Weekly Archival"
        let skippedRuns = syncMode == .archiveOnly ? primaryName : refreshInstalled
            ? "\(primaryName) and \(refreshName)"
            : primaryName
        let pauseEnd = BackupTimeDisplay.dateTime(pausedUntil, format: hourFormat)
        let duration = "\(pauseDays) day\(pauseDays == 1 ? "" : "s")"

        let pauseSummary = "\(skippedRuns) will be skipped for \(duration), until \(pauseEnd)"

        guard let firstRunAfterPause else {
            return TimedPauseStatus(
                pauseSummary: pauseSummary,
                nextRunSummary: "No runs remain after the pause"
            )
        }
        let nextRunName = firstRunAfterPause.1 == "Archival"
            ? refreshName
            : primaryName
        let nextRun = BackupTimeDisplay.dateTime(firstRunAfterPause.0, format: hourFormat)
        return TimedPauseStatus(
            pauseSummary: pauseSummary,
            nextRunSummary: "\(nextRunName): \(nextRun)"
        )
    }

    private func completedBackupDate(name: String, logDirectory: URL) -> Date? {
        guard let text = try? ElephantoDiagnosticLog.text(at: logDirectory.appendingPathComponent(name)) else { return nil }
        return Self.latestCompletionDate(in: text)
    }

    /// Returns every real completed run from the selected plan's worker logs, newest first.
    nonisolated static func completedBackupRuns(in logDirectory: URL) -> [CompletedBackupRun] {
        [
            ("manual.log", "Elephanto Now"),
            ("daily.log", "Elephanto Snapshot"),
            ("live.log", "Elephanto Live"),
            ("archive.log", "Elephanto Archive Only"),
            ("refresh.log", "Archival")
        ].flatMap { name, title -> [CompletedBackupRun] in
            let url = logDirectory.appendingPathComponent(name)
            guard let text = try? ElephantoDiagnosticLog.text(at: url) else { return [] }
            return text.split(separator: "\n").flatMap { rawLine -> [CompletedBackupRun] in
                let line = String(rawLine)
                let runTitle: String
                if line.hasPrefix("Elephanto Archive Only archival completed at ") {
                    runTitle = "Elephanto Archive Only"
                } else if line.hasPrefix("Elephanto Live archival completed at ") {
                    runTitle = "Elephanto Live Archival"
                } else if line.hasPrefix("Elephanto Snapshot archival completed at ") {
                    runTitle = "Elephanto Snapshot Archival"
                } else {
                    runTitle = title
                }
                return completionDates(in: line).map { CompletedBackupRun(title: runTitle, date: $0) }
            }
        }
        .sorted { $0.date > $1.date }
    }

    /// Persists successful manual runs so History survives navigation and app restarts.
    nonisolated static func recordManualBackupCompletion(in logDirectory: URL, at date: Date) throws {
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        formatter.isLenient = false
        let line = "Manual backup completed at \(formatter.string(from: date)).\n"
        let log = logDirectory.appendingPathComponent("manual.log")
        try ElephantoDiagnosticLog.prepend(line, to: log, at: date)
    }

    /// Parse the worker's timestamp, never the log's modification time (which skips change).
    nonisolated static func latestCompletionDate(in text: String) -> Date? {
        completionDates(in: text).max()
    }

    /// Parses every successful completion so History does not collapse repeated runs.
    nonisolated static func completionDates(in text: String) -> [Date] {
        let prefixes = [
            "Manual backup completed at ",
            "Daily backup completed at ",
            "Live sync completed at ",
            "Elephanto Snapshot completed at ",
            "Elephanto Live completed at ",
            "Elephanto Snapshot archival completed at ",
            "Elephanto Live archival completed at ",
            "Elephanto Archive Only archival completed at ",
            "Weekly refresh completed at ",
            "Monthly refresh completed at "
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        formatter.isLenient = false
        return text.split(separator: "\n").compactMap { line -> Date? in
            guard let prefix = prefixes.first(where: { line.hasPrefix($0) }), line.hasSuffix(".") else { return nil }
            return formatter.date(from: String(line.dropFirst(prefix.count).dropLast()))
        }
    }

    /// A saved plan record, independent of current scheduler availability.
    /// Unsaved drafts never enter this collection; saved History stays readable
    /// if the service or its descriptions need recovery.
    var hasInstalledSchedule: Bool {
        !installedSchedules.isEmpty
    }


    /// Calculates the newest and combined sizes of retained plain and encrypted Elephanto archives.
    private func refreshArchiveSizeSummaries(target: String) {
        guard !target.isEmpty else {
            archiveSummarySelection = nil
            lastBackupArchiveSize = "No archive recorded"
            totalBackupArchiveSize = "0 bytes"
            retainedArchiveCount = 0
            return
        }
        let request = ArchiveSummaryRequest(target: target, lineage: selectedSchedule?.config.archiveDestinations?[target])
        if archiveSummarySelection != request {
            archiveSummarySelection = request
            lastBackupArchiveSize = "Measuring…"
            totalBackupArchiveSize = "Measuring…"
            retainedArchiveCount = 0
        }
        // A slow or disconnected volume must not block plan selection. Reuse
        // an in-flight read, and never publish another destination's result.
        guard archiveSummaryReads[target]?.request != request else { return }
        let token = UUID()
        archiveSummaryReads[target] = (request, token)
        let load = archiveSizeSummaryLoader
        Task.detached(priority: .utility) { [weak self] in
            let summary = load(target, request.lineage)
            await self?.applyArchiveSizeSummary(summary, request: request, token: token)
        }
    }

    private func applyArchiveSizeSummary(_ summary: ArchiveSizeSummary, request: ArchiveSummaryRequest, token: UUID) {
        guard archiveSummaryReads[request.target]?.token == token else { return }
        archiveSummaryReads[request.target] = nil
        guard archiveSummarySelection == request else { return }
        lastBackupArchiveSize = summary.newestSize
        totalBackupArchiveSize = summary.totalSize
        retainedArchiveCount = summary.count
    }

    /// Reads archive metrics independently for each destination in a rotating plan.
    nonisolated static func archiveSizeSummary(target: String, lineage: BackupArchiveLineage? = nil) ->
        (count: Int, totalSize: String, newestSize: String, newestIsProtected: Bool?, newestPath: String?) {
        guard !target.isEmpty else { return (0, "0 bytes", "No archive recorded", nil, nil) }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey,
                                       .isRegularFileKey, .isSymbolicLinkKey]
        let archives = BackupPaths.archiveDirectories(target: target, lineage: lineage).flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        }.compactMap { url -> (Date, Int64, Bool, String)? in
            guard ArchiveCrypto.isArchive(url),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate else { return nil }
            return (date, Int64(values.fileSize ?? 0), ArchiveCrypto.isEncrypted(url), url.path)
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let total = archives.reduce(Int64(0)) { $0 + $1.1 }
        let newest = archives.max(by: { $0.0 < $1.0 })
        let newestSize = newest.map { formatter.string(fromByteCount: $0.1) } ?? "No archive recorded"
        return (archives.count, formatter.string(fromByteCount: total), newestSize,
                newest?.2, newest?.3)
    }

    // MARK: Process execution

    /// The controller owns this private manual configuration. An inherited QA or
    /// development lane must not override it when the worker resolves its paths.
    nonisolated static func manualWorkerEnvironment(arguments: [String], globalControlURL: URL,
        inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = inherited
        for key in ["ELEPHANTO_CONFIG_PATH", "ELEPHANTO_LEGACY_CONFIG_PATH", "ELEPHANTO_RUNTIME_CONTROL_PATH",
                    "ELEPHANTO_EXCLUSIONS_PATH", "ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY", "ELEPHANTO_MANUAL_CANCEL_PATH",
                    "ELEPHANTO_TRANSFER_CONFIG_PATH", "ELEPHANTO_GLOBAL_PAUSE_EXIT_CODE", "ELEPHANTO_MANAGED_CHILD"] {
            environment.removeValue(forKey: key)
        }
        let paths = ["--config": "ELEPHANTO_CONFIG_PATH", "--runtime-control": "ELEPHANTO_RUNTIME_CONTROL_PATH",
                     "--exclusions": "ELEPHANTO_EXCLUSIONS_PATH", "--diagnostic-log-directory": "ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY",
                     "--manual-cancel-file": "ELEPHANTO_MANUAL_CANCEL_PATH"]
        for (argument, variable) in paths {
            if let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) {
                environment[variable] = arguments[index + 1]
            }
        }
        environment["ELEPHANTO_GLOBAL_CONTROL_PATH"] = globalControlURL.path
        return environment
    }

    nonisolated static func manualProgressPhase(at url: URL) -> String? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size > 0, info.st_size <= 32 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 33)
        let bufferSize = bytes.count
        let count = read(descriptor, &bytes, bufferSize)
        guard count == Int(info.st_size), count <= 32 else { return nil }
        let value = String(decoding: bytes.prefix(count), as: UTF8.self)
        return ["waiting", "checking", "syncing", "archiving", "refreshing"].contains(value) ? value : nil
    }

    /// Runs the worker synchronously on the caller's background queue and returns its exit code.
    @discardableResult
    nonisolated func run(_ executable: String, _ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.environment = Self.manualWorkerEnvironment(arguments: arguments, globalControlURL: globalBackupControlURL)
        do {
            try AppInstanceLifetime.runOwnedProcess(task)
            if let progressIndex = arguments.firstIndex(of: "--manual-progress-file"),
               arguments.indices.contains(progressIndex + 1),
               let cancelIndex = arguments.firstIndex(of: "--manual-cancel-file"),
               arguments.indices.contains(cancelIndex + 1) {
                let progressURL = URL(fileURLWithPath: arguments[progressIndex + 1])
                let cancellationPath = arguments[cancelIndex + 1]
                defer { try? FileManager.default.removeItem(at: progressURL) }
                var previousPhase: String?
                while task.isRunning {
                    let phase = Self.manualProgressPhase(at: progressURL)
                    if let phase, phase != previousPhase {
                        previousPhase = phase
                        DispatchQueue.main.async {
                            guard self.isWorking, self.manualBackupCancellationURL?.path == cancellationPath,
                                  self.manualBackupProgressURL == progressURL, !self.isCancellingManualBackup else { return }
                            self.manualBackupProgressPhase = phase
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            task.waitUntilExit()
            return BackupProcessExitStatus.normalized(task)
        } catch {
            let cancellationRequested = arguments.firstIndex(of: "--manual-cancel-file").map { index in
                arguments.indices.contains(index + 1) && FileManager.default.fileExists(atPath: arguments[index + 1])
            } ?? false
            if (error as? POSIXError)?.code == .ECANCELED || cancellationRequested
                || !GlobalBackupControlStore.permitsBackupWork(at: globalBackupControlURL) { return 130 }
            if let index = arguments.firstIndex(of: "--diagnostic-log-directory"), arguments.indices.contains(index + 1) {
                let logs = URL(fileURLWithPath: arguments[index + 1])
                let log = logs.appendingPathComponent("manual-error.log")
                try? ElephantoDiagnosticLog.prepend("Could not start ElephantoWorker: \(error.localizedDescription)", to: log)
                // Only this pre-worker launch exception belongs to the controller.
                // A launched worker owns its error rows, including nonzero exits.
                if let configIndex = arguments.firstIndex(of: "--config"), arguments.indices.contains(configIndex + 1),
                   let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[configIndex + 1])),
                   let config = try? JSONDecoder().decode(BackupConfig.self, from: data) {
                    let archiveRun = config.isArchiveOnly || arguments.contains("--refresh")
                        || arguments.contains("--weekly") || arguments.contains("--archive")
                    try? SyncHistoryStore.recordRun(in: logs,
                        planName: URL(fileURLWithPath: config.source).lastPathComponent,
                        mode: archiveRun ? .archive : config.isLive ? .live : .snapshot,
                        destination: config.target, status: .failed,
                        summary: "The backup worker could not start. " + error.localizedDescription)
                }
            }
            return 1
        }
    }

    /// Legacy retirement uses the same drained, bounded command reader.
    private nonisolated func runQuietly(_ executable: String, _ arguments: [String]) -> (status: Int32, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let result = Self.readCommandResult(process, startProcess: AppInstanceLifetime.runOwnedProcess)
        return (result.status, result.output)
    }
}


/// An explicit startup handoff owns one cancellable wait. Dropped controllers
/// and superseded waits cannot perform a late registration.
@MainActor
final class SharedServiceHandoff {
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private(set) var isWaiting = false

    deinit { task?.cancel() }

    func start(wait: @escaping @Sendable () -> Bool,
               completion: @escaping @MainActor (Bool) -> Void) {
        generation &+= 1
        let token = generation
        task?.cancel()
        isWaiting = true
        let work = Task.detached(priority: .utility) { wait() }
        task = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.task = nil
            self.isWaiting = false
            completion(result)
        }
    }
}

/// One in-flight read per controller; no UI event-loop pumping or duplicate
/// launchctl processes when activation, mount and timer notifications overlap.
@MainActor
final class PassiveServiceStatusReader {
    private var value: Bool?
    var lastKnownValue: Bool? { value }
    private(set) var hasCompletedRead = false
    private var sampledAt: TimeInterval = -.infinity
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    deinit { task?.cancel() }

    func record(_ value: Bool) {
        generation &+= 1
        task?.cancel(); task = nil
        self.value = value
        hasCompletedRead = true
        sampledAt = ProcessInfo.processInfo.systemUptime
    }

    func read(force: Bool, loader: @escaping @Sendable () -> Bool?,
              onUpdate: @escaping @MainActor () -> Void) -> Bool? {
        guard task == nil else { return value }
        guard force || ProcessInfo.processInfo.systemUptime - sampledAt >= 2 else { return value }
        generation &+= 1
        let token = generation
        let work = Task.detached(priority: .utility) { loader() }
        task = Task { [weak self] in
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.task = nil
            self.value = result
            self.hasCompletedRead = true
            self.sampledAt = ProcessInfo.processInfo.systemUptime
            onUpdate()
        }
        return value
    }
}
