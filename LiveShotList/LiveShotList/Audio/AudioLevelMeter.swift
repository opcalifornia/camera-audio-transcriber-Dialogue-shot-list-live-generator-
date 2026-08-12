import AVFoundation
import Foundation

/// Computes a smoothed, normalized (0...1) input level from raw PCM buffers
/// for the on-screen meter. This exists purely so the operator can *see*
/// that the mic is live from across a room — "if I can't see levels
/// moving, I can't trust it at an event."
///
/// Deliberately reads from the buffer *before* our 16kHz/16-bit conversion
/// (fed the native-format buffer straight from the tap), so the meter
/// reflects the true input signal rather than anything altered by the
/// resample step.
@MainActor
final class AudioLevelMeter: ObservableObject {
    /// 0 (silence) ... 1 (near/at clipping). Smoothed for a readable meter,
    /// not raw sample-accurate RMS.
    @Published private(set) var normalizedLevel: Float = 0

    private var smoothedDB: Float = -60

    /// Fast attack, slower release — the meter should jump immediately when
    /// someone speaks but not flicker back to zero between syllables.
    private let attackCoefficient: Float = 0.6
    private let releaseCoefficient: Float = 0.15

    private let floorDB: Float = -50
    private let ceilingDB: Float = 0

    func ingest(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return }

        let samples = channelData[0]
        var sumOfSquares: Float = 0
        for i in 0..<frameLength {
            let sample = samples[i]
            sumOfSquares += sample * sample
        }
        let rms = sqrt(sumOfSquares / Float(frameLength))
        let db = rms > 0 ? 20 * log10(rms) : floorDB

        let coefficient = db > smoothedDB ? attackCoefficient : releaseCoefficient
        smoothedDB += coefficient * (db - smoothedDB)

        let clamped = max(floorDB, min(ceilingDB, smoothedDB))
        normalizedLevel = (clamped - floorDB) / (ceilingDB - floorDB)
    }

    func reset() {
        smoothedDB = floorDB
        normalizedLevel = 0
    }
}
