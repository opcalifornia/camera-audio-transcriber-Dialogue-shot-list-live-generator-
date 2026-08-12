import SwiftUI

/// Placeholder only. Phase 2 will replace this with an LLM-generated,
/// reviewable, approvable B-roll shot list, built from a `TranscriptConsumer`
/// that watches a rolling window of the live transcript (see
/// `TranscriptConsumer.swift`). No shot-generation logic lives here or
/// anywhere else in this build — this tab exists now purely so the app's
/// overall shape doesn't need retrofitting later, per the explicit
/// instruction not to scaffold the LLM layer yet.
///
/// Per the intended larger product context (this app as an accessory to
/// Director's Canvas): approved shots are meant to hand off to Director's
/// Canvas's own storage/sharing integrations, not to a custom mechanism
/// built here. That's a Phase 2 concern; nothing below implements it.
struct ShotListStubView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Shot List — Coming in Phase 2",
                systemImage: "list.bullet.rectangle.portrait",
                description: Text(
                    "Once live transcription is proven reliable, this tab will surface B-roll shot suggestions generated from your dialogue in real time — approve a shot here and it hands off to Director's Canvas so the rest of the crew stays in sync."
                )
            )
            .navigationTitle("Shot List")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
