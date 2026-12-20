import AppKit
import Combine
import Foundation
import CoreServices
import Darwin

/// One visible measurement shared by Dashboard and cleanup sheets. Notifications
/// invalidate hidden data without starting disk work until a card is visible.
@MainActor
final class TrashMeasurementStore: ObservableObject {
    static let shared = TrashMeasurementStore(onTrashEmptied: { ElephantoSoundPlayer.playTrashEmptied() })
    @Published private(set) var snapshot: CacheTrashService.Snapshot?
    @Published private(set) var measuredAt: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var measuringBytes: Int64 = 0
    @Published private(set) var measurementFailed = false
    @Published private(set) var measurementAccessDenied = false
    struct EmptyingResult {
        let title: String
        let detail: String
        let succeeded: Bool
        var elapsedSeconds: TimeInterval = 0
        var checkmarkCue: ElephantoCheckmarkCue? = nil
    }
    @Published private(set) var emptyingProgress: CacheTrashService.EmptyProgress?
    @Published private(set) var emptyingResult: EmptyingResult?
    @Published private(set) var emptyingElapsedSeconds: TimeInterval = 0
    @Published private(set) var emptyingCancellationRequested = false
    @Published private(set) var emptyingWaitingForFilesystem = false
    private var emptyingRun: UUID?
    typealias EmptyOperation = @Sendable (CacheTrashService.Snapshot, @Sendable (CacheTrashService.EmptyProgress) -> Void) throws -> CacheTrashService.EmptyProgress
    private struct EmptyWork: Sendable {
        let isEmpty: Bool
        let progress: CacheTrashService.EmptyProgress
    }
    private var emptyingWorker: Task<Result<EmptyWork, Error>, Never>?
    private var emptyingHeartbeat: Task<Void, Never>?
    private var lastEmptyingProgressAt: TimeInterval = 0
    private let empty: EmptyOperation
    private let measure: @Sendable (@Sendable (Int64) -> Void) throws -> CacheTrashService.Snapshot
    private let now: () -> Date
    private let onTrashEmptied: () -> Void
    private var observers = 0
    private var cacheCleanupSizingRuns: Set<UUID> = []
    private var needsPostCleanupRead = false
    var isSizingForCacheCleanup: Bool { !cacheCleanupSizingRuns.isEmpty || needsPostCleanupRead }
    private var dirty = true
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private var notifications: [AnyCancellable] = []
    private let watchLocation: (@Sendable () throws -> URL)?
    private var observation: TrashDirectoryObservation?
    private var observationKey: ObservationKey?
    private var observationGeneration = UUID()
    private var observationRetry: Task<Void, Never>?
    private var observationDebounce: Task<Void, Never>?
    private struct ObservationKey: Equatable {
        let path: String
        let device: UInt64
        let inode: UInt64
    }

