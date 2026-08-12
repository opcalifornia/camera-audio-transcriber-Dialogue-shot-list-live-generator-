import SwiftUI

/// Horizontal VU-style input meter. Exists for one reason: from across a
/// room, glancing at the phone, you need to be able to tell the mic is
/// live without reading any text.
struct LevelMeterView: View {
    /// 0...1, already smoothed by `AudioLevelMeter`.
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))

                RoundedRectangle(cornerRadius: 6)
                    .fill(gradient)
                    .frame(width: max(6, proxy.size.width * CGFloat(level)))
                    .animation(.linear(duration: 0.08), value: level)
            }
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private var gradient: LinearGradient {
        LinearGradient(
            colors: [.green, .green, .yellow, .red],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

#Preview {
    VStack(spacing: 12) {
        LevelMeterView(level: 0.05)
        LevelMeterView(level: 0.4)
        LevelMeterView(level: 0.85)
    }
    .padding()
}
