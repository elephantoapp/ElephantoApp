import AppKit
import AudioToolbox
import Foundation

/// AppKit sounds users can choose for controls and successful actions.
/// Tink is intentionally excluded from the supported choices.
enum ElephantoControlSound: String, CaseIterable, Identifiable {
    case frog = "Frog"
    case pop = "Pop"
    case purr = "Purr"
    case submarine = "Submarine"
    case glass = "Glass"
    case sugarcane = "Sugarcane"

    static let legacyCrispyChipsName = "Crispy Chips"

    var id: String { rawValue }
    var title: String { rawValue }

    static func selected(from defaults: UserDefaults = .standard) -> ElephantoControlSound {
        selected(fromStoredName: defaults.string(forKey: "controlSoundName"))
    }

    static func selected(fromStoredName stored: String?) -> ElephantoControlSound {
        if stored == legacyCrispyChipsName { return .sugarcane }
        guard let stored, let sound = ElephantoControlSound(rawValue: stored) else {
            return .sugarcane
        }
        return sound
    }
}

/// Bundled interface sounds that are retained for the duration of playback.
enum ElephantoSoundCue: String {
    case appLaunch = "AppLaunch"
    case sugarcane = "Sugarcane"

    var fileExtension: String {
        switch self {
        case .sugarcane: "wav"
        case .appLaunch: "mp3"
        }
    }
}

/// The serial queue owns its short-sound handles. Cold audio service setup and
/// decoding must not delay a button's main-actor action or layout publication.
final class ElephantoControlAudio: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.elephanto.control-audio", qos: .userInitiated)
    private var sounds: [URL: SystemSoundID] = [:]
    private let playbackOverride: (@Sendable (URL?) -> Void)?
    private let completionPlaybackOverride: (@Sendable (URL?, @escaping @Sendable () -> Void) -> Void)?

    init(playbackOverride: (@Sendable (URL?) -> Void)? = nil) {
        self.playbackOverride = playbackOverride
        completionPlaybackOverride = nil
    }

    init(completionPlaybackOverride: @escaping @Sendable (URL?, @escaping @Sendable () -> Void) -> Void) {
        playbackOverride = nil
        self.completionPlaybackOverride = completionPlaybackOverride
    }

    func enqueue(_ url: URL?, completion: @escaping @Sendable () -> Void = {}) {
        queue.async { [self] in
            if let completionPlaybackOverride { completionPlaybackOverride(url, completion); return }
            if let playbackOverride { playbackOverride(url); completion(); return }
            guard let url else {
                AudioServicesPlaySystemSoundWithCompletion(kSystemSoundID_UserPreferredAlert, completion); return
            }
            var sound = sounds[url] ?? 0
            if sound == 0 {
                guard AudioServicesCreateSystemSoundID(url as CFURL, &sound) == noErr else {
                    AudioServicesPlaySystemSoundWithCompletion(kSystemSoundID_UserPreferredAlert, completion); return
                }
                sounds[url] = sound
            }
            AudioServicesPlaySystemSoundWithCompletion(sound, completion)
        }
    }

    deinit { for sound in sounds.values { AudioServicesDisposeSystemSoundID(sound) } }
}

@MainActor
enum ElephantoSoundPlayer {
    private static var activeSounds: [ElephantoSoundCue: NSSound] = [:]
    private static let controlAudio = ElephantoControlAudio()
    private static var fadeTasks: [ElephantoSoundCue: Task<Void, Never>] = [:]
    private static var didHandleWelcomeOpeningCue = false

    /// Lets interaction tests verify sound requests without depending on audio hardware.
    static var debugInteractionHook: (() -> Void)?
    static var debugPlaybackTimingHook: ((TimeInterval) -> Void)?
    /// Replaces rejection playback in native interaction fixtures, keeping QA silent.
    static var debugInputRejectionPlaybackHook: (() -> Void)?

    private struct ControlActivation {
        let event: NSEvent?
        var requestedSound = false
    }
    private static var activations: [ControlActivation] = []

