import CoreMediaIO
import AVFoundation

/// Send frames to the input queue of the installed OBS camera extension.
/// Publishing is opt-in. No OBS scene or application settings are changed.
final class CameraSink {
    static let deviceUID = "7626645E-4425-469E-9D8B-97E0FA59AC75"
    static let label = "OBS Virtual Camera"
    private let device: CMIODeviceID
    private let stream: CMIOStreamID
    private let queue: CMSimpleQueue
    private var format: CMVideoFormatDescription?
    private var started = false

    static func findDevice() -> (device: CMIODeviceID, stream: CMIOStreamID)? {
        for device in objects(CMIOObjectID(UInt32(kCMIOObjectSystemObject)), UInt32(kCMIOHardwarePropertyDevices)) {
            var uid: Unmanaged<CFString>?
            guard read(device, UInt32(kCMIODevicePropertyDeviceUID), &uid),
                  let value = uid?.takeRetainedValue() as String?,
                  value.caseInsensitiveCompare(deviceUID) == .orderedSame else { continue }
            let streams = objects(device, UInt32(kCMIODevicePropertyStreams))
            for stream in streams {
                var direction: UInt32 = 0
                if read(stream, UInt32(kCMIOStreamPropertyDirection), &direction), direction == 0 {
                    return (device, stream)
                }
            }
        }
        return nil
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

    init() throws {
        guard let ids = Self.findDevice() else { throw Feedback("请先启用 OBS 的虚拟摄像头扩展") }
        device = ids.device
        stream = ids.stream
        var unmanaged: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &unmanaged) == noErr,
              let buffer = unmanaged?.takeRetainedValue() else { throw Feedback("无法打开 OBS 摄像头队列") }
        queue = buffer
        let status = CMIODeviceStartStream(device, stream)
        guard status == noErr else { throw Feedback("虚拟摄像头忙，请在 OBS 中停止虚拟摄像头后重试 · \(status)") }
        started = true
    }

    deinit {
        if started { CMIODeviceStopStream(device, stream) }
    }

    @discardableResult func publish(_ image: CVPixelBuffer) throws -> Bool {
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return false }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: image) {
            let result = CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                imageBuffer: image, formatDescriptionOut: &format)
            guard result == noErr else { throw Feedback("生成摄像头格式失败 · \(result)") }
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let result = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
            imageBuffer: image, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        guard result == noErr, let sample else { throw Feedback("创建摄像头画面失败 · \(result)") }
        let retained = Unmanaged.passRetained(sample)
        let status = CMSimpleQueueEnqueue(queue, element: retained.toOpaque())
        if status != noErr {
            retained.release()
            throw Feedback("摄像头输出中断 · \(status)")
        }
        return true
    }
}
