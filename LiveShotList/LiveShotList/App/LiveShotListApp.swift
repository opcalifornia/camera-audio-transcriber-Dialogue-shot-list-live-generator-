import SwiftUI

@main
struct LiveShotListApp: App {
    @StateObject private var sessionStore: SessionStore
    @StateObject private var transcriptionSession: TranscriptionSession

    init() {
        // SessionStore is created once here and handed to TranscriptionSession
        // as its one Phase-1 TranscriptConsumer, and to RootTabView for the
        // History tab — both hold the same instance, not separate copies.
        let store = SessionStore()
        _sessionStore = StateObject(wrappedValue: store)
        _transcriptionSession = StateObject(wrappedValue: TranscriptionSession(consumers: [store]))
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(session: transcriptionSession, sessionStore: sessionStore)
        }
    }
}
