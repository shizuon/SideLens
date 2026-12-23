import AppKit
import ScreenCaptureKit
import CoreGraphics
import OSLog

enum DesktopMode: String, CaseIterable, Identifiable {
    case extend = "扩展", mirror = "镜像"
    var id: Self { self }
    var label: String {
        switch self {
        case .extend: String(localized: "扩展")
        case .mirror: String(localized: "镜像")
        }
    }
}

enum StreamQuality: String, CaseIterable {
    case best = "清晰", balanced = "均衡", fast = "流畅"
    var label: String {
        switch self {
        case .best: String(localized: "清晰")
        case .balanced: String(localized: "均衡")
        case .fast: String(localized: "流畅")
        }
    }
    var bitrate: Int {
        switch self {
        case .best: 18_000_000
        case .balanced: 10_000_000
        case .fast: 6_000_000
        }
    }
    var scale: Double {
        switch self {
        case .best: 1
        case .balanced: 0.75
        case .fast: 0.5
        }
    }
}

struct DesktopOptions: Equatable {
    var mode: DesktopMode = .extend
    var source: CGDirectDisplayID = CGMainDisplayID()
    var fps = 120
    var quality = StreamQuality.best
    var largeText = false

    func constrained(to capabilities: DisplayCapabilities) -> Self {
        var result = self
        result.fps = min(fps, capabilities.refresh)
        return result
    }

    func videoSize(width: Int, height: Int, inside panel: Panel) -> Panel {
        // A larger virtual desktop already follows the phone's aspect ratio.
        // Use all panel pixels before reducing the stream for lower quality settings.
        let native = mode == .extend && width >= panel.width && height >= panel.height
            ? panel : Self.fit(width: width, height: height, inside: panel)
        return Panel(width: Int(Double(native.width) * quality.scale) & ~1,
                     height: Int(Double(native.height) * quality.scale) & ~1)
    }

    func desktop(for panel: Panel) -> Panel {
        let short = Double(min(panel.width, panel.height))
        let long = Double(max(panel.width, panel.height))
        // WindowServer can list a tiny 2x mode but activate its 1x counterpart.
        // Keep at least 540 points on the short edge and 1024 on the normal desktop's long edge.
        let requested = largeText ? 0.8 : max(1, 2048 / long)
        let scale = min(8192 / long, max(requested, 1080 / short))
        func axis(_ pixels: Int) -> Int {
            let pairs = Double(pixels) * scale / 4
            return Int(pairs.rounded(scale == 1 ? .down : .toNearestOrAwayFromZero)) * 2
        }
        return Panel(width: axis(panel.width), height: axis(panel.height))
    }

    static func fit(width: Int, height: Int, inside bounds: Panel) -> Panel {
        let scale = min(1, min(Double(bounds.width) / Double(width), Double(bounds.height) / Double(height)))
        return Panel(width: max(2, Int(Double(width) * scale) / 2 * 2),
                     height: max(2, Int(Double(height) * scale) / 2 * 2))
    }
}

@MainActor
final class ExtendedDesktop {
    private let monitor: CGVirtualDisplay
    var id: CGDirectDisplayID { monitor.displayID }

    init() {
        let spec = CGVirtualDisplayDescriptor()
        spec.setDispatchQueue(.main)
        spec.name = String(localized: "映伴 iPhone")
        spec.vendorID = 0x534c
        spec.productID = 0x0101
        spec.serialNum = 0x534c0001
        spec.maxPixelsWide = 8192
        spec.maxPixelsHigh = 8192
        spec.sizeInMillimeters = CGSize(width: 208, height: 96)
        spec.terminationHandler = { _, _ in }
        monitor = CGVirtualDisplay(descriptor: spec)
    }

