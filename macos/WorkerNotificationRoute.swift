import Foundation
import AppKit
import Darwin

/// Includes the UI and the in-bundle updater helper, even while waiting for the UI to quit.
enum AppInstanceLifetime {
    struct Instance {
        let app: URL
        let executable: URL
        let appIdentity: WorkerAppLifetime.Identity
        let executableIdentity: WorkerAppLifetime.Identity

        var exists: Bool {
            WorkerAppLifetime.Identity(app, directory: true) == appIdentity
                && WorkerAppLifetime.Identity(executable, executable: true) == executableIdentity
                && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
        }
    }

    static func instance(executableURL: URL?) -> Instance? {
        guard let executableURL else { return nil }
        let executable = executableURL.resolvingSymlinksInPath().standardizedFileURL
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              app.pathExtension == "app",
              !app.pathComponents.contains(where: { [".Trash", ".Trashes"].contains($0) }),
              let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
              identifier == "com.harishchandu.elephanto" || identifier.hasPrefix("com.harishchandu.elephanto."),
              WorkerAppLifetime.isInstalledReleaseOwner(app: app, identifier: identifier)
                || app.path.hasPrefix("/Volumes/"),
              bundle.executableURL?.standardizedFileURL.path == executable.path,
              let appIdentity = WorkerAppLifetime.Identity(app, directory: true),
              let executableIdentity = WorkerAppLifetime.Identity(executable, executable: true) else { return nil }
        return Instance(app: app, executable: executable, appIdentity: appIdentity, executableIdentity: executableIdentity)
    }

    static let current = instance(executableURL: Bundle.main.executableURL)
    private static let lock = NSLock()
    private static var replacing = false
    private static var replacementInstance: Instance?
    private static var timer: DispatchSourceTimer?
    private static let children = OwnedProcesses()

    /// Register before returning from launch so deletion cannot orphan a restore/update tool.
    final class OwnedProcesses {
        private let lock = NSLock()
        private var processes: [Process] = []

        func run(_ process: Process, ownerIsPresent: () -> Bool) throws {
            lock.lock()
            defer { lock.unlock() }
            guard ownerIsPresent() else { throw POSIXError(.ECANCELED) }
            processes.removeAll { !$0.isRunning }
            try process.run()
            processes.append(process)
        }

        @discardableResult
        func cancelIfOwnerMissing(_ ownerIsPresent: () -> Bool) -> Bool {
            guard !ownerIsPresent() else { return false }
            cancelAll()
            return true
        }

        private func cancelAll() {
            lock.lock()
            let active = processes.filter(\.isRunning)
            processes.removeAll()
            lock.unlock()
            for process in active { kill(process.processIdentifier, SIGKILL) }
            for process in active { process.waitUntilExit() }
        }
    }

    static func runOwnedProcess(_ process: Process) throws {
        try children.run(process) {
            lock.lock()
            defer { lock.unlock() }
            return (replacementInstance ?? current)?.exists == true
        }
    }

    static func enforceBeforeDispatch() {
        guard let current, current.exists else { exit(78) }
        let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.elephanto.app-lifetime"))
        monitor.schedule(deadline: .now() + 0.05, repeating: 0.05)
        monitor.setEventHandler {
            lock.lock()
            let removed = !replacing && !(replacementInstance ?? current).exists
            lock.unlock()
            if removed {
                children.cancelIfOwnerMissing { false }
                _exit(78)
            }
        }
        timer = monitor
        monitor.resume()
    }

    /// Only the helper's validated atomic replacement may move its own live bundle.
    static func beginValidatedReplacement(of app: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let current, current.exists, current.app.path == app.resolvingSymlinksInPath().standardizedFileURL.path else {
            return false
        }
        replacing = true
        return true
    }

    static func finishValidatedReplacement(at app: URL) {
        lock.lock()
        defer { lock.unlock() }
        replacementInstance = instance(executableURL: Bundle(url: app)?.executableURL)
        replacing = false
    }
}