    /// One accepted control action owns one cue, including existing explicit
    /// callers nested in its callback. A new event inside a modal dialog owns
    /// its own cue. Value setters can play after applying the new preference.
    static func performControlActivation<Result>(automaticSound: Bool = true,
        afterAction: Bool = false, defaults: UserDefaults = .standard,
        _ action: () throws -> Result) rethrows -> Result {
        let index = activations.count
        activations.append(ControlActivation(event: NSApp.currentEvent))
        defer { activations.removeLast() }
        if automaticSound && !afterAction { playSelected(defaults: defaults) }
        let result = try action()
        if automaticSound && afterAction && !activations[index].requestedSound { playSelected(defaults: defaults) }
        return result
    }

    static let launchFadeInDuration: TimeInterval = 0.12
    static let launchFadeOutDuration: TimeInterval = 0.55
    static let launchPlaybackDuration: TimeInterval = 4
    static let launchMaximumVolume: Float = 0.35

    static func resourceURL(for cue: ElephantoSoundCue, bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: cue.rawValue, withExtension: cue.fileExtension)
    }

    static func play(_ cue: ElephantoSoundCue, bundle: Bundle = .main) {
        guard let url = resourceURL(for: cue, bundle: bundle),
              let sound = NSSound(contentsOf: url, byReference: false) else {
            NSSound.beep()
            return
        }
        activeSounds[cue]?.stop()
        activeSounds[cue] = sound
        sound.play()
    }

    /// The first-use cue is separate from the recurring launch default.
    /// Preserve an existing explicit Off and never replay on remount.
    static func playWelcomeOpeningCue(defaults: UserDefaults = .standard) {
        guard !didHandleWelcomeOpeningCue else { return }
        didHandleWelcomeOpeningCue = true
        guard AppLaunchSound.isPermitted(.welcome, defaults: defaults) else { return }
        playLaunch()
    }

    static func stopLaunch() {
        fadeTasks.removeValue(forKey: .appLaunch)?.cancel()
        activeSounds.removeValue(forKey: .appLaunch)?.stop()
    }

    /// Starts the bundled opening cue with a short volume ramp.
    static func playLaunch(bundle: Bundle = .main) {
        let sound = resourceURL(for: .appLaunch, bundle: bundle)
            .flatMap { NSSound(contentsOf: $0, byReference: false) }
        stopLaunch()
        guard let sound, sound.duration > 0 else { return }

        activeSounds[.appLaunch] = sound
        sound.volume = 0
        let duration = min(sound.duration, launchPlaybackDuration)
        let startedAt = ProcessInfo.processInfo.systemUptime
        sound.play()

        fadeTasks[.appLaunch] = Task { @MainActor in
            while !Task.isCancelled, sound.isPlaying {
                let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                guard elapsed < duration else {
                    sound.volume = 0
                    sound.stop()
                    break
                }
                sound.volume = launchMaximumVolume * fadeVolume(
                    elapsed: elapsed, duration: duration,
                    fadeIn: launchFadeInDuration, fadeOut: launchFadeOutDuration
                )
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            guard !Task.isCancelled else { return }
            activeSounds.removeValue(forKey: .appLaunch)
            fadeTasks.removeValue(forKey: .appLaunch)
        }
    }

    static func fadeVolume(elapsed: TimeInterval, duration: TimeInterval,
                           fadeIn: TimeInterval, fadeOut: TimeInterval) -> Float {
        let fadeInLevel = fadeIn > 0 ? min(max(elapsed / fadeIn, 0), 1) : 1
        let remaining = duration - elapsed
        let fadeOutLevel = fadeOut > 0 ? min(max(remaining / fadeOut, 0), 1) : 1
        return Float(min(fadeInLevel, fadeOutLevel))
    }

    static func playSelected(defaults: UserDefaults = .standard, audio: ElephantoControlAudio? = nil) {
        let timingHook = debugPlaybackTimingHook
        let started = timingHook == nil ? 0 : ProcessInfo.processInfo.systemUptime
        defer { timingHook?(ProcessInfo.processInfo.systemUptime - started) }
        if let current = activations.last, current.event === NSApp.currentEvent {
            guard !activations.contains(where: { $0.event === current.event && $0.requestedSound }) else { return }
            for index in activations.indices where activations[index].event === current.event {
                activations[index].requestedSound = true
            }
        }
        debugInteractionHook?()
        guard soundsAreEnabled(in: defaults) else { return }
        let cue = StorageMapDialSound.beginControlCue()
        (audio ?? controlAudio).enqueue(controlResourceURL(for: ElephantoControlSound.selected(from: defaults))) {
            Task { @MainActor in StorageMapDialSound.endControlCue(cue) }
        }
    }

    static func soundsAreEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "controlSoundsEnabled") == nil
            || defaults.bool(forKey: "controlSoundsEnabled")
    }

    private static let finderMoveToTrashSound: URL? = {
        let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif")
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }()

    /// Move completion uses Finder's move cue, not the distinct Empty Trash cue.
    static func playTrashMoved(didMove: Bool, defaults: UserDefaults = .standard, audio: ElephantoControlAudio? = nil) {
        guard didMove, soundsAreEnabled(in: defaults) else { return }
        (audio ?? controlAudio).enqueue(finderMoveToTrashSound)
    }

    private static let finderTrashSound: URL? = {
        let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/empty trash.aif")
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }()

    /// Prefer Finder's empty-Trash effect; the system alert is the fallback.
    static func playTrashEmptied(defaults: UserDefaults = .standard) {
        guard soundsAreEnabled(in: defaults) else { return }
        controlAudio.enqueue(finderTrashSound)
    }

    static func playInputRejection(defaults: UserDefaults = .standard,
                                   audio: ElephantoControlAudio? = nil) {
        guard soundsAreEnabled(in: defaults) else { return }
        if let debugInputRejectionPlaybackHook { debugInputRejectionPlaybackHook(); return }
        (audio ?? controlAudio).enqueue(nil)
    }

    static func controlResourceURL(for selected: ElephantoControlSound, bundle: Bundle = .main) -> URL? {
        if selected == .sugarcane { return resourceURL(for: .sugarcane, bundle: bundle) }
        return URL(fileURLWithPath: "/System/Library/Sounds").appendingPathComponent(selected.rawValue + ".aiff")
    }
}

