import SwiftUI

/// The single glanceable screen: connection status, active input (with a
/// loud warning if the route silently fell back), a live level meter, the
/// scrolling transcript, and one big Start/Stop button. Built for someone
/// holding a camera and glancing down, not sitting at a desk reading
/// carefully.
struct LiveSessionView: View {
    @ObservedObject var session: TranscriptionSession
    @ObservedObject private var audioSession: AudioSessionManager
    @ObservedObject private var captureEngine: AudioCaptureEngine
    @ObservedObject private var deepgram: DeepgramStreamingClient

    @State private var showingInputPicker = false

    init(session: TranscriptionSession) {
        self.session = session
        _audioSession = ObservedObject(wrappedValue: session.audioSession)
        _captureEngine = ObservedObject(wrappedValue: session.captureEngine)
        _deepgram = ObservedObject(wrappedValue: session.deepgram)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                header

                if let error = errorMessage {
                    banner(text: error, systemImage: "xmark.octagon.fill", color: .red)
                } else if let warning = audioSession.routeWarning {
                    banner(text: warning, systemImage: "exclamationmark.triangle.fill", color: .red, actionTitle: "Reselect") {
                        showingInputPicker = true
                    }
                }

                LevelMeterView(level: captureEngine.levelMeter.normalizedLevel)
                    .padding(.horizontal)

                TranscriptListView(segments: session.finalSegments, interimText: session.interimText)

                startStopButton
            }
            .padding(.top, 8)
            .navigationTitle("Live Shot List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingInputPicker = true
                    } label: {
                        Label("Audio Input", systemImage: "mic")
                    }
                }
            }
            .sheet(isPresented: $showingInputPicker) {
                InputPickerView(audioSession: audioSession)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            ConnectionStatusView(state: deepgram.connectionState)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Image(systemName: "mic.fill")
                    .foregroundStyle(.secondary)
                Text(audioSession.activeInputName)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
                if audioSession.hardwareSampleRate > 0 {
                    Text("\(Int(audioSession.hardwareSampleRate)) Hz")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
    }

    private func banner(
        text: String,
        systemImage: String,
        color: Color,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
            Text(text)
                .font(.subheadline.bold())
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.bold())
                    .buttonStyle(.plain)
                    .underline()
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
    }

    private var startStopButton: some View {
        Button(action: toggleSession) {
            Text(buttonTitle)
                .font(.title.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
        }
        .background(buttonColor)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .disabled(session.state == .starting)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var isSessionActive: Bool {
        switch session.state {
        case .running, .starting, .interrupted: true
        case .idle, .stopped, .error: false
        }
    }

    private var buttonTitle: String {
        switch session.state {
        case .idle, .stopped, .error: "START"
        case .starting: "STARTING…"
        case .running: "STOP"
        case .interrupted: "PAUSED — STOP"
        }
    }

    private var buttonColor: Color {
        switch session.state {
        case .idle, .stopped, .error: .green
        case .starting: .gray
        case .running, .interrupted: .red
        }
    }

    private var errorMessage: String? {
        if case let .error(message) = session.state { return message }
        return nil
    }

    private func toggleSession() {
        if isSessionActive {
            session.stop()
        } else {
            Task { await session.start() }
        }
    }
}
