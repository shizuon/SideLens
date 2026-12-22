import AVFoundation

/// Audio MIDI Setup receives the iPhone's playback stream over the cable.
/// Only monitor the built-in microphone while the negotiated USB route exists.
final class USBMicrophone {
    private let engine = AVAudioEngine()
    private let amplifier = AVAudioUnitEQ(numberOfBands: 1)
    private var observer: NSObjectProtocol?

    private static var routed: Bool {
        let route = AVAudioSession.sharedInstance().currentRoute
        return route.inputs.first?.portType == .builtInMic &&
            route.outputs.count == 1 && route.outputs.first?.portType == .usbAudio
    }

    func setGain(_ gain: Float) {
        guard Self.routed else { return }
        amplifier.globalGain = 20 * log10(max(1, gain))
        engine.mainMixerNode.outputVolume = min(1, gain)
    }

    func start(gain: Float, level: @escaping (Double) -> Void, disconnected: @escaping () -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        guard let input = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            throw Feedback("未找到 iPhone 内置麦克风")
        }
        try session.setPreferredInput(input)
        guard Self.routed else { throw Feedback("未接通 USB 音频，请在 Mac 的「音频 MIDI 设置」启用 iPhone 并重新连接") }
        let source = engine.inputNode
        let format = source.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Feedback("USB 录音格式不可用") }
        let mixer = engine.mainMixerNode
        mixer.outputVolume = 0
        amplifier.bands[0].bypass = true
        engine.attach(amplifier)
        engine.connect(source, to: amplifier, format: format)
        engine.connect(amplifier, to: mixer, format: format)
        mixer.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            var peak: Float = 0
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[i])) }
            level(min(1, Double(sqrt(peak))))
        }
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: session, queue: nil) { [weak mixer] _ in
            guard !Self.routed else { return }
            mixer?.outputVolume = 0
            disconnected()
        }
        do {
            try engine.start()
            guard Self.routed else { throw Feedback("USB 音频已断开") }
            setGain(gain)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard let observer else { return }
        NotificationCenter.default.removeObserver(observer)
        self.observer = nil
        engine.mainMixerNode.outputVolume = 0
        engine.stop()
        engine.mainMixerNode.removeTap(onBus: 0)
    }

    deinit { stop() }
}
