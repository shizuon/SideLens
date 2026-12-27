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
    func bitrate(for transport: Transport) -> Int {
        switch (self, transport) {
        case (.best, .usb): 50_000_000
        case (.balanced, .usb): 25_000_000
        case (.fast, .usb): 12_000_000
        case (.best, .wifi): 30_000_000
        case (.balanced, .wifi): 16_000_000
        case (.fast, .wifi): 8_000_000
        }
    }
    var bitrate: Int { bitrate(for: .usb) }
    var scale: Double {
        switch self {
        case .best: 1
        case .balanced: 0.75
        case .fast: 0.5
        }
    }
}

enum EncodingStrategy: String, CaseIterable, Identifiable {
    case quality = "画质优先", balanced = "均衡", lowLatency = "低延迟"
    var id: Self { self }
    var label: String {
        switch self {
        case .quality: String(localized: "画质优先")
        case .balanced: String(localized: "均衡")
        case .lowLatency: String(localized: "低延迟")
        }
    }
    var lowLatency: Bool { self != .quality }
    var prioritizeSpeed: Bool { self == .lowLatency }
}

struct DesktopOptions: Equatable {
    static let bitrateRange: ClosedRange<Int> = 6...100
    static let bitratePresets = [12, 18, 30, 50, 80, 100]

    var mode: DesktopMode = .extend
    var source: CGDirectDisplayID = CGMainDisplayID()
    var fps = 120
    var quality = StreamQuality.best
    var customBitrateMbps: Int? = nil
    var strategy: EncodingStrategy = .balanced
    var largeText = false
    var blockNonHiDPI = true
    var chroma444 = false

    func effectiveBitrate(for transport: Transport) -> Int {
        if let custom = customBitrateMbps {
            let clamped = min(Self.bitrateRange.upperBound, max(Self.bitrateRange.lowerBound, custom))
            return clamped * 1_000_000
        }
        return quality.bitrate(for: transport)
    }

    func constrained(to capabilities: DisplayCapabilities) -> Self {
        var result = self
        result.fps = min(fps, capabilities.refresh)
        if capabilities.hevc444 != true { result.chroma444 = false }
        return result
    }

    func requiresDisplayReconfigure(from previous: DesktopOptions) -> Bool {
        mode != previous.mode || largeText != previous.largeText || fps != previous.fps ||
        (blockNonHiDPI && !previous.blockNonHiDPI)
    }

