import CoreMediaIO
import CoreAudio
import CoreVideo
import Foundation
import OSLog

enum CameraError: Error { case unsupportedFormat, noProducer, allocation(OSStatus) }

/// The provider delivers all client calls on the same serial queue as the timers.
/// One producer supplies video. CMIO distributes each frame to all authorized readers.
final class CameraDevice: NSObject, CMIOExtensionDeviceSource {
    static let duration = CMTime(value: 1, timescale: SideLensCamera.frameRate)
    private static let pixelType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private(set) var device: CMIOExtensionDevice!
    private var input: CameraStream!
    private var output: CameraStream!
    private let queue: DispatchQueue
    private let format: CMVideoFormatDescription
    private let black: CVPixelBuffer
    private let log = Logger(subsystem: "local.sidelens.camera.extension", category: "frames")
    private var producer: CMIOExtensionClient?
    private var polling: DispatchSourceTimer?
    private var reading = false
    private var generation = 0
    private var readers = 0
    private var standby: DispatchSourceTimer?
    private var lastFrame: TimeInterval = 0

    init(queue: DispatchQueue) throws {
        self.queue = queue
        let width = SideLensCamera.width, height = SideLensCamera.height
        var image: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        let allocated = CVPixelBufferCreate(nil, width, height, Self.pixelType, attributes, &image)
        guard allocated == kCVReturnSuccess, let image else { throw CameraError.allocation(allocated) }
        black = image
        let locked = CVPixelBufferLockBaseAddress(image, [])
        guard locked == kCVReturnSuccess else { throw CameraError.allocation(locked) }
        for plane in 0...1 {
            let count = CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane)
            memset(CVPixelBufferGetBaseAddressOfPlane(image, plane)!, plane == 0 ? 16 : 128, count)
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        var description: CMVideoFormatDescription?
        let result = CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description)
        guard result == noErr, let description else { throw CameraError.allocation(result) }
        format = description
        super.init()
        device = CMIOExtensionDevice(localizedName: SideLensCamera.name,
            deviceID: UUID(uuidString: SideLensCamera.uid)!, legacyDeviceID: nil, source: self)
        let video = CMIOExtensionStreamFormat(formatDescription: description, maxFrameDuration: Self.duration,
            minFrameDuration: Self.duration, validFrameDurations: nil)
        output = CameraStream(camera: self, format: video, sink: false)
        input = CameraStream(camera: self, format: video, sink: true)
        try device.addStream(output.stream)
        try device.addStream(input.stream)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let properties = CMIOExtensionDeviceProperties(dictionary: [:])
        if keys.contains(.deviceTransportType) { properties.transportType = Int(kAudioDeviceTransportTypeVirtual) }
        if keys.contains(.deviceModel) { properties.model = SideLensCamera.name }
        return properties
    }

    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}

    func reserve(_ client: CMIOExtensionClient) -> Bool {
        if let producer { return producer.clientID == client.clientID }
        producer = client
        return true
    }

    func disconnect(_ client: CMIOExtensionClient) {
        if producer?.clientID == client.clientID { stopInput() }
    }

    func startInput() throws {
        guard producer != nil else { throw CameraError.noProducer }
        guard polling == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 180, leeway: .microseconds(250))
        timer.setEventHandler { [weak self] in self?.consume() }
        polling = timer
        timer.resume()
    }

    func stopInput() {
        polling?.cancel()
        polling = nil
        generation += 1
        producer = nil
        reading = false
        lastFrame = 0
        if readers > 0 { sendBlack() }
    }

    private func consume() {
        guard !reading, let producer, polling != nil else { return }
        reading = true
        let epoch = generation
        input.stream.consumeSampleBuffer(from: producer) { [weak self] sample, sequence, flags, more, error in
            self?.queue.async { [weak self] in
                guard let self, self.generation == epoch else { return }
                self.reading = false
                if let error {
                    self.log.error("Camera input failed: \((error as NSError).code)")
                    return
                }
                guard let sample else { return }
                let now = CMClockGetTime(CMClockGetHostTimeClock())
                let nanos = UInt64(now.seconds * 1_000_000_000)
                if self.readers > 0, let image = sample.imageBuffer,
                   CVPixelBufferGetWidth(image) == SideLensCamera.width,
                   CVPixelBufferGetHeight(image) == SideLensCamera.height,
                   CVPixelBufferGetPixelFormatType(image) == Self.pixelType {
                    self.lastFrame = now.seconds
                    self.output.stream.send(sample, discontinuity: flags, hostTimeInNanoseconds: nanos)
                }
                self.input.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(
                    sequenceNumber: sequence, hostTimeInNanoseconds: nanos))
                if more { self.consume() }
            }
        }
    }

    func addReader() {
        readers += 1
        guard readers == 1 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self, self.readers > 0 else { return }
            if CMClockGetTime(CMClockGetHostTimeClock()).seconds - self.lastFrame >= 0.3 { self.sendBlack() }
        }
        standby = timer
        timer.resume()
    }

    func removeReader() {
        readers -= 1
        if readers == 0 {
            standby?.cancel()
            standby = nil
            lastFrame = 0
        }
    }

    // Clear the last phone image as soon as the producer stops or switches targets.
    private func sendBlack() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(duration: Self.duration, presentationTimeStamp: now, decodeTimeStamp: .invalid)
        var frame: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: black,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &frame)
        guard status == noErr, let frame else {
            log.error("Standby frame creation failed: \(status)")
            return
        }
        output.stream.send(frame, discontinuity: [], hostTimeInNanoseconds: UInt64(now.seconds * 1_000_000_000))
    }
}
