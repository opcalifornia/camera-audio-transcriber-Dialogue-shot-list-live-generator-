import AVFoundation
import Foundation

/// Owns every interaction with `AVAudioSession`: category/route
/// configuration, input enumeration and selection, and reacting to route
/// changes, interruptions, and media-server resets.
///
/// This file is the single highest-risk part of the whole app, and the part
/// most likely to behave differently on-device than the docs suggest —
/// **everything in here needs to be verified on a real iPhone with the
/// actual DJI Mic 2 TX-B paired over Bluetooth.** None of it can be
/// exercised in the simulator (Bluetooth audio input does not work in
/// Simulator at all — it will only ever show the built-in mic) and none of
/// it could be compiled or run in the environment this file was written in.
///
/// ## Category / options — the part I'm least certain about
///
/// We use `.playAndRecord` (not `.record`) with `.allowBluetoothHFP`. The
/// reasoning: on iOS, routing audio *input* through a Bluetooth Hands-Free
/// Profile device is documented and commonly reported to require the
/// session to be configured for `.playAndRecord` — `.record` alone is
/// widely reported (forums, Apple dev forums, WWDC audio sessions) to fail
/// to expose Bluetooth HFP mics as selectable/routable inputs, even though
/// nothing in Apple's written API reference states this explicitly. If, on
/// real hardware, the DJI transmitter shows up in `availableInputs` but the
/// route silently reverts to the built-in mic even after `.record` category
/// works fine for USB/wired inputs — that mismatched-category theory is the
/// first thing to check.
///
/// `.allowBluetoothHFP` (not the older, now-deprecated `.allowBluetooth`)
/// is what actually permits routing to a Bluetooth *input* device — A2DP
/// Bluetooth audio (the profile used for high-quality stereo playback, e.g.
/// most headphones for music) does not carry a microphone channel at all,
/// so it's HFP or nothing for any Bluetooth mic on iOS. This matches your
/// own note that DJI's phone-pairing mode rides HFP and is therefore capped
/// at 8/16 kHz — see `AudioCaptureEngine` for where we detect and log
/// whatever rate we actually get rather than assuming one.
@MainActor
final class AudioSessionManager: NSObject, ObservableObject {

    // MARK: Published state the UI binds to directly

    /// Every input port iOS currently reports as available (built-in mic,
    /// any paired/connected Bluetooth HFP device, wired headset mic, etc).
    /// Repopulated on init and on every route change, since Bluetooth
    /// devices appear/disappear as they power on, pair, or walk out of
    /// range.
    @Published private(set) var availableInputs: [AVAudioSessionPortDescription] = []

    /// Name of whatever is *actually* active right now, straight from
    /// `currentRoute` — never inferred, never "what we asked for." This is
    /// what the UI displays persistently so a fallback to the built-in mic
    /// is visible at a glance rather than assumed.
    @Published private(set) var activeInputName: String = "None"

    /// UID of whatever is actually active right now — ground truth, same
    /// as `activeInputName` but comparable to `AVAudioSessionPortDescription.uid`
    /// for picker-selection highlighting. Not necessarily equal to
    /// `preferredInputUID`.
    @Published private(set) var activeInputUID: String?

    /// UID of the input the user explicitly picked, if any. Used to detect
    /// when the active route has silently diverged from what was chosen.
    @Published private(set) var preferredInputUID: String?

    /// Non-nil = something the user needs to see, prominently, right now.
    /// Cleared automatically once the route matches what was requested
    /// again; never cleared just because time passed.
    @Published private(set) var routeWarning: String?

    @Published private(set) var isInterrupted = false

    /// Sample rate iOS is actually delivering on the current route, read
    /// straight from `AVAudioSession.sampleRate` after activation. Built-in
    /// mic is typically 44.1/48 kHz; Bluetooth HFP is commonly 8 kHz (mSBC
    /// wideband HFP can reach 16 kHz on newer hardware/firmware, but don't
    /// assume it). This value is measured, not guessed, and logged plainly
    /// every time it's read.
    @Published private(set) var hardwareSampleRate: Double = 0

    // MARK: Hooks for TranscriptionSession (edge-triggered, not naturally state-shaped)

    /// Media server process died and restarted — this invalidates the
    /// entire AVAudioSession/AVAudioEngine graph. Rare, but a 3+ hour
    /// continuous session is exactly the kind of run long enough to hit it.
    /// The orchestrator must fully tear down and rebuild the engine, not
    /// just resume it.
    var onMediaServicesReset: (() -> Void)?

    /// Interruption (phone call, Siri, alarm) began — the system has
    /// already taken the audio session out from under us at this point.
    /// The orchestrator should stop the capture engine cleanly rather than
    /// let it error out on its own against a session it no longer owns.
    var onInterruptionBegan: (() -> Void)?

    /// Interruption (phone call, Siri, alarm) ended and the system reports
    /// we should resume. The orchestrator should reactivate capture and, if
    /// the WebSocket also dropped, reconnect.
    var onInterruptionEnded: (() -> Void)?

    private let session = AVAudioSession.sharedInstance()

