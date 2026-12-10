// SPIKE (cli-spike): checks who is on the other end of a connected Unix domain socket, from the connection itself (its
// audit token), against a code requirement. Both the spike server (in the sandboxed app) and the spike CLI use it.
#if os(macOS)
import Darwin
import Foundation
import Security

/// What a peer check found. Every status is kept, so the spike can report exactly where a check failed.
public struct CLISpikePeerCheck: Sendable, CustomStringConvertible {
    public enum Method: String, Sendable {
        /// `kSecGuestAttributeAudit` with the audit token from `LOCAL_PEERTOKEN`.
        case auditToken
        /// `kSecGuestAttributePid` with the pid from `LOCAL_PEERPID`. Weaker: a pid can be reused.
        case pid
    }

    public var method: Method
    /// The peer's pid, for the log only (0 when `LOCAL_PEERPID` failed).
    public var pid: pid_t = 0
    /// `errno` from `getsockopt(LOCAL_PEERTOKEN or LOCAL_PEERPID)`, 0 when it worked.
    public var sockoptErrno: Int32 = 0
    /// `SecCodeCopyGuestWithAttributes`.
    public var guestStatus: OSStatus?
    /// `SecRequirementCreateWithString`.
    public var requirementStatus: OSStatus?
    /// `SecCodeCheckValidityWithErrors` against the requirement.
    public var validityStatus: OSStatus?
    public var validityError: String?
    /// From the peer's signature, for the log only: identifier and team (nil when unreadable).
    public var identifier: String?
    public var team: String?

    /// True only when every step worked and the requirement was met.
    public var passed: Bool { sockoptErrno == 0 && guestStatus == errSecSuccess && validityStatus == errSecSuccess }

    public var description: String {
        let parts: [String] = [
            "method=\(method.rawValue)", "pid=\(pid)", "sockoptErrno=\(sockoptErrno)",
            "guest=\(guestStatus.map(String.init) ?? "-")", "requirement=\(requirementStatus.map(String.init) ?? "-")",
            "validity=\(validityStatus.map(String.init) ?? "-")", "id=\(identifier ?? "-")", "team=\(team ?? "-")",
            "passed=\(passed)",
        ]
        return parts.joined(separator: " ") + (validityError.map { " error=\($0)" } ?? "")
    }
}

public enum CLISpikePeer {
    /// Checks the process at the other end of `socket` against `requirement` (a code requirement string).
    public static func check(socket fd: Int32, requirement: String, method: CLISpikePeerCheck.Method = .auditToken)
        -> CLISpikePeerCheck {
        var result = CLISpikePeerCheck(method: method)
        var pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        if getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) == 0 { result.pid = pid }

        let attributes: CFDictionary
        switch method {
        case .auditToken:
            var token = audit_token_t()
            var length = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else {
                result.sockoptErrno = errno
                return result
            }
            let data = withUnsafeBytes(of: &token) { Data($0) }
            attributes = [kSecGuestAttributeAudit: data] as CFDictionary
        case .pid:
            guard result.pid > 0 else {
                result.sockoptErrno = errno == 0 ? EINVAL : errno
                return result
            }
            attributes = [kSecGuestAttributePid: NSNumber(value: result.pid)] as CFDictionary
        }

        var code: SecCode?
        result.guestStatus = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
        guard result.guestStatus == errSecSuccess, let code else { return result }

        var info: CFDictionary?
        if SecCodeCopySigningInformation(unsafeBitCast(code, to: SecStaticCode.self),
                                         SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let info = info as? [String: Any] {
            result.identifier = info[kSecCodeInfoIdentifier as String] as? String
            result.team = info[kSecCodeInfoTeamIdentifier as String] as? String
        }

        var req: SecRequirement?
        result.requirementStatus = SecRequirementCreateWithString(requirement as CFString, [], &req)
        guard result.requirementStatus == errSecSuccess, let req else { return result }
        var error: Unmanaged<CFError>?
        result.validityStatus = SecCodeCheckValidityWithErrors(code, [], req, &error)
        if let error = error?.takeRetainedValue() { result.validityError = CFErrorCopyDescription(error) as String? }
        return result
    }

    /// Checks an app on disk (not running) against `requirement`, before launching it.
    public static func checkStatic(at url: URL, requirement: String) -> OSStatus {
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else { return status }
        var req: SecRequirement?
        status = SecRequirementCreateWithString(requirement as CFString, [], &req)
        guard status == errSecSuccess, let req else { return status }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), req)
    }
}
#endif
