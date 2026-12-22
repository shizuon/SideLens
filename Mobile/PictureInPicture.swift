import AVKit
import UIKit

struct FloatingLayout: Equatable {
    var cameraPrimary: Bool
    var showInset: Bool
    var top: Bool
    var trailing: Bool
    var fillCamera: Bool
}

/// The inline view still owns the decoded image. AVKit receives the same
/// IOSurface and can display it without submitting Metal commands in background.
@MainActor
private final class FloatingVideo: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    private var format: CMVideoFormatDescription?
    private var lastTime = -Double.infinity
    private(set) var size = CGSize.zero

    @discardableResult
    func show(_ image: CVPixelBuffer, force: Bool = false) -> Bool {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        guard force || now.seconds - lastTime > 1.0 / 70 else { return false }
        let renderer = display.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return false }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: image) {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                formatDescriptionOut: &format) == noErr else { return false }
            size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            superview?.setNeedsLayout()
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format!,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return false }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)! as NSArray
        (attachments[0] as! NSMutableDictionary)[kCMSampleAttachmentKey_DisplayImmediately] = true
        renderer.enqueue(sample)
        lastTime = now.seconds
        return true
    }

    func clear() {
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        format = nil
        size = .zero
        lastTime = -Double.infinity
    }
}

@MainActor
private final class CallPicture: AVPictureInPictureVideoCallViewController {
    let desktop = FloatingVideo()
    let camera = FloatingVideo()
    private let mic = UIImageView(image: UIImage(systemName: "mic.fill"))
    var layout: FloatingLayout
    private var cameraMain = false

    init(layout: FloatingLayout) {
        self.layout = layout
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = .black
        for item in [desktop, camera] {
            item.backgroundColor = .black
            item.clipsToBounds = true
            view.addSubview(item)
        }
        mic.tintColor = .systemOrange
        mic.contentMode = .scaleAspectFit
        mic.backgroundColor = .black.withAlphaComponent(0.65)
        mic.layer.cornerRadius = 8
        view.addSubview(mic)
    }

    required init?(coder: NSCoder) { fatalError("Use init(layout:)") }

    func update(hasDesktop: Bool, hasCamera: Bool, front: Bool, microphone: Bool) {
        cameraMain = hasCamera && (!hasDesktop || layout.cameraPrimary)
        camera.isHidden = !hasCamera || (!cameraMain && !layout.showInset)
        desktop.isHidden = !hasDesktop || (cameraMain && !layout.showInset)
        camera.transform = CGAffineTransform(scaleX: front ? -1 : 1, y: 1)
        camera.display.videoGravity = cameraMain && layout.fillCamera ? .resizeAspectFill : .resizeAspect
        mic.isHidden = !microphone
        view.sendSubviewToBack(cameraMain ? camera : desktop)
        let size = (cameraMain ? camera : desktop).size
        if size != .zero { preferredContentSize = size }
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let large = cameraMain ? camera : desktop
        let small = cameraMain ? desktop : camera
        large.layer.cornerRadius = 0
        large.bounds = CGRect(origin: .zero, size: bounds.size)
        large.center = CGPoint(x: bounds.midX, y: bounds.midY)
        mic.frame = CGRect(x: 6, y: bounds.height - 24, width: 18, height: 18)
        guard !small.isHidden, small.size != .zero else { return }
        let ratio = min(bounds.width * 0.36 / small.size.width, bounds.height * 0.36 / small.size.height)
        let size = CGSize(width: small.size.width * ratio, height: small.size.height * ratio)
        small.layer.cornerRadius = 6
        small.bounds = CGRect(origin: .zero, size: size)
        small.center = CGPoint(x: layout.trailing ? bounds.width - 6 - size.width / 2 : 6 + size.width / 2,
                               y: layout.top ? 6 + size.height / 2 : bounds.height - 6 - size.height / 2)
    }
}

@MainActor
final class StreamPicture: NSObject, @MainActor AVPictureInPictureControllerDelegate, @MainActor AVPictureInPictureSampleBufferPlaybackDelegate {
    static var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    private var controller: AVPictureInPictureController?
    private var call: CallPicture?
    private var screen: FloatingVideo?
    private var startRequest: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var restoring = false
    private var paused = false
    private var latest: CVPixelBuffer?
    var onStart: () -> Void = {}
    var onStop: (Bool, String?) -> Void = { _, _ in }
    var onHomeUnavailable: () -> Void = {}

    var supportsCapture: Bool { call != nil }
    var needsCameraPreview: Bool { call?.camera.isHidden == true && call?.layout.showInset == true }