    func configure(points: Panel, fps: Int) async throws {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: UInt(points.width), height: UInt(points.height),
                                               refreshRate: Double(fps))]
        guard monitor.apply(settings) else { throw Feedback(String(localized: "创建扩展桌面失败，请切换到镜像")) }
        // WindowServer publishes the scaled modes after the display appears.
        var stable = 0
        for _ in 0..<16 {
            try Task.checkCancellation()
            if CGDisplayIsOnline(id) == 1 {
                if CGDisplayIsInMirrorSet(id) == 1 {
                    var transaction: CGDisplayConfigRef?
                    if CGBeginDisplayConfiguration(&transaction) == .success {
                        CGConfigureDisplayMirrorOfDisplay(transaction, id, kCGNullDirectDisplay)
                        CGCompleteDisplayConfiguration(transaction, .forSession)
                    }
                }
                let flags = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
                if let modes = CGDisplayCopyAllDisplayModes(id, flags) as? [CGDisplayMode],
                   let mode = modes.first(where: { $0.width == points.width && $0.height == points.height
                       && $0.pixelWidth == points.width * 2 && $0.pixelHeight == points.height * 2 }) {
                    if CGDisplayCopyDisplayMode(id)?.width != points.width ||
                        CGDisplayCopyDisplayMode(id)?.pixelWidth != points.width * 2 {
                        stable = 0
                        var config: CGDisplayConfigRef?
                        if CGBeginDisplayConfiguration(&config) == .success {
                            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
                            CGCompleteDisplayConfiguration(config, .forSession)
                        }
                    }
                    if let actual = CGDisplayCopyDisplayMode(id),
                       actual.width == points.width, actual.height == points.height,
                       actual.pixelWidth == points.width * 2, CGDisplayIsInMirrorSet(id) == 0 {
                        stable += 1
                        if stable == 3 { return }
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        guard CGDisplayIsActive(id) == 1, CGDisplayIsInMirrorSet(id) == 0 else {
            throw Feedback(String(localized: "扩展屏未就绪，请重试或选择镜像"))
        }
    }
}

final class DesktopFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "SideLens.display", qos: .userInteractive)
    private let encoder: VideoEncoder
    private let failed: (String) -> Void
    private var running = true
    private var pending: CMSampleBuffer?
    private var latestID: UInt64 = 0
    private var recovering = false
    private var limiter: FrameRateLimiter
    private var timer: DispatchSourceTimer?
    private var blocked = false
    private var captured = 0, submitted = 0, replaced = 0, delayed = 0
    private var since = ProcessInfo.processInfo.systemUptime
    private let log = Logger(subsystem: "local.sidelens.mac", category: "display")
    private let started: (Bool) -> Void
    private var hasStarted = false

    init(encoder: VideoEncoder, fps: Int, started: @escaping (Bool) -> Void, failed: @escaping (String) -> Void) {
        self.encoder = encoder
        self.limiter = FrameRateLimiter(framesPerSecond: fps)
        self.started = started
        self.failed = failed
    }

    func stop() {
        queue.async { [self] in
            running = false
            timer?.cancel()
            timer = nil
            pending = nil
            encoder.invalidate()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { failed(error.localizedDescription) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard running, type == .screen, sample.isValid, sample.imageBuffer != nil,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = metadata.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue else { return }
        enqueue(sample)
    }

    func enqueue(_ sample: CMSampleBuffer) {
        captured += 1
        latestID += 1
        recovering = false
        if pending != nil {
            if blocked { delayed += 1 } else { replaced += 1 }
        }
        pending = sample
        if !blocked && timer == nil { encodeLatest() }
    }

    // A still desktop may never produce a second frame. Both the timer and
    // the window wake-up use the same newest capture, including a final change.
    private func encodeLatest() {
        guard running, let sample = pending, let image = sample.imageBuffer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var slot = limiter
        let delay = slot.liveDelay(at: now)
        if delay > 0 {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            self.timer = timer
            timer.schedule(deadline: .now() + delay)
            timer.setEventHandler { [weak self] in
                self?.timer = nil
                self?.encodeLatest()
            }
            timer.resume()
            return
        }
        let id = latestID
        let attempt = recovering
        let pts = attempt ? CMClockGetTime(CMClockGetHostTimeClock()) : sample.presentationTimeStamp
        guard encoder.encode(image, time: pts, retry: { [weak self] in
            self?.queue.async { [weak self] in
                self?.blocked = false
                self?.encodeLatest()
            }
        }, onDrop: { [weak self] in
            // VT may drop a frame under rate pressure. If the desktop then
            // goes still, refresh just that final image with a fresh keyframe.
            self?.queue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                guard let self, self.running, self.latestID == id else { return }
                guard !attempt else { self.failed(String(localized: "最后一帧编码失败，请重开副屏")); return }
                self.encoder.invalidate()
                self.recovering = true
                self.pending = sample
                self.encodeLatest()
            }
        }) else {
            blocked = true
            return
        }
        limiter = slot
        pending = nil
        submitted += 1
        if !hasStarted { hasStarted = true; started(encoder.hevc) }
        if now - since >= 5 {
            log.info("capture dt=\(now - self.since, privacy: .public) in=\(self.captured) submit=\(self.submitted) paced=\(self.replaced) busy=\(self.delayed)")
            since = now
            captured = 0
            submitted = 0
            replaced = 0
            delayed = 0
        }
    }
}

@MainActor
final class DesktopFeed {
    private var screen: ExtendedDesktop?
    private var capture: SCStream?
    private var frames: DesktopFrames?
    private var task: Task<Void, Never>?
    private var generation = 0
    var virtualID: CGDirectDisplayID? { screen?.id }
    var onFailure: (String) -> Void = { _ in }
    var onStart: (Panel, CGDirectDisplayID) -> Void = { _, _ in }

    var onCodec: (String) -> Void = { _ in }

    func start(_ options: DesktopOptions, panel: Panel, hevc: Bool = true, link: Link) {
        stop(keepingScreen: options.mode == .extend)
        let current = generation
        let failed: (String) -> Void = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.stop()
                self.onFailure(message)
            }
        }
        task = Task { [weak self, link] in
            guard let self else { return }
            do {
                let id: CGDirectDisplayID
                if options.mode == .extend {
                    let monitor = screen ?? ExtendedDesktop()
                    screen = monitor
                    try await monitor.configure(points: options.desktop(for: panel), fps: options.fps)
                    id = monitor.id
                } else { id = options.source }
                try Task.checkCancellation()
                let source = try await Self.display(id)
                try Task.checkCancellation()
                let mode = CGDisplayCopyDisplayMode(id)
                let target = options.videoSize(width: mode?.pixelWidth ?? source.width,
                                                height: mode?.pixelHeight ?? source.height, inside: panel)
                let filter = SCContentFilter(display: source, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = target.width
                config.height = target.height
                config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                config.colorSpaceName = CGColorSpace.sRGB
                config.minimumFrameInterval = options.fps > 60 ? .zero : CMTime(value: 1, timescale: 120)
                config.queueDepth = 8
                config.showsCursor = true
                config.capturesAudio = false
                config.scalesToFit = true

                let encoder = VideoEncoder(fps: options.fps, bitrate: options.quality.bitrate, preferHEVC: hevc,
                    frames: link.frames, emit: { [weak link] in link?.sendVideo($0) }, failure: failed)
                let output = DesktopFrames(encoder: encoder, fps: options.fps, started: { [weak self] usedHEVC in
                    DispatchQueue.main.async {
                        guard let self, self.generation == current else { return }
                        self.onCodec(usedHEVC ? "HEVC" : "H.264")
                    }
                }, failed: failed)
                let stream = SCStream(filter: filter, configuration: config, delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                frames = output
                capture = stream
                link.send(.display(enabled: true, title: options.mode.rawValue))
                try await stream.startCapture()
                if Task.isCancelled {
                    try await stream.stopCapture()
                    return
                }
                onStart(target, id)
            } catch is CancellationError {
                return
            } catch { failed(error.localizedDescription) }
        }
    }

    private static func display(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<12 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let display = content.displays.first(where: { $0.displayID == id }) { return display }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Feedback(String(localized: "找不到所选显示器，请重新选择"))
    }

    func stop(keepingScreen: Bool = false) {
        generation += 1
        task?.cancel()
        task = nil
        frames?.stop()
        frames = nil
        capture?.stopCapture(completionHandler: nil)
        capture = nil
        if !keepingScreen { screen = nil }
    }
}
