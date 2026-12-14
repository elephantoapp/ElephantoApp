import Foundation
import Darwin

/// A recorded failure plus a concrete recovery step, shared by UI and worker.
/// Classification uses filesystem observations or explicit diagnostics, never a
/// missing-path guess that a folder was definitely deleted or a disk unplugged.
struct BackupFailureReason: Equatable, Sendable {
    enum Operation: String, Sendable { case backup, archive }
    enum Kind: String, Sendable {
        case missingFolder, unavailableVolume, permission, storage, readOnly
        case network, inputOutput, fileBusy, backupInProgress, archiveLocked, archiveRetryNeeded, archiveVerification, backgroundService, other
    }
    let kind: Kind
    let title: String
    let detail: String
    let recovery: String
    let path: String?
    var operation: Operation = .backup
    var interruptedAccessEndpoint: FolderAccess.Endpoint? = nil
    /// A failure kind alone does not establish app-wide scope. Local saved-plan
    /// controls historically share the service kind and must remain reviewable.
    private(set) var isAppWideServiceFailure = false
    private(set) var isScheduleControlsFailure = false
    private(set) var isRecordedServiceDiagnostic = false
    /// Recovery is chosen from the recorded cause, not from the status wording.
    var recoveryActions: [BackupRecoveryAction] {
        // A durable verification hold is cleared only by an explicit verified
        // retry or a saved context change, never by dismissing a journal entry.
        if kind == .archiveVerification { return [.retryArchive, .openLogs] }
        if isScheduleControlsFailure { return [.checkControls, .openLogs] }
        if interruptedAccessEndpoint != nil {
            return [.retryAccess, .accessSettings, .modifyPlan]
                + (operation == .archive ? [.cancelArchiveRetry] : [])
        }
        let actions: [BackupRecoveryAction]
        switch kind {
        case .archiveLocked: actions = [.archiveSecurity, .openLogs]
        case .archiveRetryNeeded: actions = [.retryArchive, .openLogs]
        case .permission: actions = [.accessSettings, .retryAccess, .modifyPlan]
        case .missingFolder, .unavailableVolume: actions = [.checkFolders, .modifyPlan, .openLogs]
        case .storage, .readOnly: actions = [.modifyPlan, operation == .archive ? .retryArchive : .retryBackup, .openLogs]
        case .backgroundService: actions = [.serviceSettings, .checkService, .openLogs]
        case .backupInProgress: actions = [.openLogs]
        default: actions = [operation == .archive ? .retryArchive : .retryBackup, .openLogs]
        }
        return operation == .archive && kind != .backupInProgress ? actions + [.cancelArchiveRetry] : actions
    }

    static func operation(in text: String) -> Operation {
        let lower = text.lowercased()
        return lower.contains("archiv") || lower.contains("backup refresh") ? .archive : .backup
    }

    var message: String { detail + "\n\n" + recovery }

