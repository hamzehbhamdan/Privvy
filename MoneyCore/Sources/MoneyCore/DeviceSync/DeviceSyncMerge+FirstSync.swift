import Foundation

extension DeviceSyncMerge {
    // MARK: Rule 6: the first sync

    /// The first sync is a union, so duplicates both devices made before syncing collapse into one: custom categories
    /// with the same name (every reference follows), then rules with the same match and category. The phone's copy
    /// stays; when neither copy is the phone's, the smaller ID does, so both devices pick the same one. Every key this
    /// changes is stamped by this device, so the other device takes the same result.
    ///
    /// Categories fold on either device, whichever merges first, stamped now. When the other device merged first, its
    /// deletions of this device's duplicates have just arrived through the edit step. Those categories still fold, so
    /// references that never travel as edits follow too: the automatic category on rows this device owns, and
    /// merchant matches of every source.
    ///
    /// Rules can be added, edited and deleted in the app, so every rule key the fold writes (a duplicate's deletion,
    /// or a rule pointed at the category its own folded into) is stamped just after the stamp the fold saw for that
    /// rule (`foldedRuleStamp`), never now: an edit or deletion of that rule made on the other device after the bundle
    /// the fold came from is newer, and wins on both (Task 10a, fix round 1: I1 and the soak after it). Still
    /// order-dependent (S4, Task 10a; ruled, pinned by `firstSyncFoldsRulesByTheiPhonesRulesAsTheyAreNow`): a fold
    /// made by a copy of the kept rule that the other device has changed since (it changed it before its own first
    /// sync, its next bundle still on its way) deletes a rule the other order never folds (soak seed 217663733061).
    /// The later edit survives in both orders; only whether the stale duplicate is folded differs.
    ///
    /// Categories are still stamped now: order-dependent if categories can be added or renamed around a first sync
    /// (F7, Task 10a; pinned by `firstSyncFoldDependsOnOrderWhenCategoriesCanBeRenamed`). The app can't do either today.
    /// A future category editor must refuse duplicate names, and must land with this fix for categories: stamp the
    /// fold just after the stamps it saw, not now, so a later edit on the other device wins; and keep folding until
    /// both sides have merged each other's first-sync bundle. Merchant matches, budgets and the transactions' own
    /// categories that follow a folded category are stamped now as well.
    static func collapseFirstSyncDuplicates(local: SyncSide, remote: DeviceSyncBundle, payload: inout BackupPayload,
                                            state: inout DeviceSyncState, now: Date) {
        let phone = phoneRecordIDs(local: local, remote: remote)
        let held = Set(payload.categories.map(\.id))
        let deletedHere = local.payload.categories.filter { !held.contains($0.id) }
        let merges = sameNamedCategories(held: payload.categories, deleted: deletedHere, phoneIDs: phone.categories)
        let duplicateRules = duplicateRuleIDs(payload.rules.map { rule in
            var r = rule
            if let keep = merges[r.categoryID] { r.categoryID = keep }
            return r
        }, phoneIDs: phone.rules)
        guard !merges.isEmpty || !duplicateRules.isEmpty else { return }

        let before = EditKeys.extract(payload)
        if !merges.isEmpty { reassign(merges, in: &payload) }
        payload.rules.removeAll { duplicateRules.contains($0.id) }
        let after = EditKeys.extract(payload)

        let t = max(now, state.stamps.maxSeen.addingTimeInterval(0.001))
        for key in Set(before.keys).union(after.keys).sorted() where before[key] != after[key] {
            if case .rule? = EditField(key: key) {
                state.stamps.adopt(key, foldedRuleStamp(key, value: after[key], state: state, remote: remote))
                continue
            }
            let stamp = after[key].map { SyncStamp(editedAt: t, deviceID: state.deviceID, valueHash: EditKeys.hash($0)) }
                ?? SyncStamp(editedAt: t, deviceID: state.deviceID, deleted: true, valueHash: "")
            state.stamps.adopt(key, stamp)
        }
    }

    /// A rule the fold changed (`value`) or deleted (nil), dated from what the fold saw: just after the rule's own
    /// stamp, or the bundle it came in when it has none. Never "now": an edit or deletion the other device made to that
    /// rule after that bundle (its next one still on its way) is newer, and wins on both. The same inputs give the same
    /// stamp, so a merge done again, or the other device pointing the same rule at the same category, agrees.
    private static func foldedRuleStamp(_ key: String, value: Data?, state: DeviceSyncState,
                                        remote: DeviceSyncBundle) -> SyncStamp {
        let at = (state.stamps.stamps[key]?.editedAt ?? remote.createdAt).addingTimeInterval(0.001)
        guard let value else { return SyncStamp(editedAt: at, deviceID: state.deviceID, deleted: true, valueHash: "") }
        return SyncStamp(editedAt: at, deviceID: state.deviceID, valueHash: EditKeys.hash(value))
    }

