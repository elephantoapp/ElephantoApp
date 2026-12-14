import AppKit

// Requested QA isolation is admitted before lifetime, scheduler, history or backup dispatch.
ArchiveQATrashIsolation.enforceWorkerPreflight()

WorkerAppLifetime.enforceBeforeDispatch()

BackgroundScheduleManager.runFiniteAttemptIfRequested()

// Internal transfer guardians need no AppKit registration or launch side effects.
runGuardedTransferIfRequested()

// The long-running scheduler registers as a background AppKit application for
// process UI presentation. Short-lived backup workers have no UI: initializing
// NSApplication can synchronously wait ~20 seconds for launch disclosure via TCC,
// before any backup runs. Keep that presentation work off their critical path.
if CommandLine.arguments.contains("--manage-schedules") {
    let workerApplication = NSApplication.shared
    workerApplication.setActivationPolicy(.prohibited)
    if let iconFile = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String {
        let iconName = (iconFile as NSString).deletingPathExtension
        let iconExtension = (iconFile as NSString).pathExtension
        let iconURL = Bundle.main.url(
            forResource: iconName,
            withExtension: iconExtension.isEmpty ? "icns" : iconExtension
        )
        if let iconURL, let icon = NSImage(contentsOf: iconURL) {
            workerApplication.applicationIconImage = icon
        }
    }
    if !workerApplication.isRunning { workerApplication.finishLaunching() }
}

// Command-line entry point for ElephantoWorker; all validation and mode routing live in runWorker().
if CommandLine.arguments.contains("--manage-schedules") {
    let root = argumentValue(after: "--scheduler-root").map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? home.appendingPathComponent("Library/Application Support/Elephanto")
    let legacy = argumentValue(after: "--legacy-agents").map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? home.appendingPathComponent("Library/LaunchAgents")
    BackgroundScheduleManager(jobs: root.appendingPathComponent("ScheduleJobs"),
        legacyAgents: legacy, executable: Bundle.main.executableURL!).run()
} else {
    runWorker()
}
