import Darwin
import Foundation

/// Serializes a plan's control reads and writes across the app and both workers.
/// A journal plus reserved rollback files makes an interrupted multi-file update
/// recoverable before any reader can observe it. Existing control JSON is unchanged.
enum RuntimeControlStore {
    static let maximumPayloadBytes = 65_536
    private struct Entry: Codable {
        let target: String
        let replacement: String
        let backup: String?
        let originalInode: UInt64?
        let backupInode: UInt64?
        let replacementInode: UInt64
        let device: UInt64
    }
    private struct Journal: Codable {
        let id: UUID
        let entries: [Entry]
    }
    private static func failure(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "ElephantoRuntimeControl", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func isContention(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "ElephantoRuntimeControl" && error.code == Int(EBUSY)
    }

    static func primaryURL(for url: URL) -> URL {
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: ".")
        let suffix = parts.last ?? ""
        if parts.count >= 3, parts[parts.count - 2] == "destination",
           suffix.count == 16, suffix.allSatisfy({ "0123456789abcdef".contains($0) }) {
            return url.deletingLastPathComponent()
                .appendingPathComponent(parts.dropLast(2).joined(separator: "."))
                .appendingPathExtension("runtime")
        }
        // Providers and legacy fixtures may use .json or no extension. Destination
        // filenames already normalize to .runtime, so use the same lock namespace.
        return url.deletingPathExtension().appendingPathExtension("runtime")
    }

    static func journalURL(for url: URL) -> URL {
        primaryURL(for: url).appendingPathExtension("transaction")
    }

    private static func metadata(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw failure("Schedule controls are unavailable: \(url.lastPathComponent).")
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size >= 0,
              info.st_size <= off_t(maximumPayloadBytes) else {
            throw failure("Schedule controls are not a private regular file: \(url.lastPathComponent).")
        }
        return info
    }

