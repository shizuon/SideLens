import Foundation

// Based on OpenDisplay LAN's live limiter. Charge only accepted captures,
// keep fractional deadlines, and restart immediately after a long pause.
struct FrameRateLimiter {
    let framesPerSecond: Int
    private var next: TimeInterval?

    init(framesPerSecond: Int) { self.framesPerSecond = framesPerSecond }

    mutating func liveDelay(at now: TimeInterval) -> TimeInterval {
        let interval = 1.0 / Double(framesPerSecond)
        let due = next ?? now
        if due - now > 0.0005 { return due - now }
        let base = now - due >= interval ? now : max(due, now - interval / 2)
        next = base + interval
        return 0
    }
}

// Each direction of the TCP stream has its own window. A permit is held
// from admission to the peer's acknowledgement, including time in VT.
// VideoToolbox completions may race. Send in input order even when a large
// keyframe blocks its already encoded successor.
final class VideoWindow {
    private struct Pending {
        let id: UInt64
        let budget: Int
        let emit: (Data) -> Void
        var data: Data?
    }

    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var pending: [Pending] = []
    private var sent: [(bytes: Int, time: TimeInterval)] = []
    private var bytes = 0
    private var retry: (() -> Void)?

    func reserve(bitrate: Int, parallelism: Int, emit: @escaping (Data) -> Void,
                 retry: (() -> Void)? = nil) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        let budget = bitrate / 160  // 50 ms of compressed video
        guard pending.count < parallelism, pending.count + sent.count < 4, bytes < budget else {
            self.retry = retry
            return nil
        }
        nextID += 1
        pending.append(Pending(id: nextID, budget: budget, emit: emit))
        return nextID
    }

    func complete(_ id: UInt64, data: Data?) {
        lock.lock()
        guard let index = pending.firstIndex(where: { $0.id == id }) else { lock.unlock(); return }
        if let data { pending[index].data = data }
        else { pending.remove(at: index) }
        drainAndUnlock()
    }

    // The peer sends exactly one receipt per framed video packet, in order.
    func acknowledge() {
        lock.lock()
        guard !sent.isEmpty else { lock.unlock(); return }
        bytes -= sent.removeFirst().bytes
        drainAndUnlock()
    }

    private func drainAndUnlock() {
        while let head = pending.first, let data = head.data, bytes < head.budget {
            pending.removeFirst()
            bytes += data.count
            sent.append((data.count, ProcessInfo.processInfo.systemUptime))
            head.emit(data)
        }
        let wake = retry
        retry = nil
        lock.unlock()
        wake?()
    }

    func timedOut(at now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let oldest = sent.first else { return false }
        return now - oldest.time > 5
    }
}
