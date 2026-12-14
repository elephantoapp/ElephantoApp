import Foundation
import Darwin

/// The sole launchd service. Children are ordinary processes, never registrations.
final class BackgroundScheduleManager {
    private let jobs: URL
    private let legacyAgents: URL
    private let executable: URL
    private var children: [String: Process] = [:]
    private var liveIdentities: [String: String] = [:]
    private var retryAfter: [String: Date] = [:]
    private var cursors: [String: ManagedScheduleCursor] = [:]
    private var errorMessages: [String: String] = [:]
    private var lockWaitStarted: [String: Date] = [:]
    private var stopped = false
    private var retiring: [Process] = []
    private var globalBackupControlURL: URL {
        GlobalBackupControlStore.url(exclusionsURL: jobs.deletingLastPathComponent().appendingPathComponent("backup-exclusions.json"))
    }

    init(jobs: URL, legacyAgents: URL, executable: URL) {
        self.jobs = jobs
        self.legacyAgents = legacyAgents
        self.executable = executable
    }

    func run() {
        let lockURL = jobs.appendingPathComponent("scheduler.lock")
        do {
            try ArchiveQATrashIsolation.validateWorkerWritePaths(jobs, lockURL)
            try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        }
        catch { fputs("Scheduler could not open its job directory: \(error)\n", stderr); exit(1) }
        let lock = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(0) }
        defer { close(lock) }
        // Keep the lock file: unlinking it would permit two locks on different inodes.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let signals = [SIGTERM, SIGINT].map { number -> DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { self.stopped = true }
            source.resume()
            return source
        }
        defer {
            signals.forEach { $0.cancel() }
            children.values.forEach { terminate($0) }
            // Live monitors finish their current batch before exiting. Finite backups
            // also finish normally, so their destination lock is always released.
            retiring.forEach { if $0.isRunning { $0.waitUntilExit() } }
        }
        let initialRevision = revision()
        var lastRevisionCheck = Date()
        while !stopped {
            // This manual loop does not use NSApplication's event-loop pools.
            // Release temporary Foundation objects after each scheduler cycle.
            autoreleasepool {
                tick(now: Date())
                if Date().timeIntervalSince(lastRevisionCheck) > 15 {
                    lastRevisionCheck = Date()
                    if revision() != initialRevision { stopped = true }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
        }
    }

    private func revision() -> Date? {
        (try? executable.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private func terminate(_ process: Process) {
        if process.isRunning, process.arguments?.contains("--live") == true { process.terminate() }
        retiring.append(process)
    }

    private func tick(now: Date) {
        do { try ScheduleInstallationStore.read(jobs: jobs) { tickUnlocked(now: now) } }
        catch { fputs("Scheduler is waiting for schedule recovery: \(error.localizedDescription)\n", stderr) }
    }

    private func tickUnlocked(now: Date) {
        retiring.removeAll { !$0.isRunning }
        guard GlobalBackupControlStore.permitsBackupWork(at: globalBackupControlURL) else {
            // Live monitors finish their owned batch through the existing signal
            // handler. Finite workers also consult the global gate at safe points.
            for label in Array(children.keys) {
                guard let process = children[label], process.arguments?.contains("--live") == true else { continue }
                children.removeValue(forKey: label)
                liveIdentities.removeValue(forKey: label)
                terminate(process)
            }
            // Do not advance cursors or consume pending occurrences while paused.
            return
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: jobs,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let allJobs = files.filter { $0.pathExtension == "plist" }.compactMap(ManagedScheduleJob.init(url:))
        let active = allJobs.filter { job in
            do { try ArchiveQATrashIsolation.validateWorkerJob(job) }
            catch { return false }
            return !job.isOwnedByLegacyAgent(in: legacyAgents)
        }
            .flatMap(destinationJobs(for:))
        let labels = Set(active.map(\.label))
        let accessHolds: [ProtectedFolderAccessStore.Block]
        do { accessHolds = try ProtectedFolderAccessStore.read(at: ProtectedFolderAccessStore.url(globalControlURL: globalBackupControlURL)) }
        catch { return } // Invalid access state never authorizes another worker.
        for label in Array(children.keys) where !labels.contains(label) {
            if let process = children.removeValue(forKey: label) { terminate(process) }
            liveIdentities.removeValue(forKey: label)
        }
        for job in active {
            // A changed/removed Live monitor drains its in-flight batch first.
            if retiring.contains(where: { $0.isRunning && $0.arguments == job.arguments }) { continue }
            guard let data = try? Data(contentsOf: job.configURL),
                  let config = try? JSONDecoder().decode(BackupConfig.self, from: data) else {
                report("The saved schedule configuration could not be read.", job: job)
                if let process = children.removeValue(forKey: job.label) { terminate(process) }
                continue
            }
            if accessHolds.contains(where: { $0.contains(config.source) || $0.contains(config.target) }) {
                // Keep the pending occurrence/cursor untouched. Live monitors
                // also read this hold; do not launch another child or log poll.
                continue
            }
            // A config change cannot let an obsolete Live/Snapshot job copy files.
            if config.isArchiveOnly != (job.arguments.first == "--archive") {
                if let process = children.removeValue(forKey: job.label) { terminate(process) }
                continue
            }
            try? ElephantoLogContext.configure(config, in: job.outputURL.deletingLastPathComponent())
            let archiveJob = job.arguments.first == "--archive" || job.arguments.first == "--refresh"
            let ended = config.dailyStopDate.map { now >= $0 } ?? false
            if ended {
                _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
                    ElephantoActivityEvent(date: now, kind: .scheduleAutoStopped,
                        title: "Elephanto Automatically Stopped", detail: "The plan's configured stop date was reached."),
                    to: ElephantoActivityHistory.file(in: job.outputURL.deletingLastPathComponent()),
                    relatedKinds: [.scheduleStopped, .scheduleAutoStopped, .scheduleReactivated, .scheduleModified]
                ) { $0 != .scheduleStopped && $0 != .scheduleAutoStopped }
                if let process = children.removeValue(forKey: job.label) { terminate(process) }
                continue
            }
            if let process = children[job.label], !process.isRunning {
                children.removeValue(forKey: job.label)
                retryAfter[job.label] = now.addingTimeInterval(10)
            }
            if job.isLive {
                // The monitor reads other preferences itself. Only a changed watched
                // source/destination or command requires replacing the monitor.
                let identity = job.fingerprint + "|" + config.source + "|" + config.target
                if liveIdentities[job.label] != identity, let process = children.removeValue(forKey: job.label) {
                    terminate(process)
                    retryAfter[job.label] = now.addingTimeInterval(1)
                }
                liveIdentities[job.label] = identity
                guard children[job.label] == nil,
                      retryAfter[job.label].map({ now >= $0 }) ?? true else { continue }
                launch(job, now: now)
            } else {
                // Keep a due run pending while another finite operation for this
                // plan is finishing; do not consume it merely because it is busy.
                if children.values.contains(where: {
                    $0.isRunning && $0.arguments?.contains("--live") != true
                        && $0.arguments?.contains(job.configURL.path) == true
                }) { continue }
                let destinationLock = lockDirectory.appendingPathComponent("com.elephanto.worker.\(destinationIdentity(config.target)).lock")
                if FileManager.default.fileExists(atPath: destinationLock.path) {
                    let since = lockWaitStarted[job.label] ?? now
                    lockWaitStarted[job.label] = since
                    if now.timeIntervalSince(since) < 5 { continue }
                    // Let the normal worker report a persistent/stale lock instead
                    // of leaving the plan silently pending forever.
                } else { lockWaitStarted.removeValue(forKey: job.label) }
                let cursorURL = jobs.appendingPathComponent(job.label + ".cursor")
                var cursor = cursors[job.label]
                    ?? (try? Data(contentsOf: cursorURL)).flatMap { try? JSONDecoder().decode(ManagedScheduleCursor.self, from: $0) }
                    ?? ManagedScheduleCursor(fingerprint: job.fingerprint, checkedThrough: job.installedAt)
                let previous = cursor
                _ = cursor.stageDueRun(for: job, now: now)
                if archiveJob, let request = ArchiveRetryRequest.read(in: job.outputURL.deletingLastPathComponent()) {
                    cursor.stageManualArchiveRetry(request, config: config,
                        completedResult: ManagedScheduleResult.read(from: resultURL(for: job)))
                }
                let pending = cursor.pendingRun
                // Save even between runs, so a restart/sleep coalesces missed occurrences
                // once instead of replaying every interval since installation.
                if var pending, children[job.label] == nil {
                    if archiveJob, ElephantoActivityHistory.load(from: ElephantoActivityHistory.file(in: job.outputURL.deletingLastPathComponent()))
                        .contains(where: { $0.kind == .archiveRetryCancelled && $0.date >= pending.scheduledAt }) {
                        cursor.clearPendingRun()
                        do { try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic) }
                        catch { report("Could not save cancelled archive retry: \(error.localizedDescription)", job: job) }
                        cursors[job.label] = cursor
                        continue
                    }
                    if ManagedScheduleResult.read(from: resultURL(for: job))?
                        .completes(fingerprint: job.fingerprint, scheduledAt: pending.scheduledAt, retryFailedArchive: archiveJob) == true {
                        cursor.clearPendingRun()
                        do { try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic) }
                        catch { report("Could not save scheduler state: \(error.localizedDescription)", job: job) }
                        cursors[job.label] = cursor
                        continue
                    }
                    var destinationIsDirectory: ObjCBool = false
                    let destinationAvailable = FileManager.default.fileExists(
                        atPath: config.target, isDirectory: &destinationIsDirectory
                    ) && destinationIsDirectory.boolValue
                        && BackupSafety.savedVolumeIsMounted(for: config.target)
                    if destinationAvailable {
                        // Folder recovery is independent of the remaining power
                        // wait and of whether the worker can access its source.
                        recordDestinationAvailability(.destinationRecovered, job: job, at: now)
                    }
                    var delay = ManagedScheduleReadiness.delayReason(
                        config: config,
                        destinationAvailable: destinationAvailable,
                        onACPower: ManagedScheduleReadiness.onACPower()
                    )
                    if delay == nil, archiveJob {
                        let runtime: URL
                        if let index = job.arguments.firstIndex(of: "--runtime-control"), job.arguments.indices.contains(index + 1) {
                            runtime = URL(fileURLWithPath: job.arguments[index + 1])
                        } else { runtime = BackupPaths.runtimeControl(forConfigURL: job.configURL) }
                        if let data = try? RuntimeControlStore.read(from: runtime),
                           let control = try? JSONDecoder().decode(ScheduleRuntimeControl.self, from: data) {
                            if control.isPaused, control.pausedUntil.map({ now < $0 }) ?? true { delay = .planPaused }
                            else { delay = ManagedScheduleReadiness.archivalDelay(config: config, control: control) }
                        } else { delay = ManagedScheduleReadiness.archivalDelay(config: config, control: .active) }
                    }
                    if let delay {
                        if delay == .destinationUnavailable {
                            // Older persisted waits may predate folder diagnostics.
                            // The shared writer deduplicates polls and backfills Logs.
                            recordDestinationAvailability(.destinationUnavailable, job: job, at: now)
                        }
                        if pending.delayReason != delay {
                            recordDelay(delay, job: job, at: now)
                            pending.delayReason = delay
                            cursor.pendingRun = pending
                        }
                        do { try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic) }
                        catch { report("Could not save scheduler state: \(error.localizedDescription)", job: job) }
                        cursors[job.label] = cursor
                        continue
                    }

                    // A failed archive retains this occurrence. Generic errors
                    // retry with a durable bounded backoff; returning resources
                    // or a saved configuration repair can retry immediately.
                    if archiveJob, pending.delayReason == nil,
                       let result = ManagedScheduleResult.read(from: resultURL(for: job)),
                       result.fingerprint == job.fingerprint, result.scheduledAt == pending.scheduledAt,
                       result.status != 0, let retry = result.retryNotBefore, now < retry,
                       let finished = result.finishedAt,
                       ((try? job.configURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <= finished {
                        cursors[job.label] = cursor
                        continue
                    }

                    let archiveNotice = archiveJob ? ManagedArchiveStartNotice.event(
                        pending: pending, fingerprint: job.fingerprint,
                        result: ManagedScheduleResult.read(from: resultURL(for: job)), at: now) : nil
                    if archiveJob {
                        if pending.delayReason != nil { retryAfter.removeValue(forKey: job.label) }
                    } else if pending.delayReason != nil
                        || (pending.hasAttempted != true && now.timeIntervalSince(pending.scheduledAt) > 5) {
                        if pending.delayReason == nil {
                            recordDelay(.systemUnavailable, job: job, at: pending.scheduledAt)
                        }
                        recordResume(pending.delayReason ?? .systemUnavailable, job: job, at: now)
                    }
                    pending.hasAttempted = true
                    pending.delayReason = nil
                    cursor.pendingRun = pending
                    do {
                        try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic)
                        if !launch(job, now: now, occurrence: pending.scheduledAt) {
                            cursor = previous
                            try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic)
                        } else if let notice = archiveNotice {
                            appendActivity(notice.kind, title: notice.title, detail: notice.detail, job: job, at: notice.date)
                        }
                    } catch { report("Could not save scheduler state: \(error.localizedDescription)", job: job); cursor = previous }
                }
                cursors[job.label] = cursor
            }
        }
    }

    /// Expand one plan description into independent execution lanes. The primary
    /// lane keeps its historical files; the secondary lane owns a separate config,
    /// cursor, worker process, diagnostics, activity timeline, and destination lock.
    private func destinationJobs(for job: ManagedScheduleJob) -> [ManagedScheduleJob] {
        guard let data = try? Data(contentsOf: job.configURL),
              let config = try? JSONDecoder().decode(BackupConfig.self, from: data),
              let secondary = config.secondaryTarget,
              !secondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              BackupPaths.destinationIdentity(secondary) != BackupPaths.destinationIdentity(config.target) else { return [job] }
        let identity = String(BackupPaths.destinationIdentity(secondary).prefix(16))
        // Daily sync, archival refresh, and Live descriptions for one plan must
        // point at the same destination config. That preserves the existing
        // per-plan finite-operation overlap guard across all modes.
        let planKey = job.configURL.deletingPathExtension().lastPathComponent
        let runtimeConfig = jobs.appendingPathComponent("destination." + planKey + "." + identity + ".json")
        let logDirectory = BackupPaths.destinationLogs(
            base: job.outputURL.deletingLastPathComponent(), target: secondary, isPrimary: false
        )
        let primaryRuntimeControl = job.arguments.firstIndex(of: "--runtime-control").flatMap { index in
            job.arguments.indices.contains(index + 1) ? URL(fileURLWithPath: job.arguments[index + 1]) : nil
        }
        let secondaryRuntimeControl = primaryRuntimeControl.map {
            BackupPaths.destinationRuntimeControl(primary: $0, target: secondary)
        } ?? BackupPaths.runtimeControl(forConfigURL: runtimeConfig)
        let secondaryJob = job.destinationVariant(labelSuffix: identity, configURL: runtimeConfig,
            logDirectory: logDirectory, runtimeControlURL: secondaryRuntimeControl)
        do { try ArchiveQATrashIsolation.validateWorkerWritePaths(logDirectory, runtimeConfig, secondaryRuntimeControl) }
        catch { return [job] }
        do {
            try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "ElephantoScheduler", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The saved plan is not a JSON object."])
            }
            object["target"] = secondary
            object.removeValue(forKey: "secondaryTarget")
            object["useDefaultDestination"] = false
            object["customDestination"] = secondary
            let secondaryData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            var saved = stat()
            if lstat(runtimeConfig.path, &saved) != 0
                || saved.st_mode & mode_t(S_IFMT) != mode_t(S_IFREG)
                || saved.st_uid != geteuid() || saved.st_nlink != 1
                || (try? Data(contentsOf: runtimeConfig)) != secondaryData {
                try secondaryData.write(to: runtimeConfig, options: .atomic)
            }
            try ElephantoLogContext.configure(JSONDecoder().decode(BackupConfig.self, from: secondaryData), in: logDirectory)
            if let primaryRuntimeControl {
                do { try RuntimeControlStore.initializeIfMissing(at: secondaryRuntimeControl, from: primaryRuntimeControl) }
                catch where RuntimeControlStore.isContention(error) {
                    // The worker reads/inherits controls under the same lock.
                    // Leave this lane pending rather than blaming the primary.
                }
            }
            return [job, secondaryJob]
        } catch {
            report("The secondary destination could not be prepared: \(error.localizedDescription)", job: secondaryJob)
            return [job]
        }
    }

    private func recordDelay(_ reason: ManagedScheduleDelayReason, job: ManagedScheduleJob, at date: Date) {
        if job.arguments.first == "--archive" || job.arguments.first == "--refresh" {
            guard reason != .systemUnavailable else { return }
            appendActivity(.automaticRunDelayed, title: "Archival On Hold",
                detail: reason.archiveDetail + (reason == .archiveVerification ? "" : " Elephanto will continue the pending archive automatically when this condition clears."), job: job, at: date)
            return
        }
        let detail: String
        switch reason {
        case .destinationUnavailable:
            detail = "The scheduled operation is waiting for its saved destination folder to become available."
        case .waitingForACPower:
            detail = "The scheduled operation is waiting for the Mac to return to connected power."
        case .systemUnavailable:
            detail = "The scheduled time passed while the Mac was asleep or Elephanto's scheduler was unavailable."
        case .sourceUnavailable, .archiveLocationUnavailable, .archiveCapacity, .archiveAccess, .archiveVerification, .planPaused:
            detail = reason.archiveDetail
        }
        appendActivity(.automaticRunDelayed, title: "Scheduled Backup Delayed", detail: detail, job: job, at: date)
    }

    private func recordResume(_ reason: ManagedScheduleDelayReason, job: ManagedScheduleJob, at date: Date) {
        let detail: String
        switch reason {
        case .destinationUnavailable:
            detail = "The destination became available, so Elephanto resumed the delayed operation."
        case .waitingForACPower:
            detail = "The Mac returned to connected power, so Elephanto resumed the delayed operation."
        case .systemUnavailable:
            detail = "The Mac or scheduler became available, so Elephanto resumed the missed operation."
        case .sourceUnavailable, .archiveLocationUnavailable, .archiveCapacity, .archiveAccess, .archiveVerification, .planPaused:
            detail = "The condition cleared, so Elephanto resumed the pending operation."
        }
        appendActivity(.automaticRunResumed, title: "Scheduled Backup Resumed", detail: detail, job: job, at: date)
    }

    private func recordDestinationAvailability(_ kind: ElephantoActivityEvent.Kind,
                                               job: ManagedScheduleJob, at date: Date) {
        let directory = job.outputURL.deletingLastPathComponent()
        guard let context = ElephantoLogContext.load(in: directory) else { return }
        let unavailable = kind == .destinationUnavailable
        let detail = unavailable
            ? "The saved destination folder is unavailable at \(context.destination). Restore or reconnect it, or use Modify to select its current location and save the plan. Elephanto will wait without recreating it."
            : "The saved destination folder became available at \(context.destination). Elephanto will check it before retrying; the backup is not yet complete."
        // A delayed Snapshot never launches its worker. Record the incident here
        // using the same lane-scoped journal and diagnostic writer as the worker.
        _ = try? ElephantoActivityHistory.appendIfLatestRelatedKind(
            ElephantoActivityEvent(date: date, kind: kind,
                title: unavailable ? "Destination Folder Unavailable" : "Destination Folder Recovered",
                detail: detail), to: ElephantoActivityHistory.file(in: directory), context: context,
            relatedKinds: [.destinationUnavailable, .destinationRecovered]
        ) { unavailable ? $0 != .destinationUnavailable : $0 == .destinationUnavailable }
    }

    private func appendActivity(_ kind: ElephantoActivityEvent.Kind, title: String, detail: String,
                                job: ManagedScheduleJob, at date: Date) {
        let activity = ElephantoActivityHistory.file(in: job.outputURL.deletingLastPathComponent())
        _ = try? ElephantoActivityHistory.append(
            ElephantoActivityEvent(date: date, kind: kind, title: title, detail: detail), to: activity
        )
    }

    private func resultURL(for job: ManagedScheduleJob) -> URL {
        jobs.appendingPathComponent(job.label + ".result.json")
    }

    @discardableResult private func launch(_ job: ManagedScheduleJob, now: Date, occurrence: Date? = nil) -> Bool {
        guard GlobalBackupControlStore.permitsBackupWork(at: globalBackupControlURL) else { return false }
        guard retryAfter[job.label].map({ now >= $0 }) ?? true else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = job.arguments
        if let occurrence {
            process.arguments! += ["--managed-result", resultURL(for: job).path,
                                   "--managed-fingerprint", job.fingerprint,
                                   "--managed-occurrence", String(occurrence.timeIntervalSince1970)]
        }
        var environment = ProcessInfo.processInfo.environment
        for key in ["ELEPHANTO_CONFIG_PATH", "ELEPHANTO_RUNTIME_CONTROL_PATH", "ELEPHANTO_ACTIVITY_LOG_PATH", "ELEPHANTO_EXCLUSIONS_PATH"] {
            environment.removeValue(forKey: key)
        }
        environment["ELEPHANTO_MANAGED_CHILD"] = "1"
        environment["ELEPHANTO_GLOBAL_CONTROL_PATH"] = globalBackupControlURL.path
        environment["ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY"] = job.outputURL.deletingLastPathComponent().path
        process.environment = environment
        do {
            try FileManager.default.createDirectory(at: job.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Workers persist complete newest-first records directly. An open append
            // descriptor would bypass ordering and retain a replaced log inode.
            try ElephantoDiagnosticLog.normalize(at: job.outputURL)
            try ElephantoDiagnosticLog.normalize(at: job.errorURL)
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            children[job.label] = process
            errorMessages.removeValue(forKey: job.label)
            return true
        } catch {
            report("Could not start the scheduled backup: \(error.localizedDescription)", job: job)
            retryAfter[job.label] = now.addingTimeInterval(10)
            return false
        }
    }

    /// Keep the completion handshake outside transfer code: every normal,
    /// failed and temporary worker exit receives the same durable accounting.
    /// A stable wrapper lock also prevents a restarted manager replaying a
    /// still-running attempt, or overwriting its successful receipt with Busy.
    static func runFiniteAttemptIfRequested() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.contains("--managed-result") else { return }
        guard arguments.count >= 7,
              arguments[arguments.count - 6] == "--managed-result",
              arguments[arguments.count - 4] == "--managed-fingerprint",
              arguments[arguments.count - 2] == "--managed-occurrence",
              ["--daily", "--refresh", "--archive"].contains(arguments[0]),
              let instant = Double(arguments.last!), instant.isFinite else { exit(78) }
        let result = URL(fileURLWithPath: arguments[arguments.count - 5])
        let fingerprint = arguments[arguments.count - 3]
        guard result.path.hasPrefix("/"), result.lastPathComponent.hasSuffix(".result.json"),
              fingerprint.count == 64, fingerprint.allSatisfy({ "0123456789abcdef".contains($0) }) else { exit(78) }
        let occurrence = Date(timeIntervalSince1970: instant)
        let archiveAttempt = arguments.first == "--archive" || arguments.first == "--refresh"
        do { try ArchiveQATrashIsolation.validateWorkerWritePaths(result, result.appendingPathExtension("lock")) }
        catch { exit(78) }
        let fd = open(result.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { exit(75) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == getuid(), info.st_nlink == 1,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); exit(75) }
        let previous = ManagedScheduleResult.read(from: result)
        if previous?.completes(fingerprint: fingerprint, scheduledAt: occurrence, retryFailedArchive: archiveAttempt) == true {
            close(fd); exit(0)
        }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = Array(arguments.dropLast(6))
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.standardOutput
        child.standardError = FileHandle.standardError
        do {
            try child.run()
            child.waitUntilExit()
            let status: Int32 = child.terminationReason == .exit ? child.terminationStatus : 75
            let finished = Date()
            let priorAttempt = previous?.fingerprint == fingerprint && previous?.scheduledAt == occurrence ? previous?.attempt ?? 0 : 0
            var outcome = ManagedScheduleResult(fingerprint: fingerprint, scheduledAt: occurrence, status: status, finishedAt: finished)
            if archiveAttempt, status != 0 {
                outcome.attempt = min(max(priorAttempt, 0) + (status == 75 ? 0 : 1), 64)
                if status != 75 { outcome.retryNotBefore = finished.addingTimeInterval(ManagedScheduleResult.retryDelay(attempt: outcome.attempt ?? 1)) }
            }
            try JSONEncoder().encode(outcome).write(to: result, options: .atomic)
            _ = chmod(result.path, 0o600)
            close(fd); exit(status)
        } catch {
            fputs("Could not retain the scheduled worker outcome: \(error.localizedDescription)\n", stderr)
            close(fd); exit(75)
        }
    }

    private func report(_ message: String, job: ManagedScheduleJob) {
        guard errorMessages[job.label] != message else { return }
        errorMessages[job.label] = message
        let directory = job.outputURL.deletingLastPathComponent()
        let activity = ElephantoActivityHistory.file(in: directory)
        let config = (try? Data(contentsOf: job.configURL)).flatMap { try? JSONDecoder().decode(BackupConfig.self, from: $0) }
        let context = config.map(ElephantoLogContext.init(config:)) ?? ElephantoLogContext.load(in: directory)
        if let context, context.source.hasPrefix("/"), context.destination.hasPrefix("/"),
           !URL(fileURLWithPath: context.source).lastPathComponent.isEmpty {
            // These failures happen before any worker can retain an outcome.
            // Preserve the saved lane identity and operation, without inventing
            // a file transfer or concealing the error behind older structured rows.
            let mode: SyncHistoryMode = job.arguments.first == "--archive" || job.arguments.first == "--refresh"
                ? .archive : job.isLive ? .live : .snapshot
            try? SyncHistoryStore.recordRun(in: directory,
                planName: URL(fileURLWithPath: context.source).lastPathComponent, mode: mode,
                destination: context.destination, status: .failed, summary: message)
        }
        _ = try? ElephantoActivityHistory.append(ElephantoActivityEvent(date: Date(), kind: .backupFailed,
            title: "Background Schedule Needs Attention", detail: message), to: activity)
        try? ElephantoDiagnosticLog.prepend(message, to: job.errorURL)
        fputs("\(Date()): \(job.label): \(message)\n", stderr)
    }
}