    func start(desktop: VideoSurface, preview: VideoSurface, layout: FloatingLayout, front: Bool,
               microphone: Bool, allowCapture: Bool) {
        let cameraMain = preview.image != nil && (desktop.image == nil || layout.cameraPrimary)
        guard Self.supported, let anchor = (cameraMain ? preview : desktop).pictureSource, anchor.window != nil else {
            onStop(false, String(localized: "请等画面稳定后再开启画中画"))
            return
        }
        let source: AVPictureInPictureController.ContentSource
        if preview.image != nil || microphone || allowCapture {
            let content = CallPicture(layout: layout)
            if let image = desktop.image { content.desktop.show(image) }
            if let image = preview.image { content.camera.show(image) }
            content.update(hasDesktop: desktop.image != nil, hasCamera: preview.image != nil, front: front, microphone: microphone)
            call = content
            source = .init(activeVideoCallSourceView: anchor, contentViewController: content)
        } else if let image = desktop.image {
            let video = FloatingVideo(frame: anchor.bounds)
            video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            video.isUserInteractionEnabled = false
            anchor.addSubview(video)
            screen = video
            source = .init(sampleBufferDisplayLayer: video.display, playbackDelegate: self)
            video.show(image)
        } else {
            onStop(false, String(localized: "画中画需要桌面或相机画面"))
            return
        }
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.requiresLinearPlayback = true
        pip.canStartPictureInPictureAutomaticallyFromInline = false
        controller = pip
        // After returning inline, AVKit can briefly report possible before
        // the system window is ready and ignore start without a callback.
        startRequest = Task { [weak self, weak pip] in
            for delay in [100, 350, 700] {
                do {
                    try await Task.sleep(for: .milliseconds(delay))
                    while pip?.isPictureInPicturePossible == false {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                } catch { return }
                guard let pip, self?.controller === pip, !pip.isPictureInPictureActive else { return }
                pip.startPictureInPicture()
            }
        }
        timeout = Task { [weak self, weak pip] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, let pip, self.controller === pip else { return }
            self.finish(String(localized: "画中画启动超时，请重试"))
        }
    }

    func update(desktop: VideoSurface, preview: VideoSurface, front: Bool, microphone: Bool, layout: FloatingLayout) {
        guard controller != nil else { return }
        guard desktop.image != nil || preview.image != nil else { stop(); return }
        guard let call else {
            if desktop.image == nil { stop() }
            return
        }
        call.layout = layout
        if desktop.image == nil { call.desktop.clear() }
        if preview.image == nil { call.camera.clear() }
        call.update(hasDesktop: desktop.image != nil, hasCamera: preview.image != nil, front: front, microphone: microphone)
    }

    func desktopFrame(_ frame: CVPixelBuffer) -> Bool {
        guard !paused else { latest = frame; return false }
        guard let output = call?.desktop ?? screen, !output.isHidden else { return false }
        return output.show(frame)
    }

    func cameraFrame(_ frame: CVPixelBuffer) {
        if let output = call?.camera, !output.isHidden { output.show(frame) }
    }

    func resumeInline() {
        guard !restoring, let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }

    func stop() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        else { finish(nil) }
    }

    func reset() {
        startRequest?.cancel()
        startRequest = nil
        timeout?.cancel()
        timeout = nil
        controller?.delegate = nil
        controller?.contentSource = nil
        controller = nil
        call?.desktop.clear()
        call?.camera.clear()
        call = nil
        screen?.clear()
        screen?.removeFromSuperview()
        screen = nil
        paused = false
        latest = nil
        restoring = false
    }

    private func finish(_ error: String?) {
        let returning = restoring
        reset()
        onStop(returning, error)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        startRequest?.cancel()
        startRequest = nil
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        timeout?.cancel()
        onStart()
        // Background the current app only after AVKit has taken ownership of the
        // live picture. Destroying the sole phone scene would lose the session.
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller, self.controller === controller,
                  controller.isPictureInPictureActive, !self.restoring else { return }
            let app = UIApplication.shared
            guard app.applicationState == .active else { return }
            let suspend = NSSelectorFromString("suspend")
            if app.responds(to: suspend) { _ = app.perform(suspend) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak controller] in
                guard let self, let controller, self.controller === controller,
                      controller.isPictureInPictureActive, !self.restoring, app.applicationState == .active else { return }
                self.onHomeUnavailable()
            }
        }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        finish(String(localized: "无法开启画中画，\(error.localizedDescription)"))
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        restoring = true
        completion(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        finish(nil)
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { paused }
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        paused = !playing
        if playing, let latest { screen?.show(latest, force: true); self.latest = nil }
        controller.invalidatePlaybackState()
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion: @escaping () -> Void) { completion() }
}
