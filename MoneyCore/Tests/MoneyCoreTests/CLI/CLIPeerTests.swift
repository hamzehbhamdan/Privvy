// The peer check's policy on top of a valid signature. The peer must run with the hardened runtime, and in every build
// it must not carry an entitlement that lets libraries in (DYLD variables, no library validation). Outside Debug builds
// it must also not allow a debugger to attach (`get-task-allow`). Real code signing can't run in a unit test, so these
// call the pure policy and the entitlement reader with made-up values. Anything unread fails closed.
#if os(macOS)
import Foundation
import Security
import Testing
@testable import MoneyCore

@Suite("CLI peer policy")
struct CLIPeerTests {
    static let runtime = SecCodeSignatureFlags.runtime.rawValue
    /// Ad-hoc and linker-signed: signed, but without the hardened runtime.
    static let adhoc = SecCodeSignatureFlags.adhoc.rawValue | 0x20000

    /// The policy, with a clean peer's values unless a test says otherwise.
    static func policy(validity: OSStatus = errSecSuccess, flags: UInt32? = runtime, getTaskAllow: Bool? = false,
                       dyld: Bool? = false, noLibraryValidation: Bool? = false, isDebug: Bool) -> Bool {
        CLIPeer.meetsPolicy(validity: validity, flags: flags, getTaskAllow: getTaskAllow, allowsDyldVariables: dyld,
                            disablesLibraryValidation: noLibraryValidation, isDebug: isDebug)
    }

    @Test func cleanPeerPasses() {
        #expect(Self.policy(isDebug: false))
        #expect(Self.policy(isDebug: true))
    }

    @Test func peerWithoutHardenedRuntimeFails() {
        for isDebug in [false, true] {
            #expect(!Self.policy(flags: 0, isDebug: isDebug))
            #expect(!Self.policy(flags: Self.adhoc, isDebug: isDebug))
        }
        #expect(Self.policy(flags: Self.runtime | Self.adhoc, isDebug: false),
                "other bits alongside the runtime don't matter")
    }

    @Test func peerWithGetTaskAllowFailsInRelease() {
        #expect(!Self.policy(getTaskAllow: true, isDebug: false))
        #expect(!Self.policy(getTaskAllow: nil, isDebug: false), "entitlements that couldn't be read count as allowing it")
    }

    @Test func peerWithGetTaskAllowPassesInDebug() {
        #expect(Self.policy(getTaskAllow: true, isDebug: true))
    }

    @Test func peerAllowingDyldVariablesFails() {
        for isDebug in [false, true] {
            #expect(!Self.policy(dyld: true, isDebug: isDebug))
            #expect(!Self.policy(dyld: nil, isDebug: isDebug), "unreadable entitlements fail in every build")
        }
    }

    @Test func peerWithoutLibraryValidationFails() {
        for isDebug in [false, true] {
            #expect(!Self.policy(noLibraryValidation: true, isDebug: isDebug))
            #expect(!Self.policy(noLibraryValidation: nil, isDebug: isDebug), "unreadable entitlements fail in every build")
        }
    }

    @Test func missingSigningInfoFails() {
        for isDebug in [false, true] {
            for getTaskAllow in [Bool?.none, false, true] {
                #expect(!Self.policy(flags: nil, getTaskAllow: getTaskAllow, isDebug: isDebug))
            }
            // An invalid signature fails whatever its flags say (-67050: the requirement wasn't met).
            #expect(!Self.policy(validity: -67050, isDebug: isDebug))
        }
    }

    @Test func entitlementsAreReadFailingClosed() {
        let key = "com.apple.security.cs.disable-library-validation"
        let dict = kSecCodeInfoEntitlementsDict as String
        let blob = kSecCodeInfoEntitlements as String
        #expect(CLIPeer.entitlement(key, in: [:]) == false, "no entitlements at all")
        #expect(CLIPeer.entitlement(key, in: [dict: [String: Any](), blob: Data([1])]) == false, "not this one")
        #expect(CLIPeer.entitlement(key, in: [dict: [key: true], blob: Data([1])]) == true)
        #expect(CLIPeer.entitlement(key, in: [dict: [key: false], blob: Data([1])]) == false)
        #expect(CLIPeer.entitlement(key, in: [dict: [key: "no"], blob: Data([1])]) == true, "a form not understood")
        #expect(CLIPeer.entitlement(key, in: [blob: Data([1])]) == nil, "there, but not readable as a dictionary")
    }

    @Test func passedRequiresThePolicy() {
        var check = CLIPeerCheck()
        check.guestStatus = errSecSuccess
        check.requirementStatus = errSecSuccess
        check.validityStatus = errSecSuccess
        check.codeFlags = Self.runtime
        check.getTaskAllow = false
        check.allowsDyldVariables = false
        check.disablesLibraryValidation = false
        #expect(check.passed)
        #expect(check.hardenedRuntime == true)
        #expect(check.description.contains("runtime=true"))

        var noRuntime = check
        noRuntime.codeFlags = 0
        #expect(!noRuntime.passed)
        #expect(noRuntime.hardenedRuntime == false)

        var unread = check
        unread.codeFlags = nil
        #expect(!unread.passed)
        #expect(unread.hardenedRuntime == nil)

        var dyld = check
        dyld.allowsDyldVariables = true
        #expect(!dyld.passed)

        var noLibraryValidation = check
        noLibraryValidation.disablesLibraryValidation = nil
        #expect(!noLibraryValidation.passed)

        var invalid = check
        invalid.validityStatus = nil
        #expect(!invalid.passed)

        var noToken = check
        noToken.sockoptErrno = EBADF
        #expect(!noToken.passed)
    }
}
#endif
