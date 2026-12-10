// Settings › General: how long the window waits before locking, and the `finances` command-line tool's access, unlock
// time and Ask saving. A change that loosens anything asks for Touch ID first; a stricter one applies at once.
import AppKit
import MoneyCore
import SwiftUI

/// Builds and applies the changes. Each control is bound to the stored setting, so one that's refused shows the old
/// value again.
@MainActor
private struct CLISettingsChanger {
    let access: CLIAccess
    let lock: AppLock
    /// Called when Touch ID refused a change, so the control can be redrawn with the stored value.
    let refused: @MainActor () -> Void

    func binding<Value>(_ value: @escaping (CLISettingsModel) -> Value,
                        _ change: @escaping (Value) -> CLISettingChange) -> Binding<Value> {
        Binding(get: { value(access.settings) }, set: { apply(change($0)) })
    }

    func apply(_ change: CLISettingChange) {
        let current = access.settings
        guard change.applied(to: current) != current else { return }
        if change.isStricter(than: current) {
            access.apply(change)
            return
        }
        let reason = change.reason(from: current)
        Task { @MainActor in
            if await lock.confirmIdentity(reason: reason) { access.apply(change) } else { refused() }
        }
    }
}

/// "Lock after", for the Privacy section, below "Lock with Touch ID".
struct MacLockAfterRow: View {
    @Environment(AppLock.self) private var lock
    @State private var revision = 0

    var body: some View {
        let changer = CLISettingsChanger(access: .shared, lock: lock, refused: { revision += 1 })
        Picker(selection: changer.binding(\.lockAfter, CLISettingChange.lockAfter)) {
            ForEach(AppLockAfter.allCases, id: \.self) { Text($0.label).tag($0) }
        } label: {
            Text("Lock after")
            Text("How long Finances can be in another app before it locks.")
        }
        .id("lockAfter-\(revision)")
    }
}

/// The command-line tool's rows, with the install command in the footer.
struct MacCommandLineSection: View {
    @Environment(AppLock.self) private var lock
    @State private var revision = 0
    @State private var copied = false

    private var access: CLIAccess { .shared }

    /// The bundled tool, run once to put `finances` on the PATH.
    static var installCommand: String {
        "\"\(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/finances").path)\" install"
    }

    var body: some View {
        let changer = CLISettingsChanger(access: access, lock: lock, refused: { revision += 1 })
        Section {
            Picker(selection: changer.binding(\.access, CLISettingChange.access)) {
                ForEach(CLIAccessLevel.selectable, id: \.self) { Text(Self.label($0)).tag($0) }
            } label: {
                Text("Command-line access")
                Text("Lets `finances` in Terminal read your finances after Touch ID. It can't change them.")
            }
            // Each row needs its own identity: rows sharing one `.id` in a Form all draw as the first.
            .id("access-\(revision)")
            // Keeps the unlocked line below current, only while these rows are on screen.
            .task {
                while !Task.isCancelled {
                    access.refresh()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            Picker(selection: changer.binding(\.unlockFor, CLISettingChange.unlockFor)) {
                ForEach(CLIUnlockDuration.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
            } label: {
                Text("CLI unlock lasts")
                Text("Within this time, anything running as you can read your finances through `finances`.")
            }
            .id("unlockFor-\(revision)")
            if access.settings.unlockFor == .off {
                Text("Anything you run can read your finances through the finances command without Touch ID.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            Toggle(isOn: changer.binding(\.saveQuestions, CLISettingChange.saveQuestions)) {
                Text("Save CLI questions to Ask history")
                Text("Questions asked with `finances ask` show in Ask, like your own.")
            }
            .id("saveQuestions-\(revision)")
            if access.isUnlocked && !access.touchIDOff {
                LabeledContent {
                    Button("Lock Now") { access.lockNow() }
                } label: {
                    Text(Self.unlockedLine(until: access.unlockedUntil))
                }
            }
        } header: {
            Text("Command-Line Tool")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("To use `finances` in Terminal, run this once:").settingsFooter()
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: Self.installCommand)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.installCommand, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private static func label(_ level: CLIAccessLevel) -> String { level.title }

    private static func label(_ duration: CLIUnlockDuration) -> String { duration.title }

    /// "CLI unlocked until 9:41 PM", with the day when it isn't today; with Touch ID Off, there's no end.
    private static func unlockedLine(until: ContinuousClock.Instant?) -> String {
        guard let until else { return "CLI open without Touch ID" }
        let end = Date.now.addingTimeInterval(Self.seconds(ContinuousClock.now.duration(to: until)))
        let time = Calendar.current.isDateInToday(end)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(date: .abbreviated, time: .shortened)
        return "CLI unlocked until \(time)"
    }

    private static func seconds(_ d: Duration) -> TimeInterval {
        let (s, atto) = d.components
        return TimeInterval(s) + TimeInterval(atto) / 1e18
    }
}
