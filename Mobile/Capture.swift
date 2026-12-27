import UIKit
import AVFoundation

/// All capture-session mutations and delegate calls use one serial queue.
final class PhoneCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "SideLens.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private let recording = AVCaptureSession()
    private var direct: USBMicrophone?
    private var usbGain: Float = 1
    private var usbLimiter = true
    private var usbRate: Int?
    private var floating = false
    private var camera: AVCaptureDeviceInput?
    private var microphone: AVCaptureDeviceInput?
    private var compressor: VideoEncoder?
    private var converter = PCMConverter()
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?
    private var front = true
    private var mirrored = false
    private var observers: [NSObjectProtocol] = []
    private weak var link: Link?
    private var lastMeter = 0.0
    var onState: (Bool, Bool, Bool, Bool) -> Void = { _, _, _, _ in }
    var onError: (String) -> Void = { _ in }
    var onImage: (CVPixelBuffer) -> Void = { _ in }
    var onLevel: (Double) -> Void = { _ in }
    var onLens: (LensSettings, LensSettings) -> Void = { _, _ in }

    override init() {
        super.init()
        session.automaticallyConfiguresApplicationAudioSession = false
        recording.automaticallyConfiguresApplicationAudioSession = false
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        audio.setSampleBufferDelegate(self, queue: queue)
        // The user may foreground another camera app without interrupting the microphone.
        for (capture, sensor) in [(session, Sensor.camera), (recording, .mic)] {
            for event in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                let token = NotificationCenter.default.addObserver(forName: event, object: capture, queue: nil) {
                    [weak self] _ in
                    self?.fail(sensor, message: sensor == .camera
                        ? String(localized: "相机已中断，恢复后可在映伴中重新开启")
                        : String(localized: "麦克风已中断，恢复后可在映伴中重新开启"))
                }
                observers.append(token)
            }
        }
        let token = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: nil) { [weak self] note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                self?.fail(.mic, message: String(localized: "麦克风被系统中断，请重新开启"))
            }
        }
        observers.append(token)
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func set(_ sensor: Sensor, enabled: Bool, link: Link, usb: Bool = false) {
        queue.async { [self] in
            self.link = link
            do {
                switch sensor {
                case .camera: try configureCamera(enabled: enabled, front: front)
                case .mic: try configureMicrophone(enabled: enabled, usb: usb)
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

    func setUSBGain(_ gain: Float, limiter: Bool) {
        queue.async { [self] in
            usbGain = gain
            usbLimiter = limiter
            direct?.setGain(gain, limiter: limiter)
        }
    }

    func setUSBRate(_ rate: Int?) {
        queue.async { [self] in usbRate = rate }
    }

    func setMirrored(_ enabled: Bool) {
        queue.async { [self] in
            mirrored = enabled
            if let connection = video.connection(with: .video) {
                applyMirror(to: connection)
            }
        }
    }

    private func applyMirror(to connection: AVCaptureConnection) {
        guard connection.isVideoMirroringSupported else { return }
        if connection.automaticallyAdjustsVideoMirroring {
            connection.automaticallyAdjustsVideoMirroring = false
        }
        if connection.isVideoMirrored != mirrored {
            connection.isVideoMirrored = mirrored
        }
    }

    func adjust(_ settings: LensSettings) {
        queue.async { [self] in
            mirrored = settings.mirrored
            if let connection = video.connection(with: .video) {
                applyMirror(to: connection)
            }
            guard let device = camera?.device else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.videoZoomFactor = max(device.minAvailableVideoZoomFactor, min(CGFloat(settings.zoom), device.maxAvailableVideoZoomFactor))
                let locked = settings.locked
                let focus: AVCaptureDevice.FocusMode = locked ? .locked : .continuousAutoFocus
                let light: AVCaptureDevice.ExposureMode = locked ? .locked : .continuousAutoExposure
                let white: AVCaptureDevice.WhiteBalanceMode = locked ? .locked : .continuousAutoWhiteBalance
                if device.isFocusModeSupported(focus) { device.focusMode = focus }
                if device.isExposureModeSupported(light) { device.exposureMode = light }
                if device.isWhiteBalanceModeSupported(white) { device.whiteBalanceMode = white }
                let bias = max(device.minExposureTargetBias, min(settings.exposure, device.maxExposureTargetBias))
                // The device still reports the previous bias until it applies this change to a frame.
                device.setExposureTargetBias(bias) { [weak self, weak device] _ in
                    self?.queue.async { [weak self, weak device] in
                        guard let self, let device, self.camera?.device === device else { return }
                        self.reportLens(device, request: settings)
                    }
                }
            } catch {
                onError(String(localized: "镜头调节失败，\(error.localizedDescription)"))
                reportLens(device, request: settings)
            }
        }
    }

    private func reportLens(_ device: AVCaptureDevice, request: LensSettings) {
        let zoom = (Float(device.videoZoomFactor) * 10).rounded() / 10
        let bias = (device.exposureTargetBias * 10).rounded() / 10
        let actualMirrored = video.connection(with: .video)?.isVideoMirrored ?? mirrored
        onLens(request, LensSettings(zoom: zoom, exposure: bias, locked: device.exposureMode == .locked, mirrored: actualMirrored))
    }

    func stop() {
        queue.async { [self] in
            link = nil
            shutdown()
        }
    }

    var supportsMultitaskingCamera: Bool { session.isMultitaskingCameraAccessEnabled }

    func setPictureAudio(_ enabled: Bool, completion: @escaping (String?) -> Void = { _ in }) {
        queue.async { [self] in
            floating = enabled
            if microphone == nil && direct == nil {
                do { try updatePlayback() }
                catch {
                    floating = false
                    completion(String(localized: "画中画音频会话启动失败，\(error.localizedDescription)"))
                    return
                }
            }
            completion(nil)
        }
    }

    private func shutdown() {
        usbGain = 1
        usbLimiter = true
        usbRate = nil
        mirrored = false
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        removeCamera()
        session.commitConfiguration()
        let hadAudio = floating || microphone != nil || direct != nil
        floating = false
        removeMicrophone()
        if hadAudio { deactivateAudio() }
    }

    private func publish() {
        onState(camera != nil, microphone != nil || direct != nil, front, direct != nil)
    }

    private func reconcile() {
        if camera != nil {
            if !session.isRunning { session.startRunning() }
            if !session.isRunning {
                session.beginConfiguration()
                removeCamera()
                session.commitConfiguration()
                onError(String(localized: "无法启动相机，请检查相机权限"))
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
        else { throw Feedback(String(localized: "这台设备没有可用的相机")) }
        let next = try AVCaptureDeviceInput(device: device)
        let old = camera
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let old { session.removeInput(old) }
        guard session.canAddInput(next) else {
            if let old { session.addInput(old) }
            throw Feedback(String(localized: "这枚镜头暂时不可用"))
        }
        session.addInput(next)
        if old == nil {
            guard session.canAddOutput(video) else {
                session.removeInput(next)
                throw Feedback(String(localized: "相机输出不可用"))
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
        if let connection = video.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .off
            }
            applyMirror(to: connection)
        }
        camera = next
        self.front = front
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotation = coordinator
        observation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) {
            [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            self?.queue.async { [weak self] in
                guard let self, let connection = self.video.connection(with: .video) else { return }
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
                self.applyMirror(to: connection)
            }
        }
        compressor?.invalidate()
        compressor = VideoEncoder(fps: rate, bitrate: rate == 60 ? 12_000_000 : 7_000_000, prioritizeSpeed: true,
            frames: link.frames, emit: { [weak link] in link?.sendVideo($0) },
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
        throw Feedback(String(localized: "镜头没有可用的 1080p 或 720p 视频格式"))
    }

    private func configureMicrophone(enabled: Bool, usb: Bool) throws {
        guard enabled != (microphone != nil || direct != nil) else { return }
        if !enabled {
            removeMicrophone()
            try updatePlayback()
            return
        }
        let route = AVAudioSession.sharedInstance()
        do {
            try route.setCategory(.playAndRecord, mode: .measurement, options: usb ? [] : [.mixWithOthers])
            if usb {
                if let usbRate { try route.setPreferredSampleRate(Double(usbRate)) }
            } else {
                try route.setPreferredSampleRate(Sound.rate)
            }
            try route.setActive(true)
            if usb {
                let monitor = USBMicrophone()
                try monitor.start(gain: usbGain, limiter: usbLimiter, level: onLevel) { [weak self, weak monitor] in
                    self?.queue.async { [weak self, weak monitor] in
                        guard let self, let monitor, self.direct === monitor else { return }
                        self.fail(.mic, message: String(localized: "USB 音频已断开，已停止收音"))
                    }
                }
                direct = monitor
                link?.send(.usbOutputRate(monitor.outputRate))
                return
            }
            guard let device = AVCaptureDevice.default(for: .audio) else { throw Feedback(String(localized: "没有可用的麦克风")) }
            let input = try AVCaptureDeviceInput(device: device)
            guard recording.canAddInput(input) else { throw Feedback(String(localized: "无法连接麦克风")) }
            recording.addInput(input)
            guard recording.canAddOutput(audio) else {
                recording.removeInput(input)
                throw Feedback(String(localized: "无法读取麦克风"))
            }
            recording.addOutput(audio)
            microphone = input
            converter = PCMConverter()
            recording.startRunning()
            if !recording.isRunning { throw Feedback(String(localized: "麦克风启动失败")) }
        } catch {
            removeMicrophone()
            try updatePlayback()
            throw error
        }
    }

    private func removeMicrophone() {
        direct?.stop()
        direct = nil
        if let microphone {
            recording.stopRunning()
            recording.removeInput(microphone)
            recording.removeOutput(audio)
            self.microphone = nil
        }
    }

    private func updatePlayback() throws {
        guard floating else { deactivateAudio(); return }
        let route = AVAudioSession.sharedInstance()
        try route.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try route.setActive(true)
    }

    private func deactivateAudio() {
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { onError(String(localized: "释放录音设备失败，\(error.localizedDescription)")) }
    }

    private func fail(_ sensor: Sensor, message: String) {
        queue.async { [weak self] in
            guard let self, self.link != nil else { return }
            if sensor == .camera {
                guard self.camera != nil else { return }
                self.session.beginConfiguration()
                self.removeCamera()
                self.session.commitConfiguration()
                self.reconcile()
            } else {
                guard self.microphone != nil || self.direct != nil else { return }
                self.removeMicrophone()
                do { try self.updatePlayback() }
                catch { self.onError(error.localizedDescription) }
            }
            self.publish()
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
