import UIKit
import AVFoundation

/// All capture-session mutations and delegate calls use one serial queue.
final class PhoneCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "SideLens.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private var camera: AVCaptureDeviceInput?
    private var microphone: AVCaptureDeviceInput?
    private var compressor: VideoEncoder?
    private var converter = PCMConverter()
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?
    private var front = true
    private var observers: [NSObjectProtocol] = []
    private weak var link: Link?
    private var lastMeter = 0.0
    var onState: (Bool, Bool, Bool) -> Void = { _, _, _ in }
    var onError: (String) -> Void = { _ in }
    var onImage: (CVPixelBuffer) -> Void = { _ in }
    var onLevel: (Double) -> Void = { _ in }

    override init() {
        super.init()
        session.automaticallyConfiguresApplicationAudioSession = false
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        audio.setSampleBufferDelegate(self, queue: queue)
        for event in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            let observer = NotificationCenter.default.addObserver(forName: event, object: session, queue: nil) {
                [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self, self.camera != nil || self.microphone != nil else { return }
                    self.shutdown()
                    self.publish()
                    self.onError("采集中断，请重新开启摄像头或麦克风")
                }
            }
            observers.append(observer)
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func set(_ sensor: Sensor, enabled: Bool, link: Link) {
        queue.async { [self] in
            self.link = link
            do {
                switch sensor {
                case .camera: try configureCamera(enabled: enabled, front: front)
                case .mic: try configureMicrophone(enabled: enabled)
                }
                reconcile()
            } catch { onError(error.localizedDescription) }
            publish()
        }
    }

    func flip() {
        queue.async { [self] in
            guard camera != nil else { return }
            do { try configureCamera(enabled: true, front: !front) }
            catch { onError(error.localizedDescription) }
            publish()
        }
    }

    func adjust(zoom: CGFloat, locked: Bool, exposure: Float) {
        queue.async { [self] in
            guard let device = camera?.device else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.videoZoomFactor = max(device.minAvailableVideoZoomFactor, min(zoom, device.maxAvailableVideoZoomFactor))
                let focus: AVCaptureDevice.FocusMode = locked ? .locked : .continuousAutoFocus
                let light: AVCaptureDevice.ExposureMode = locked ? .locked : .continuousAutoExposure
                let white: AVCaptureDevice.WhiteBalanceMode = locked ? .locked : .continuousAutoWhiteBalance
                if device.isFocusModeSupported(focus) { device.focusMode = focus }
                if device.isExposureModeSupported(light) { device.exposureMode = light }
                if device.isWhiteBalanceModeSupported(white) { device.whiteBalanceMode = white }
                let bias = max(device.minExposureTargetBias, min(exposure, device.maxExposureTargetBias))
                device.setExposureTargetBias(bias)
            } catch { onError(error.localizedDescription) }
        }
    }

    func stop() {
        queue.async { [self] in
            link = nil
            shutdown()
        }
    }

    private func shutdown() {
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        removeCamera()
        if let microphone {
            session.removeInput(microphone)
            session.removeOutput(audio)
            self.microphone = nil
            deactivateAudio()
        }
        session.commitConfiguration()
    }

    private func publish() {
        onState(camera != nil, microphone != nil, front)
    }

    private func reconcile() {
        if camera != nil || microphone != nil {
            if !session.isRunning { session.startRunning() }
            if !session.isRunning {
                shutdown()
                onError("无法启动采集，请检查相机与麦克风权限")
            }
        } else if session.isRunning { session.stopRunning() }
    }

    private func removeCamera() {
        observation = nil
        rotation = nil
        if let camera {
            session.removeInput(camera)
            session.removeOutput(video)
            self.camera = nil
        }
        compressor?.invalidate()
        compressor = nil
    }

    private func configureCamera(enabled: Bool, front: Bool) throws {
        if !enabled {
            session.beginConfiguration()
            removeCamera()
            session.commitConfiguration()
            return
        }
        guard let link,
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video,
                                                   position: front ? .front : .back)
        else { throw Feedback("这台设备没有可用的相机") }
        let next = try AVCaptureDeviceInput(device: device)
        let old = camera
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let old { session.removeInput(old) }
        guard session.canAddInput(next) else {
            if let old { session.addInput(old) }
            throw Feedback("这枚镜头暂时不可用")
        }
        session.addInput(next)
        if old == nil {
            guard session.canAddOutput(video) else {
                session.removeInput(next)
                throw Feedback("相机输出不可用")
            }
            session.addOutput(video)
        }
        let rate: Int
        do {
            rate = try selectFormat(device)
        } catch {
            session.removeInput(next)
            if let old { session.addInput(old) } else { session.removeOutput(video) }
            throw error
        }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        if let connection = video.connection(with: .video), connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
        camera = next
        self.front = front
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = coordinator
        observation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) {
            [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            self?.queue.async { [weak self] in
                guard let connection = self?.video.connection(with: .video), connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
        compressor?.invalidate()
        compressor = VideoEncoder(fps: rate, bitrate: rate == 60 ? 12_000_000 : 7_000_000, frames: link.frames,
            emit: { [weak link] in link?.sendVideo($0) },
            failure: { [weak self] error in self?.fail(.camera, message: error) })
    }

    // Explicitly choose a video format. A resolution preset alone may
    // select a 30 fps format even when the lens supports 1080p60.
    private func selectFormat(_ device: AVCaptureDevice) throws -> Int {
        let candidates = device.formats.filter {
            let type = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                   type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        for (width, height, rate) in [(1920, 1080, 60), (1280, 720, 60), (1920, 1080, 30), (1280, 720, 30)] {
            let modes = candidates.filter { format in
                let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return size.width == width && size.height == height &&
                    format.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
                    }
            }
            guard let format = modes.first(where: {
                CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            }) ?? modes.first else { continue }
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if #available(iOS 18.0, *), device.isAutoVideoFrameRateEnabled {
                device.isAutoVideoFrameRateEnabled = false
            }
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(rate))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            return rate
        }
        throw Feedback("镜头没有可用的 1080p 或 720p 视频格式")
    }

    private func configureMicrophone(enabled: Bool) throws {
        guard enabled != (microphone != nil) else { return }
        if !enabled, let microphone {
            session.beginConfiguration()
            session.removeInput(microphone)
            session.removeOutput(audio)
            self.microphone = nil
            session.commitConfiguration()
            deactivateAudio()
            return
        }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw Feedback("没有可用的麦克风") }
        let input = try AVCaptureDeviceInput(device: device)
        let route = AVAudioSession.sharedInstance()
        try route.setCategory(.record, mode: .measurement)
        try route.setPreferredSampleRate(Sound.rate)
        try route.setActive(true)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input) else { deactivateAudio(); throw Feedback("无法连接麦克风") }
        session.addInput(input)
        guard session.canAddOutput(audio) else {
            session.removeInput(input)
            deactivateAudio()
            throw Feedback("无法读取麦克风")
        }
        session.addOutput(audio)
        microphone = input
        converter = PCMConverter()
    }

    private func deactivateAudio() {
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { onError("释放录音设备失败 · \(error.localizedDescription)") }
    }

    private func fail(_ sensor: Sensor, message: String) {
        queue.async { [weak self] in
            guard let self, let link = self.link else { return }
            self.set(sensor, enabled: false, link: link)
            self.onError(message)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let link else { return }
        let now = CACurrentMediaTime()
        if output === video, let image = sample.imageBuffer, let compressor {
            compressor.encode(image, time: sample.presentationTimeStamp)
            onImage(image)
        } else if output === audio, microphone != nil {
            do {
                let pcm = try converter.convert(sample)
                guard !pcm.isEmpty else { return }
                for start in stride(from: 0, to: pcm.count, by: 3840) {
                    link.sendSound(pcm.subdata(in: start..<min(start + 3840, pcm.count)))
                }
                if now - lastMeter > 0.07 {
                    lastMeter = now
                    onLevel(Sound.peak(pcm))
                }
            } catch { fail(.mic, message: error.localizedDescription) }
        }
    }
}
