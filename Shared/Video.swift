import AVFoundation
import VideoToolbox

// Each access unit carries two H.264 or three HEVC parameter sets. A new
// format therefore starts cleanly after rotation or a quality change.
enum VideoPacket {
    static func make(_ sample: CMSampleBuffer) throws -> Data {
        guard let format = sample.formatDescription, let block = sample.dataBuffer else {
            throw Feedback(String(localized: "视频帧缺少格式或数据"))
        }
        var data = Data(capacity: block.dataLength + 128)
        let hevc = CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC
        let count = hevc ? 3 : 2
        data.append(UInt8(count))
        for i in 0..<count {
            var base: UnsafePointer<UInt8>?
            var size = 0
            var header: Int32 = 0
            let status = hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format,
                    parameterSetIndex: i, parameterSetPointerOut: &base, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: &header)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format,
                parameterSetIndex: i, parameterSetPointerOut: &base, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: &header)
            guard status == noErr, let base, header == 4 else { throw Feedback(String(localized: "编码格式异常")) }
            data.appendBig(UInt32(size))
            data.append(base, count: size)
        }
        let offset = data.count
        data.count += block.dataLength
        let result = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength,
                                       destination: bytes.baseAddress!.advanced(by: offset))
        }
        guard result == noErr else { throw Feedback(String(localized: "无法读取编码帧")) }
        return data
    }
}

final class VideoReader {
    private var config = Data()
    private var format: CMVideoFormatDescription?

    func sample(_ data: Data) throws -> CMSampleBuffer {
        let invalid = Feedback(String(localized: "视频帧格式无效"))
        guard let first = data.first, first == 2 || first == 3 else { throw invalid }
        let count = Int(first)
        var offsets: [Int] = []
        var sizes: [Int] = []
        var start = 1
        for _ in 0..<count {
            guard start + 4 <= data.count else { throw invalid }
            let size = Int(data.bigUInt32(at: start))
            start += 4
            guard (1...4096).contains(size), start + size <= data.count else { throw invalid }
            offsets.append(start)
            sizes.append(size)
            start += size
        }
        guard start + 5 <= data.count else { throw invalid }
        let params = data.prefix(start)
        if config != params {
            var description: CMFormatDescription?
            let result = data.withUnsafeBytes { bytes -> OSStatus in
                let base = bytes.bindMemory(to: UInt8.self).baseAddress!
                let pointers = offsets.map { base.advanced(by: $0) }
                if count == 3 {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault,
                        parameterSetCount: count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
                }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                    parameterSetCount: count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
            guard result == noErr, let description else { throw invalid }
            let size = CMVideoFormatDescriptionGetDimensions(description)
            guard (1...8192).contains(size.width), (1...8192).contains(size.height),
                  Int(size.width) * Int(size.height) <= 16_777_216 else { throw invalid }
            config = Data(params)
            format = description
        }

        var length = data.count - start
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
            memoryBlock: nil, blockLength: length, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: length, flags: 0,
            blockBufferOut: &block) == noErr, let block else { throw invalid }
        let copy = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!.advanced(by: start),
                blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copy == noErr else { throw invalid }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &length,
            sampleBufferOut: &sample) == noErr, let sample else { throw invalid }
        return sample
    }
}

final class VideoEncoder {
    private let fps: Int
    private let bitrate: Int
    private let frames: VideoWindow
    private let preferHEVC: Bool
    private(set) var hevc = false
    private let emit: (Data) -> Void
    private let failure: (String) -> Void
    private var session: VTCompressionSession?
    private var dimensions = CGSize.zero

    init(fps: Int, bitrate: Int, preferHEVC: Bool = false, frames: VideoWindow, emit: @escaping (Data) -> Void,
         failure: @escaping (String) -> Void) {
        self.fps = fps
        self.bitrate = bitrate
        self.frames = frames
        self.preferHEVC = preferHEVC
        self.emit = emit
        self.failure = failure
    }

    deinit { invalidate() }