    override init() {
        super.init()
        registerNotifications()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Setup

    /// Must be called (and succeed) before starting the audio engine.
    /// Idempotent — safe to call again after a media-services reset.
    func activate() throws {
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)
        hardwareSampleRate = session.sampleRate
        Log.audio.notice("AVAudioSession activated. category=\(self.session.category.rawValue, privacy: .public) sampleRate=\(self.session.sampleRate, privacy: .public)Hz")
        refreshAvailableInputs()
        evaluateCurrentRoute(context: "activate")
    }

    func deactivate() {
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// iOS 17+ permission API. Call before `activate()` — recording without
    /// permission granted will simply produce silent/zeroed buffers rather
    /// than throwing, which is a nasty silent failure mode to debug live.
    func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: Input selection

    func refreshAvailableInputs() {
        availableInputs = session.availableInputs ?? []
        Log.audio.notice("Available inputs: \(self.availableInputs.map(\.portName).joined(separator: ", "), privacy: .public)")
    }

    /// Sets the preferred input and verifies the route actually changed —
    /// never assumes `setPreferredInput` succeeding (no thrown error) means
    /// the route followed. iOS applies route changes asynchronously, so we
    /// poll `currentRoute` briefly rather than checking exactly once
    /// immediately after the call, which was seen to read stale state.
    ///
    /// Returns `true` only if the verified active route's UID matches the
    /// requested port's UID.
    @discardableResult
    func selectInput(_ port: AVAudioSessionPortDescription) async -> Bool {
        preferredInputUID = port.uid
        do {
            try session.setPreferredInput(port)
        } catch {
            Log.audio.error("setPreferredInput failed for \(port.portName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            evaluateCurrentRoute(context: "selectInput-threw")
            return false
        }

        // Poll for up to ~1s in short steps rather than a single fixed
        // delay: on-device this has been observed to resolve almost
        // immediately for already-paired Bluetooth devices, but there's no
        // documented upper bound, so we don't wait indefinitely either.
        for _ in 0..<5 {
            if session.currentRoute.inputs.first?.uid == port.uid {
                hardwareSampleRate = session.sampleRate
                Log.audio.notice("Verified route switched to \(port.portName, privacy: .public), sampleRate=\(self.session.sampleRate, privacy: .public)Hz")
                evaluateCurrentRoute(context: "selectInput-verified")
                return true
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        Log.audio.error("Route did NOT switch to \(port.portName, privacy: .public) after setPreferredInput; still on \(self.session.currentRoute.inputs.first?.portName ?? "none", privacy: .public)")
        evaluateCurrentRoute(context: "selectInput-timeout")
        return false
    }

    /// Re-derives `activeInputName`, `hardwareSampleRate`, and
    /// `routeWarning` from ground truth (`currentRoute`) rather than from
    /// what we last asked for. This is the one function responsible for
    /// making sure the UI never silently shows a stale or assumed input
    /// name.
    private func evaluateCurrentRoute(context: String) {
        let input = session.currentRoute.inputs.first
        activeInputName = input?.portName ?? "None"
        activeInputUID = input?.uid
        hardwareSampleRate = session.sampleRate

        if let preferredInputUID, input?.uid != preferredInputUID {
            let requestedName = availableInputs.first(where: { $0.uid == preferredInputUID })?.portName ?? "selected device"
            routeWarning = "\(requestedName) is not active. Currently using: \(activeInputName)."
            Log.audio.error("Route mismatch (\(context, privacy: .public)): wanted \(requestedName, privacy: .public), got \(self.activeInputName, privacy: .public)")
        } else {
            routeWarning = nil
        }
    }

    // MARK: Notifications

    private func registerNotifications() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleRouteChange), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(handleInterruption), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(handleMediaServicesReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }

        Task { @MainActor in
            self.refreshAvailableInputs()
            self.evaluateCurrentRoute(context: "routeChange:\(reason.rawValue)")

            switch reason {
            case .oldDeviceUnavailable:
                // The mic that just vanished — battery died, walked out of
                // range, powered off — may or may not have been our
                // selected one. evaluateCurrentRoute already set
                // routeWarning if it was. Deliberately NOT auto-reselecting
                // if/when the same device reappears (.newDeviceAvailable):
                // silently swapping the live audio source mid-take is worse
                // than asking the operator to confirm. The UI surfaces
                // routeWarning and the input picker so they can reselect.
                Log.audio.notice("Route change: old device unavailable")
            case .newDeviceAvailable:
                Log.audio.notice("Route change: new device available")
            default:
                break
            }
        }
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        Task { @MainActor in
            switch type {
            case .began:
                Log.audio.notice("Interruption began (call, Siri, alarm, etc.)")
                self.isInterrupted = true
                self.onInterruptionBegan?()
            case .ended:
                let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                self.isInterrupted = false
                Log.audio.notice("Interruption ended, shouldResume=\(options.contains(.shouldResume))")
                if options.contains(.shouldResume) {
                    do {
                        try self.activate()
                        self.onInterruptionEnded?()
                    } catch {
                        Log.audio.error("Failed to reactivate session after interruption: \(error.localizedDescription, privacy: .public)")
                    }
                }
            @unknown default:
                break
            }
        }
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        Log.audio.error("Media services were reset — audio graph is invalid, full reinit required")
        Task { @MainActor in
            self.onMediaServicesReset?()
        }
    }
}