    static func load(from defaults: UserDefaults = .standard) -> DesktopOptions {
        var options = DesktopOptions()
        let savedFPS = defaults.integer(forKey: "desktopFPS")
        if [30, 60, 120].contains(savedFPS) { options.fps = savedFPS }
        if let raw = defaults.string(forKey: "desktopQuality"), let q = StreamQuality(rawValue: raw) {
            options.quality = q
        }
        let savedMbps = defaults.integer(forKey: "desktopCustomBitrateMbps")
        if Self.bitrateRange.contains(savedMbps) { options.customBitrateMbps = savedMbps }
        if let raw = defaults.string(forKey: "desktopStrategy"), let s = EncodingStrategy(rawValue: raw) {
            options.strategy = s
        }
        if defaults.object(forKey: "desktopLargeText") != nil {
            options.largeText = defaults.bool(forKey: "desktopLargeText")
        }
        if defaults.object(forKey: "desktopBlockNonHiDPI") != nil {
            options.blockNonHiDPI = defaults.bool(forKey: "desktopBlockNonHiDPI")
        }
        if defaults.object(forKey: "desktopChroma444") != nil {
            options.chroma444 = defaults.bool(forKey: "desktopChroma444")
        }
        return options
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(fps, forKey: "desktopFPS")
        defaults.set(quality.rawValue, forKey: "desktopQuality")
        if let custom = customBitrateMbps {
            defaults.set(custom, forKey: "desktopCustomBitrateMbps")
        } else {
            defaults.removeObject(forKey: "desktopCustomBitrateMbps")
        }
        defaults.set(strategy.rawValue, forKey: "desktopStrategy")
        defaults.set(largeText, forKey: "desktopLargeText")
        defaults.set(blockNonHiDPI, forKey: "desktopBlockNonHiDPI")
        defaults.set(chroma444, forKey: "desktopChroma444")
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

struct DisplayArrangement: Codable, Equatable {
    enum Edge: String, Codable { case left, right, top, bottom }
    struct ScreenInfo: Equatable {
        let id: CGDirectDisplayID
        let bounds: CGRect
        let vendor: UInt32
        let model: UInt32
        let serial: UInt32
    }

    private static let storageKey = "virtualDisplayArrangement"

    let anchorVendor: UInt32
    let anchorModel: UInt32
    let anchorSerial: UInt32
    let edge: Edge
    let alignment: Double

    static func onlineScreens() -> [ScreenInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            ScreenInfo(id: id, bounds: CGDisplayBounds(id),
                       vendor: CGDisplayVendorNumber(id),
                       model: CGDisplayModelNumber(id),
                       serial: CGDisplaySerialNumber(id))
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> DisplayArrangement? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(DisplayArrangement.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    static func capture(virtual id: CGDirectDisplayID, screens: [ScreenInfo]) -> DisplayArrangement? {
        guard let target = screens.first(where: { $0.id == id }) else { return nil }
        let others = screens.filter { $0.id != id }
        guard !others.isEmpty else { return nil }
        var best: (screen: ScreenInfo, edge: Edge, gap: CGFloat, overlap: CGFloat)?
        for anchor in others {
            let hGap = max(0, max(anchor.bounds.minX - target.bounds.maxX, target.bounds.minX - anchor.bounds.maxX))
            let vGap = max(0, max(anchor.bounds.minY - target.bounds.maxY, target.bounds.minY - anchor.bounds.maxY))
            let hOverlap = max(0, min(anchor.bounds.maxX, target.bounds.maxX) - max(anchor.bounds.minX, target.bounds.minX))
            let vOverlap = max(0, min(anchor.bounds.maxY, target.bounds.maxY) - max(anchor.bounds.minY, target.bounds.minY))
            let gap = hypot(hGap, vGap)
            let edge: Edge
            let overlap: CGFloat
            if vOverlap >= hOverlap {
                edge = target.bounds.midX >= anchor.bounds.midX ? .right : .left
                overlap = vOverlap
            } else {
                edge = target.bounds.midY >= anchor.bounds.midY ? .bottom : .top
                overlap = hOverlap
            }
            if let current = best {
                if gap < current.gap - 1 || (abs(gap - current.gap) <= 1 && overlap > current.overlap) {
                    best = (anchor, edge, gap, overlap)
                }
            } else {
                best = (anchor, edge, gap, overlap)
            }
        }
        guard let chosen = best else { return nil }
        let alignment: Double
        switch chosen.edge {
        case .left, .right:
            alignment = chosen.screen.bounds.height > 0
                ? Double((target.bounds.midY - chosen.screen.bounds.minY) / chosen.screen.bounds.height) : 0.5
        case .top, .bottom:
            alignment = chosen.screen.bounds.width > 0
                ? Double((target.bounds.midX - chosen.screen.bounds.minX) / chosen.screen.bounds.width) : 0.5
        }
        return DisplayArrangement(anchorVendor: chosen.screen.vendor, anchorModel: chosen.screen.model,
                                  anchorSerial: chosen.screen.serial, edge: chosen.edge, alignment: alignment)
    }

    func origin(for size: CGSize, anchor: CGRect) -> CGPoint {
        switch edge {
        case .right, .left:
            let x = edge == .right ? anchor.maxX : anchor.minX - size.width
            let rawY = anchor.minY + anchor.height * CGFloat(alignment) - size.height / 2
            let minOverlap = min(64, min(size.height, anchor.height) * 0.5)
            let clampedY = min(anchor.maxY - minOverlap, max(anchor.minY - size.height + minOverlap, rawY))
            return CGPoint(x: x.rounded(), y: clampedY.rounded())
        case .bottom, .top:
            let y = edge == .bottom ? anchor.maxY : anchor.minY - size.height
            let rawX = anchor.minX + anchor.width * CGFloat(alignment) - size.width / 2
            let minOverlap = min(64, min(size.width, anchor.width) * 0.5)
            let clampedX = min(anchor.maxX - minOverlap, max(anchor.minX - size.width + minOverlap, rawX))
            return CGPoint(x: clampedX.rounded(), y: y.rounded())
        }
    }

    func resolveOrigin(for size: CGSize, excluding virtualID: CGDirectDisplayID,
                       screens: [ScreenInfo], mainID: CGDirectDisplayID) -> CGPoint? {
        let others = screens.filter { $0.id != virtualID }
        let anchor = others.first(where: {
            $0.vendor == anchorVendor && $0.model == anchorModel && $0.serial == anchorSerial
        }) ?? others.first(where: {
            $0.vendor == anchorVendor && $0.model == anchorModel
        }) ?? others.first(where: { $0.id == mainID }) ?? others.first
        guard let anchor else { return nil }
        return origin(for: size, anchor: anchor.bounds)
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

    func configure(points: Panel, fps: Int, arrangement: DisplayArrangement?) async throws {
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: UInt(points.width), height: UInt(points.height),
                                               refreshRate: Double(fps))]
        guard monitor.apply(settings) else { throw Feedback(String(localized: "创建扩展桌面失败，请切换到镜像")) }
        // WindowServer publishes the scaled modes after the display appears.
        var stable = 0
        for _ in 0..<20 {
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
                    let desiredOrigin = arrangement?.resolveOrigin(
                        for: CGSize(width: points.width, height: points.height),
                        excluding: id, screens: DisplayArrangement.onlineScreens(), mainID: CGMainDisplayID())
                    let current = CGDisplayCopyDisplayMode(id)
                    let modeMatches = current?.width == points.width && current?.height == points.height &&
                        current?.pixelWidth == points.width * 2
                    let bounds = CGDisplayBounds(id)
                    let originMatches = desiredOrigin.map {
                        abs(bounds.origin.x - $0.x) <= 2 && abs(bounds.origin.y - $0.y) <= 2
                    } ?? true
                    if !modeMatches || !originMatches {
                        stable = 0
                        var config: CGDisplayConfigRef?
                        if CGBeginDisplayConfiguration(&config) == .success {
                            if !modeMatches { CGConfigureDisplayWithDisplayMode(config, id, mode, nil) }
                            if let origin = desiredOrigin, !originMatches {
                                CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
                            }
                            CGCompleteDisplayConfiguration(config, .forSession)
                        }
                    }
                    if let actual = CGDisplayCopyDisplayMode(id),
                       actual.width == points.width, actual.height == points.height,
                       actual.pixelWidth == points.width * 2, CGDisplayIsInMirrorSet(id) == 0 {
                        let actualBounds = CGDisplayBounds(id)
                        let settledOrigin = desiredOrigin.map {
                            abs(actualBounds.origin.x - $0.x) <= 2 && abs(actualBounds.origin.y - $0.y) <= 2
                        } ?? true
                        if settledOrigin {
                            stable += 1
                            if stable == 3 { return }
                        }
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        guard CGDisplayIsActive(id) == 1, CGDisplayIsInMirrorSet(id) == 0 else {
            throw Feedback(String(localized: "扩展屏未就绪，请重试或选择镜像"))
        }
    }

    @discardableResult
    func enforceHiDPI(preferred: Panel, fallback: Panel, arrangement: DisplayArrangement?) -> Bool {
        let flags = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, flags) as? [CGDisplayMode] else { return false }
        let targetMode =
            modes.first(where: { $0.width == preferred.width && $0.height == preferred.height
                && $0.pixelWidth == preferred.width * 2 && $0.pixelHeight == preferred.height * 2 }) ??
            modes.first(where: { $0.width == fallback.width && $0.height == fallback.height
                && $0.pixelWidth == fallback.width * 2 && $0.pixelHeight == fallback.height * 2 }) ??
            modes.filter({ $0.pixelWidth == $0.width * 2 }).max(by: { $0.width * $0.height < $1.width * $1.height })
        guard let targetMode else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        CGConfigureDisplayWithDisplayMode(config, id, targetMode, nil)
        if let origin = arrangement?.resolveOrigin(
            for: CGSize(width: targetMode.width, height: targetMode.height),
            excluding: id, screens: DisplayArrangement.onlineScreens(), mainID: CGMainDisplayID()) {
            CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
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
    private let started: (Bool, Bool) -> Void
    private var hasStarted = false

    init(encoder: VideoEncoder, fps: Int, started: @escaping (Bool, Bool) -> Void, failed: @escaping (String) -> Void) {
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
        if !hasStarted { hasStarted = true; started(encoder.hevc, encoder.chroma444) }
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
    private var settleTask: Task<Void, Never>?
    private var generation = 0
    private var configuring = false
    private var lastHiDPIPoints: Panel?
    private var active: (options: DesktopOptions, panel: Panel, target: Panel, hevc: Bool, transport: Transport)?
    private weak var activeLink: Link?
    var virtualID: CGDirectDisplayID? { screen?.id }
    var onFailure: (String) -> Void = { _ in }
    var onStart: (Panel, CGDirectDisplayID, Bool) -> Void = { _, _, _ in }
    var onRestoredHiDPI: () -> Void = {}
    var onCodec: (String) -> Void = { _ in }

    func start(_ options: DesktopOptions, panel: Panel, hevc: Bool = true, transport: Transport = .usb,
               reconfigure: Bool = true, link: Link) {
        if options.mode == .extend, let existing = screen, !configuring,
           CGDisplayIsActive(existing.id) == 1 {
            saveCurrentArrangement(for: existing.id)
        }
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
                    let desired = options.desktop(for: panel)
                    let savedArrangement = DisplayArrangement.load()
                    if reconfigure || CGDisplayIsActive(monitor.id) == 0 {
                        markConfiguring()
                        defer { finishConfiguring(generation: current) }
                        try await monitor.configure(points: desired, fps: options.fps, arrangement: savedArrangement)
                        lastHiDPIPoints = desired
                    } else if options.blockNonHiDPI,
                              let currentMode = CGDisplayCopyDisplayMode(monitor.id),
                              currentMode.pixelWidth <= currentMode.width {
                        markConfiguring()
                        defer { finishConfiguring(generation: current) }
                        monitor.enforceHiDPI(preferred: Panel(width: currentMode.width, height: currentMode.height),
                                             fallback: lastHiDPIPoints ?? desired, arrangement: savedArrangement)
                    }
                    id = monitor.id
                } else { id = options.source }
                try Task.checkCancellation()
                let source = try await Self.display(id)
                try Task.checkCancellation()
                let mode = CGDisplayCopyDisplayMode(id)
                let hiDPI = mode.map { $0.pixelWidth > $0.width } ?? true
                if options.mode == .extend, hiDPI, let mode {
                    lastHiDPIPoints = Panel(width: mode.width, height: mode.height)
                    if DisplayArrangement.load() == nil { saveCurrentArrangement(for: id) }
                }
                let target = options.videoSize(width: mode?.pixelWidth ?? source.width,
                                                height: mode?.pixelHeight ?? source.height, inside: panel)
                let filter = SCContentFilter(display: source, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = target.width
                config.height = target.height
                config.captureResolution = .best
                config.pixelFormat = (hevc && options.chroma444)
                    ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                config.colorSpaceName = CGColorSpace.sRGB
                config.minimumFrameInterval = options.fps > 60 ? .zero : CMTime(value: 1, timescale: 120)
                config.queueDepth = 8
                config.showsCursor = true
                config.capturesAudio = false
                config.scalesToFit = true

                let encoder = VideoEncoder(fps: options.fps, bitrate: options.effectiveBitrate(for: transport),
                    preferHEVC: hevc, prefer444: options.chroma444,
                    lowLatency: options.strategy.lowLatency, prioritizeSpeed: options.strategy.prioritizeSpeed,
                    frames: link.frames, emit: { [weak link] in link?.sendVideo($0) }, failure: failed)
                let output = DesktopFrames(encoder: encoder, fps: options.fps, started: { [weak self] usedHEVC, used444 in
                    DispatchQueue.main.async {
                        guard let self, self.generation == current else { return }
                        self.onCodec(usedHEVC ? (used444 ? "HEVC 4:4:4" : "HEVC") : "H.264")
                    }
                }, failed: failed)
                let stream = SCStream(filter: filter, configuration: config, delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                frames = output
                capture = stream
                active = (options, panel, target, hevc, transport)
                activeLink = link
                link.send(.display(enabled: true, title: options.mode.rawValue))
                try await stream.startCapture()
                if Task.isCancelled {
                    try await stream.stopCapture()
                    return
                }
                onStart(target, id, hiDPI)
            } catch is CancellationError {
                return
            } catch { failed(error.localizedDescription) }
        }
    }

    func reconcileDisplayMode() {
        guard !configuring, let state = active, state.options.mode == .extend,
              let monitor = screen, let link = activeLink,
              let mode = CGDisplayCopyDisplayMode(monitor.id) else { return }
        let hiDPI = mode.pixelWidth > mode.width
        if !hiDPI && state.options.blockNonHiDPI {
            let current = generation
            markConfiguring()
            let preferred = Panel(width: mode.width, height: mode.height)
            let fallback = lastHiDPIPoints ?? state.options.desktop(for: state.panel)
            let saved = DisplayArrangement.load()
            let restored = monitor.enforceHiDPI(preferred: preferred, fallback: fallback, arrangement: saved)
            finishConfiguring(generation: current)
            if restored {
                onRestoredHiDPI()
                let updated = CGDisplayCopyDisplayMode(monitor.id)
                let target = state.options.videoSize(width: updated?.pixelWidth ?? fallback.width * 2,
                                                     height: updated?.pixelHeight ?? fallback.height * 2,
                                                     inside: state.panel)
                if target != state.target {
                    start(state.options, panel: state.panel, hevc: state.hevc, transport: state.transport,
                          reconfigure: false, link: link)
                } else {
                    onStart(target, monitor.id, true)
                }
            }
            return
        }
        saveCurrentArrangement(for: monitor.id)
        if hiDPI { lastHiDPIPoints = Panel(width: mode.width, height: mode.height) }
        let target = state.options.videoSize(width: mode.pixelWidth, height: mode.pixelHeight, inside: state.panel)
        if target != state.target {
            start(state.options, panel: state.panel, hevc: state.hevc, transport: state.transport,
                  reconfigure: false, link: link)
        } else {
            onStart(target, monitor.id, hiDPI)
        }
    }

    private func markConfiguring() {
        settleTask?.cancel()
        settleTask = nil
        configuring = true
    }

    private func finishConfiguring(generation expected: Int) {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, self.generation == expected else { return }
            self.configuring = false
        }
    }

    private func saveCurrentArrangement(for id: CGDirectDisplayID) {
        if let current = DisplayArrangement.capture(virtual: id, screens: DisplayArrangement.onlineScreens()) {
            current.save()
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
        if !keepingScreen {
            settleTask?.cancel()
            settleTask = nil
            configuring = false
            lastHiDPIPoints = nil
        }
        frames?.stop()
        frames = nil
        capture?.stopCapture(completionHandler: nil)
        capture = nil
        active = nil
        activeLink = nil
        if !keepingScreen { screen = nil }
    }
}