    func invalidate() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    // The caller serializes input with teardown on its capture queue.
    @discardableResult
    func encode(_ image: CVPixelBuffer, time: CMTime, retry: (() -> Void)? = nil,
                onDrop: (() -> Void)? = nil) -> Bool {
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let size = CGSize(width: width, height: height)
        if size != dimensions || session == nil {
            invalidate()
            do {
                session = try makeSession(width, height)
                dimensions = size
            } catch {
                failure(error.localizedDescription)
                return false
            }
        }
        let parallelism = hevc && fps > 60 ? 2 : 1
        guard let ticket = frames.reserve(bitrate: bitrate, parallelism: parallelism, emit: emit, retry: retry)
        else { return false }
        let status = VTCompressionSessionEncodeFrame(session!, imageBuffer: image,
            presentationTimeStamp: time, duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: nil, infoFlagsOut: nil) { [frames, failure] code, flags, sample in
                guard code == noErr, let sample, !flags.contains(.frameDropped) else {
                    frames.complete(ticket, data: nil)
                    if code != noErr { failure(String(localized: "视频编码中断 (\(code))")) }
                    else { onDrop?() }
                    return
                }
                do { frames.complete(ticket, data: try VideoPacket.make(sample)) }
                catch { frames.complete(ticket, data: nil); failure(error.localizedDescription) }
            }
        if status != noErr {
            frames.complete(ticket, data: nil)
            failure(String(localized: "视频编码失败 (\(status))"))
            return false
        }
        return true
    }

    private func makeSession(_ width: Int, _ height: Int) throws -> VTCompressionSession {
        var lastError: OSStatus = noErr
        for useHEVC in preferHEVC ? [true, false] : [false] {
            for lowLatency in [true, false] {
                var spec: [CFString: Any] = [:]
                if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
                #if os(macOS)
                if useHEVC { spec[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder] = true }
                #endif
                var candidate: VTCompressionSession?
                lastError = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(width),
                    height: Int32(height), codecType: useHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                    encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                    compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &candidate)
                guard lastError == noErr, let candidate else { continue }
                let options: [CFString: Any] = [
                    kVTCompressionPropertyKey_RealTime: true,
                    kVTCompressionPropertyKey_AllowFrameReordering: false,
                    kVTCompressionPropertyKey_ProfileLevel: useHEVC
                        ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel,
                    kVTCompressionPropertyKey_ExpectedFrameRate: fps,
                    kVTCompressionPropertyKey_MaxKeyFrameInterval: 3600,
                    kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 60,
                    kVTCompressionPropertyKey_MaxFrameDelayCount: 0,
                    kVTCompressionPropertyKey_AverageBitRate: bitrate
                ]
                lastError = VTSessionSetProperties(candidate, propertyDictionary: options as CFDictionary)
                if lastError == noErr {
                    VTSessionSetProperty(candidate, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality,
                                         value: kCFBooleanTrue)
                    lastError = VTCompressionSessionPrepareToEncodeFrames(candidate)
                }
                if lastError == noErr {
                    hevc = useHEVC
                    return candidate
                }
                VTCompressionSessionInvalidate(candidate)
            }
        }
        throw Feedback(String(localized: "设备无法启动低延迟视频编码 (\(lastError))"))
    }
}

@MainActor
final class VideoDecoder {
    private let reader = VideoReader()
    private var session: VTDecompressionSession?
    private var activeFormat: CMFormatDescription?

    deinit { Self.retire(session) }

    private nonisolated static func retire(_ session: VTDecompressionSession?) {
        guard let session else { return }
        // VideoToolbox can wait for outstanding frames when a display rotates.
        Task.detached(priority: .utility) { VTDecompressionSessionInvalidate(session) }
    }

    func decode(_ data: Data, completion: @escaping @MainActor (Result<CVPixelBuffer, Error>) -> Void) throws {
        let sample = try reader.sample(data)
        let format = sample.formatDescription!
        if activeFormat !== format {
            Self.retire(session)
            session = nil
            activeFormat = nil
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferIOSurfacePropertiesKey: [:],
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault,
                formatDescription: format, decoderSpecification: nil,
                imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                decompressionSessionOut: &session)
            guard status == noErr else { throw Feedback(String(localized: "无法创建解码器 (\(status))")) }
            activeFormat = format
        }
        let result = VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback], infoFlagsOut: nil) {
                [weak self] code, _, pixel, _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard self?.activeFormat === format else { return }
                    if let pixel, code == noErr { completion(.success(pixel)) }
                    else { completion(.failure(Feedback(String(localized: "视频解码失败 (\(code))")))) }
                }
            }
        if result != noErr { throw Feedback(String(localized: "解码器无法接收画面 (\(result))")) }
    }
}