    /// The scheduler is app-wide even when its diagnostic mentions permissions
    /// or storage. It must not be mistaken for a source/destination failure.
    static func backgroundService(_ diagnostic: String, title: String = "Automatic backups need attention") -> Self {
        var detail = diagnostic
        let saveAgain = "Close and reopen Elephanto, then try saving the schedule again."
        for guidance in ["Reopen Elephanto to retry background-service startup.",
                         "Reopen Elephanto to retry.", "Reopen Elephanto to retry migration.",
                         "Check Logs for details.", "Open Logs for details.", "Open Logs for startup details.", saveAgain] {
            detail = detail.replacingOccurrences(of: guidance, with: "")
        }
        return .init(kind: .backgroundService, title: title,
            detail: String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)),
            recovery: "Reopen Elephanto to retry startup. If macOS requires approval, allow Elephanto in System Settings → General → Login Items. Open Logs if startup still fails."
                + (diagnostic.contains(saveAgain) ? " Then try saving the schedule again." : ""),
            path: nil, isAppWideServiceFailure: true)
    }

    /// A failed plan-control read is local state, not a scheduler startup failure.
    static func scheduleControls(_ diagnostic: String) -> Self {
        .init(kind: .other, title: "Schedule controls need attention",
            detail: String(diagnostic.prefix(1000)),
            recovery: "Check the saved plan’s schedule controls again. If the error remains, open its logs to review the cause. Your source and destination files are unchanged.",
            path: nil, isScheduleControlsFailure: true)
    }

    private static func unprovenServiceDiagnostic(_ diagnostic: String) -> Self {
        var local = Self.backgroundService(diagnostic)
        local.isAppWideServiceFailure = false
        local.isRecordedServiceDiagnostic = true
        local.operation = operation(in: diagnostic)
        return local
    }

    static func capacityWait(required: Int64, available: Int64?, target: String, archive: Bool) -> Self {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let requiredText = formatter.string(fromByteCount: required)
        let title: String
        let detail: String
        if let available {
            title = "Not enough storage"
            detail = "Elephanto needs about \(requiredText) but only \(formatter.string(fromByteCount: available)) is available on this destination."
        } else {
            title = "Storage capacity unavailable"
            detail = "The destination's free space could not be measured. The saved \(archive ? "safety archive" : "backup") capacity wait still requires about \(requiredText); no backup changes were made."
        }
        return Self(kind: .storage, title: title, detail: detail,
            recovery: "Check this destination's connection and available space or choose another destination in Modify, then \(archive ? "choose Retry archive." : "retry the backup.")",
            path: target, operation: archive ? .archive : .backup)
    }
    func resolvingAutomaticArchiveProtection(isReady: Bool) -> Self {
        guard kind == .archiveLocked, isReady else { return self }
        return Self(kind: .archiveRetryNeeded, title: "Archive ready to retry",
            detail: "Automatic Archive Protection is ready. The last protected archive failed before protection was updated.",
            recovery: "Choose Retry archive to create a safety archive and refresh this destination. Its earlier failure remains in History.", path: path, operation: .archive)
    }
    var icon: String {
        switch kind {
        case .archiveVerification: return "pause.circle"
        case .permission, .archiveLocked: return "lock.shield"
        case .storage: return "externaldrive.badge.exclamationmark"
        case .network: return "network"
        case .unavailableVolume, .readOnly, .inputOutput: return "externaldrive.badge.questionmark"
        case .missingFolder: return "folder.badge.questionmark"
        case .backupInProgress: return "arrow.triangle.2.circlepath"
        default: return "exclamationmark.triangle"
        }
    }

    static func missingFolder(path: String, endpoint: FolderAccess.Endpoint,
                              mountedVolumes: [String]? = nil) -> Self {
        let role = endpoint == .source ? "Source" : "Destination"
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let mount = "/Volumes/" + components[2]
            let mounted = mountedVolumes ?? FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil, options: [])?.map(\.path)
            if let mounted, !mounted.contains(mount) {
                return Self(kind: .unavailableVolume, title: "\(role) drive unavailable",
                    detail: "The saved drive ‘\(components[2])’ is not mounted.",
                    recovery: "Connect the external disk or reconnect the network drive, then check the folders again. Keep the saved path or choose its new location in Modify.", path: path)
            }
        }
        return Self(kind: .missingFolder, title: "\(role) folder not found",
            detail: "The saved \(role.lowercased()) folder is unavailable at its saved path. It may have been renamed, moved or deleted.",
            recovery: "Restore the folder at its saved path, or use Modify to select its current location and save the plan. Then check the folders again.", path: path)
    }

    /// A mount-list observation is stronger than an old permission incident.
    /// A missing path alone is not proof of a disconnected volume.
    static func unavailableVolume(path: String, endpoint: FolderAccess.Endpoint,
                                  mountedVolumes: [String]? = nil) -> Self? {
        let reason = missingFolder(path: path, endpoint: endpoint, mountedVolumes: mountedVolumes)
        return reason.kind == .unavailableVolume ? reason : nil
    }

    static func containsStorageError(_ text: String) -> Bool {
        ["no space left on device", "not enough free space", "disk quota exceeded",
         "not enough storage", "not enough space", "isn't enough space", "isn’t enough space",
         "out of space"].contains { text.localizedCaseInsensitiveContains($0) }
    }

    static func isStorageError(_ error: Error, depth: Int = 0) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, [Int(ENOSPC), Int(EDQUOT)].contains(ns.code) { return true }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return true }
        guard depth < 8, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isStorageError(underlying, depth: depth + 1)
    }

    /// Calendar rendering needs only this classification, not recovery copy or
    /// endpoint parsing for every ordinary historical failure. All recognized
    /// busy messages contain one of these words; positive candidates still use
    /// the authoritative parser, including truncation and precedence rules.
    static func isBackupInProgressDiagnostic(_ text: String) -> Bool {
        if isTransientFolderHoldCheck(text) { return true }
        let lower = text.lowercased()
        guard lower.contains("progress") || lower.contains("running")
                || lower.contains("updated") || lower.contains("busy") else { return false }
        return diagnostic(text, source: "", target: "").kind == .backupInProgress
    }

    /// One Live preflight was deferred before touching files. This exact legacy
    /// message is diagnostic history, not evidence of an active outage.
    private static func isTransientFolderHoldCheck(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(
            "Folder access holds could not be checked. Automatic work is waiting. Schedule controls are busy. Try again."
        ) == .orderedSame
    }

    static func diagnostic(_ text: String, source: String, target: String) -> Self {
        // A long tar/rsync transcript can put the actual disk error after 4 KiB.
        // Retain that evidence while keeping displayed diagnostics bounded.
        let storageLine = text.components(separatedBy: .newlines).first { containsStorageError($0) }
        let text = (String(text.prefix(4096)) + (storageLine.map { "\n" + String($0.prefix(1024)) } ?? ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if isTransientFolderHoldCheck(text) {
            return Self(kind: .backupInProgress, title: "Waiting to check folder access", detail: text,
                recovery: "Elephanto will check again automatically. This attempt made no backup changes.", path: nil)
        }
        if lower.hasPrefix("schedule controls:") { return .scheduleControls(text) }
        if lower.hasPrefix("background service:") { return .unprovenServiceDiagnostic(text) }
        let endpoint = FolderAccess.endpoint(forRsyncDiagnostic: text, source: source, target: target)
        let namesEndpoint = (!source.isEmpty && text.contains(source)) || (!target.isEmpty && text.contains(target))
            || ["mkstemp", "recv_", "receiver", "utimensat", "unlink", "rmdir", "chmod", "mkdir", "./"].contains(where: lower.contains)
        let path: String? = namesEndpoint ? (endpoint == .source ? source : target) : nil
        func reason(_ kind: Kind, _ title: String, _ detail: String, _ recovery: String,
                    at path: String? = nil) -> Self {
            Self(kind: kind, title: title, detail: detail, recovery: recovery, path: path,
                 operation: operation(in: text))
        }
        if lower.hasPrefix("schedule controls are being updated.")
            || lower.hasPrefix("schedule update in progress:")
            || lower.hasPrefix("saved plan controls are busy:")
            || lower.hasPrefix("saved archive locations could not be checked. backup stopped to protect existing archives. schedule update in progress:") {
            return reason(.backupInProgress, "Saved plan controls are busy",
                "Another Elephanto operation was using saved plan controls. This attempt made no backup changes.",
                "Automatic work will retry after the other operation finishes.")
        }
        if lower.hasPrefix("storage capacity unavailable:") {
            return reason(.storage, "Storage capacity unavailable",
                "The destination's free space could not be measured. The saved capacity wait remains active; no backup changes were made.",
                "Check this destination's connection and available space or choose another destination in Modify, then "
                    + (operation(in: text) == .archive ? "choose Retry archive." : "retry the backup."), at: target)
        }
        // A destination lock protects an existing transfer. It does not mean
        // source files are unreadable; retain that distinction in UI and logs.
        if lower.contains("another backup operation is running")
            || lower.contains("backup already in progress")
            || (lower.contains("could not acquire the backup lock") && lower.contains("resource busy")) {
            return reason(.backupInProgress, "Backup already in progress",
                "Another backup operation is using this destination. This attempt did not change any backup files.",
                operation(in: text) == .archive
                    ? "Wait for the current backup to finish, then choose Retry archive. Open Logs if the conflict continues."
                    : "Wait for the current backup to finish, then retry Elephanto Now.", at: target)
        }
        if lower.contains("destination changed during backup")
            || lower.contains("destination is missing or changed during backup")
            || lower.contains("destination disconnected or changed during the backup") {
            return reason(.missingFolder, "Destination unavailable during backup",
                "This destination is missing or changed during backup. This attempt stopped; the saved path was not recreated.",
                "Check the disk connection or reconnect the network drive. If the folder moved, select its new location in Modify. Elephanto Live checks the saved folder again automatically while the plan is active.", at: target)
        }
        if containsStorageError(text) {
            let measured = text.components(separatedBy: .newlines).first { $0.localizedCaseInsensitiveContains("Elephanto needs about") }.flatMap { line in
                line.range(of: "Elephanto needs about", options: .caseInsensitive).map { String(line[$0.lowerBound...]) }
            }
            return reason(.storage, "Not enough storage", measured ?? "The destination reported insufficient free space or a storage quota limit.",
                "Free space on this destination or choose a destination with enough capacity in Modify, then "
                    + (operation(in: text) == .archive ? "choose Retry archive." : "retry the backup."), at: target)
        }
        if lower.contains("archival security:") || lower.contains("elephanto secure:") || lower.contains("archive keychain access failed") || lower.contains("archive protection needs unlocking") {
            return reason(.archiveLocked, "Archive Protection needs attention", text.components(separatedBy: .newlines).first ?? text,
                "Open Preferences → Elephanto Secure and update Archive Protection if requested, then retry archival.", at: target)
        }
        if FolderAccess.containsPermissionError(text) || lower.contains("access required") || lower.contains("macos denied") {
            return reason(.permission, "Folder access required", "macOS denied access to the backup folder.",
                "Allow Elephanto access in System Settings → Privacy & Security → Files and Folders. Check the folder's sharing permissions, then retry access.", at: path)
        }
        if lower.contains("read-only file system") || lower.contains("write-protected") || lower.contains("destination is read-only") {
            return reason(.readOnly, "Destination is read-only", "The destination does not currently allow writes.",
                "Reconnect it with write access, check its sharing permissions or choose a writable destination in Modify, then retry.", at: target)
        }
        if ["network is unreachable", "no route to host", "host is down", "connection timed out", "connection refused", "socket is not connected", "stale file handle", "network drive unavailable"].contains(where: lower.contains) {
            return reason(.network, "Network drive unavailable", "The backup reported a network connection or mounted-share error.",
                "Check your network or VPN, reconnect the shared drive in Finder, then retry the backup.", at: path)
        }
        if lower.contains("input/output error") || lower.contains("device not configured") || lower.contains("drive read or write error") {
            return reason(.inputOutput, "Drive read or write error", "The drive reported a read or write error.",
                "Check the disk connection or network share and its health. Reconnect it, then retry. Open Logs if the error continues.", at: path)
        }
        if let line = text.components(separatedBy: .newlines).first(where: { $0.localizedCaseInsensitiveContains("not a directory") }) {
            let endpoint = FolderAccess.endpoint(forRsyncDiagnostic: line, source: source, target: target)
            // Relative fstatat/openat failures can originate on either side of
            // rsync. Only identify a folder when this error line supplies evidence.
            let identifiesEndpoint = (!source.isEmpty && line.contains(source))
                || (!target.isEmpty && line.contains(target))
                || ["mkstemp", "mkpathat", "recv_", "receiver", "utimensat", "rename", "unlink", "rmdir", "chmod", "mkdir", "./"]
                    .contains(where: line.lowercased().contains)
            return reason(.inputOutput, "Folder structure changed", "The backup encountered a file where a folder was needed.",
                "Check the affected folder in Finder and confirm the saved source and destination. Let any moves or replacements finish, then retry. Open Logs for the affected item.",
                at: identifiesEndpoint ? (endpoint == .source ? source : target) : nil)
        }
        if lower.contains("file truncated while hashing") || lower.contains("source files are changing") {
            return reason(.fileBusy, "Files changed during backup", "A file changed size while the backup was reading it.",
                "Let file changes finish in the source and destination, then retry. Elephanto Live will also check again automatically.", at: path)
        }
        if lower.contains("resource deadlock avoided") || lower.contains("resource busy") || lower.contains("file-read conflict") || lower.contains("files temporarily unavailable") {
            let toolError = text.components(separatedBy: .newlines).first {
                $0.localizedCaseInsensitiveContains("resource deadlock avoided")
                    || ($0.localizedCaseInsensitiveContains("resource busy") && !$0.contains("#"))
            }
            return reason(.fileBusy, "Files temporarily unavailable",
                "Some files are busy or could not be read at this time." + (toolError.map { "\n" + String($0.prefix(500)) } ?? ""),
                "Open Logs to identify the unavailable file. Make it available in Finder or close the app using it, then retry.", at: path)
        }
        if lower.contains("background service") || lower.contains("schedule controls") {
            return .unprovenServiceDiagnostic(text)
        }
        if lower.contains("rsync status 11") {
            return reason(.inputOutput, "Backup file read or write error", "rsync could not finish reading or writing a backup file. The status alone does not identify the affected folder.",
                "Check the source and destination in Finder, allow any file changes to finish, then retry. Open Logs for the recorded file error.")
        }
        let canonicalInterrupted = [(source, FolderAccess.Endpoint.source), (target, .destination)].first { path, endpoint in
            !path.isEmpty && FolderAccess.Denial(path: path, endpoint: endpoint, verificationInterrupted: true).detail == text
        }
        if canonicalInterrupted != nil || (lower.contains("interrupted system call")
            && (lower.contains("folder access preflight") || lower.contains("access check"))) {
            var result = reason(.fileBusy, "Folder check interrupted",
                "macOS interrupted the folder check before Elephanto could confirm access."
                    + (lower.contains("no backup changes were made") ? " No backup changes were made in that attempt." : ""),
                "Wait a moment, then retry. If it happens again, open the source and destination in Finder and confirm they are available. Open logs if the interruption continues.", at: canonicalInterrupted?.0 ?? path)
            result.interruptedAccessEndpoint = canonicalInterrupted?.1 ?? (namesEndpoint ? endpoint : nil)
            if result.interruptedAccessEndpoint != nil {
                result = Self(kind: result.kind, title: result.title, detail: result.detail,
                    recovery: "Review the affected folder’s access, then choose Retry access.", path: result.path,
                    operation: result.operation, interruptedAccessEndpoint: result.interruptedAccessEndpoint)
            }
            return result
        }
        let recorded = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("#") && !$0.isEmpty }.prefix(2).joined(separator: " ")
        return reason(.other, "Backup could not complete", recorded.isEmpty ? "No detailed failure was recorded." : String(recorded.prefix(500)),
            "Open Logs for the recorded error, resolve it, then retry the backup.")
    }
}

