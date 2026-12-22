import Darwin
import Foundation
import OSLog

// The fixed interface is the only privileged resource. Launchd supplies the
// Mach service on demand. There are no command arguments or shell processes.
private let logger = Logger(subsystem: WirelessService.name, category: "service")
private let socketFD = socket(AF_INET, SOCK_DGRAM, 0)
guard geteuid() == 0, socketFD >= 0,
      let appRequirement = WirelessService.requirement(for: WirelessService.appID) else {
    logger.error("Missing privilege, socket, or signing team")
    exit(EX_CONFIG)
}
private let controller = WirelessController(
    read: {
        let value = SLAWDLRead(socketFD)
        return value < 0 ? nil : value == 1
    },
    set: { SLAWDLSet(socketFD, $0) == 0 }
)

private final class Endpoint: NSObject, WirelessControl {
    let id = UUID()
    weak var connection: NSXPCConnection?

    func setActive(_ active: Bool, reply: @escaping (Int32) -> Void) {
        DispatchQueue.main.async {
            guard let connection = self.connection, clients[self.id] === connection else {
                reply(WirelessResult.unavailable.rawValue)
                return
            }
            let result = active ? controller.acquire(self.id) : controller.release(self.id)
            reply(result.rawValue)
        }
    }
}

private var clients: [UUID: NSXPCConnection] = [:]
private var lastUse = ProcessInfo.processInfo.systemUptime
private final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        var console = stat()
        guard stat("/dev/console", &console) == 0, console.st_uid != 0,
              connection.effectiveUserIdentifier == console.st_uid else { return false }
        let endpoint = Endpoint()
        let id = endpoint.id
        endpoint.connection = connection
        connection.exportedInterface = NSXPCInterface(with: WirelessControl.self)
        connection.exportedObject = endpoint
        connection.invalidationHandler = {
            DispatchQueue.main.async {
                clients[id] = nil
                lastUse = ProcessInfo.processInfo.systemUptime
                if controller.release(id) == .restoreFailed { logger.error("AWDL restoration pending") }
            }
        }
        DispatchQueue.main.async {
            clients[id] = connection
            connection.activate()
        }
        return true
    }
}

private func maintainPause() {
    let result = controller.maintain()
    if result != .success {
        logger.error("AWDL control failed: \(result.rawValue)")
        for connection in clients.values { connection.invalidate() }
    }
}

private let delegate = Listener()
private let listener = NSXPCListener(machServiceName: WirelessService.name)
listener.setConnectionCodeSigningRequirement(appRequirement)
listener.delegate = delegate
listener.activate()

// Kernel flag events arrive before the routing table update. Keep a periodic
// check in case an event is coalesced or the event socket is unavailable.
private let eventFD = SLOpenLinkEvents()
private var events: DispatchSourceRead?
if eventFD >= 0 {
    let source = DispatchSource.makeReadSource(fileDescriptor: eventFD, queue: .main)
    source.setEventHandler {
        var event = kern_event_msg()
        let size = MemoryLayout<kern_event_msg>.size
        guard recv(eventFD, &event, size, MSG_DONTWAIT) == size,
              event.event_code == KEV_DL_SIFFLAGS, controller.ownsPause else { return }
        maintainPause()
    }
    source.resume()
    events = source
} else {
    logger.error("No interface notifications, using periodic checks")
}

private let tick = DispatchSource.makeTimerSource(queue: .main)
tick.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
tick.setEventHandler {
    if controller.ownsPause {
        maintainPause()
    } else if clients.isEmpty, ProcessInfo.processInfo.systemUptime - lastUse >= 15 {
        exit(EXIT_SUCCESS)
    }
}
tick.resume()

signal(SIGTERM, SIG_IGN)
private let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    exit(controller.restore() == .success ? EXIT_SUCCESS : EXIT_FAILURE)
}
termination.resume()
dispatchMain()
