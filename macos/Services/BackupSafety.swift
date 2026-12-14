import Foundation
import Darwin

// Path validation shared by the controller and its tests.

// MARK: - Filesystem safety

/// Prevents a backup from targeting itself or a nested source/destination pair.
enum BackupSafety {
    /// Do not promise purgeable capacity that a safety archive cannot write yet.
    /// External file systems can also report an anomalous zero for important usage.
    static func availableCapacityForBackup(important: Int64?, ordinary: Int?) -> Int64? {
        if let ordinary, ordinary >= 0 {
            if let important, important > 0 { return min(important, Int64(ordinary)) }
            return Int64(ordinary)
        }
        return important.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Compression is unknown before tar runs. Sparse/compressed files still
    /// contribute their logical length, rather than only their allocated blocks.
    static func requiredArchiveCapacity(at url: URL, checkCancellation: () -> Void = {}) throws -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey,
            .fileSizeKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(at: url,
            includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                enumerationError = error
                return false
            }) else { throw CocoaError(.fileReadUnknown) }
        var required: Int64 = 100_000_000 // tar/compression/encryption headroom
        func add(_ bytes: Int64) {
            let sum = required.addingReportingOverflow(max(0, bytes))
            required = sum.overflow ? .max : sum.partialValue
        }
        for case let entry as URL in entries {
            checkCancellation()
            let values = try entry.resourceValues(forKeys: keys)
            add(1_024) // archive entry metadata and padding, including empty folders
            if values.isRegularFile == true, values.isSymbolicLink != true {
                add(max(Int64(values.fileSize ?? 0),
                    Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)))
            }
        }
        if let enumerationError { throw enumerationError }
        return required
    }

    /// Standardize paths and resolve symbolic links before comparing them.
    static func canonicalPath(_ path: String) -> String {
        var ancestor = URL(fileURLWithPath: path).standardizedFileURL
        var missing: [String] = []
        // Foundation may leave symlink components unresolved (or change /private
        // aliases) when the last folder does not exist yet. Resolve the nearest
        // existing ancestor so future archive folders compare like their source.
        while true {
            if let resolved = realpath(ancestor.path, nil) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved))
                for component in missing.reversed() { result.appendPathComponent(component) }
                return result.path
            }
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return ancestor.path }
            missing.append(ancestor.lastPathComponent)
            ancestor = parent
        }
    }

    /// A destination must be a folder inside its volume, never the volume itself.
    /// Read the kernel's cached mount table without waiting on disconnected shares.
    static func destinationIsVolumeRoot(_ path: String) -> Bool {
        let selected = canonicalPath(path)
        if selected == "/" || selected == "/Volumes" { return true }
        let parts = URL(fileURLWithPath: selected).pathComponents
        // An offline drive root is invalid too; never fabricate its mount folder.
        if parts.count == 3 && parts[1] == "Volumes" { return true }
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0, count < 10_000 else { return true }
        var mounts: [statfs] = Array(repeating: statfs(), count: Int(count) + 8)
        let copied = mounts.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        // Fail closed if the table cannot be read or grows beyond our snapshot.
        guard copied > 0, Int(copied) < mounts.count else { return true }
        return mounts.prefix(Int(copied)).contains { entry in
            var entry = entry
            let mountedAt = withUnsafePointer(to: &entry.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
            }
            return URL(fileURLWithPath: mountedAt).standardizedFileURL.path == selected
        }
    }

    static func pathsAreSafelySeparated(source: String, target: String) -> Bool {
        guard source.hasPrefix("/"), target.hasPrefix("/") else { return false }
        // Compare canonical values so alternate spellings cannot bypass nesting checks.
        let sourcePath = canonicalPath(source)
        let targetPath = canonicalPath(target)
        return sourcePath != "/" && targetPath != "/"
            && !destinationIsVolumeRoot(targetPath)
            && sourcePath != targetPath
            && !targetPath.hasPrefix(sourcePath + "/")
            && !sourcePath.hasPrefix(targetPath + "/")
    }
}

/// Last measured demand belongs to one destination and operation. Persisting it
/// prevents monitor restarts or source events from restarting a known blocked copy.
/// A verification failure needs a deliberate retry, not repeated archive writes.
/// Changing the saved source, destination, storage or protection starts a new context.
struct ArchiveVerificationWait: Codable, Equatable {
    let source: String
    let target: String
    let storagePath: String
    var keyID: String? = nil
    let reason: String
    let savedAt: Date

    func matches(source: String, target: String, storagePath: String, keyID: String?) -> Bool {
        self.source == source && self.target == target && self.keyID == keyID
            && BackupSafety.canonicalPath(self.storagePath) == BackupSafety.canonicalPath(storagePath)
    }
}

struct DestinationCapacityWait: Codable, Equatable {
    let source: String
    let target: String
    let requiredBytes: Int64
    var storagePath: String? = nil

    func isWaiting(source: String, target: String, available: Int64?, storagePath: String? = nil) -> Bool {
        guard self.source == source, self.target == target, requiredBytes > 0 else { return false }
        if let saved = self.storagePath, let storagePath,
           BackupSafety.canonicalPath(saved) != BackupSafety.canonicalPath(storagePath) { return false }
        guard let available else { return true }
        return available < requiredBytes
    }
}

extension BackupSafety {
    static func availableCapacity(at url: URL) -> Int64? {
        guard savedVolumeIsMounted(for: url.path) else { return nil }
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            probe.deleteLastPathComponent()
        }
        guard let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        return availableCapacityForBackup(important: values.volumeAvailableCapacityForImportantUsage, ordinary: values.volumeAvailableCapacity)
    }

    /// An abandoned /Volumes mount folder can exist on the startup disk. Require
    /// the selected external volume itself to be mounted, including network mounts.
    static func savedVolumeIsMounted(for path: String) -> Bool {
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[1] == "Volumes" else { return true }
        let mount = "/Volumes/" + parts[2]
        var info = statfs()
        guard statfs(mount, &info) == 0 else { return false }
        let mountedAt = withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
        }
        return mountedAt == mount
    }
}
