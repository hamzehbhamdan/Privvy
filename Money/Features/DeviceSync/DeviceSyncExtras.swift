import Foundation
import MoneyCore
#if os(iOS)
import UIKit
#endif

/// Reads and writes the synced values kept outside the store: three shared settings, dismissed rule suggestions, the
/// person's reviewed place lists, saved statement formats, and Ask's conversations and learned wordings while this
/// device's "Sync Ask conversations" is on. All encoding is `DeviceSyncExtrasCodec`'s (tested in MoneyCore), so
/// `collect` right after `apply` gives the same bytes. Always the real stores, never the demo's.
@MainActor
enum DeviceSyncExtras {
    /// The place lists' folder, as sync names it.
    static let placeLists = DeviceSyncExtrasCodec.placeListPrefix
    /// The saved statement formats' folder (templates and layouts), as sync names it.
    static let importFormats = DeviceSyncExtrasCodec.importFormatPrefix
    /// Ask's conversations, learned wordings and rejections, as sync names them.
    static let ask = DeviceSyncExtrasCodec.askPrefix
    /// The folders whose files may be unreadable here.
    static let folders = [placeLists, importFormats]

    /// iPhone: the files the place lists and statement formats are kept in (complete protection) can't be opened, or
    /// saved, while the phone is locked. Never on the Mac.
    static var filesLocked: Bool {
        #if os(iOS)
        !UIApplication.shared.isProtectedDataAvailable
        #else
        false
        #endif
    }

    /// The values now, as extras. A folder whose file can't be opened yet (a locked iPhone) is locked: the rest still
    /// syncs, nothing in it is sent, taken or stamped, and its stamps stay as they were (`SyncExtras.lockedFolders`),
    /// so it never reads as "none" and deletes the lists on the other device. A folder that can't be read for any other
    /// reason is unknown instead: a damaged place-list file, a statement-format library that's damaged or was set aside
    /// (`ImportLibraryFile`), or a file that can't be opened while the device isn't locked (any Mac), which no unlock
    /// would open, so a merge isn't held for it.
    static func collect(app: AppModel) async throws -> SyncExtras {
        var v = DeviceSyncExtrasCodec.Values(settings: sharedSettings())
        v.dismissed = Set(AppProfile.defaults.stringArray(forKey: AppModel.dismissedSuggestionsKey) ?? [])

        var unknown = Set<String>(), locked = Set<String>()
        let fileLock = filesLocked
        let matcher = app.syncedMerchantMatcher
        // Even lists already in memory count as locked: a merge's write to them couldn't be saved until the unlock.
        switch fileLock ? MerchantMatcher.SyncReadiness.notYet : await matcher.syncReadiness() {
        case .notYet:
            // Asked again: the iPhone may have locked since.
            if fileLock || filesLocked { locked.insert(placeLists) } else { unknown.insert(placeLists) }
        case .damaged:
            unknown.insert(placeLists)
        case .ready:
            for (key, title) in await matcher.reviewedPhrases() {
                v.placeLists[key] = DeviceSyncExtrasCodec.PlaceList(title: title, decisions: await matcher.list(key) ?? [:])
            }
        }

        switch ImportLibrary.readForSync(deviceLocked: fileLock || filesLocked) {
        case .read(let library):
            v.templates = library.templates
            v.layouts = library.valueLayouts
        case .locked:
            locked.insert(importFormats)
        case .unknown:
            unknown.insert(importFormats)
        }

        var values = DeviceSyncExtrasCodec.encode(v)
        var keptBack = Set<String>()
        // Ask: the switch off here (or turned off since sync let go of that) is unknown, so nothing of it is sent, taken or
        // marked deleted. Its file is readable
        // once the iPhone has been unlocked since it started; before that it's locked like the others.
        switch app.askChats.syncRead() {
        case .off, .unreadable:
            unknown.insert(ask)
        case .notYet:
            if fileLock || filesLocked { locked.insert(ask) } else { unknown.insert(ask) }
        case .ready(let askValues, let back):
            values.merge(askValues) { _, theirs in theirs }
            keptBack = back
        }
        return SyncExtras(values, unknownFolders: unknown, lockedFolders: locked, keptBack: keptBack)
    }

    /// Makes the stores hold exactly these values. A key that's missing is removed here too, except in a folder named
    /// unknown or locked (it couldn't be read when these values were worked out): that's left as it is, so a list the
    /// person reviewed meanwhile stays. A folder that was read then and can't be written now (the phone locked since)
    /// throws `filesUnavailable`, so the apply's journal settles it after the unlock.
    ///
    /// Ask's values are settled against what the last read handed over (`AskChatStore.applySynced`), so a reply that
    /// landed meanwhile stays. `puttingBack` (Undo first sync, a restore): they're added to what's here instead.
    static func apply(_ extras: SyncExtras, app: AppModel, puttingBack: Bool = false) async throws {
        let v = DeviceSyncExtrasCodec.decode(extras.values.filter { !$0.key.hasPrefix(ask) })
        let d = AppProfile.defaults
        set(v.settings.backfillPrices, forKey: SyncedSetting.backfillPrices.rawValue, in: d)
        set(v.settings.compareSP500, forKey: SyncedSetting.compareSP500.rawValue, in: d)
        set(v.settings.monthsBack, forKey: SyncedSetting.monthsBack.rawValue, in: d)
        app.replaceDismissedSuggestions(v.dismissed)

        // Before the folders below, the last of which may end the apply early.
        if !extras.unknownFolders.contains(ask) {
            let askValues = extras.values.filter { $0.key.hasPrefix(ask) }
            let store = app.askChats
            if puttingBack {
                if store.syncCanWrite { store.putBackSynced(askValues) }
            } else if store.syncCanWrite {
                store.applySynced(askValues)
            } else if AskChatStore.syncIsOn {
                // Not read yet (an iPhone not unlocked since it started): the journal settles it later.
                throw DeviceSyncError.filesUnavailable
            }
            // Turned off since it was read: nothing is written, and its stamps are forgotten at the next look.
        }

        let matcher = app.syncedMerchantMatcher
        if !extras.unknownFolders.contains(placeLists) {
            switch filesLocked ? MerchantMatcher.SyncReadiness.notYet : await matcher.syncReadiness() {
            case .notYet: throw DeviceSyncError.filesUnavailable
            case .damaged: break
            case .ready: await applyPlaceLists(v.placeLists, to: matcher)
            }
        }

        guard !extras.unknownFolders.contains(importFormats) else { return }
        // Locked or set aside since it was read: the journal settles it on a later cycle.
        guard case .read(var library) = ImportLibrary.readForSync(deviceLocked: filesLocked) else {
            throw DeviceSyncError.filesUnavailable
        }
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

    /// The three shared settings as they are now.
    static func sharedSettings() -> DeviceSyncExtrasCodec.SharedSettings {
        let d = AppProfile.defaults
        return DeviceSyncExtrasCodec.SharedSettings(
            backfillPrices: d.object(forKey: SyncedSetting.backfillPrices.rawValue) as? Bool,
            compareSP500: d.object(forKey: SyncedSetting.compareSP500.rawValue) as? Bool,
            monthsBack: d.object(forKey: SyncedSetting.monthsBack.rawValue) as? Int)
    }

    private static func set(_ value: (some Any)?, forKey key: String, in d: UserDefaults) {
        if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
    }
}