enum AppLaunchSound {
    static let enabledKey = "launchSoundEnabled"
    static let defaultEnabled = false

    enum Context { case welcome, regular }

    static func agreementIsAccepted(
        defaults: UserDefaults,
        appURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        ElephantoEULAAcceptance.isAccepted(defaults.data(forKey: ElephantoEULAAcceptance.receiptKey))
    }

    static func isPermitted(_ context: Context,
        appURL: URL = Bundle.main.bundleURL, defaults: UserDefaults,
        runningTests: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
        backgroundQA: Bool = ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] == "1"
            || ProcessInfo.processInfo.environment["ELEPHANTO_UI_TEST_HOME"] != nil) -> Bool {
        guard !runningTests, !backgroundQA, !ElephantoLaunchLocation.isOnMountedVolume(appURL),
              defaults.object(forKey: "controlSoundsEnabled") == nil
                || defaults.bool(forKey: "controlSoundsEnabled") else { return false }
        switch context {
        case .welcome:
            // Fresh profiles get a Welcome cue; respect a stored Off.
            return defaults.object(forKey: enabledKey) == nil || defaults.bool(forKey: enabledKey)
        case .regular:
            return defaults.bool(forKey: enabledKey)
        }
    }
}

extension Notification.Name {
    static let elephantoFirstLaunchWelcomePresented = Notification.Name(
        "com.harishchandu.elephanto.firstLaunchWelcomePresented"
    )
    static let elephantoEULAAccepted = Notification.Name(
        "com.harishchandu.elephanto.eulaAccepted"
    )
    static let elephantoFirstLaunchTourCompleted = Notification.Name(
        "com.harishchandu.elephanto.firstLaunchTourCompleted"
    )
    static let elephantoDashboardReadyForUpdate = Notification.Name(
        "com.harishchandu.elephanto.dashboardReadyForUpdate"
    )
    static let elephantoDashboardHiddenForUpdate = Notification.Name(
        "com.harishchandu.elephanto.dashboardHiddenForUpdate"
    )
}

