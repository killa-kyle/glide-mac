import Foundation
import Security

/// Bind local consent to the signed process that opened the stdio pipe.
/// clientInfo, launch arguments and tool payloads are never identity evidence.
struct SignedMCPHost {
    static let key = "mcp.trustedHost"
    static let delegationKey = "mcp.approvalHost"
    let identity: String
    private let pid: pid_t

    init?() {
        pid = getppid()
        guard pid > 1, let identity = Self.verifiedIdentity(pid) else { return nil }
        self.identity = identity
    }

    var connected: Bool { getppid() == pid && Self.verifiedIdentity(pid) == identity }

    static func verifiedIdentity(_ pid: pid_t) -> String? {
        var guest: SecCode?
        let attrs = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        var requirement: SecRequirement?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest) == errSecSuccess,
              let guest,
              SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(guest, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any],
              let team = details[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let id = details[kSecCodeInfoIdentifier as String] as? String, !id.isEmpty
        else { return nil }
        return team + "/" + id
    }
}
