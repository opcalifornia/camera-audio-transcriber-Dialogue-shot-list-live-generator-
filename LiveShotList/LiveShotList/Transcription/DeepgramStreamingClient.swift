import Foundation

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case failed(String)
}

/// One parsed result from Deepgram's streaming API. `start`/`duration` are
/// seconds relative to when *this WebSocket connection* began — not
/// relative to the overall recording session. A reconnect starts Deepgram's
/// internal clock over at zero, which is exactly why `TranscriptionSession`
/// (not this file) is responsible for adding a per-connection offset to
/// produce session-relative timestamps. Keeping that translation out of
/// this file keeps it a straightforward "talk to Deepgram" client that
/// doesn't need to know anything about session lifecycle.
struct DeepgramTranscriptResult {
    let text: String
    let isFinal: Bool
    let start: TimeInterval
    let duration: TimeInterval
}

/// Streams 16-bit/16kHz/mono PCM to Deepgram's real-time transcription
/// endpoint over a WebSocket and reports interim/final results back.
///
/// Handles the full connection lifecycle asked for: open, interim, final,
/// keepalive, graceful close, and reconnect-with-backoff on an unexpected
/// drop. Reconnects never give up on their own during an active session —
/// only `stop()` (an explicit, user-driven or session-driven call) ends
/// retries. A 3-hour event can have long stretches of bad venue Wi-Fi/LTE;
/// the operator, not a retry counter, should be the one who decides the
/// session is over.
///
/// One deliberate limitation, worth knowing about: Deepgram's live API is a
/// real-time stream, not a resumable one. When a connection drops and we
/// reconnect, that opens a *new* Deepgram stream — audio spoken during the
/// gap is not retroactively transcribed (we do not buffer-and-replay it;
/// replaying old audio into a "real-time" stream after the fact would just
/// produce out-of-order, misleadingly-timestamped text). `TranscriptionSession`
/// records the gap explicitly in the persisted transcript rather than
/// pretending continuity.
@MainActor
final class DeepgramStreamingClient: NSObject, ObservableObject {

    @Published private(set) var connectionState: ConnectionState = .disconnected

    var onResult: ((DeepgramTranscriptResult) -> Void)?

    /// Fires every time a connection newly opens (first connect, or any
    /// reconnect). This is the edge `TranscriptionSession` uses to capture
    /// "session-elapsed time when this connection's clock started at zero."
    var onConnectionOpened: (() -> Void)?

    /// Fires exactly once per genuine drop (not once per retry attempt) —
    /// the moment we transition from connected/idle into "trying to
    /// reconnect." `TranscriptionSession` uses this edge to mark where a
    /// gap in the transcript begins; `onConnectionOpened` on the eventual
    /// successful reconnect marks where it ends.
    var onDisconnected: (() -> Void)?

    private var urlSession: URLSession!
    private var webSocketTask: URLSessionWebSocketTask?
    private var keepAliveTimer: Timer?
    private var reconnectTask: Task<Void, Never>?

    /// False only after an explicit `stop()`. Distinguishes "we meant to
    /// close this" from "the network took it away" so we know whether a
    /// close/error should trigger a reconnect.
    private var shouldReconnect = false
    private var reconnectAttempt = 0
    private var lastAudioSentAt = Date.distantPast

