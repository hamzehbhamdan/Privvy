import MoneyCore
import SwiftUI

/// Remembers the last result of an expensive calculation in a view's `body`, so it reruns only when its key changes
/// (not on every keystroke, tap or scroll). Keep it in `@State`. It is a class on purpose: filling it while `body`
/// runs doesn't ask SwiftUI to redraw.
final class Memo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    func get(_ key: Key, _ make: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let fresh = make()
        self.key = key
        self.value = fresh
        return fresh
    }
}

/// Tells one set of numbers from the next: `AppModel` bumps `insightsVersion` every time it replaces `Insights`.
struct InsightsStamp: Hashable {
    let version: Int
    let today: DayKey
}

extension AppModel {
    var stamp: InsightsStamp { InsightsStamp(version: insightsVersion, today: insights.today) }
}

/// A memo key for a calculation over the app's numbers: what was asked, and which numbers it was asked of.
struct StampedKey<Input: Equatable>: Equatable {
    let input: Input
    let stamp: InsightsStamp
}
