import Foundation

/// Continuous local persistence for sessions. This is the one
/// `TranscriptConsumer` wired up in Phase 1 — every finalized segment gets
/// written to disk as it arrives, not batched until Stop, so a crash at
/// minute 40 of a 3-hour session still leaves minutes 1–40 on disk.
///
/// Deliberately local-only: plain JSON files in the app's Documents
/// directory, exported as plain text via the system share sheet. No custom
/// cloud sync, no crew-broadcast networking. That's intentional — this app
/// is meant to plug into Director's Canvas's existing storage/sharing
/// integrations once Phase 2 exists, not grow a competing, redundant
/// version of them here. See `TranscriptConsumer.swift` and the Shot List
/// tab for the seam that handoff will use.
@MainActor
final class SessionStore: TranscriptConsumer {

    private let sessionsDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.opcalifornia.liveshotlist.sessionstore", qos: .utility)

    private var activeRecord: SessionRecord?

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        sessionsDirectory = documents.appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    }

    // MARK: TranscriptConsumer

    func sessionDidStart(sessionId: UUID, startedAt: Date, inputDeviceName: String?) {
        let record = SessionRecord(id: sessionId, startTime: startedAt, inputDeviceName: inputDeviceName, segments: [])
        activeRecord = record
        persist(record)
    }

    func consume(_ segment: TranscriptSegment) {
        guard var record = activeRecord else {
            Log.session.error("Received a segment with no active session — dropping it")
            return
        }
        record.segments.append(segment)
        activeRecord = record
        persist(record)
    }

    func sessionDidEnd(sessionId: UUID) {
        activeRecord = nil
    }

    // MARK: Persistence

    /// Writes the *entire* session record on every finalized segment,
    /// rather than appending to an open file. For the data sizes involved
    /// here (a few hundred KB to low single-digit MB of transcript text
    /// over a 3-hour session) that's cheap enough not to matter, and it
    /// sidesteps the real complexity of safely appending to a JSON array on
    /// disk (tracking brackets/commas, recovering from a torn write).
    /// `Data.write(to:options:.atomic)` writes to a temp file and renames
    /// it into place, so a crash mid-write can never leave a corrupted
    /// session file — worst case you lose the segment that was writing,
    /// never the whole session.
    private func persist(_ record: SessionRecord) {
        let url = fileURL(for: record.id)
        ioQueue.async {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(record)
                try data.write(to: url, options: .atomic)
            } catch {
                Log.session.error("Failed to persist session \(record.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func fileURL(for id: UUID) -> URL {
        sessionsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    // MARK: Listing / export

    /// Reads and decodes every session file. No caching — called on demand
    /// (e.g. `SessionHistoryView.onAppear`) since sessions only change when
    /// a recording starts or stops, and the file count/sizes involved here
    /// are small enough that re-reading is not worth the complexity of a
    /// kept-in-sync in-memory index.
    func listSessions() -> [SessionRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDirectory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let records: [SessionRecord] = files.compactMap { url in
            guard url.pathExtension == "json", let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(SessionRecord.self, from: data)
        }
        return records.sorted { $0.startTime > $1.startTime }
    }

    func delete(_ record: SessionRecord) {
        try? FileManager.default.removeItem(at: fileURL(for: record.id))
    }

    /// Renders a session as plain text (`[MM:SS] text` per line) to a
    /// temporary file suitable for `ShareLink`/`UIActivityViewController` —
    /// AirDrop, Messages, Mail, Files, whatever the operator picks from the
    /// system share sheet.
    func exportPlainText(_ record: SessionRecord) -> URL? {
        var lines = [
            "Live Shot List session",
            "Started: \(record.startTime.formatted(date: .abbreviated, time: .standard))",
            "Input: \(record.inputDeviceName ?? "unknown")",
            "",
        ]
        for segment in record.segments {
            lines.append("[\(segment.startOffset.asClockString)] \(segment.text)")
        }
        let text = lines.joined(separator: "\n")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LiveShotList-\(record.id.uuidString).txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            Log.session.error("Failed to export plain text: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
