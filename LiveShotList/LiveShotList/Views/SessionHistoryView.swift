import SwiftUI

/// Past sessions, for review and export. Reads directly from `SessionStore`
/// on appear rather than observing a continuously-published list — sessions
/// only change when a recording starts or stops, and re-reading a handful
/// of small JSON files on `.onAppear`/pull-to-refresh is simpler than
/// keeping a cached index in sync, for no real cost.
struct SessionHistoryView: View {
    let sessionStore: SessionStore
    @State private var sessions: [SessionRecord] = []

    var body: some View {
        NavigationStack {
            Group {
                if sessions.isEmpty {
                    ContentUnavailableView(
                        "No Sessions Yet",
                        systemImage: "waveform",
                        description: Text("Recorded sessions will appear here as soon as you start one.")
                    )
                } else {
                    List {
                        ForEach(sessions) { record in
                            NavigationLink(value: record.id) {
                                SessionRow(record: record)
                            }
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .navigationTitle("Session History")
            .navigationDestination(for: UUID.self) { id in
                if let record = sessions.first(where: { $0.id == id }) {
                    SessionDetailView(record: record, sessionStore: sessionStore)
                }
            }
            .onAppear(perform: reload)
            .refreshable { reload() }
        }
    }

    private func reload() {
        sessions = sessionStore.listSessions()
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            sessionStore.delete(sessions[index])
        }
        reload()
    }
}

private struct SessionRow: View {
    let record: SessionRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.startTime.formatted(date: .abbreviated, time: .shortened))
                .font(.headline)
            HStack {
                Text(record.inputDeviceName ?? "Unknown input")
                Spacer()
                Text(record.durationEstimate.asClockString)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
