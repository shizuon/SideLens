import Darwin
import Foundation
import Network

/// The Bonjour path is scoped to the interface that advertised the receiver.
/// Never turn a disappearing LAN service into an unscoped dial.
enum LANTransport {
    static func configure(_ parameters: NWParameters) {
        parameters.includePeerToPeer = false
        parameters.prohibitedInterfaceTypes = [.cellular, .other]
    }

    static func accepts(name: String, type: NWInterface.InterfaceType) -> Bool {
        switch type {
        case .wifi:
            return name.hasPrefix("en")
        default:
            return false
        }
    }

    // A listener can also be reached through USB forwarding (loopback).
    // Match literal peer addresses against up LAN interfaces, including
    // IPv6 prefixes. Never infer trust from a private address alone.
    static func accepts(peer: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = peer else { return false }
        let remote: Data
        switch host {
        case .ipv4(let address):
            if address.isLoopback { return true }
            remote = address.rawValue
        case .ipv6(let address):
            if address.isLoopback { return true }
            if address.isIPv4Mapped {
                guard let v4 = IPv4Address(Data(address.rawValue.suffix(4))) else { return false }
                if v4.isLoopback { return true }
                remote = v4.rawValue
            } else {
                if address.isLinkLocal, let scope = address.interface {
                    return accepts(name: scope.name, type: scope.type)
                }
                remote = address.rawValue
            }
        default: return false
        }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(first) }
        for row in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = row.pointee
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en"),
                  Int32(interface.ifa_flags) & IFF_UP != 0,
                  let addr = interface.ifa_addr, let mask = interface.ifa_netmask else { continue }
            func bytes(_ ptr: UnsafePointer<sockaddr>) -> Data {
                if remote.count == 4 {
                    var value = UnsafeRawPointer(ptr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                    return Data(bytes: &value, count: 4)
                }
                var value = UnsafeRawPointer(ptr).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                return Data(bytes: &value, count: 16)
            }
            guard Int32(addr.pointee.sa_family) == (remote.count == 4 ? AF_INET : AF_INET6) else { continue }
            if sameSubnet(remote, bytes(addr), mask: bytes(mask)) { return true }
        }
        return false
    }

    static func sameSubnet(_ remote: Data, _ local: Data, mask: Data) -> Bool {
        mask.contains(where: { $0 != 0 }) &&
            remote.indices.allSatisfy { (remote[$0] ^ local[$0]) & mask[$0] == 0 }
    }

    #if os(macOS)
    // A charging iPhone can advertise on both Wi-Fi and a USB NCM Ethernet
    // adapter. Constrain discovery and the connection, including re-resolution.
    static func wifiParameters(code: String? = nil, pairings: [Pairing] = []) -> NWParameters {
        let parameters = code.map { Transport.wifi.parameters(code: $0, pairings: pairings) } ?? NWParameters.tcp
        configure(parameters)
        parameters.requiredInterfaceType = .wifi
        return parameters
    }

    static func endpoint(for result: NWBrowser.Result) -> NWEndpoint? {
        guard case .service(let name, let type, let domain, let scope) = result.endpoint else { return nil }
        let candidates = scope.map { [$0] } ?? Array(result.interfaces)
        guard let interface = candidates.first(where: { accepts(name: $0.name, type: $0.type) }) else { return nil }
        return .service(name: name, type: type, domain: domain, interface: interface)
    }
    #endif
}
