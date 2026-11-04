import Foundation
import Security

/// Verifies that the process on the other end of a Unix socket is signed as `identifier` by the
/// same team as this app. Same-UID processes can reach a 0600 socket, so file permissions alone
/// do not authenticate the peer.
enum PeerCheck {
    private static let localPeerToken: Int32 = 0x006  // LOCAL_PEERTOKEN in <sys/un.h>

    static func teamIdentifier() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func peerIsSigned(fd: Int32, identifier: String) -> Bool {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, 0 /* SOL_LOCAL */, localPeerToken, &token, &length) == 0 else { return false }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        // Without a team (ad-hoc build) only the identifier can be checked.
        let text = teamIdentifier().map {
            "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\($0)\""
        } ?? "identifier \"\(identifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