    override init() {
        super.init()
        urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func connect() {
        shouldReconnect = true
        reconnectAttempt = 0
        openSocket()
    }

    /// Ends the session's use of Deepgram for good — no further automatic
    /// reconnects. Sends a normal WebSocket close rather than just dropping
    /// the TCP connection, so Deepgram flushes any final result it's
    /// holding before tearing down its side.
    func stop() {
        shouldReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        stopKeepAliveTimer()
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        connectionState = .disconnected
    }

    func send(audioData: Data) {
        guard connectionState == .connected, let webSocketTask else { return }
        lastAudioSentAt = Date()
        webSocketTask.send(.data(audioData)) { error in
            if let error {
                Log.network.error("Deepgram send failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Connection lifecycle

    private func openSocket() {
        connectionState = reconnectAttempt == 0 ? .connecting : .reconnecting(attempt: reconnectAttempt)

        var request = URLRequest(url: Self.buildURL())
        request.setValue("Token \(Config.deepgramAPIKey)", forHTTPHeaderField: "Authorization")

        let task = urlSession.webSocketTask(with: request)
        webSocketTask = task
        task.resume()
        receiveLoop(task: task)
        startKeepAliveTimer()
    }

    private static func buildURL() -> URL {
        var components = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        components.queryItems = [
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "model", value: Config.deepgramModel),
            URLQueryItem(name: "interim_results", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            // Milliseconds of trailing silence before an utterance is
            // finalized. Short enough to keep finals arriving promptly
            // (the ~1s "text appears" target), long enough not to chop
            // finals mid-sentence on every micro-pause.
            URLQueryItem(name: "endpointing", value: "300"),
        ]
        return components.url!
    }

    private func handleUnexpectedDisconnect() {
        stopKeepAliveTimer()
        webSocketTask = nil

        guard shouldReconnect else {
            connectionState = .disconnected
            return
        }

        if reconnectAttempt == 0 {
            onDisconnected?()
        }
        reconnectAttempt += 1
        let delay = backoffDelay(for: reconnectAttempt)

        // We never actually stop retrying on our own — a 3-hour event can
        // outlast a long stretch of bad venue network. But "Reconnecting…"
        // forever reads as fine when it isn't; after a handful of failed
        // attempts (roughly a minute of trying), surface .failed instead so
        // the connection indicator is unmistakably bad at a glance, even
        // though retries keep happening underneath it.
        connectionState = reconnectAttempt > 5
            ? .failed("No connection for \(reconnectAttempt) attempts — still retrying")
            : .reconnecting(attempt: reconnectAttempt)
        Log.network.notice("Deepgram disconnected; reconnecting in \(delay, privacy: .public)s (attempt \(self.reconnectAttempt, privacy: .public))")

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.shouldReconnect else { return }
            self.openSocket()
        }
    }

    /// 1, 2, 4, 8, 16, capped at 30s.
    private func backoffDelay(for attempt: Int) -> TimeInterval {
        min(30, pow(2.0, Double(attempt - 1)))
    }

    // MARK: Receiving

    private func receiveLoop(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                switch result {
                case .failure(let error):
                    // Expected during a deliberate stop/cancel — only log
                    // and reconnect if we didn't ask for this.
                    if self.shouldReconnect {
                        Log.network.error("Deepgram receive error: \(error.localizedDescription, privacy: .public)")
                        self.handleUnexpectedDisconnect()
                    }
                case .success(let message):
                    self.handle(message: message)
                    // Only keep looping if this task is still the current
                    // one — avoids two overlapping receive loops if a
                    // reconnect has already replaced it.
                    if self.webSocketTask === task {
                        self.receiveLoop(task: task)
                    }
                }
            }
        }
    }

    private func handle(message: URLSessionWebSocketTask.Message) {
        let text: String?
        switch message {
        case .string(let string):
            text = string
        case .data(let data):
            text = String(data: data, encoding: .utf8)
        @unknown default:
            text = nil
        }

        guard let text, let jsonData = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = json["type"] as? String else { return }

        switch type {
        case "Results":
            parseResults(json)
        case "Metadata":
            Log.network.notice("Deepgram metadata received")
        case "Error":
            Log.network.error("Deepgram reported an error: \(text, privacy: .public)")
        default:
            break
        }
    }

    private func parseResults(_ json: [String: Any]) {
        guard let channel = json["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]],
              let transcript = alternatives.first?["transcript"] as? String,
              !transcript.isEmpty else { return }

        let isFinal = (json["is_final"] as? Bool) ?? false
        let start = (json["start"] as? Double) ?? 0
        let duration = (json["duration"] as? Double) ?? 0

        onResult?(DeepgramTranscriptResult(text: transcript, isFinal: isFinal, start: start, duration: duration))
    }

    // MARK: Keepalive

    /// Deepgram closes idle connections after a short silence timeout.
    /// During real pauses in dialogue (no audio being sent because there's
    /// genuinely nothing being said, not because we've disconnected) we
    /// send a text KeepAlive frame so the connection survives quiet
    /// stretches of a live event.
    private func startKeepAliveTimer() {
        stopKeepAliveTimer()
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sendKeepAliveIfIdle()
            }
        }
    }

    private func stopKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    private func sendKeepAliveIfIdle() {
        guard connectionState == .connected, Date().timeIntervalSince(lastAudioSentAt) > 5 else { return }
        webSocketTask?.send(.string(#"{"type":"KeepAlive"}"#)) { error in
            if let error {
                Log.network.error("KeepAlive send failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

// MARK: - URLSessionWebSocketDelegate

extension DeepgramStreamingClient: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in
            self.connectionState = .connected
            self.reconnectAttempt = 0
            Log.network.notice("Deepgram WebSocket connected")
            self.onConnectionOpened?()
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        Task { @MainActor in
            Log.network.notice("Deepgram WebSocket closed, code=\(closeCode.rawValue, privacy: .public)")
            self.handleUnexpectedDisconnect()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            Log.network.error("Deepgram task completed with error: \(error.localizedDescription, privacy: .public)")
            self.handleUnexpectedDisconnect()
        }
    }
}
