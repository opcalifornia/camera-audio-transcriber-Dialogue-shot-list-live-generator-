import SwiftUI

/// Read-only full transcript for one past session, with a plain-text export
/// via the system share sheet — AirDrop, Messages, Mail, Files, whatever
/// gets it in front of another crew member fastest. Deliberately just the
/// OS share sheet, not a custom sharing/broadcast mechanism — see
/// `SessionStore` for why.
struct SessionDetailView: View {
    let record: SessionRecord
    let sessionStore: SessionStore

    @State private var exportURL: URL?

    var body: some View {
        TranscriptListView(segments: record.segments, interimText: "")
            .navigationTitle(record.startTime.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Export", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .onAppear {
                exportURL = sessionStore.exportPlainText(record)
            }
    }
}