enum BackupRecoveryAction: String, CaseIterable, Sendable {
    case retryBackup, retryArchive, cancelArchiveRetry, modifyPlan, checkFolders, accessSettings, retryAccess
    case archiveSecurity, serviceSettings, checkService, checkControls, openLogs, resume, activate
    var title: String {
        switch self {
        case .retryBackup: return "Retry backup"
        case .retryArchive: return "Retry archive"
        case .cancelArchiveRetry: return "Cancel archive retry"
        case .modifyPlan: return "Modify Elephanto"
        case .checkFolders: return "Check folders"
        case .accessSettings: return "Access settings"
        case .retryAccess: return "Retry access"
        case .archiveSecurity: return "Archive settings"
        case .serviceSettings: return "Login Item settings"
        case .checkService: return "Check service"
        case .checkControls: return "Check controls"
        case .openLogs: return "Open logs"
        case .resume: return "Resume schedule"
        case .activate: return "Activate schedule"
        }
    }
    var icon: String {
        switch self {
        case .retryBackup, .retryArchive, .checkFolders, .retryAccess, .checkService, .checkControls: return "arrow.clockwise"
        case .cancelArchiveRetry: return "xmark.circle"
        case .modifyPlan: return "folder.badge.gearshape"
        case .accessSettings, .serviceSettings: return "gear"
        case .archiveSecurity: return "lock.shield"
        case .openLogs: return "doc.text.magnifyingglass"
        case .resume, .activate: return "play.fill"
        }
    }
}

