import Foundation

/// The full on-disk shape of one session file: `Sessions/<id>.json`.
/// Matches the spec exactly — session id, start time, and the segment
/// array — with one addition (`inputDeviceName`) kept because knowing which
/// mic a session was recorded on is worth far more than the few bytes it
/// costs, especially when reviewing sessions days later.
struct SessionRecord: Codable, Identifiable {
    var id: UUID
    var startTime: Date
    var inputDeviceName: String?
    var segments: [TranscriptSegment]

    /// Convenience for the history list: the offset of the last segment's
    /// end, i.e. "how long was this session," without needing an explicit
    /// endTime field written at stop time (which a crash would leave unset).
    var durationEstimate: TimeInterval {
        segments.last?.endOffset ?? 0
    }
}
