import Foundation
import Darwin

/// A profile-wide backup gate, separate from every plan's pause and stop state.
/// The app, scheduler and workers read the same private file before starting work.
enum GlobalBackupControlStore {
    struct State: Codable, Equatable, Sendable {
        var isPaused: Bool
        var changedAt: Date
        var transitionID: String? = nil
    }

    static func url(exclusionsURL: URL,
                    environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["ELEPHANTO_GLOBAL_CONTROL_PATH"], path.hasPrefix("/"), path != "/" {
            return URL(fileURLWithPath: path)
        }
        return exclusionsURL.deletingLastPathComponent().appendingPathComponent("global-backup-control.json")
    }

    static func url(home: URL,
                    environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        url(exclusionsURL: home.appendingPathComponent("Library/Application Support/Elephanto/backup-exclusions.json"),
            environment: environment)
    }

    /// Missing preferences mean active; unreadable or invalid preferences never mean active.
    static func read(at url: URL) throws -> State? {
        // A default read must not create a profile directory or lock, including
        // read-only/native-render fixtures that never saved this preference.
        var metadata = stat()
        if lstat(url.path, &metadata) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let data = try RuntimeControlStore.read(from: url) else { return nil }
        return try JSONDecoder().decode(State.self, from: data)
    }

    static func permitsBackupWork(at url: URL) -> Bool {
        do { return try read(at: url)?.isPaused != true }
        catch { return false }
    }

    @discardableResult
    static func setPaused(_ paused: Bool, at url: URL, now: Date = Date()) throws -> State {
        try updatePaused(paused, at: url, now: now).state
    }

    /// Decide whether this is a transition under the same lock as the write.
    /// Repeated clicks and a stale second controller must not invent events.
    static func updatePaused(_ paused: Bool, at url: URL, now: Date = Date()) throws -> (state: State, changed: Bool) {
        let state = State(isPaused: paused, changedAt: now, transitionID: UUID().uuidString)
        var changed = false
        // A malformed existing preference can be explicitly repaired from Settings.
        let data = try RuntimeControlStore.update(at: url) { previous in
            if let previous, let saved = try? JSONDecoder().decode(State.self, from: previous), saved.isPaused == paused {
                return previous
            }
            changed = previous != nil || paused
            return try JSONEncoder().encode(state)
        }
        return (try JSONDecoder().decode(State.self, from: data), changed)
    }
}
