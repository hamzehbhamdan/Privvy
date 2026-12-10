import Foundation

/// What the first sync is summed up in, once, for the person.
public enum DeviceSyncSummary {
    /// "Your iPhone's version replaced 12 changes made on this Mac." (the spec's words), then the banks it added or
    /// removed and any of the other device's changes that couldn't be read. With nothing replaced it starts "Synced
    /// with your iPhone." `otherDevice` and `thisDevice` are "iPhone" or "Mac".
    public static func firstSync(_ r: MergeReport, before: BackupPayload, after: BackupPayload, otherDevice: String,
                                 thisDevice: String) -> String {
        func changes(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }
        func names(_ ids: [String], in p: BackupPayload) -> String {
            let byID = Dictionary(p.items.map { ($0.id, $0.institutionName) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { byID[$0] }.sorted().formatted(.list(type: .and))
        }
        let replaced = r.replacedLocalEdits + r.replacedLocalRows
        var parts = [replaced > 0
            ? "Your \(otherDevice)'s version replaced \(changes(replaced)) made on this \(thisDevice)."
            : "Synced with your \(otherDevice)."]
        if !r.addedBanks.isEmpty { parts.append("Added \(names(r.addedBanks, in: after)).") }
        if !r.removedBanks.isEmpty { parts.append("Removed \(names(r.removedBanks, in: before)).") }
        if r.droppedEdits > 0 {
            parts.append("\(changes(r.droppedEdits)) from your \(otherDevice) couldn't be read and were left out.")
        }
        return parts.joined(separator: " ")
    }
}
