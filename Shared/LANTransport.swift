import Darwin
import Foundation
import Network
#if os(macOS)
import IOKit
#endif

/// The Bonjour path is scoped to the interface that advertised the receiver.
/// Never turn a disappearing LAN service into an unscoped dial.
enum LANTransport {
    static func configure(_ parameters: NWParameters) {
        parameters.includePeerToPeer = false
        parameters.prohibitedInterfaceTypes = [.cellular, .other]
    }

    static func accepts(name: String, type: NWInterface.InterfaceType) -> Bool {
        guard name.hasPrefix("en") else { return false }
        switch type {
        case .wifi:
            return true
        #if os(macOS)
        case .wiredEthernet:
            // Both a physical Ethernet port and iPhone USB can be named enN.
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
            guard service != IO_OBJECT_NULL else { return false }
            defer { IOObjectRelease(service) }
            guard let path = IORegistryEntryCopyPath(service, kIOServicePlane)?.takeRetainedValue() else { return false }
            return isEthernetPort(path as String)
        #endif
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
    // Exclude phone tethering and direct device links without excluding a
    // physical Ethernet adapter connected through a USB or Thunderbolt dock.
    static func isEthernetPort(_ registryPath: String) -> Bool {
        !["/AppleUSBEthernetHost", "/AppleUSBDeviceNCM", "/AppleThunderboltIP",
          "/iPhone@", "/iPad@", "/iPod@"].contains(where: registryPath.contains)
    }

    static func browseParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        configure(parameters)
        return parameters
    }

    struct Receiver: Equatable {
        let phone: UUID
        let name: String
        let type: String
        let domain: String
        let interface: NWInterface

        var priority: (Int, Int, String, String) {
            (interface.type == .wiredEthernet ? 0 : 1, interface.index, name, domain)
        }

        func connection(code: String, pairings: [Pairing] = []) -> NWConnection {
            let parameters = Transport.wifi.parameters(code: code, pairings: pairings)
            parameters.requiredInterface = interface
            let endpoint = NWEndpoint.service(name: name, type: type, domain: domain, interface: interface)
            return NWConnection(to: endpoint, using: parameters)
        }
    }

    static func receivers(in results: Set<NWBrowser.Result>) -> [Receiver] {
        var phones: [UUID: Receiver] = [:]
        for result in results {
            guard case .service(let name, let type, let domain, let scope) = result.endpoint,
                  case .bonjour(let record) = result.metadata,
                  let value = record["phone"], let phone = UUID(uuidString: value) else { continue }
            let candidates = scope.map { [$0] } ?? result.interfaces
            for interface in candidates where accepts(name: interface.name, type: interface.type) {
                let receiver = Receiver(phone: phone, name: name, type: type, domain: domain, interface: interface)
                if let current = phones[phone], current.priority <= receiver.priority { continue }
                phones[phone] = receiver
            }
        }
        return phones.values.sorted { ($0.name, $0.phone.uuidString) < ($1.name, $1.phone.uuidString) }
    }
    #endif
}
