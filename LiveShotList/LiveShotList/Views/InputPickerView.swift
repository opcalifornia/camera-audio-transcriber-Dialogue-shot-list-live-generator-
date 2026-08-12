import AVFoundation
import SwiftUI

/// Lets the operator explicitly choose an input by name (e.g. the DJI Mic 2
/// transmitter once it's paired) rather than trusting whatever iOS defaults
/// to. The checkmark reflects the *actually active* route (`activeInputUID`),
/// not just what was last requested — if a selection silently failed to
/// take effect, this list will honestly show that nothing here is checked,
/// consistent with the rest of the app never asserting success it hasn't verified.
struct InputPickerView: View {
    @ObservedObject var audioSession: AudioSessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectionInFlight: String?

    var body: some View {
        NavigationStack {
            List {
                if audioSession.availableInputs.isEmpty {
                    ContentUnavailableView(
                        "No Inputs Found",
                        systemImage: "mic.slash",
                        description: Text("Pair your DJI transmitter over Bluetooth in iOS Settings, then tap Refresh.")
                    )
                } else {
                    ForEach(audioSession.availableInputs, id: \.uid) { port in
                        Button {
                            select(port)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(port.portName)
                                        .font(.body)
                                    Text(friendlyPortType(port.portType))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectionInFlight == port.uid {
                                    ProgressView()
                                } else if audioSession.activeInputUID == port.uid {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .navigationTitle("Audio Input")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Refresh") { audioSession.refreshAvailableInputs() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { audioSession.refreshAvailableInputs() }
    }

    private func select(_ port: AVAudioSessionPortDescription) {
        selectionInFlight = port.uid
        Task {
            _ = await audioSession.selectInput(port)
            selectionInFlight = nil
        }
    }

    private func friendlyPortType(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .builtInMic: "Built-in Microphone"
        case .bluetoothHFP: "Bluetooth (Hands-Free)"
        case .bluetoothLE: "Bluetooth LE"
        case .bluetoothA2DP: "Bluetooth (A2DP — no mic)"
        case .headsetMic: "Wired Headset"
        case .usbAudio: "USB Audio"
        default: type.rawValue
        }
    }
}
