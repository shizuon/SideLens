import Foundation
import Security

/// Shared by the Mac app and the privileged helper. Compile this file into both
/// targets. No network, file or command arguments cross XPC.
@objc(SLWirelessControl)
protocol WirelessControl {
    func setActive(_ active: Bool, reply: @escaping (Int32) -> Void)
}

enum WirelessResult: Int32 {
    case success, alreadyDown, unavailable, restoreFailed
}

enum WirelessService {
    static let appID = "local.sidelens.mac"
    static let name = appID + ".awdl"
    static let helperProduct = "SideLensAWDL"
    static let daemonPlist = name + ".plist"

    // Derive the team from this process's own signature. An ad hoc build must
    // never accept clients or connect using just a bundle identifier.
    static func requirement(for identifier: String) -> String? {
        var code: SecCode?
        var own: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &own) == errSecSuccess, let own,
              SecCodeCopySigningInformation(own, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return requirement(for: identifier, team: team)
    }

    static func requirement(for identifier: String, team: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            + " and identifier \"\(identifier)\" and ! (entitlement[\"com.apple.security.get-task-allow\"] exists)"
    }
}
