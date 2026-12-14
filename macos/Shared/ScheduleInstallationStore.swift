import Foundation
import Darwin

/// Plan JSON and private jobs are one recoverable installation. All readers
/// recover an interrupted save under the same lock before observing any files.
enum ScheduleInstallationStore {
    private struct Entry: Codable {
        let path: String
        let previous: Data?
        let permissions: UInt16
    }
    private struct Journal: Codable {
        let version: Int
        let entries: [Entry]
        var runningLegacyServices: [String]? = nil
    }
    private static let maximumFileBytes = 1_048_576
    private static let maximumJournalBytes = 12 * maximumFileBytes

    private static func failure(_ message: String, code: Int = 1) -> NSError {
        NSError(domain: "ElephantoScheduleInstallation", code: code,
            userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func isContention(_ error: Error) -> Bool {
        let value = error as NSError
        return value.domain == "ElephantoScheduleInstallation" && value.code == Int(EBUSY)
    }
    private static func journalURL(_ jobs: URL) -> URL { jobs.appendingPathComponent(".installation.pending") }
    private static func valid(_ file: URL, jobs: URL) -> Bool {
        // Foundation standardization rewrites /private/tmp to /tmp. Validate
        // lexical components instead so trusted macOS aliases remain usable.
        guard file.isFileURL, [nil, "", "localhost"].contains(file.host),
              file.path.hasPrefix("/"), !file.pathComponents.contains("."),
              !file.pathComponents.contains("..") else { return false }
        let parent = file.deletingLastPathComponent()
        let leaf = file.deletingPathExtension().lastPathComponent
        if parent.path == jobs.deletingLastPathComponent().appendingPathComponent("Schedules").path {
            return file.pathExtension == "json" && !leaf.isEmpty && leaf.count <= 128
                && leaf.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
        if parent.path == jobs.path {
            return ["plist", "cursor"].contains(file.pathExtension) && ManagedScheduleJob.owns(label: leaf)
        }
        return parent.path == BackupPaths.agents.path && file.pathExtension == "plist" && ManagedScheduleJob.owns(label: leaf)
    }
    private static func readPrivate(_ file: URL, limit: Int = maximumFileBytes) throws -> (Data, UInt16)? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw failure("Could not read the previous schedule file: " + file.lastPathComponent)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= limit else {
            throw failure("A schedule file is not a private regular file: " + file.lastPathComponent)
        }
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        var after = stat()
        guard bytes.count <= limit, bytes.count == Int(info.st_size),
              fstat(fd, &after) == 0, info.st_ino == after.st_ino, info.st_dev == after.st_dev,
              info.st_size == after.st_size, info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
            throw failure("A schedule file changed while preparing the save.")
        }
        return (bytes, UInt16(info.st_mode & 0o777))
    }
    private static func withLock<T>(jobs: URL, recoverInterruptedInstallation: Bool = true, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        var directory = stat()
        guard lstat(jobs.path, &directory) == 0, directory.st_mode & S_IFMT == S_IFDIR,
              directory.st_uid == getuid(), directory.st_mode & 0o022 == 0 else {
            throw failure("The schedule directory is shared, redirected, or unavailable.")
        }
        let fd = open(jobs.appendingPathComponent(".installation.lock").path,
            O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure("Could not lock the schedule installation.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else {
            throw failure("The schedule installation lock is invalid.")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK else { throw failure("Could not lock the schedule installation.") }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw failure("Schedule update in progress: try again after the save finishes.", code: Int(EBUSY))
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        defer { _ = flock(fd, LOCK_UN) }
        if recoverInterruptedInstallation {
            try recover(jobs: jobs)
        } else {
            var journal = stat()
            guard lstat(journalURL(jobs).path, &journal) < 0, errno == ENOENT else {
                throw failure("A schedule update needs recovery before saved folders can be checked.", code: Int(EBUSY))
            }
        }
        return try body()
    }
    private static func recover(jobs: URL) throws {
        let pending = journalURL(jobs)
        guard let (bytes, _) = try readPrivate(pending, limit: maximumJournalBytes) else { return }
        let journal = try JSONDecoder().decode(Journal.self, from: bytes)
        guard journal.version == 1, (1...8).contains(journal.entries.count),
              Set(journal.entries.map(\.path)).count == journal.entries.count,
              (journal.runningLegacyServices?.count ?? 0) <= 4,
              (journal.runningLegacyServices ?? []).allSatisfy({ path in
                  let file = URL(fileURLWithPath: path)
                  return file.deletingLastPathComponent().path == BackupPaths.agents.path && valid(file, jobs: jobs)
                      && journal.entries.contains(where: { $0.path == path && $0.previous != nil })
              }),
              journal.entries.allSatisfy({ valid(URL(fileURLWithPath: $0.path), jobs: jobs)
                  && ($0.previous?.count ?? 0) <= maximumFileBytes && $0.permissions & ~0o777 == 0 }) else {
            throw failure("An interrupted schedule save needs recovery; its journal is invalid.")
        }
        for entry in journal.entries {
            let file = URL(fileURLWithPath: entry.path)
            let current = try readPrivate(file)
            if let previous = entry.previous {
                if current?.0 != previous {
                    try previous.write(to: file, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: Int(entry.permissions)], ofItemAtPath: file.path)
                }
            } else if current != nil {
                guard unlink(file.path) == 0 else { throw failure("Could not roll back a new schedule file.") }
            }
        }
        for path in journal.runningLegacyServices ?? [] {
            let file = URL(fileURLWithPath: path)
            guard file.deletingLastPathComponent().path == BackupPaths.agents.path,
                  valid(file, jobs: jobs), journal.entries.contains(where: { $0.path == path && $0.previous != nil }),
                  !QAProfiles.enabled, ProcessInfo.processInfo.environment["ELEPHANTO_UI_TEST_HOME"] == nil else {
                throw failure("Legacy service recovery is unavailable in this profile; no service was changed.")
            }
            let target = "gui/\(getuid())/" + file.deletingPathExtension().lastPathComponent
            if try launchctl(["print", target]) != 0 {
                guard try launchctl(["bootstrap", "gui/\(getuid())", file.path]) == 0
                        || launchctl(["print", target]) == 0 else {
                    throw failure("Previous settings were restored, but an earlier background job could not restart.")
                }
            }
        }
        guard unlink(pending.path) == 0 else { throw failure("Could not finish schedule recovery.") }
    }
    private static func launchctl(_ arguments: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
        try task.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while task.isRunning && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        task.waitUntilExit()
        return task.terminationStatus
    }
    static func read<T>(jobs: URL, _ body: () throws -> T) throws -> T {
        try withLock(jobs: jobs, body)
    }
    static func transaction<T>(files: [URL], jobs: URL, runningLegacyServices: [URL] = [], _ body: () throws -> T) throws -> T {
        try withLock(jobs: jobs) {
            let unique = Array(Set(files)).sorted { $0.path < $1.path }
            guard (1...8).contains(unique.count), unique.allSatisfy({ valid($0, jobs: jobs) }) else {
                throw failure("Invalid schedule transaction files.")
            }
            let entries = try unique.map { file -> Entry in
                let previous = try readPrivate(file)
                return Entry(path: file.path, previous: previous?.0, permissions: previous?.1 ?? 0o600)
            }
            let pending = journalURL(jobs)
            guard runningLegacyServices.count <= 4, runningLegacyServices.allSatisfy({
                $0.deletingLastPathComponent().path == BackupPaths.agents.path && unique.contains($0)
            }) else { throw failure("Invalid legacy service rollback state.") }
            let data = try JSONEncoder().encode(Journal(version: 1, entries: entries,
                runningLegacyServices: runningLegacyServices.map(\.path)))
            guard data.count <= maximumJournalBytes else { throw failure("Schedule transaction exceeds the safe size limit.") }
            // The rollback journal is durable before any active file changes.
            let staged = pending.appendingPathExtension(UUID().uuidString)
            let fd = open(staged.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw failure("Could not prepare schedule rollback.") }
            let journal = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do { try journal.write(contentsOf: data); try journal.synchronize(); try journal.close() }
            catch { try? journal.close(); _ = unlink(staged.path); throw error }
            guard rename(staged.path, pending.path) == 0 else {
                _ = unlink(staged.path); throw failure("Could not publish schedule rollback.")
            }
            do {
                let result = try body()
                // Removing the journal is the commit point. A crash before it
                // always restores the previous generation before a reader runs.
                guard unlink(pending.path) == 0 else { throw failure("Could not commit the schedule installation.") }
                return result
            } catch {
                let original = error
                do { try recover(jobs: jobs) }
                catch { throw failure("Schedule save failed and recovery is pending. Automatic jobs will wait until recovery succeeds. " + error.localizedDescription) }
                throw original
            }
        }
    }
    /// Read the complete profile registry under the installation lock. A bad
    /// record blocks destructive work instead of silently dropping protection.
    /// Stopped plans and former locations still own their retained archives.
    static func archiveProtectionPlans(support: URL, recoverInterruptedInstallation: Bool = true) throws -> [BackupConfig] {
        try withLock(jobs: support.appendingPathComponent("ScheduleJobs"),
                     recoverInterruptedInstallation: recoverInterruptedInstallation) {
            let schedules = support.appendingPathComponent("Schedules")
            var files: [URL] = []
            var info = stat()
            if lstat(schedules.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    throw failure("Saved archive locations cannot be checked: schedule directory is redirected.")
                }
                files = try FileManager.default.contentsOfDirectory(at: schedules,
                    includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
            } else if errno != ENOENT {
                throw failure("Saved archive locations cannot be checked: schedule directory is unavailable.")
            }
            files.append(support.appendingPathComponent("config.json"))
            return try files.sorted { $0.path < $1.path }.compactMap { file in
                guard let (data, _) = try readPrivate(file) else { return nil }
                return try JSONDecoder().decode(BackupConfig.self, from: data)
            }
        }
    }

    /// Only installed plan/secondary configurations share an installation lock.
    /// Standalone manual and disposable configurations remain independent.
    static func configurationData(at file: URL) throws -> Data {
        let parent = file.deletingLastPathComponent()
        let jobs: URL?
        if parent.lastPathComponent == "Schedules" { jobs = parent.deletingLastPathComponent().appendingPathComponent("ScheduleJobs") }
        else if parent.lastPathComponent == "ScheduleJobs" { jobs = parent }
        else { jobs = nil }
        if let jobs { return try read(jobs: jobs) { try Data(contentsOf: file) } }
        return try Data(contentsOf: file)
    }
}