/// Keep a tool killed by signal 11 distinct from its ordinary file-I/O exit 11.
enum BackupProcessExitStatus {
    static func normalized(_ process: Process) -> Int32 {
        normalized(status: process.terminationStatus, reason: process.terminationReason)
    }

    static func normalized(status: Int32, reason: Process.TerminationReason) -> Int32 {
        reason == .uncaughtSignal ? 128 + status : status
    }
}

/// Detect a replacement or remount even when the saved path exists again.
struct BackupFolderIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    static func read(_ path: String) -> Self? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return Self(device: info.st_dev, inode: info.st_ino)
    }
}

/// macOS openrsync can return file-I/O status 11 when a source file is truncated
/// during checksum hashing. Retry that explicit race, never an unexplained I/O
/// failure or a receiver/storage/permission error. A retry must still finish at 0.
enum LiveRsyncRecoveryPolicy {
    static func shouldRetry(status: Int32, diagnostics: String, source: String, attempt: Int) -> Bool {
        guard attempt < 2, status > 0, status < 128 else { return false }
        let lower = diagnostics.lowercased()
        guard !FolderAccess.containsPermissionError(diagnostics),
              !["not a directory", "input/output error", "device not configured", "no space left on device",
                "disk quota exceeded", "read-only file system"].contains(where: lower.contains) else { return false }
        // macOS can transiently refuse to read a file.
        // Retry only an explicit read conflict, never a permission/storage error.
        if lower.contains("resource deadlock avoided") { return true }
        if status == 23 || status == 24 { return true }
        guard status == 11, !source.isEmpty else { return false }
        let root = source.hasSuffix("/") ? source : source + "/"
        return diagnostics.components(separatedBy: .newlines).contains { line in
            line.localizedCaseInsensitiveContains("file truncated while hashing") && line.contains(root)
        }
    }
}

