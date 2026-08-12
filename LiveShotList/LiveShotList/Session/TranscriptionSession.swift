import Foundation

enum SessionState: Equatable {
    case idle
    case starting
    case running
    /// Audio interrupted (phone call, Siri, alarm) — capture is paused,
    /// not stopped. `AudioSessionManager` resumes it automatically when the
    /// system says the interruption ended.
    case interrupted
    case stopped
    case error(String)
}

/// Wires the audio and transcription layers together and owns the overall
/// session lifecycle: `AudioSessionManager` → `AudioCaptureEngine` →
/// `DeepgramStreamingClient` → every registered `TranscriptConsumer`.
///
/// This is the one place that understands the *session* as a whole —
/// elapsed time since session start, how per-connection Deepgram timestamps
/// map onto that, what to do when the mic drops or the network drops. None
/// of the layers underneath it know about each other directly.
@MainActor
final class TranscriptionSession: ObservableObject {
    @Published private(set) var state: SessionState = .idle
    @Published private(set) var finalSegments: [TranscriptSegment] = []
    @Published private(set) var interimText: String = ""

    let audioSession = AudioSessionManager()
    let captureEngine = AudioCaptureEngine()
    let deepgram = DeepgramStreamingClient()

    private var consumers: [TranscriptConsumer]
    private var sessionId: UUID?
    private var sessionStartedAt: Date?

    /// Session-elapsed time (seconds since `sessionStartedAt`) at the
    /// moment the *current* Deepgram connection opened. Deepgram's own
    /// `start`/`duration` fields in each result are relative to that
    /// connection, not the session — adding this offset converts them to
    /// session-relative time, which is what gets persisted and what you'll
    /// want for correlating dialogue to timecode later. Reset on every
    /// reconnect.
    private var connectionStartOffset: TimeInterval = 0

    /// Wall-clock time a disconnect began, if we're currently in a gap.
    /// Used to synthesize a marker segment spanning the gap once
    /// reconnected, so the persisted transcript is honest about the hole
    /// rather than silently skipping over it.
    private var gapStartedAt: Date?

    init(consumers: [TranscriptConsumer]) {
        self.consumers = consumers
        wireCallbacks()
    }

    var connectionState: ConnectionState { deepgram.connectionState }

    func addConsumer(_ consumer: TranscriptConsumer) {
        consumers.append(consumer)
    }

    // MARK: Lifecycle

    func start() async {
        switch state {
        case .starting, .running, .interrupted:
            return
        case .idle, .stopped, .error:
            break
        }

        state = .starting

        guard await audioSession.requestRecordPermission() else {
            state = .error("Microphone access denied. Enable it in Settings → Privacy & Security → Microphone.")
            return
        }

        do {
            try audioSession.activate()
        } catch {
            state = .error("Couldn't start the audio session: \(error.localizedDescription)")
            return
        }

        let id = UUID()
        let startedAt = Date()
        sessionId = id
        sessionStartedAt = startedAt
        connectionStartOffset = 0
        gapStartedAt = nil
        finalSegments = []
        interimText = ""

        for consumer in consumers {
            consumer.sessionDidStart(sessionId: id, startedAt: startedAt, inputDeviceName: audioSession.activeInputName)
        }

        captureEngine.onAudioData = { [weak self] data in
            self?.deepgram.send(audioData: data)
        }

        do {
            try captureEngine.start()
        } catch {
            state = .error("Couldn't start audio capture: \(error.localizedDescription)")
            return
        }

        deepgram.connect()
        IdleTimerManager.sessionDidStart()
        state = .running
    }

    func stop() {
        switch state {
        case .idle, .stopped:
            return
        default:
            break
        }

        captureEngine.onAudioData = nil
        captureEngine.stop()
        deepgram.stop()
        audioSession.deactivate()
        IdleTimerManager.sessionDidEnd()

        if let id = sessionId {
            for consumer in consumers {
                consumer.sessionDidEnd(sessionId: id)
            }
        }
        sessionId = nil
        state = .stopped
    }

    // MARK: Wiring

    private func wireCallbacks() {
        deepgram.onResult = { [weak self] result in
            self?.handle(result: result)
        }

        deepgram.onDisconnected = { [weak self] in
            guard let self else { return }
            self.gapStartedAt = Date()
            Log.session.notice("Transcription connection lost; marking a gap in the transcript")
        }

        deepgram.onConnectionOpened = { [weak self] in
            guard let self, let startedAt = self.sessionStartedAt else { return }
            self.connectionStartOffset = Date().timeIntervalSince(startedAt)
            self.closeGapIfNeeded()
        }

        audioSession.onInterruptionBegan = { [weak self] in
            guard let self, self.state == .running else { return }
            self.captureEngine.stop()
            self.state = .interrupted
        }

        audioSession.onInterruptionEnded = { [weak self] in
            guard let self, self.state == .interrupted else { return }
            do {
                try self.captureEngine.start()
                self.state = .running
            } catch {
                self.state = .error("Failed to resume capture after an interruption: \(error.localizedDescription)")
            }
        }

        audioSession.onMediaServicesReset = { [weak self] in
            guard let self else { return }
            guard self.state == .running || self.state == .interrupted else { return }
            Log.session.error("Rebuilding audio pipeline after a media services reset")
            do {
                try self.audioSession.activate()
                try self.captureEngine.start()
                self.state = .running
            } catch {
                self.state = .error("Lost audio after a system reset and couldn't recover: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Result handling

    private func handle(result: DeepgramTranscriptResult) {
        guard state == .running else { return }

        if result.isFinal {
            interimText = ""
            let absoluteStart = connectionStartOffset + result.start
            let absoluteEnd = absoluteStart + result.duration
            appendFinal(TranscriptSegment(startOffset: absoluteStart, endOffset: absoluteEnd, text: result.text))
        } else {
            interimText = result.text
        }
    }

    private func appendFinal(_ segment: TranscriptSegment) {
        finalSegments.append(segment)
        for consumer in consumers {
            consumer.consume(segment)
        }
    }

    private func closeGapIfNeeded() {
        guard let gapStartedAt else { return }
        self.gapStartedAt = nil

        let gapDuration = Date().timeIntervalSince(gapStartedAt)
        // Anything under a second or two is just normal reconnect
        // housekeeping, not a meaningful hole in coverage — not worth a
        // marker line cluttering the transcript.
        guard gapDuration > 2 else { return }

        appendFinal(TranscriptSegment(
            startOffset: max(0, connectionStartOffset - gapDuration),
            endOffset: connectionStartOffset,
            text: "[connection interrupted — approximately \(Int(gapDuration))s not transcribed]"
        ))
    }
}
