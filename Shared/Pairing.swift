import CryptoKit
import Foundation
import Security

/// A new installation on a Mac gets a separate credential for each iPhone.
/// Neither the Bonjour service name nor the name shown in the UI grants access.
struct Pairing: Codable, Identifiable, Equatable {
    let id: UUID
    let phone: UUID
    let name: String
    let key: Data
    var directAccess = false

    static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private func challenge(_ nonce: UUID) -> Data {
        Data("SideLens Mac v1 \(phone) \(id) \(nonce)".utf8)
    }

    func proof(for nonce: UUID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge(nonce), using: SymmetricKey(data: key)))
    }

    func accepts(_ proof: Data, for nonce: UUID) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge(nonce),
                                              using: SymmetricKey(data: key))
    }
}

struct Pairings: Codable {
    private(set) var identity = UUID()
    private(set) var devices: [Pairing] = []

    func device(_ id: UUID) -> Pairing? { devices.first { $0.id == id } }

    // Called on the phone only after USB or TLS has admitted the connection.
    // A new credential always starts with local confirmation enabled.
    func authenticate(id: UUID, name: String, proof: Data?, nonce: UUID) throws -> Pairing {
        if let known = device(id) {
            guard let proof, known.accepts(proof, for: nonce) else {
                throw Feedback(String(localized: "设备验证失败，请在 iPhone 上忘记这台 Mac 后重新配对"))
            }
            return known
        }
        return Pairing(id: id, phone: identity, name: String(name.prefix(64)), key: Pairing.newKey())
    }

    mutating func remember(_ device: Pairing) throws {
        var updated = self
        if let index = updated.devices.firstIndex(where: { $0.id == device.id }) {
            updated.devices[index] = device
        } else {
            updated.devices.append(device)
        }
        try updated.save()
        self = updated
    }

    mutating func forget(_ id: UUID) throws {
        var updated = self
        updated.devices.removeAll { $0.id == id }
        try updated.save()
        self = updated
    }

    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "local.sidelens.pairings",
         kSecAttrAccount: Bundle.main.bundleIdentifier!]
    }

    static func load() throws -> Pairings {
        var query = Self.query
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return Pairings() }
        guard status == errSecSuccess, let data = result as? Data else {
            throw Feedback(String(localized: "无法从钥匙串读取配对记录 (\(status))"))
        }
        return try JSONDecoder().decode(Pairings.self, from: data)
    }

    private func save() throws {
        var query = Self.query
        let value = try JSONEncoder().encode(self)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: value] as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData] = value
            #if os(iOS)
            query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Feedback(String(localized: "无法将配对记录存入钥匙串 (\(status))")) }
    }
}