/// Actual filesystem operations detect TCC/POSIX denial; existence checks cannot.
enum FolderAccess {
    static let waitingForAccessSummary = "Waiting for folder access"

    enum Endpoint: Equatable, Sendable { case source, destination }
    struct Denial: Equatable {
        let path: String
        let endpoint: Endpoint
        var verificationInterrupted = false
        var title: String {
            let area = ["Documents", "Desktop", "Downloads"].first {
                URL(fileURLWithPath: path).pathComponents.contains($0)
            }
            return "\(area ?? (endpoint == .source ? "Source Folder" : "Destination Folder")) Access "
                + (verificationInterrupted ? "Check Required" : "Required")
        }
        var detail: String {
            if verificationInterrupted {
                return "macOS repeatedly interrupted the access check for \(path). Access could not be verified; no backup changes were made. Automatic work for this folder is waiting. Check access in System Settings → Privacy & Security → Files and Folders, then choose Retry access."
            }
            return "macOS denied \(endpoint == .source ? "reading the source" : "access to the destination"): \(path). Open System Settings → Privacy & Security → Files and Folders and allow the relevant access for Elephanto or ElephantoWorker. If access is still blocked, check the folder's sharing permissions or Full Disk Access. Automatic backup work waits until access is restored."
        }
        var deniedKind: ElephantoActivityEvent.Kind { endpoint == .source ? .sourceAccessDenied : .destinationAccessDenied }
        var restoredKind: ElephantoActivityEvent.Kind { endpoint == .source ? .sourceAccessRestored : .destinationAccessRestored }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return ns.code == Int(EACCES) || ns.code == Int(EPERM) }
        if ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code) { return true }
        return (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { isPermissionError($0) } ?? false
    }

    static func isInterruptedAccessError(_ error: Error, depth: Int = 0) -> Bool {
        let value = error as NSError
        if value.domain == NSPOSIXErrorDomain, value.code == Int(EINTR) { return true }
        guard depth < 8, let underlying = value.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isInterruptedAccessError(underlying, depth: depth + 1)
    }

    static func containsPermissionError(_ text: String) -> Bool {
        let text = text.lowercased()
        return text.contains("permission denied") || text.contains("operation not permitted")
    }

    static func preflightFailureMessage(status: Int32, diagnostics: String) -> String {
        if status == 78 {
            return "Backup safety check could not start the transfer. Check the saved plan and retry. No backup changes were made."
        }
        if diagnostics.localizedCaseInsensitiveContains("Resource deadlock avoided") {
            return "Some files are temporarily unavailable: macOS reported a file-read conflict. Wait for the files to become available, then retry. No backup changes were made."
        }
        return "Folder access preflight failed with rsync status \(status). No backup changes were made."
    }

    /// A failed root-open access check must not be treated as a generic copy
    /// failure forever. EINTR alone does not prove denial: retain that uncertainty
    /// and wait for an explicit retry after the bounded preflight attempts.
    static func interruptedRootAccess(status: Int32, diagnostics: String, source: String, target: String) -> Denial? {
        guard status == 23 || status == 20,
              diagnostics.localizedCaseInsensitiveContains("Interrupted system call"),
              !BackupFailureReason.containsStorageError(diagnostics),
              !diagnostics.localizedCaseInsensitiveContains("Input/output error") else { return nil }
        for (path, endpoint) in [(source, Endpoint.source), (target, .destination)] where !path.isEmpty {
            guard ProtectedFolderAccessStore.protectedRoot(for: path) != nil else { continue }
            let root = path.hasSuffix("/") ? path : path + "/"
            if diagnostics.components(separatedBy: .newlines).contains(where: {
                $0.contains("error: open " + root + ":") && $0.localizedCaseInsensitiveContains("Interrupted system call")
            }) { return Denial(path: path, endpoint: endpoint, verificationInterrupted: true) }
        }
        return nil
    }

    static func endpoint(forRsyncDiagnostic text: String, source: String, target: String) -> Endpoint {
        if text.contains(source) { return .source }
        let receiverOperations = ["mkstemp", "mkpathat", "recv_", "receiver", "utimensat", "rename", "unlink", "rmdir", "chmod", "mkdir"]
        return text.contains(target) || text.contains("./") || receiverOperations.contains(where: text.lowercased().contains)
            ? .destination : .source
    }

    /// Root enumeration detects Documents denial even when stat/fileExists works.
    /// Only workers request a write probe, before transferring any backup content.
    static func denial(at path: String, endpoint: Endpoint, checkWrite: Bool = false) -> Denial? {
        do { _ = try FileManager.default.contentsOfDirectory(atPath: path) }
        catch { return isPermissionError(error) ? Denial(path: path, endpoint: endpoint) : nil }
        if checkWrite {
            let probe = URL(fileURLWithPath: path).appendingPathComponent(".elephanto-access-\(UUID().uuidString)")
            let fd = open(probe.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if fd < 0 {
                return errno == EACCES || errno == EPERM ? Denial(path: path, endpoint: endpoint) : nil
            }
            close(fd)
            unlink(probe.path)
        }
        return nil
    }

    @discardableResult
    static func record(_ denial: Denial, restored: Bool, at log: URL, date: Date = Date(), context: ElephantoLogContext? = nil) throws -> Bool {
        let event = ElephantoActivityEvent(date: date,
            kind: restored ? denial.restoredKind : denial.deniedKind,
            title: restored ? (denial.endpoint == .source ? "Source Access Restored" : "Destination Access Restored") : denial.title,
            detail: restored ? "The worker verified folder access again: \(denial.path). Backup work can continue." : denial.detail)
        return try ElephantoActivityHistory.appendIfLatestRelatedKind(event, to: log, context: context,
            relatedKinds: [denial.deniedKind, denial.restoredKind]) {
                restored ? $0 == denial.deniedKind : $0 != denial.deniedKind
            }
    }

    static func outstanding(in events: [ElephantoActivityEvent]) -> ElephantoActivityEvent? {
        let source = events.first { [.sourceAccessDenied, .sourceAccessRestored].contains($0.kind) }
        let destination = events.first { [.destinationAccessDenied, .destinationAccessRestored].contains($0.kind) }
        return [source, destination].compactMap { $0 }.first {
            [.sourceAccessDenied, .destinationAccessDenied].contains($0.kind)
        }
    }

    /// Presentation chooses the newest unresolved endpoint. Worker gates retain
    /// their source-first ordering through outstanding(in:).
    static func latestOutstandingForPresentation(in events: [ElephantoActivityEvent]) -> ElephantoActivityEvent? {
        let source = events.filter { [.sourceAccessDenied, .sourceAccessRestored].contains($0.kind) }.max { $0.date < $1.date }
        let destination = events.filter { [.destinationAccessDenied, .destinationAccessRestored].contains($0.kind) }.max { $0.date < $1.date }
        return [source, destination].compactMap { $0 }.filter {
            [.sourceAccessDenied, .destinationAccessDenied].contains($0.kind)
        }.max { $0.date < $1.date }
    }

    /// Presentation evidence only. Bind a newer retry to the exact source
    /// incident and its original runtime lane; a generic nonzero token is not
    /// proof. Current denials/holds always win, including deduplicated events.
    /// The bound incident's date also limits passive diagnostic filtering. A
    /// later error remains current even if an older root error has been retried.
    static func sourceRetryHistoricalDate(source: String, denial: ElephantoActivityEvent?,
        controls: [(URL, ScheduleRuntimeControl?)], recordedHolds: [ProtectedFolderAccessStore.Block],
        activeHolds: [ProtectedFolderAccessStore.Block]) -> Date? {
        guard let denial, denial.kind == .sourceAccessDenied,
              !controls.isEmpty, controls.allSatisfy({ $0.1 != nil }),
              !activeHolds.contains(where: { $0.contains(source) }),
              !controls.contains(where: { pair in pair.1.map { $0.permissionDeniedSequence == $0.permissionRetrySequence } ?? false }) else { return nil }
        return recordedHolds.compactMap { hold -> Date? in
            guard hold.source, hold.path == source, hold.contains(source),
                  hold.savedAt >= denial.date.addingTimeInterval(-1),
                  (hold.detail == denial.detail || (hold.scope != hold.path
                    && hold.detail == denial.detail + " All Elephantos using \(URL(fileURLWithPath: hold.scope).lastPathComponent) are waiting for access.")),
                  let path = hold.runtimeControlPath, let oldSequence = hold.retrySequence,
                  let control = controls.first(where: { $0.0.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path })?.1,
                  control.permissionRetrySequence > oldSequence,
                  control.permissionDeniedSequence != control.permissionRetrySequence else { return nil }
            return max(hold.savedAt, denial.date).addingTimeInterval(1)
        }.max()
    }

    /// Exact root incident only. A nested-file denial or another diagnostic
    /// remains actionable even when an earlier root incident is historical.
    static func isSourceRootDiagnostic(_ text: String, source: String) -> Bool {
        let denial = Denial(path: source, endpoint: .source)
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return message == denial.detail || message == denial.title + ": " + denial.detail
    }

    /// Supersede a recorded root-access error only with the worker's later
    /// recovery for that same endpoint and exact path. A readable root does not
    /// resolve nested-file permissions, storage errors or another folder's denial.
    static func isResolvedRootDiagnostic(_ text: String, at date: Date,
                                        source: String, target: String,
                                        events: [ElephantoActivityEvent]) -> Bool {
        for (path, endpoint) in [(source, Endpoint.source), (target, .destination)] where !path.isEmpty {
            let denial = Denial(path: path, endpoint: endpoint)
            let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard message == denial.detail || message == denial.title + ": " + denial.detail else { continue }
            let latest = events.filter { [denial.deniedKind, denial.restoredKind].contains($0.kind) }
                .max { $0.date < $1.date }
            if let latest, latest.kind == denial.restoredKind, latest.date > date,
               latest.detail.contains("The worker verified folder access again: \(path).") { return true }
        }
        return false
    }
}

