import Testing
@testable import MoneyCore

/// What may be done to a bank or a statement on this device, by whose it is.
@Suite("Item ownership")
struct ItemOwnershipTests {
    enum Kind { case bank, imported }

    struct Row: CustomTestStringConvertible {
        var demo = false
        var mac: Bool
        var mode: DeviceSyncMode
        var kind: Kind
        var token = false
        var received = false
        // What follows from them.
        var link: Bool
        var refresh: Bool
        var removal: ItemOwnership.Removal
        var othersCopy: Bool

        var testDescription: String {
            "\(demo ? "demo " : "")\(mac ? "Mac" : "iPhone") \(mode) \(kind)\(token ? " signed in" : "")\(received ? " received" : "")"
        }
    }

    static let table: [Row] = [
        // The iPhone holds the banks, whatever the sync mode.
        Row(mac: false, mode: .off, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid, othersCopy: false),
        Row(mac: false, mode: .iCloud, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid, othersCopy: false),
        Row(mac: false, mode: .nearby, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid, othersCopy: false),
        // A bank with no sign-in here is a copy: removed here only, never refreshed.
        Row(mac: false, mode: .iCloud, kind: .bank, link: true, refresh: false, removal: .here, othersCopy: true),
        Row(mac: false, mode: .iCloud, kind: .imported, link: true, refresh: false, removal: .here, othersCopy: false),
        // The Mac's statements on the iPhone.
        Row(mac: false, mode: .iCloud, kind: .imported, received: true, link: true, refresh: false, removal: .here, othersCopy: true),
        // The Mac with sync on: the iPhone's banks, and even one signed in here, are dealt with on the iPhone.
        Row(mac: true, mode: .iCloud, kind: .bank, received: true, link: false, refresh: false, removal: .onIPhone, othersCopy: true),
        Row(mac: true, mode: .nearby, kind: .bank, received: true, link: false, refresh: false, removal: .onIPhone, othersCopy: true),
        Row(mac: true, mode: .nearby, kind: .bank, token: true, link: false, refresh: false, removal: .onIPhone, othersCopy: false),
        Row(mac: true, mode: .iCloud, kind: .imported, link: false, refresh: false, removal: .here, othersCopy: false),
        Row(mac: true, mode: .iCloud, kind: .imported, received: true, link: false, refresh: false, removal: .here, othersCopy: true),
        // The Mac with sync off reaches Plaid itself; the iPhone's banks it kept are copies.
        Row(mac: true, mode: .off, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid, othersCopy: false),
        Row(mac: true, mode: .off, kind: .bank, link: true, refresh: false, removal: .here, othersCopy: true),
        Row(mac: true, mode: .off, kind: .imported, link: true, refresh: false, removal: .here, othersCopy: false),
        // A demo never reaches Plaid; its banks are removed from its own store.
        Row(demo: true, mac: false, mode: .off, kind: .bank, token: true, link: false, refresh: false, removal: .here, othersCopy: false),
        Row(demo: true, mac: true, mode: .iCloud, kind: .bank, received: true, link: false, refresh: false, removal: .here,
            othersCopy: false),
        Row(demo: true, mac: false, mode: .iCloud, kind: .imported, link: false, refresh: false, removal: .here, othersCopy: false),
    ]

    @Test(arguments: table) func whatMayBeDone(_ row: Row) {
        let id = row.kind == .bank ? "item-1" : Item.importPrefix + "1"
        let ownership = ItemOwnership(itemID: id, demo: row.demo, received: row.received, signedInHere: row.token)
        let plaidHere = ItemOwnership.plaidHere(demo: row.demo, isMac: row.mac, mode: row.mode)
        #expect(plaidHere == row.link)
        #expect(ownership.mayRefresh(plaidHere: plaidHere) == row.refresh)
        #expect(ownership.removal(plaidHere: plaidHere) == row.removal)
        #expect(ownership.isOthersCopy == row.othersCopy)
    }
}