    private static func withLock<T>(for url: URL, _ body: () throws -> T) throws -> T {
        let primary = primaryURL(for: url)
        try FileManager.default.createDirectory(at: primary.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let fd = open(primary.appendingPathExtension("lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw failure("Could not lock schedule controls.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1 else {
            throw failure("The schedule control lock is invalid.")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let lockError = errno
            guard lockError == EWOULDBLOCK else {
                throw failure("Could not lock schedule controls: \(String(cString: strerror(lockError)))")
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw failure("Schedule controls are busy. Try again.", code: Int(EBUSY))
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        defer { _ = flock(fd, LOCK_UN) }
        try recover(for: primary)
        return try body()
    }

    static func read(from url: URL) throws -> Data? {
        try withLock(for: url) { try readUnlocked(from: url) }
    }

    private static func readUnlocked(from url: URL) throws -> Data? {
        if try metadata(url) != nil { return try Data(contentsOf: url) }
        let primary = primaryURL(for: url)
        // A new secondary lane inherits pause/skip before the scheduler seeds
        // its file. Apply this to direct automatic worker entry points too.
        if url.pathExtension == "runtime", url.deletingPathExtension().lastPathComponent
            .hasPrefix(primary.deletingPathExtension().lastPathComponent + ".destination."),
           try metadata(primary) != nil { return try Data(contentsOf: primary) }
        return nil
    }

    static func readAll(from urls: [URL]) throws -> [Data?] {
        guard let first = urls.first else { return [] }
        guard urls.count <= 2, urls.allSatisfy({ primaryURL(for: $0) == primaryURL(for: first) }) else {
            throw failure("Invalid destination controls.")
        }
        return try withLock(for: first) {
            try urls.map { url in try metadata(url) == nil ? nil : Data(contentsOf: url) }
        }
    }

    static func write(_ data: Data, to urls: [URL], beforeReplacing: ((URL) -> Void)? = nil) throws {
        guard let first = urls.first else { return }
        try withLock(for: first) { try commit(data, to: urls, beforeReplacing: beforeReplacing) }
    }

    /// Mutate destination-local fields using the latest values under one plan lock.
    /// Different payloads still commit or roll back as a single transaction.
    static func updateAll(at urls: [URL], transform: ([Data?]) throws -> [Data]) throws -> [Data] {
        guard let first = urls.first, urls.count <= 2,
              urls.allSatisfy({ primaryURL(for: $0) == primaryURL(for: first) }) else {
            throw failure("Invalid destination controls.")
        }
        return try withLock(for: first) {
            let current = try urls.map { url in try metadata(url) == nil ? nil : Data(contentsOf: url) }
            let changed = try transform(current)
            try commit(changed, to: urls, beforeReplacing: nil)
            return changed
        }
    }

    /// A worker changes only its own lane, without overwriting a concurrent pause.
    static func update(at url: URL, transform: (Data?) throws -> Data) throws -> Data {
        try withLock(for: url) {
            let hasOwnControl = try metadata(url) != nil
            let current = try readUnlocked(from: url)
            let changed = try transform(current)
            if !hasOwnControl || changed != current { try commit(changed, to: [url], beforeReplacing: nil) }
            return changed
        }
    }

    static func initializeIfMissing(at url: URL, from primary: URL) throws {
        guard primaryURL(for: url) == primaryURL(for: primary) else { throw failure("Invalid destination controls.") }
        try withLock(for: primary) {
            guard try metadata(url) == nil, try metadata(primary) != nil else { return }
            try commit(Data(contentsOf: primary), to: [url], beforeReplacing: nil)
        }
    }

    private static func commit(_ data: Data, to urls: [URL], beforeReplacing: ((URL) -> Void)?) throws {
        try commit(Array(repeating: data, count: urls.count), to: urls, beforeReplacing: beforeReplacing)
    }

    private static func commit(_ payloads: [Data], to urls: [URL], beforeReplacing: ((URL) -> Void)?) throws {
        let primary = primaryURL(for: urls[0])
        let parent = primary.deletingLastPathComponent()
        guard payloads.count == urls.count, payloads.allSatisfy({ $0.count <= maximumPayloadBytes }),
              urls.count <= 2, Set(urls.map(\.path)).count == urls.count,
              urls.allSatisfy({ primaryURL(for: $0) == primary }) else {
            throw failure("The schedule control transaction is invalid.")
        }
        let id = UUID()
        var entries: [Entry] = []
        var staged: [URL] = []
        var journalPresent = false
        defer {
            if !journalPresent { for url in staged { _ = unlink(url.path) } }
        }
        // Reserve every new and rollback file before changing either destination.
        for (index, url) in urls.enumerated() {
            let data = payloads[index]
            let original = try metadata(url)
            if let original, original.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0 {
                throw failure("Schedule controls are locked: \(url.lastPathComponent).")
            }
            let prefix = ".elephanto-control-\(id.uuidString)-\(index)"
            let replacement = parent.appendingPathComponent(prefix + "-new")
            staged.append(replacement)
            try data.write(to: replacement, options: .withoutOverwriting)
            _ = chmod(replacement.path, mode_t(0o600))
            guard let replacementInfo = try metadata(replacement) else {
                throw failure("Staged schedule controls disappeared.")
            }
            var backup: URL?
            var backupInfo: stat?
            if original != nil {
                let saved = parent.appendingPathComponent(prefix + "-old")
                staged.append(saved)
                try Data(contentsOf: url).write(to: saved, options: .withoutOverwriting)
                _ = chmod(saved.path, mode_t(0o600))
                backup = saved
                backupInfo = try metadata(saved)
            }
            entries.append(Entry(target: url.lastPathComponent, replacement: replacement.lastPathComponent,
                                 backup: backup?.lastPathComponent,
                                 originalInode: original.map { UInt64($0.st_ino) },
                                 backupInode: backupInfo.map { UInt64($0.st_ino) },
                                 replacementInode: UInt64(replacementInfo.st_ino),
                                 device: UInt64(replacementInfo.st_dev)))
        }
        let journal = journalURL(for: primary)
        try JSONEncoder().encode(Journal(id: id, entries: entries)).write(to: journal, options: .atomic)
        journalPresent = true
        do {
            for entry in entries {
                let target = parent.appendingPathComponent(entry.target)
                beforeReplacing?(target)
                let current = try metadata(target)
                guard current.map({ UInt64($0.st_ino) }) == entry.originalInode,
                      current.map({ UInt64($0.st_dev) == entry.device }) ?? true,
                      rename(parent.appendingPathComponent(entry.replacement).path, target.path) == 0 else {
                    throw failure("Could not update schedule controls: \(entry.target).")
                }
            }
            // Removing the journal is the commit point; readers remain locked out.
            guard unlink(journal.path) == 0 else { throw failure("Could not commit schedule controls.") }
            journalPresent = false
        } catch {
            do { try recover(for: primary); journalPresent = false } catch {
                throw failure("Schedule controls could not be restored. Automatic work is blocked until recovery succeeds. \(error.localizedDescription)")
            }
            throw error
        }
    }

    private static func recover(for primary: URL) throws {
        let url = journalURL(for: primary)
        guard try metadata(url) != nil else { return }
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
        let parent = primary.deletingLastPathComponent()
        guard !journal.entries.isEmpty, journal.entries.count <= 2,
              Set(journal.entries.map(\.target)).count == journal.entries.count else {
            throw failure("The schedule recovery journal is invalid.")
        }
        // Validate all names before using any journal path for recovery.
        for (index, entry) in journal.entries.enumerated() {
            let prefix = ".elephanto-control-\(journal.id.uuidString)-\(index)"
            guard !entry.target.contains("/"), ![".", ".."].contains(entry.target),
                  primaryURL(for: parent.appendingPathComponent(entry.target)) == primary,
                  entry.replacement == prefix + "-new",
                  entry.backup == (entry.originalInode == nil ? nil : prefix + "-old"),
                  (entry.backupInode == nil) == (entry.backup == nil) else {
                throw failure("The schedule recovery journal is invalid.")
            }
        }
        for entry in journal.entries.reversed() {
            let target = parent.appendingPathComponent(entry.target)
            let current = try metadata(target)
            if let current, UInt64(current.st_dev) != entry.device {
                throw failure("Schedule controls changed volumes during recovery.")
            }
            let inode = current.map { UInt64($0.st_ino) }
            if inode == entry.originalInode || (entry.backupInode != nil && inode == entry.backupInode) { continue }
            guard inode == entry.replacementInode else {
                throw failure("Schedule controls changed during recovery. Automatic work remains blocked.")
            }
            if let saved = entry.backup {
                let backup = parent.appendingPathComponent(saved)
                guard let info = try metadata(backup), UInt64(info.st_ino) == entry.backupInode,
                      UInt64(info.st_dev) == entry.device, rename(backup.path, target.path) == 0 else {
                    throw failure("Could not restore schedule controls: \(entry.target).")
                }
            } else if unlink(target.path) != 0 {
                throw failure("Could not restore schedule controls: \(entry.target).")
            }
        }
        guard unlink(url.path) == 0 else { throw failure("Could not finish schedule recovery.") }
        for entry in journal.entries {
            for name in [entry.replacement, entry.backup].compactMap({ $0 }) {
                _ = unlink(parent.appendingPathComponent(name).path)
            }
        }
    }
}
