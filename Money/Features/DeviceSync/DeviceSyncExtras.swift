import Foundation
import MoneyCore

/// Reads and writes the synced values kept outside the store: three shared settings, dismissed rule suggestions, the
/// person's reviewed place lists and saved statement formats. All encoding is `DeviceSyncExtrasCodec`'s (tested in
/// MoneyCore), so `collect` right after `apply` gives the same bytes. Always the real stores, never the demo's.
@MainActor
enum DeviceSyncExtras {
    /// The place lists' folder, as sync names it.
    static let placeLists = DeviceSyncExtrasCodec.placeListPrefix

    /// The values now, as extras. Throws `filesUnavailable` when a file can't be read yet (a locked iPhone), so a cycle
    /// stops rather than send "none" and delete them on the other device. A damaged place-list file makes that folder
    /// unknown instead: the rest still syncs, and nothing in it is sent, taken or deleted.
    static func collect(app: AppModel) async throws -> SyncExtras {
        let d = AppProfile.defaults
        var v = DeviceSyncExtrasCodec.Values()
        v.settings.backfillPrices = d.object(forKey: PriceHistory.backfillKey) as? Bool
        v.settings.compareSP500 = d.object(forKey: compareSP500Key) as? Bool
        v.settings.monthsBack = d.object(forKey: Compare.storageKey) as? Int
        v.dismissed = Set(d.stringArray(forKey: AppModel.dismissedSuggestionsKey) ?? [])

        var unknown = Set<String>()
        let matcher = app.syncedMerchantMatcher
        switch await matcher.syncReadiness() {
        case .notYet:
            throw DeviceSyncError.filesUnavailable
        case .damaged:
            unknown.insert(placeLists)
        case .ready:
            for (key, title) in await matcher.reviewedPhrases() {
                v.placeLists[key] = DeviceSyncExtrasCodec.PlaceList(title: title, decisions: await matcher.list(key) ?? [:])
            }
        }

        guard let library = ImportLibrary.loadForSync() else { throw DeviceSyncError.filesUnavailable }
        v.templates = library.templates
        v.layouts = library.valueLayouts
        return SyncExtras(DeviceSyncExtrasCodec.encode(v), unknownFolders: unknown)
    }

    /// Makes the stores hold exactly these values. A key that's missing is removed here too, except in a folder named
    /// unknown (it couldn't be read when these values were worked out) or one that can't be read now: that's left as
    /// it is, so a list the person reviewed meanwhile stays.
    static func apply(_ extras: SyncExtras, app: AppModel) async throws {
        let v = DeviceSyncExtrasCodec.decode(extras.values)
        let d = AppProfile.defaults
        set(v.settings.backfillPrices, forKey: PriceHistory.backfillKey, in: d)
        set(v.settings.compareSP500, forKey: compareSP500Key, in: d)
        set(v.settings.monthsBack, forKey: Compare.storageKey, in: d)
        app.replaceDismissedSuggestions(v.dismissed)

        let matcher = app.syncedMerchantMatcher
        switch await matcher.syncReadiness() {
        case .notYet: throw DeviceSyncError.filesUnavailable
        case .damaged: break
        case .ready where !extras.unknownFolders.contains(placeLists): await applyPlaceLists(v.placeLists, to: matcher)
        case .ready: break
        }

        guard var library = ImportLibrary.loadForSync() else { throw DeviceSyncError.filesUnavailable }
        let byName: (String, String) -> Bool = { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let templates = v.templates.sorted { byName($0.name, $1.name) }
        let layouts = v.layouts.sorted { byName($0.name, $1.name) }
        if library.templates != templates || library.valueLayouts != layouts {
            library.templates = templates
            library.valueLayouts = layouts
            try library.save()
        }
    }

    private static func applyPlaceLists(_ lists: [String: DeviceSyncExtrasCodec.PlaceList], to matcher: MerchantMatcher) async {
        let current = await matcher.reviewedPhrases()
        // Sync's own writes don't count as changes made here (`notify: false`).
        for (key, _) in current where lists[key] == nil {
            await matcher.removeList(key, notify: false)
        }
        let titles = Dictionary(current.map { ($0.key, $0.title) }, uniquingKeysWith: { a, _ in a })
        for (key, list) in lists {
            // Only lists that differ are rewritten (each write saves the file).
            if titles[key] == list.title, await matcher.list(key) == list.decisions { continue }
            await matcher.removeList(key, notify: false)
            await matcher.review(key, title: list.title, list.decisions, notify: false)
        }
    }

    /// `InvestmentsView`'s S&P 500 comparison switch.
    private static let compareSP500Key = "investments.compareSP500"

    /// The three shared settings as they are now, to tell a change to one of them from any other default's.
    static func sharedSettingsSnapshot() -> [String] {
        let d = AppProfile.defaults
        return [PriceHistory.backfillKey, compareSP500Key, Compare.storageKey].map { key in
            d.object(forKey: key).map { String(describing: $0) } ?? "-"
        }
    }

    private static func set(_ value: (some Any)?, forKey key: String, in d: UserDefaults) {
        if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
    }
}
