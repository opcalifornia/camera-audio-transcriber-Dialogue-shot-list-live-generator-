import SwiftUI

struct RootTabView: View {
    @ObservedObject var session: TranscriptionSession
    let sessionStore: SessionStore

    var body: some View {
        TabView {
            LiveSessionView(session: session)
                .tabItem { Label("Live", systemImage: "waveform.circle.fill") }

            SessionHistoryView(sessionStore: sessionStore)
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }

            ShotListStubView()
                .tabItem { Label("Shot List", systemImage: "list.bullet.rectangle.portrait") }
        }
    }
}
