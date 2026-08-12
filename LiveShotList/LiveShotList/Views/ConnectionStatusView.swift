import SwiftUI

/// Connected / reconnecting / failed, unmistakable at a glance — meant to
/// be readable in peripheral vision while the operator is looking through
/// a viewfinder, not something you have to stop and read carefully.
struct ConnectionStatusView: View {
    let state: ConnectionState

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 14, height: 14)
            Text(label)
                .font(.headline)
                .foregroundStyle(color)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Transcription connection: \(label)")
    }

    private var label: String {
        switch state {
        case .disconnected: "Not Connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .reconnecting(let attempt): "Reconnecting (\(attempt))…"
        case .failed: "Connection Failed"
        }
    }

    private var color: Color {
        switch state {
        case .connected: .green
        case .connecting, .reconnecting: .yellow
        case .disconnected: .gray
        case .failed: .red
        }
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 16) {
        ConnectionStatusView(state: .connected)
        ConnectionStatusView(state: .connecting)
        ConnectionStatusView(state: .reconnecting(attempt: 2))
        ConnectionStatusView(state: .failed("test"))
        ConnectionStatusView(state: .disconnected)
    }
    .padding()
}