    init(measure: (@Sendable () throws -> CacheTrashService.Snapshot)? = nil,
         empty: @escaping EmptyOperation = { try CacheTrashService.empty($0, onProgress: $1) },
         now: @escaping () -> Date = Date.init, observeNotifications: Bool = true,
         watchRoot: URL? = nil, onTrashEmptied: @escaping () -> Void = {}) {
        if let measure { self.measure = { _ in try measure() } }
        else { self.measure = { try CacheTrashService.measure(onProgress: $0) } }
        self.empty = empty; self.now = now
        self.onTrashEmptied = onTrashEmptied
        if let watchRoot { watchLocation = { watchRoot } }
        else if measure == nil && observeNotifications { watchLocation = { try CacheTrashService.root() } }
        else { watchLocation = nil } // Custom/isolated readers never implicitly watch the real Trash.
        if observeNotifications {
            for name in [NSApplication.didBecomeActiveNotification, .elephantoTrashContentsDidChange] {
                notifications.append(NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.invalidate() }
                })
            }
        }
    }

    func attach() {
        observers += 1
        if observers == 1 { startObservation() }
        if !isRefreshing, measuredAt.map({ now().timeIntervalSince($0) >= 30 }) ?? true { dirty = true }
        refreshIfNeeded()
    }

    func detach() {
        observers = max(0, observers - 1)
        guard observers == 0 else { return }
        stopObservation()
        guard cacheCleanupSizingRuns.isEmpty, !needsPostCleanupRead else {
            refreshIfNeeded()
            return
        }
        generation = UUID(); task?.cancel(); task = nil
        isRefreshing = false; dirty = true
    }

    func invalidate() {
        dirty = true
        if observers > 0 { _ = reconcileObservation() }
        refreshIfNeeded()
    }

    /// Overlap a read-only scan with the confirmed cache move, even before the
    /// receipt is visible. A read taken during the move cannot authorize Empty Trash.
    func beginCacheCleanupSizing(_ run: UUID) {
        guard cacheCleanupSizingRuns.insert(run).inserted else { return }
        dirty = true
        observationDebounce?.cancel(); observationDebounce = nil
        refreshIfNeeded(cleanupPreview: true)
    }

    func endCacheCleanupSizing(_ run: UUID) {
        guard cacheCleanupSizingRuns.remove(run) != nil, cacheCleanupSizingRuns.isEmpty else { return }
        needsPostCleanupRead = true
        dirty = true
        observationDebounce?.cancel(); observationDebounce = nil
        refreshIfNeeded()
    }

    private func startObservation() {
        guard watchLocation != nil else { return }
        _ = reconcileObservation()
        observationRetry = Task { [weak self] in
            var delay: Double = 1
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.observers > 0 else { return }
                if self.reconcileObservation() { self.dirty = true; self.refreshIfNeeded() }
                // Healthy observation needs only a cheap root-identity check, not a tree scan.
                delay = self.observation == nil ? min(30, delay * 2) : 2
            }
        }
    }

    private func stopObservation() {
        observationGeneration = UUID()
        observationRetry?.cancel(); observationRetry = nil
        observationDebounce?.cancel(); observationDebounce = nil
        observation?.cancel(); observation = nil; observationKey = nil
    }

    @discardableResult private func reconcileObservation() -> Bool {
        guard observers > 0, let watchLocation else { return false }
        let root = try? watchLocation()
        var info = stat()
        let key: ObservationKey?
        if let root, root.isFileURL, lstat(root.path, &info) == 0,
           info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid() {
            key = .init(path: root.standardizedFileURL.path, device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
        } else { key = nil }
        if observation != nil && observationKey == key { return false }
        let changed = observationKey != key
        observationGeneration = UUID()
        observation?.cancel(); observation = nil; observationKey = nil
        guard let root, let key else { return changed }
        let token = observationGeneration
        observation = TrashDirectoryObservation(root: root) { [weak self] rootChanged in
            Task { @MainActor [weak self] in
                guard let self, self.observers > 0, self.observationGeneration == token else { return }
                self.directoryChanged(rootChanged: rootChanged)
            }
        }
        if observation != nil { observationKey = key }
        return changed || observation != nil
    }

    private func directoryChanged(rootChanged: Bool) {
        // Known-stale data cannot authorize confirmation during the debounce interval.
        dirty = true
        if rootChanged {
            observationGeneration = UUID()
            observation?.cancel(); observation = nil; observationKey = nil
            _ = reconcileObservation()
        }
        guard emptyingRun == nil, cacheCleanupSizingRuns.isEmpty else { return }
        isRefreshing = true // Includes the queued read; the cached footer stays visually quiet.
        observationDebounce?.cancel()
        observationDebounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, self.observers > 0, !Task.isCancelled else { return }
            self.observationDebounce = nil
            self.refreshIfNeeded()
        }
    }

    func captureForConfirmation() -> CacheTrashService.Snapshot? {
        guard emptyingRun == nil, cacheCleanupSizingRuns.isEmpty, !needsPostCleanupRead,
              !isRefreshing, !dirty, !measurementFailed,
              let snapshot, snapshot.complete, !snapshot.exceedsEmptyingBudget, !snapshot.items.isEmpty else { return nil }
        return snapshot
    }

    /// Only the separately confirmed snapshot is passed here. Keep the operation
    /// shared across cards so reopening a page cannot start a second deletion.
    func emptyConfirmed(_ captured: CacheTrashService.Snapshot) {
        guard emptyingRun == nil, cacheCleanupSizingRuns.isEmpty, !needsPostCleanupRead else { return }
        let run = UUID(); emptyingRun = run; emptyingResult = nil
        observationDebounce?.cancel(); observationDebounce = nil
        generation = UUID(); task?.cancel(); task = nil; isRefreshing = false; dirty = true
        let started = ProcessInfo.processInfo.systemUptime
        emptyingElapsedSeconds = 0; emptyingCancellationRequested = false; emptyingWaitingForFilesystem = false
        lastEmptyingProgressAt = started
        emptyingProgress = .init(completed: 0, total: captured.items.count)
        let empty = self.empty
        let reportProgress: @Sendable (CacheTrashService.EmptyProgress) -> Void = { [self] progress in
            Task { @MainActor [self] in
                guard self.emptyingRun == run,
                      progress.removedNodes >= (self.emptyingProgress?.removedNodes ?? 0),
                      progress.elapsedSeconds >= (self.emptyingProgress?.elapsedSeconds ?? 0),
                      progress.completed >= (self.emptyingProgress?.completed ?? 0) else { return }
                self.emptyingProgress = progress
                self.lastEmptyingProgressAt = ProcessInfo.processInfo.systemUptime
                self.emptyingWaitingForFilesystem = false
            }
        }
        let worker = Task.detached(priority: .utility) {
            Result {
                let progress = try empty(captured, reportProgress)
                return EmptyWork(isEmpty: CacheTrashService.isEmptyAfterRemoval(captured.root), progress: progress)
            }
        }
        emptyingWorker = worker
        emptyingHeartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.emptyingRun == run else { return }
                let instant = ProcessInfo.processInfo.systemUptime
                self.emptyingElapsedSeconds = max(0, instant - started)
                self.emptyingWaitingForFilesystem = instant - self.lastEmptyingProgressAt >= 10
            }
        }
        Task {
            let result = await worker.value
            guard emptyingRun == run else { return }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
            emptyingHeartbeat?.cancel(); emptyingHeartbeat = nil; emptyingWorker = nil
            emptyingElapsedSeconds = elapsed; emptyingWaitingForFilesystem = false
            emptyingRun = nil; emptyingProgress = nil
            switch result {
            case .success(let work):
                let empty = work.isEmpty
                let completed = work.progress.completed == captured.items.count
                emptyingResult = .init(title: empty ? "Trash emptied" : "Confirmed Trash items deleted",
                    detail: "\(work.progress.completed.formatted()) confirmed entries finished; \(work.progress.removedNodes.formatted()) files, folders and links removed. New top-level arrivals are kept.",
                    succeeded: completed, elapsedSeconds: elapsed,
                    checkmarkCue: completed && empty && work.progress.removedNodes > 0 ? ElephantoCheckmarkCue() : nil)
                if completed && empty && !captured.items.isEmpty { onTrashEmptied() }
            case .failure(let error):
                let failure = error as? CacheTrashService.EmptyFailure
                let cancelled = failure?.underlying is CancellationError || error is CancellationError
                emptyingResult = .init(title: cancelled ? "Emptying Trash stopped" : "Could not finish emptying Trash",
                    detail: "\(failure?.completed ?? 0) of \(captured.items.count) confirmed entries finished; \(failure?.removedNodes ?? 0) files, folders and links removed. "
                        + (cancelled ? "Already deleted items cannot be restored. Review remaining items before emptying again." : failure?.underlying.localizedDescription ?? error.localizedDescription),
                    succeeded: false, elapsedSeconds: elapsed)
            }
            emptyingCancellationRequested = false
            invalidate()
            NotificationCenter.default.post(name: .elephantoTrashContentsDidChange, object: nil)
        }
    }

    /// Cancellation is cooperative. Retain ownership until the worker returns;
    /// an individual blocked filesystem call cannot be interrupted safely.
    func cancelEmptying() {
        guard emptyingRun != nil, !emptyingCancellationRequested else { return }
        emptyingCancellationRequested = true
        emptyingWorker?.cancel()
    }

    private func refreshIfNeeded(cleanupPreview: Bool = false) {
        guard emptyingRun == nil, dirty, task == nil, observationDebounce == nil,
              cleanupPreview || cacheCleanupSizingRuns.isEmpty,
              cleanupPreview || needsPostCleanupRead || observers > 0 else { return }
        let isPostCleanupRead = !cleanupPreview && needsPostCleanupRead
        dirty = false; isRefreshing = true; measuringBytes = 0
        let token = UUID(); generation = token
        let measure = measure
        let report: @Sendable (Int64) -> Void = { [weak self] bytes in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.isRefreshing else { return }
                self.measuringBytes = max(self.measuringBytes, bytes)
            }
        }
        task = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { Result { try measure(report) } }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.task = nil
            switch result {
            case .success(let value):
                self.measurementAccessDenied = value.accessDenied
                self.snapshot = value; self.measuredAt = self.now(); self.measurementFailed = false
            case .failure(let error):
                self.measurementAccessDenied = StorageReadFailure.isPermissionFailure(error)
                // Keep the last displayed amount while clearly marking it stale.
                self.measurementFailed = true
            }
            if isPostCleanupRead && !self.dirty { self.needsPostCleanupRead = false }
            self.refreshIfNeeded() // coalesce invalidations during the read
            if self.task == nil && self.observationDebounce == nil && self.cacheCleanupSizingRuns.isEmpty {
                self.isRefreshing = false
            }
        }
    }

    deinit {
        observationRetry?.cancel(); observationDebounce?.cancel(); observation?.cancel()
    }
}

/// One read-only recursive stream. Its callback context is retained by CoreServices
/// until the stream is invalidated/released; queued callbacks carry no raw Store pointer.
private final class TrashDirectoryObservation {
    private final class Callback {
        let changed: @Sendable (Bool) -> Void
        init(_ changed: @escaping @Sendable (Bool) -> Void) { self.changed = changed }
    }
    private let callback: Callback
    private let queue = DispatchQueue(label: "com.elephanto.trash-observation", qos: .utility)
    private var stream: FSEventStreamRef?
    init?(root: URL, changed: @escaping @Sendable (Bool) -> Void) {
        callback = Callback(changed)
        var context = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Callback>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Callback>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let receive: FSEventStreamCallback = { _, info, count, _, flags, _ in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            let rootChanged = (0..<count).contains { flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 }
            callback.changed(rootChanged)
        }
        stream = FSEventStreamCreate(kCFAllocatorDefault, receive, &context,
            [root.standardizedFileURL.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else { cancel(); return nil }
    }
    func cancel() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
    }
    deinit { cancel() }
}
