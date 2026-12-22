import AVFoundation

/// Normalize whatever sample rate and channel count the iPhone route supplies.
final class PCMConverter {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Sound.rate, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?

    func convert(_ sample: CMSampleBuffer) throws -> Data {
        guard let description = sample.formatDescription, sample.numSamples > 0 else {
            throw Feedback(String(localized: "未收到录音格式"))
        }
        guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: stream) else { throw Feedback(String(localized: "录音格式无效")) }
        if converter?.inputFormat != format { converter = AVAudioConverter(from: format, to: target) }
        let count = AVAudioFrameCount(sample.numSamples)
        let frames = AVAudioFrameCount(ceil(Double(count) * Sound.rate / format.sampleRate)) + 64
        guard let converter, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else {
            throw Feedback(String(localized: "当前麦克风格式无法转换"))
        }
        input.frameLength = count
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                                   into: input.mutableAudioBufferList)
        guard status == noErr else { throw Feedback(String(localized: "读取麦克风数据失败 (\(status))")) }
        var used = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if used { state.pointee = .noDataNow; return nil }
            used = true
            state.pointee = .haveData
            return input
        }
        guard result != .error else { throw error ?? Feedback(String(localized: "麦克风转换失败")) as Error }
        return Data(bytes: output.int16ChannelData![0], count: Int(output.frameLength) * 2)
    }
}