/// Recheck a previously denied Live lane at a bounded cadence. macOS retains
/// the user's permission decision; no privacy reset or consent bypass is used.
/// Explicit Retry access still bypasses the delay immediately.
struct FolderAccessRetryGate {
    private(set) var blockedSequence: Int?
    private var nextProbeUptime: TimeInterval = 0
    static let retryInterval: TimeInterval = 10
    var wasBlocked: Bool { blockedSequence != nil }

    mutating func shouldProbe(sequence: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let blockedSequence else { return true }
        guard sequence != blockedSequence || now >= nextProbeUptime else { return false }
        nextProbeUptime = now + Self.retryInterval
        return true
    }

    mutating func block(sequence: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard blockedSequence != sequence else { return }
        blockedSequence = sequence
        nextProbeUptime = now + Self.retryInterval
    }
    mutating func clear() { blockedSequence = nil; nextProbeUptime = 0 }
}


/// A failure dialog keeps the plan and destination that produced its action.
struct BackupRecoveryRequest: Equatable {
    let action: BackupRecoveryAction
    let target: String?
    let scheduleID: String
    var sourcePath: String? = nil
}

/// A profile-scoped access hold shared by plans. It never changes pause/skip state
/// and is cleared by an explicit retry or successful worker verification of the
/// original endpoint. Source/destination paths outside the subtree stay independent.
enum ProtectedFolderAccessStore {
    struct Block: Codable, Equatable, Sendable {
        let scope: String
        let path: String
        let source: Bool
        let title: String
        let detail: String
        let savedAt: Date
        var runtimeControlPath: String? = nil
        var retrySequence: Int? = nil
        var supersededByRetry: Bool? = nil
        func contains(_ path: String) -> Bool { path == scope || path.hasPrefix(scope + "/") }
    }
    static func url(globalControlURL: URL) -> URL {
        globalControlURL.deletingLastPathComponent().appendingPathComponent("folder-access-holds.json")
    }
    static func protectedRoot(for path: String, userHome: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String? {
        ["Desktop", "Documents", "Downloads"].map { userHome + "/" + $0 }
            .first { path == $0 || path.hasPrefix($0 + "/") }
    }
    static func read(at url: URL) throws -> [Block] {
        try readRecorded(at: url).filter(isActive)
    }
    /// Retained incidents are read only for presentation/migration evidence.
    /// Worker blocking continues to use read(), never this unfiltered history.
    static func readRecorded(at url: URL) throws -> [Block] {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return [] }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let data = try RuntimeControlStore.read(from: url) else { return [] }
        return try JSONDecoder().decode([Block].self, from: data)
    }
    private static func isActive(_ block: Block) -> Bool {
        guard block.supersededByRetry != true else { return false }
        guard let path = block.runtimeControlPath, let sequence = block.retrySequence else { return true }
        do {
            guard let data = try RuntimeControlStore.read(from: URL(fileURLWithPath: path)),
                  let values = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = values["permissionRetrySequence"] as? Int else { return true }
            return current == sequence
        } catch { return true }
    }
    static func block(_ value: Block, at url: URL) throws -> Bool {
        var changed = false
        _ = try RuntimeControlStore.update(at: url) { data in
            let values = try data.map { try JSONDecoder().decode([Block].self, from: $0) } ?? []
            var active: [Block] = []
            var history: [Block] = []
            for var incident in values {
                if isActive(incident) { active.append(incident) }
                else if incident.source {
                    incident.supersededByRetry = true
                    history.append(incident)
                }
            }
            if active.contains(where: { $0.scope == value.scope }), let data { return data }
            guard active.count < 128 else { throw POSIXError(.ENOSPC) }
            var retained = active
            retained.append(value)
            let encoder = JSONEncoder()
            var historyBytes = RuntimeControlStore.maximumPayloadBytes - (try encoder.encode(retained)).count
            // Inactive Source incidents still establish why an old denial is
            // historical. Give active holds priority within the existing limits.
            for past in history.sorted(by: { $0.savedAt > $1.savedAt }) {
                guard retained.count < 128 else { break }
                let bytes = (try encoder.encode(past)).count + 1
                guard bytes <= historyBytes else { continue }
                retained.append(past)
                historyBytes -= bytes
            }
            changed = true
            return try encoder.encode(retained)
        }
        return changed
    }
    static func blocked(paths: [String], at url: URL) throws -> Block? {
        try read(at: url).first { block in paths.contains(where: block.contains) }
    }
    @discardableResult static func clear(paths: [String], at url: URL) throws -> [Block] {
        let current = try read(at: url)
        guard current.contains(where: { block in paths.contains(where: block.contains) }) else { return [] }
        var removed: [Block] = []
        _ = try RuntimeControlStore.update(at: url) { data in
            let values = try data.map { try JSONDecoder().decode([Block].self, from: $0) } ?? []
            let retained = values.filter { block in
                guard paths.contains(where: block.contains), isActive(block) else { return true }
                removed.append(block)
                return false
            }
            if removed.isEmpty, let data { return data }
            return try JSONEncoder().encode(retained)
        }
        return removed
    }

    /// A completed worker may clear only the exact incidents it observed before
    /// its attempt. Never erase another lane's newer denial or an unrelated hold.
    @discardableResult static func clearVerified(_ verified: [Block], at url: URL) throws -> [Block] {
        guard !verified.isEmpty else { return [] }
        var removed: [Block] = []
        _ = try RuntimeControlStore.update(at: url) { data in
            let values = try data.map { try JSONDecoder().decode([Block].self, from: $0) } ?? []
            removed = values.filter(verified.contains)
            return try JSONEncoder().encode(values.filter { !verified.contains($0) })
        }
        return removed
    }
}

/// A current typed Source incident tied to the selected saved plan.
struct SavedSourceAccessIncident: Equatable, Sendable {
    let planID: String
    let sourcePath: String
    let title: String
    let message: String
}
