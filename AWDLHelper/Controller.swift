import Foundation

/// Shared by the daemon's XPC endpoints. Only the daemon's main queue touches this state.
final class WirelessController {
    private let read: () -> Bool?
    private let set: (Bool) -> Bool
    private var holders: Set<UUID> = []
    private(set) var ownsPause = false

    init(read: @escaping () -> Bool?, set: @escaping (Bool) -> Bool) {
        self.read = read
        self.set = set
    }

    func acquire(_ owner: UUID) -> WirelessResult {
        guard let up = read() else { return .unavailable }
        if !ownsPause {
            guard up else { return .alreadyDown }
            guard set(false) else { return .unavailable }
            ownsPause = true
        }
        holders.insert(owner)
        return maintain()
    }

    func release(_ owner: UUID) -> WirelessResult {
        holders.remove(owner)
        return holders.isEmpty ? restore() : .success
    }

    func maintain() -> WirelessResult {
        guard ownsPause else { return .success }
        if holders.isEmpty { return restore() }
        for _ in 0..<3 {
            if read() == false { return .success }
            if !set(false) { break }
        }
        if read() == false { return .success }
        return restore() == .success ? .unavailable : .restoreFailed
    }

    func restore() -> WirelessResult {
        holders.removeAll()
        guard ownsPause else { return .success }
        for _ in 0..<3 {
            if read() == true || (set(true) && read() == true) {
                ownsPause = false
                return .success
            }
        }
        return .restoreFailed
    }
}