    /// The categories and rules the phone holds: this device's own if it is the phone, else those the phone's bundle
    /// carries.
    private static func phoneRecordIDs(local: SyncSide, remote: DeviceSyncBundle) -> (categories: Set<CategoryID>, rules: Set<UUID>) {
        if local.state.role == .phone {
            return (Set(local.payload.categories.map(\.id)), Set(local.payload.rules.map(\.id)))
        }
        guard remote.role == .phone else { return ([], []) }
        var categories = Set<CategoryID>(), rules = Set<UUID>()
        for e in remote.edits where !e.stamp.deleted {
            switch EditField(key: e.key) {
            case .category(let id)?: categories.insert(id)
            case .rule(let id)?: rules.insert(id)
            default: break
            }
        }
        return (categories, rules)
    }

    /// Each custom category to fold away, mapped to the one it folds into. Names match trimmed and case-insensitively.
    /// The one kept is a category still held: the phone's if there is one, else the smallest ID. Categories this merge
    /// deleted fold too, but are never kept. Built-in categories never fold: the app refers to them by ID.
    private static func sameNamedCategories(held: [Category], deleted: [Category], phoneIDs: Set<CategoryID>) -> [CategoryID: CategoryID] {
        let builtIn = Set(Category.seed.map(\.id))
        let heldIDs = Set(held.map(\.id))
        var byName: [String: [CategoryID]] = [:]
        for c in held + deleted where !builtIn.contains(c.id) {
            let name = c.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !name.isEmpty { byName[name, default: []].append(c.id) }
        }
        var out: [CategoryID: CategoryID] = [:]
        for ids in byName.values where Set(ids).count > 1 {
            let keepable = ids.filter(heldIDs.contains)
            let phones = keepable.filter(phoneIDs.contains)
            guard let keep = (phones.isEmpty ? keepable : phones).min() else { continue }
            for id in ids where id != keep { out[id] = keep }
        }
        return out
    }

    /// Points every reference at the category kept, and drops the others still held.
    private static func reassign(_ merges: [CategoryID: CategoryID], in p: inout BackupPayload) {
        p.categories.removeAll { merges[$0.id] != nil }
        for i in p.transactions.indices {
            if let c = p.transactions[i].categoryID, let keep = merges[c] { p.transactions[i].categoryID = keep }
            if let c = p.transactions[i].userCategoryID, let keep = merges[c] { p.transactions[i].userCategoryID = keep }
        }
        for i in p.rules.indices { if let keep = merges[p.rules[i].categoryID] { p.rules[i].categoryID = keep } }
        for i in p.merchantMap.indices { if let keep = merges[p.merchantMap[i].categoryID] { p.merchantMap[i].categoryID = keep } }
        // A budget holding lines for both adds them up; the kept category's note stays if it has one.
        for i in p.budgets.indices {
            for (old, keep) in merges.sorted(by: { $0.key < $1.key }) {
                if let cents = p.budgets[i].lines.removeValue(forKey: old) { p.budgets[i].lines[keep, default: 0] += cents }
                if let note = p.budgets[i].notes.removeValue(forKey: old), p.budgets[i].notes[keep] == nil { p.budgets[i].notes[keep] = note }
            }
        }
    }

    /// Rules to drop because another rule has the same match (case-insensitive) and category.
    private static func duplicateRuleIDs(_ rules: [Rule], phoneIDs: Set<UUID>) -> Set<UUID> {
        struct Match: Hashable { var kind: RuleMatchKind; var value: String; var category: CategoryID }
        var groups: [Match: [UUID]] = [:]
        for r in rules { groups[Match(kind: r.matchKind, value: r.matchValue.lowercased(), category: r.categoryID), default: []].append(r.id) }
        var drop = Set<UUID>()
        for ids in groups.values where ids.count > 1 {
            let phones = ids.filter(phoneIDs.contains)
            guard let keep = (phones.isEmpty ? ids : phones).min(by: { $0.uuidString < $1.uuidString }) else { continue }
            drop.formUnion(ids.filter { $0 != keep })
        }
        return drop
    }
}
