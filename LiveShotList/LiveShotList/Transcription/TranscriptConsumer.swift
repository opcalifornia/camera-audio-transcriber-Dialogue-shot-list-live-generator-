import Foundation

/// Extension seam for Phase 2.
///
/// Anything that wants to react to finalized transcript segments as they
/// arrive — during a live session, in near-real time — conforms to this and
/// registers itself with `TranscriptionSession`. `SessionStore` is the only
/// consumer wired up in this build, for continuous persistence.
///
/// Phase 2's B-roll shot-list generator attaches here as a second consumer
/// (almost certainly maintaining its own rolling window over recent
/// segments rather than reacting to each one in isolation). It gets the
/// exact same segment stream as persistence does; nothing in the audio,
/// transcription, or session-orchestration layers needs to change to
/// support it. Do not add any shot-list-specific logic to this file or to
/// `TranscriptionSession` — the whole point of the protocol is that this
/// layer stays ignorant of what Phase 2 does with the segments.
protocol TranscriptConsumer: AnyObject {
    /// Called on the main actor once per finalized segment, in order,
    /// as soon as Deepgram marks it final. Interim (non-final) text is
    /// intentionally never delivered here — consumers that need low-latency
    /// partial text should be built as a separate, explicitly-interim-aware
    /// mechanism, not bolted onto this protocol.
    func consume(_ segment: TranscriptSegment)

    /// Called once when a session starts, before any segments arrive, so
    /// consumers can prepare (e.g. open a file, reset a rolling window).
    func sessionDidStart(sessionId: UUID, startedAt: Date, inputDeviceName: String?)

    /// Called once when a session ends (user-initiated stop, not a
    /// transient reconnect).
    func sessionDidEnd(sessionId: UUID)
}