/// Every unmodified worker entry point belongs to one enclosing app instance.
/// Quitting the UI is allowed; removing/moving/replacing that instance ends its work.
enum WorkerAppLifetime {
    static func isInstalledReleaseOwner(app: URL, identifier: String) -> Bool {
        guard identifier == "com.harishchandu.elephanto" else { return true }
        let parent = app.deletingLastPathComponent().path
        return parent == "/Applications"
            || parent == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    }
    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL, directory: Bool = false, executable: Bool = false) {
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else { return nil }
            if executable {
                guard access(url.path, X_OK) == 0,
                      let file = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? file.close() }
                guard let magic = try? file.read(upToCount: 4),
                      [Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xfe, 0xed, 0xfa, 0xcf]),
                       Data([0xce, 0xfa, 0xed, 0xfe]), Data([0xfe, 0xed, 0xfa, 0xce]),
                       Data([0xca, 0xfe, 0xba, 0xbe]), Data([0xbe, 0xba, 0xfe, 0xca]),
                       Data([0xca, 0xfe, 0xba, 0xbf]), Data([0xbf, 0xba, 0xfe, 0xca])].contains(magic) else { return nil }
            }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    struct Owner {
        let app: URL
        let mainExecutable: URL
        let workerExecutable: URL
        let appIdentity: Identity
        let mainIdentity: Identity
        let workerIdentity: Identity

        var exists: Bool {
            Identity(app, directory: true) == appIdentity
                && Identity(mainExecutable, executable: true) == mainIdentity
                && Identity(workerExecutable, executable: true) == workerIdentity
                && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
        }
    }

    static func owner(executableURL: URL?) -> Owner? {
        guard let executableURL else { return nil }
        let executable = executableURL.resolvingSymlinksInPath().standardizedFileURL
        let workerApp = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let loginItems = workerApp.deletingLastPathComponent()
        let library = loginItems.deletingLastPathComponent()
        let contents = library.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard executable.lastPathComponent == "ElephantoWorker",
              executable.deletingLastPathComponent().lastPathComponent == "MacOS",
              executable.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Contents",
              workerApp.lastPathComponent == "ElephantoWorker.app",
              loginItems.lastPathComponent == "LoginItems", library.lastPathComponent == "Library",
              contents.lastPathComponent == "Contents", app.pathExtension == "app",
              !app.pathComponents.contains(where: { [".Trash", ".Trashes"].contains($0) }),
              let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
              identifier == "com.harishchandu.elephanto" || identifier.hasPrefix("com.harishchandu.elephanto."),
              isInstalledReleaseOwner(app: app, identifier: identifier),
              let main = bundle.executableURL,
              main.deletingLastPathComponent().standardizedFileURL.path == app.appendingPathComponent("Contents/MacOS").path,
              let appIdentity = Identity(app, directory: true), let mainIdentity = Identity(main, executable: true),
              let workerIdentity = Identity(executable, executable: true) else { return nil }
        return Owner(app: app, mainExecutable: main, workerExecutable: executable,
                     appIdentity: appIdentity, mainIdentity: mainIdentity, workerIdentity: workerIdentity)
    }

    static let current = owner(executableURL: Bundle.main.executableURL)
    private static var timer: DispatchSourceTimer?

    static func enforceBeforeDispatch() {
        guard let current, current.exists else {
            fputs("ElephantoWorker requires its enclosing Elephanto application.\n", stderr)
            exit(78)
        }
        // Guardians manage their own child cancellation before releasing their lock.
        guard !CommandLine.arguments.contains("--guarded-transfer") else { return }
        let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.elephanto.owner-lifetime"))
        monitor.schedule(deadline: .now() + 0.05, repeating: 0.05)
        monitor.setEventHandler {
            if !current.exists {
                fputs("Owning Elephanto app was removed or replaced; stopping worker.\n", stderr)
                // Avoid AppKit/Live atexit handlers blocking on the main thread.
                _exit(78)
            }
        }
        timer = monitor
        monitor.resume()
    }
}

/// Keep background feedback in the same app bundle that owns the worker.
/// A bare URL can launch a different registered development or installed copy.
enum WorkerNotificationRoute {
    static let notificationName = Notification.Name("com.elephanto.worker.feedback")

    static func ownerURL(executableURL: URL?) -> URL? {
        guard let executableURL else { return nil }
        let executable = executableURL.resolvingSymlinksInPath().standardizedFileURL
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let immediateApp = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS",
              contents.lastPathComponent == "Contents",
              immediateApp.pathExtension == "app" else { return nil }

        // The background worker is embedded as:
        // Elephanto.app/Contents/Library/LoginItems/ElephantoWorker.app.
        // Route feedback to the outer app so Live events never launch a helper UI.
        let loginItems = immediateApp.deletingLastPathComponent()
        let library = loginItems.deletingLastPathComponent()
        let outerContents = library.deletingLastPathComponent()
        let outerApp = outerContents.deletingLastPathComponent()
        if loginItems.lastPathComponent == "LoginItems",
           library.lastPathComponent == "Library",
           outerContents.lastPathComponent == "Contents",
           outerApp.pathExtension == "app" {
            return outerApp
        }
        return immediateApp
    }

    /// Deliver only to a running owner. A background backup must not reopen an
    /// app the user closed, especially when an old worker lives in a backup copy.
    @discardableResult
    static func deliverIfRunning(
        executableURL: URL?, callbackURL: String,
        runningBundleURLs: [URL] = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL),
        post: (String, String) -> Void = { owner, callback in
            DistributedNotificationCenter.default().postNotificationName(
                notificationName, object: owner, userInfo: ["callback": callback],
                deliverImmediately: true
            )
        }
    ) -> Bool {
        guard let app = ownerURL(executableURL: executableURL) else { return false }
        guard runningBundleURLs.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == app.path
        }) else { return false }
        post(app.path, callbackURL)
        return true
    }
}
