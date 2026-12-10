// The peer check's policy on top of a valid signature: the peer must run with the hardened runtime (so no library can be
// injected into it), and outside Debug builds it must not allow a debugger to attach (`get-task-allow`). Real code
// signing can't run in a unit test, so these call the pure policy with made-up values. Anything unread fails closed.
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

    @Test func peerWithoutHardenedRuntimeFails() {
        for isDebug in [false, true] {
            #expect(!CLIPeer.meetsPolicy(validity: errSecSuccess, flags: 0, getTaskAllow: false, isDebug: isDebug))
            #expect(!CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.adhoc, getTaskAllow: false,
                                         isDebug: isDebug))
        }
        #expect(CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime | Self.adhoc, getTaskAllow: false,
                                    isDebug: false), "other bits alongside the runtime don't matter")
    }

    @Test func peerWithGetTaskAllowFailsInRelease() {
        #expect(!CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime, getTaskAllow: true, isDebug: false))
        #expect(!CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime, getTaskAllow: nil, isDebug: false),
                "entitlements that couldn't be read count as allowing it")
        #expect(CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime, getTaskAllow: false, isDebug: false))
    }

    @Test func peerWithGetTaskAllowPassesInDebug() {
        #expect(CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime, getTaskAllow: true, isDebug: true))
        #expect(CLIPeer.meetsPolicy(validity: errSecSuccess, flags: Self.runtime, getTaskAllow: false, isDebug: true))
    }

    @Test func missingSigningInfoFails() {
        for isDebug in [false, true] {
            for getTaskAllow in [Bool?.none, false, true] {
                #expect(!CLIPeer.meetsPolicy(validity: errSecSuccess, flags: nil, getTaskAllow: getTaskAllow,
                                             isDebug: isDebug))
            }
            // An invalid signature fails whatever its flags say (-67050: the requirement wasn't met).
            #expect(!CLIPeer.meetsPolicy(validity: -67050, flags: Self.runtime, getTaskAllow: false, isDebug: isDebug))
        }
    }

    @Test func passedRequiresThePolicy() {
        var check = CLIPeerCheck()
        check.guestStatus = errSecSuccess
        check.requirementStatus = errSecSuccess
        check.validityStatus = errSecSuccess
        check.codeFlags = Self.runtime
        check.getTaskAllow = false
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

        var invalid = check
        invalid.validityStatus = nil
        #expect(!invalid.passed)

        var noToken = check
        noToken.sockoptErrno = EBADF
        #expect(!noToken.passed)
    }
}
#endif
