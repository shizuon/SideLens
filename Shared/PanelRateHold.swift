import Foundation

protocol PanelRateLink: AnyObject {
    var isPaused: Bool { get set }
    func invalidate()
}

protocol PanelRateTimer: AnyObject {
    func cancel()
}

// Adapted from OpenDisplay. Request ProMotion while the picture moves,
// release it on a still image, backgrounding, or Low Power Mode.
final class PanelRateHold {
    static let fastestOrdinaryPanelRate = 62

    static func wantsLink(panelRate: Int, isPhone: Bool) -> Bool {
        isPhone && panelRate > fastestOrdinaryPanelRate
    }

    static let motionGap: TimeInterval = 0.15
    static let idleAfter: TimeInterval = 0.5
    static let idleCheckInterval: TimeInterval = 0.25

    struct Signals {
        var center: NotificationCenter
        var background: Notification.Name
        var foreground: Notification.Name
        var powerStateChanged: Notification.Name
        var isForeground: () -> Bool
        var isLowPowerMode: () -> Bool
    }

    var panelRate = 0 {
        didSet { if panelRate != oldValue { reconcile() } }
    }

    private(set) var isForeground = true
    private(set) var isLowPowerMode = false

    var isHolding: Bool { link != nil }
    var isAsking: Bool { link.map { !$0.isPaused } ?? false }

    private let isPhone: Bool
    private let makeLink: () -> PanelRateLink
    private let makeTimer: (TimeInterval, @escaping () -> Void) -> PanelRateTimer
    private let now: () -> TimeInterval
    private var link: PanelRateLink?
    private var idleTimer: PanelRateTimer?
    private var followed: (signals: Signals, tokens: [NSObjectProtocol])?

    private let frameLock = NSLock()
    private var lastFrameAt = -TimeInterval.infinity
    private var lastMotionAt = -TimeInterval.infinity
    private var waitingForMotion = false

    init(isPhone: Bool,
         makeLink: @escaping () -> PanelRateLink,
         makeTimer: @escaping (TimeInterval, @escaping () -> Void) -> PanelRateTimer
             = { MainQueueTimer(interval: $0, handler: $1) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.isPhone = isPhone
        self.makeLink = makeLink
        self.makeTimer = makeTimer
        self.now = now
    }

    deinit {
        stopFollowing()
        idleTimer?.cancel()
        link?.invalidate()
    }

    func follow(_ signals: Signals) {
        stopFollowing()
        let center = signals.center
        let tokens = [
            center.addObserver(forName: signals.background, object: nil, queue: nil) { [weak self] _ in
                self?.isForeground = false
                self?.reconcile()
            },
            center.addObserver(forName: signals.foreground, object: nil, queue: nil) { [weak self] _ in
                self?.isForeground = true
                self?.reconcile()
            },
            center.addObserver(forName: signals.powerStateChanged, object: nil, queue: .main) { [weak self] _ in
                self?.isLowPowerMode = signals.isLowPowerMode()
                self?.reconcile()
            },
        ]
        followed = (signals, tokens)
        isForeground = signals.isForeground()
        isLowPowerMode = signals.isLowPowerMode()
        reconcile()
    }

    func noteFrame() {
        let time = now()
        frameLock.lock()
        let isMotion = time - lastFrameAt <= Self.motionGap
        lastFrameAt = time
        if isMotion { lastMotionAt = time }
        let wake = waitingForMotion && isMotion
        if wake { waitingForMotion = false }
        frameLock.unlock()
        guard wake else { return }
        if Thread.isMainThread {
            resume()
        } else {
            DispatchQueue.main.async { [weak self] in self?.resume() }
        }
    }

    private func stopFollowing() {
        guard let followed else { return }
        followed.tokens.forEach(followed.signals.center.removeObserver)
        self.followed = nil
    }

    private func reconcile() {
        let wanted = isForeground && !isLowPowerMode
            && Self.wantsLink(panelRate: panelRate, isPhone: isPhone)
        if wanted, link == nil {
            link = makeLink()
            setWaitingForMotion(true)
        } else if !wanted, let running = link {
            link = nil
            stopIdleTimer()
            setWaitingForMotion(false)
            running.invalidate()
        }
    }

    private func resume() {
        guard let link else { return }
        link.isPaused = false
        stopIdleTimer()
        idleTimer = makeTimer(Self.idleCheckInterval) { [weak self] in self?.pauseIfStill() }
    }

    private func pauseIfStill() {
        guard let link else { return }
        frameLock.lock()
        // Motion, not any frame: one changed frame every half second must
        // not hold a running link awake.
        let still = now() - lastMotionAt >= Self.idleAfter
        if still { waitingForMotion = true }
        frameLock.unlock()
        guard still else { return }
        link.isPaused = true
        stopIdleTimer()
    }

    private func stopIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func setWaitingForMotion(_ waiting: Bool) {
        frameLock.lock()
        waitingForMotion = waiting
        frameLock.unlock()
    }
}

private final class MainQueueTimer: PanelRateTimer {
    private let source = DispatchSource.makeTimerSource(queue: .main)

    init(interval: TimeInterval, handler: @escaping () -> Void) {
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
        source.setEventHandler(handler: handler)
        source.resume()
    }

    deinit { source.cancel() }

    func cancel() { source.cancel() }
}

#if canImport(UIKit)
import UIKit

extension PanelRateHold {
    static func forVideoView() -> PanelRateHold {
        let hold = PanelRateHold(isPhone: UIDevice.current.userInterfaceIdiom == .phone) {
            DisplayLinkRequest()
        }
        hold.follow(Signals(
            center: .default,
            background: UIApplication.didEnterBackgroundNotification,
            foreground: UIApplication.willEnterForegroundNotification,
            powerStateChanged: .NSProcessInfoPowerStateDidChange,
            isForeground: { UIApplication.shared.applicationState != .background },
            isLowPowerMode: { ProcessInfo.processInfo.isLowPowerModeEnabled }))
        return hold
    }
}

private final class DisplayLinkRequest: PanelRateLink {
    private final class Target: NSObject {
        @objc func tick(_ link: CADisplayLink) {}
    }

    private let link: CADisplayLink

    init() {
        link = CADisplayLink(target: Target(), selector: #selector(Target.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.isPaused = true
        link.add(to: .main, forMode: .common)
    }

    var isPaused: Bool {
        get { link.isPaused }
        set { link.isPaused = newValue }
    }

    deinit { link.invalidate() }

    func invalidate() {
        link.invalidate()
    }
}
#endif
