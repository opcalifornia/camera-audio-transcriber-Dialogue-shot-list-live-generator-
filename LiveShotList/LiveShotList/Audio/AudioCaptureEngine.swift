import AVFoundation
import Foundation

enum AudioCaptureError: Error {
    case converterCreationFailed
}

/// Taps `AVAudioEngine`'s input node and converts every buffer to the
/// format Deepgram's streaming API expects — 16-bit signed linear PCM,
/// mono, 16 kHz — using `AVAudioConverter`. We do not hand-roll resampling
/// math anywhere in this file, by design: `AVAudioConverter` is Apple's
/// system resampler/format-converter and is what should be trusted here.
///
/// ## Why we tap at the *native* hardware format, not the target format
///
/// It's tempting to pass the 16kHz/Int16 target format directly to
/// `installTap(onBus:bufferSize:format:block:)` and let the engine handle
/// conversion invisibly. On the **input node specifically**, requesting a
/// tap format that doesn't match the hardware's native format is a known
/// source of runtime crashes/exceptions on iOS (widely reported, format
/// mismatch assertions inside CoreAudio) — it works more reliably for
/// *output*/mixer nodes than for the raw input node. So instead we always
/// tap using the input node's own native format (whatever that is — 8kHz
/// mono for Bluetooth HFP, 44.1/48kHz for the built-in mic, we do not
/// assume) and convert ourselves, explicitly, after the fact. This is also
/// what makes it possible to log the real hardware rate before any
/// conversion happens.
@MainActor
final class AudioCaptureEngine: ObservableObject {

    @Published private(set) var isRunning = false

    /// True native format of whatever's currently plugged/paired in,
    /// updated every time capture (re)starts. This is the ground-truth
    /// answer to "what sample rate are we actually receiving" — log it,
    /// don't assume it.
    @Published private(set) var nativeInputFormat: AVAudioFormat?

    let levelMeter = AudioLevelMeter()

    /// Fires with raw 16-bit/16kHz/mono PCM bytes, ready to send to
    /// Deepgram as-is (matches the `encoding=linear16&sample_rate=16000`
    /// query params `DeepgramStreamingClient` connects with).
    var onAudioData: ((Data) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
    )!

    // Tap buffer size in frames, at the *native* input rate. 1024 frames is
    // a conservative middle ground: small enough to keep added latency low
    // (~21ms at 48kHz, ~64ms at 16kHz, ~128ms at 8kHz) without generating
    // an excessive number of tiny buffers/converter calls per second.
    private let tapBufferSize: AVAudioFrameCount = 1024

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange),
            name: .AVAudioEngineConfigurationChange,
            object: engine
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Starts (or restarts) capture using the input node's current native
    /// format. Call this after `AudioSessionManager.activate()` and after
    /// every confirmed route change — the native format can change (e.g.
    /// built-in mic's 48kHz vs. a Bluetooth HFP device's 8kHz) and a tap
    /// installed against the old format becomes invalid.
    func start() throws {
        stop()

        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        nativeInputFormat = inputFormat

        Log.audio.notice(
            "Starting capture. Native input format: \(inputFormat.sampleRate, privacy: .public)Hz, \(inputFormat.channelCount, privacy: .public)ch, commonFormat=\(inputFormat.commonFormat.rawValue, privacy: .public)"
        )

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            Log.audio.error("Failed to create AVAudioConverter from \(inputFormat.sampleRate) to \(self.targetFormat.sampleRate)")
            throw AudioCaptureError.converterCreationFailed
        }
        self.converter = converter

        levelMeter.reset()

        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            Task { @MainActor in
                self.levelMeter.ingest(buffer)
                self.convertAndEmit(buffer, converter: converter)
            }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    /// Safe to call even when nothing is running (also used internally by
    /// `start()` to reset state before installing a fresh tap) —
    /// `removeTap(onBus:)` is a documented no-op if no tap is installed.
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        converter = nil
        isRunning = false
    }

    /// Converts one native-format buffer to the fixed 16-bit/16kHz/mono
    /// target and hands the raw bytes to `onAudioData`. Uses the
    /// block-based `AVAudioConverter.convert(to:error:withInputFrom:)` API:
    /// each call here converts exactly one input buffer — the input block
    /// hands it over once (`.haveData`) then reports `.noDataNow` on any
    /// further pull within the same call, which is the documented pattern
    /// for converting discrete buffers one at a time rather than a
    /// continuous file/stream.
    private func convertAndEmit(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter) {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            return
        }

        var bufferConsumed = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            if bufferConsumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            bufferConsumed = true
            inputStatus.pointee = .haveData
            return buffer
        }

        if let conversionError {
            Log.audio.error("AVAudioConverter error: \(conversionError.localizedDescription, privacy: .public)")
            return
        }
        guard status != .error, outputBuffer.frameLength > 0, let channelData = outputBuffer.int16ChannelData else {
            return
        }

        let byteCount = Int(outputBuffer.frameLength) * MemoryLayout<Int16>.size
        let data = Data(bytes: channelData[0], count: byteCount)
        onAudioData?(data)
    }

    /// `AVAudioEngine` posts this when the underlying hardware
    /// configuration changes — most relevantly here, when the active audio
    /// route changes (a Bluetooth device connects/disconnects, etc). Any
    /// tap installed against the old native format is now invalid, so we
    /// restart capture against whatever the (possibly new) native format
    /// is. `AudioSessionManager`'s route-change handling covers the
    /// session-level state (which device is active, user-facing warnings);
    /// this is the lower-level engine-graph plumbing needed to keep taps
    /// alive across that same event.
    @objc private func handleEngineConfigurationChange(_ notification: Notification) {
        Task { @MainActor in
            guard self.isRunning else { return }
            Log.audio.notice("AVAudioEngine configuration changed; restarting capture with new native format")
            do {
                try self.start()
            } catch {
                Log.audio.error("Failed to restart capture after configuration change: \(error.localizedDescription, privacy: .public)")
                self.isRunning = false
            }
        }
    }
}
