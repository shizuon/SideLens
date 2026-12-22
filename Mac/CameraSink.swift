import CoreMediaIO
import AVFoundation
import VideoToolbox

/// A camera must provide both a readable video source and a writable CMIO sink.
final class CameraSink {
    static let obsUID = "7626645E-4425-469E-9D8B-97E0FA59AC75"

    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let device: CMIODeviceID
        let stream: CMIOStreamID
        let width: Int
        let height: Int
        let pixelType: OSType
        let duration: CMTime
    }

    let destination: Device
    private let queue: CMSimpleQueue
    private var format: CMVideoFormatDescription?
    private var conversion: CameraConversion?
    private var started = false

    static func devices() -> [Device] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        return objects(system, UInt32(kCMIOHardwarePropertyDevices)).compactMap { device in
            var transport: UInt32 = 0
            guard read(device, UInt32(kCMIODevicePropertyTransportType), &transport),
                  transport == kAudioDeviceTransportTypeVirtual,
                  let uid = string(device, UInt32(kCMIODevicePropertyDeviceUID)),
                  let name = string(device, UInt32(kCMIOObjectPropertyName)) else { return nil }
            let streams = objects(device, UInt32(kCMIODevicePropertyStreams))
            var hasSource = false
            var sink: Device?
            for stream in streams {
                var direction: UInt32 = 0
                var value: Unmanaged<CMFormatDescription>?
                guard read(stream, UInt32(kCMIOStreamPropertyDirection), &direction),
                      read(stream, UInt32(kCMIOStreamPropertyFormatDescription), &value),
                      let format = value?.takeRetainedValue(), format.mediaType == .video else { continue }
                if direction == 1 { hasSource = true; continue }
                let pixel = format.mediaSubType.rawValue
                let size = format.dimensions
                guard direction == 0, sink == nil, size.width > 0, size.height > 0,
                      [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_32BGRA, kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_422YpCbCr8_yuvs].contains(pixel)
                else { continue }
                var fps: Double = 0
                let valid = read(stream, UInt32(kCMIOStreamPropertyFrameRate), &fps) && fps.isFinite && fps > 0
                let duration = CMTime(seconds: 1 / (valid ? fps : 60), preferredTimescale: 60_000)
                sink = Device(id: uid, name: name, device: device, stream: stream, width: Int(size.width),
                              height: Int(size.height), pixelType: pixel, duration: duration)
            }
            return hasSource ? sink : nil
        }.sorted {
            if $0.id == SideLensCamera.uid || $1.id == SideLensCamera.uid { return $1.id != SideLensCamera.uid }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func string(_ device: CMIODeviceID, _ key: UInt32) -> String? {
        var result: Unmanaged<CFString>?
        guard read(device, key, &result) else { return nil }
        return result?.takeRetainedValue() as String?
    }

    private static func objects(_ object: CMIOObjectID, _ selector: CMIOObjectPropertySelector) -> [UInt32] {
        var address = CMIOObjectPropertyAddress(mSelector: selector, mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                                                mElement: UInt32(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size >= 4 else { return [] }
        var values = [UInt32](repeating: 0, count: Int(size) / 4)
        var used: UInt32 = 0
        let status = values.withUnsafeMutableBytes {
            CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, $0.baseAddress)
        }
        return status == noErr ? Array(values.prefix(Int(used) / 4)) : []
    }

    private static func read<T>(_ object: CMIOObjectID, _ selector: CMIOObjectPropertySelector, _ value: inout T) -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: selector, mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
                                                mElement: UInt32(kCMIOObjectPropertyElementMain))
        var used: UInt32 = 0
        return withUnsafeMutableBytes(of: &value) {
            CMIOObjectGetPropertyData(object, &address, 0, nil, UInt32($0.count), &used, $0.baseAddress) == noErr
        }
    }

    init(destination: Device) throws {
        self.destination = destination
        var unmanaged: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(destination.stream, { _, _, _ in }, nil, &unmanaged) == noErr,
              let buffer = unmanaged?.takeRetainedValue() else { throw Feedback(String(localized: "无法打开 \(destination.name) 的画面队列")) }
        queue = buffer
        let status = CMIODeviceStartStream(destination.device, destination.stream)
        guard status == noErr else { throw Feedback(String(localized: "\(destination.name) 无法接收画面，请检查是否被占用：\(status)")) }
        started = true
    }

    deinit {
        if started { CMIODeviceStopStream(destination.device, destination.stream) }
    }

    @discardableResult func publish(_ frame: CVPixelBuffer) throws -> Bool {
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return false }
        let image: CVPixelBuffer
        // OBS accepts the native decoder format. Other sinks receive their declared format.
        if destination.id == Self.obsUID || (CVPixelBufferGetWidth(frame) == destination.width &&
            CVPixelBufferGetHeight(frame) == destination.height && CVPixelBufferGetPixelFormatType(frame) == destination.pixelType) {
            image = frame
        } else {
            if conversion == nil { conversion = try CameraConversion(destination) }
            guard let converted = try conversion!.convert(frame) else { return false }
            image = converted
        }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: image) {
            let result = CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                imageBuffer: image, formatDescriptionOut: &format)
            guard result == noErr else { throw Feedback(String(localized: "生成摄像头格式失败：\(result)")) }
        }
        var timing = CMSampleTimingInfo(duration: destination.duration,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let result = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: image, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        guard result == noErr, let sample else { throw Feedback(String(localized: "创建摄像头画面失败：\(result)")) }
        let retained = Unmanaged.passRetained(sample)
        let status = CMSimpleQueueEnqueue(queue, element: retained.toOpaque())
        if status != noErr {
            retained.release()
            throw Feedback(String(localized: "摄像头输出中断：\(status)"))
        }
        return true
    }
}

/// Preserve the full portrait frame when the receiving camera expects landscape.
final class CameraConversion {
    private let session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    private let limit = [kCVPixelBufferPoolAllocationThresholdKey: 8] as CFDictionary

    init(_ device: CameraSink.Device) throws {
        var transfer: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) == noErr, let transfer,
              VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_ScalingMode,
                  value: kVTScalingMode_Letterbox) == noErr else { throw Feedback(String(localized: "无法准备摄像头画面转换")) }
        session = transfer
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: device.width,
            kCVPixelBufferHeightKey: device.height,
            kCVPixelBufferPixelFormatTypeKey: device.pixelType,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        var storage: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &storage) == kCVReturnSuccess, let storage
        else { throw Feedback(String(localized: "无法创建摄像头画面缓冲区")) }
        pool = storage
    }

    func convert(_ image: CVPixelBuffer) throws -> CVPixelBuffer? {
        var target: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &target)
        if status == kCVReturnWouldExceedAllocationThreshold { return nil }
        guard status == kCVReturnSuccess, let target else { throw Feedback(String(localized: "摄像头画面分配失败：\(status)")) }
        let result = VTPixelTransferSessionTransferImage(session, from: image, to: target)
        guard result == noErr else { throw Feedback(String(localized: "摄像头画面转换失败：\(result)")) }
        return target
    }
}
