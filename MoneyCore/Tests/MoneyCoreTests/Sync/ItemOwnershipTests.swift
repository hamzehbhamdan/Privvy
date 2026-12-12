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
        // What follows from them.
        var link: Bool
        var refresh: Bool
        var removal: ItemOwnership.Removal

        var testDescription: String {
            "\(demo ? "demo " : "")\(mac ? "Mac" : "iPhone") \(mode) \(kind)\(token ? " signed in" : "")"
        }
    }

    static let table: [Row] = [
        // The iPhone holds the banks, whatever the sync mode.
        Row(mac: false, mode: .off, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid),
        Row(mac: false, mode: .iCloud, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid),
        Row(mac: false, mode: .nearby, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid),
        // A bank with no sign-in here is a copy: removed here only, never refreshed.
        Row(mac: false, mode: .iCloud, kind: .bank, link: true, refresh: false, removal: .here),
        // A statement, imported here or sync's copy of the other device's, is removed here.
        Row(mac: false, mode: .iCloud, kind: .imported, link: true, refresh: false, removal: .here),
        // The Mac with sync on: the iPhone's banks, and even one signed in here, are dealt with on the iPhone.
        Row(mac: true, mode: .iCloud, kind: .bank, link: false, refresh: false, removal: .onIPhone),
        Row(mac: true, mode: .nearby, kind: .bank, link: false, refresh: false, removal: .onIPhone),
        Row(mac: true, mode: .nearby, kind: .bank, token: true, link: false, refresh: false, removal: .onIPhone),
        Row(mac: true, mode: .iCloud, kind: .imported, link: false, refresh: false, removal: .here),
        // The Mac with sync off reaches Plaid itself; the iPhone's banks it kept are copies.
        Row(mac: true, mode: .off, kind: .bank, token: true, link: true, refresh: true, removal: .atPlaid),
        Row(mac: true, mode: .off, kind: .bank, link: true, refresh: false, removal: .here),
        Row(mac: true, mode: .off, kind: .imported, link: true, refresh: false, removal: .here),
        // A demo never reaches Plaid; its banks are removed from its own store.
        Row(demo: true, mac: false, mode: .off, kind: .bank, token: true, link: false, refresh: false, removal: .here),
        Row(demo: true, mac: true, mode: .iCloud, kind: .bank, link: false, refresh: false, removal: .here),
        Row(demo: true, mac: false, mode: .iCloud, kind: .imported, link: false, refresh: false, removal: .here),
    ]

    @Test(arguments: table) func whatMayBeDone(_ row: Row) {
        let id = row.kind == .bank ? "item-1" : Item.importPrefix + "1"
        var askedKeychain = false
        let ownership = ItemOwnership(itemID: id, demo: row.demo) { askedKeychain = true; return row.token }
        // Only a bank's sign-in is looked up.
        #expect(askedKeychain == (row.kind == .bank && !row.demo))
        let plaidHere = ItemOwnership.plaidHere(demo: row.demo, isMac: row.mac, mode: row.mode)
        #expect(plaidHere == row.link)
        #expect(ownership.mayRefresh(plaidHere: plaidHere) == row.refresh)
        #expect(ownership.removal(plaidHere: plaidHere) == row.removal)
    }
}
