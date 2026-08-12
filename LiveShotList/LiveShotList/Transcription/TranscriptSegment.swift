import Foundation

/// A single finalized piece of transcript, timestamped relative to the
/// session's start (not wall-clock time, not per-WebSocket-connection time —
/// see `TranscriptionSession` for how that offset is computed across
/// reconnects).
///
/// This is the on-disk unit: `SessionStore` persists an array of these
/// verbatim as the "segments" array described in the product spec. The
/// on-disk JSON intentionally contains only `startOffset`, `endOffset`,
/// `text` — `id` exists purely so SwiftUI can use `Identifiable` in lists
/// and is not encoded.
struct TranscriptSegment: Identifiable, Equatable, Codable {
    let id: UUID
    var startOffset: TimeInterval
    var endOffset: TimeInterval
    var text: String

    init(id: UUID = UUID(), startOffset: TimeInterval, endOffset: TimeInterval, text: String) {
        self.id = id
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case startOffset, endOffset, text
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID()
        self.startOffset = try container.decode(TimeInterval.self, forKey: .startOffset)
        self.endOffset = try container.decode(TimeInterval.self, forKey: .endOffset)
        self.text = try container.decode(String.self, forKey: .text)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startOffset, forKey: .startOffset)
        try container.encode(endOffset, forKey: .endOffset)
        try container.encode(text, forKey: .text)
    }
}

/// Formats a `TimeInterval` as `H:MM:SS` (or `MM:SS` under an hour) for
/// display and for plain-text export. Not locale-sensitive on purpose —
/// this is a technical timecode-adjacent value, not a user-facing duration.
extension TimeInterval {
    var asClockString: String {
        let total = Int(self.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