/// A bounded mechanical tick: no file access, timer loop, or queued playback.
struct StorageMapDialFeedback {
    private var previous: String?
    private var lastTick = -Double.infinity
    mutating func crossed(_ node: String?, at time: TimeInterval, enabled: Bool) -> Bool {
        let old = previous
        previous = node
        guard enabled, let node, let old, old != node, time - lastTick >= 0.06 else { return false }
        lastTick = time
        return true
    }
}

/// Reference state avoids republishing the map for every pixel of pointer motion.
@MainActor final class StorageMapDialFeedbackState {
    private var feedback = StorageMapDialFeedback()
    func crossed(_ node: String?, at time: TimeInterval, enabled: Bool) -> Bool {
        feedback.crossed(node, at: time, enabled: enabled)
    }
    func dragged(translation: CGFloat, at time: TimeInterval, enabled: Bool) -> Bool {
        // Give feedback between reorder slots too; stationary pointer updates
        // remain silent and the shared dial limiter bounds rapid movement.
        feedback.crossed("drag:\(Int((translation / 8).rounded()))", at: time, enabled: enabled)
    }
}

@MainActor enum StorageMapDialSound {
    static let preferenceKey = "storageMapDialSoundEnabled"
    private static var sound: NSSound?
    static var debugStopHook: (() -> Void)?
    private static var activeControlCues: Set<UUID> = []

    static func beginControlCue() -> UUID {
        let token = UUID()
        activeControlCues.insert(token)
        // A click takes priority over a tick already playing. Pending and
        // overlapping control cues keep the dial quiet until all complete.
        sound?.stop()
        debugStopHook?()
        return token
    }

    static func endControlCue(_ token: UUID) { activeControlCues.remove(token) }
    nonisolated static func waveData() -> Data {
        let rate = 22050, count = 397
        var samples = Data(); var seed: UInt32 = 17
        for index in 0..<count {
            let t = Double(index) / Double(rate)
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(seed & 65535) / 32767.5 - 1
            let sample = (sin(2 * .pi * 1900 * t) * 0.65 + noise * 0.35) * exp(-t * 380)
            var value = Int16(sample * 6500).littleEndian
            withUnsafeBytes(of: &value) { samples.append(contentsOf: $0) }
        }
        var data = Data("RIFF".utf8)
        func integer(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        integer(UInt32(36 + samples.count)); data.append(Data("WAVEfmt ".utf8)); integer(16)
        data.append(contentsOf: [1,0,1,0]); integer(UInt32(rate)); integer(UInt32(rate * 2))
        data.append(contentsOf: [2,0,16,0]); data.append(Data("data".utf8)); integer(UInt32(samples.count)); data.append(samples)
        return data
    }
    static func play(defaults: UserDefaults = .standard) {
        _ = playIfPermitted(defaults: defaults, applicationActive: NSApp.isActive,
            backgroundQA: ProcessInfo.processInfo.environment["ELEPHANTO_BACKGROUND_QA"] == "1") {
            if sound == nil { sound = NSSound(data: waveData()) }
            sound?.stop(); sound?.volume = 0.35; sound?.play()
        }
    }

    @discardableResult
    static func playIfPermitted(defaults: UserDefaults, applicationActive: Bool,
                                backgroundQA: Bool, playback: () -> Void) -> Bool {
        guard applicationActive, !backgroundQA, activeControlCues.isEmpty,
              defaults.object(forKey: "controlSoundsEnabled") == nil || defaults.bool(forKey: "controlSoundsEnabled"),
              defaults.object(forKey: preferenceKey) == nil || defaults.bool(forKey: preferenceKey) else { return false }
        playback()
        return true
    }
}
