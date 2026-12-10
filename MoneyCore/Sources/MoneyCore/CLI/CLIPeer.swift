// Checks who is on the other end of a connected Unix domain socket, from the connection itself (its audit token),
// against a code requirement. The Mac app checks the `finances` tool with it, and the tool checks the app. There is no
// pid fallback: a pid can be reused, an audit token can't.
#if os(macOS)
import Darwin
import Foundation
import Security

/// What a peer check found. Every status is kept, so a caller can tell where a check failed (for instance the app's
/// code on disk changing under the running app, -67034, from a process that isn't Finances at all).
public struct CLIPeerCheck: Sendable, CustomStringConvertible {
    /// The peer's pid, for the log only (0 when `LOCAL_PEERPID` failed). Never used to decide anything.
    public var pid: pid_t = 0
    /// `errno` from `getsockopt(LOCAL_PEERTOKEN)`, 0 when it worked.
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
    /// The peer's code-signature flags (`kSecCodeInfoFlags`), read only once its signature was valid; nil when unread.
    public var codeFlags: UInt32?
    /// Whether the peer's entitlements let a debugger attach (`com.apple.security.get-task-allow`). False when it has
    /// no entitlements; nil when they couldn't be read.
    public var getTaskAllow: Bool?

    /// Whether the peer runs with the hardened runtime, which keeps injected libraries out; nil when unread.
    public var hardenedRuntime: Bool? { codeFlags.map { $0 & CLIPeer.hardenedRuntimeFlag != 0 } }

    /// True only when every step worked, the requirement was met, and the peer meets `CLIPeer.meetsPolicy`.
    public var passed: Bool {
        guard sockoptErrno == 0, guestStatus == errSecSuccess, let validityStatus else { return false }
        return CLIPeer.meetsPolicy(validity: validityStatus, flags: codeFlags, getTaskAllow: getTaskAllow,
                                   isDebug: CLIPeer.isDebugBuild)
    }

    public var description: String {
        let parts: [String] = [
            "pid=\(pid)", "sockoptErrno=\(sockoptErrno)",
            "guest=\(guestStatus.map(String.init) ?? "-")", "requirement=\(requirementStatus.map(String.init) ?? "-")",
            "validity=\(validityStatus.map(String.init) ?? "-")", "id=\(identifier ?? "-")", "team=\(team ?? "-")",
            "runtime=\(hardenedRuntime.map(String.init) ?? "-")", "getTaskAllow=\(getTaskAllow.map(String.init) ?? "-")",
            "passed=\(passed)",
        ]
        return parts.joined(separator: " ") + (validityError.map { " error=\($0)" } ?? "")
    }
}

public enum CLIPeer {
    /// `kSecCodeSignatureRuntime`, 0x10000.
    static let hardenedRuntimeFlag = SecCodeSignatureFlags.runtime.rawValue

    static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// A valid signature isn't enough on its own: code can be injected into a validly signed process that runs without
    /// the hardened runtime (`DYLD_INSERT_LIBRARIES`), or that allows a debugger to attach (`get-task-allow`). So the
    /// peer must have the hardened runtime, and outside Debug builds it must not allow attaching. Debug builds keep
    /// `get-task-allow` so Xcode can attach. Anything unread fails.
    static func meetsPolicy(validity: OSStatus, flags: UInt32?, getTaskAllow: Bool?, isDebug: Bool) -> Bool {
        guard validity == errSecSuccess, let flags, flags & hardenedRuntimeFlag != 0 else { return false }
        return isDebug || getTaskAllow == false
    }

    /// Checks the process at the other end of `socket` against `requirement` (a code requirement string), by the
    /// connection's audit token (`LOCAL_PEERTOKEN`, then `kSecGuestAttributeAudit`), with strict validation, then
    /// reads its runtime flags and entitlements for `meetsPolicy`.
    public static func check(socket fd: Int32, requirement: String) -> CLIPeerCheck {
        var result = CLIPeerCheck()
        var pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        if getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) == 0 { result.pid = pid }

        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else {
            result.sockoptErrno = errno
            return result
        }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit: data] as CFDictionary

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
        result.validityStatus = SecCodeCheckValidityWithErrors(code, SecCSFlags(rawValue: kSecCSStrictValidate), req,
                                                               &error)
        if let error = error?.takeRetainedValue() { result.validityError = CFErrorCopyDescription(error) as String? }
        guard result.validityStatus == errSecSuccess else { return result }

        // Only now that the signature is known valid: what it says about the runtime and the entitlements.
        var signed: CFDictionary?
        guard SecCodeCopySigningInformation(unsafeBitCast(code, to: SecStaticCode.self),
                                            SecCSFlags(rawValue: kSecCSDynamicInformation | kSecCSSigningInformation),
                                            &signed) == errSecSuccess,
              let signed = signed as? [String: Any],
              let flags = signed[kSecCodeInfoFlags as String] as? NSNumber else { return result }
        result.codeFlags = flags.uint32Value
        if let entitlements = signed[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
            switch entitlements["com.apple.security.get-task-allow"] {
            case nil: result.getTaskAllow = false
            case let allowed as Bool: result.getTaskAllow = allowed
            default: result.getTaskAllow = true  // there, in a form not understood: assume the worst
            }
        } else if signed[kSecCodeInfoEntitlements as String] == nil {
            result.getTaskAllow = false  // no entitlements at all
        }  // else: entitlements not in dictionary form, so unknown (nil), which fails outside Debug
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
