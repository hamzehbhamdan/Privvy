// Ctrl-C in either look, as one rule: it stops what's running; else it closes the settings picker (Inline); else it
// clears a typed line; else, on an empty line, it says `Press Ctrl-C again to quit`, and a second press within 2 s
// quits. Pure: the session passes the clock in.
import Foundation

public struct CLIInterrupt: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case stop, closePicker, clearLine, armed, quit }

    public static let window: Duration = .seconds(2)
    public static let pressAgain = "Press Ctrl-C again to quit"

    /// The first press on an empty line, while it still counts.
    private var armedAt: ContinuousClock.Instant?

    public init() {}

    public mutating func press(busy: Bool, pickerOpen: Bool = false, lineEmpty: Bool,
                               now: ContinuousClock.Instant) -> Outcome {
        if busy || pickerOpen || !lineEmpty {
            armedAt = nil
            return busy ? .stop : pickerOpen ? .closePicker : .clearLine
        }
        if let at = armedAt, now - at < Self.window {
            armedAt = nil
            return .quit
        }
        armedAt = now
        return .armed
    }

    /// Whether the first press still counts at `now`, so the note shows.
    public func isArmed(now: ContinuousClock.Instant) -> Bool {
        guard let at = armedAt else { return false }
        return now - at < Self.window
    }

    /// Something else happened (a request started): the next press starts over.
    public mutating func disarm() {
        armedAt = nil
    }
}
