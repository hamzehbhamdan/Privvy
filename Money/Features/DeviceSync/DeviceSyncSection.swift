import MoneyCore
import SwiftUI

// Settings › Sync on both devices. Views read the controller's state and change sync only through its actions:
// setMode, turnOff, scanned, showJoinCode, answerAdd, removeDevice, leave, unpair, syncNow, undoFirstSync (and
// checkICloud, dismissFirstSyncMessage).

/// Stable names for the sync controls, for UI checks.
enum DeviceSyncID {
    static let mode = "deviceSync.mode"
    static func mode(_ m: DeviceSyncMode) -> String { "deviceSync.mode.\(m.rawValue)" }
    static let status = "deviceSync.status"
    static let syncNow = "deviceSync.syncNow"
    static let pair = "deviceSync.pair"
    static let unpair = "deviceSync.unpair"
    static let undoFirstSync = "deviceSync.undoFirstSync"
    static let qrCode = "deviceSync.qrCode"
    static let copyCode = "deviceSync.copyCode"
    static let pasteField = "deviceSync.pasteCode.field"
    static let pasteButton = "deviceSync.pasteCode.paste"
    static let pastePair = "deviceSync.pasteCode.pair"
    static let testProfile = "deviceSync.testProfile"
}

/// The three ways to sync, in Settings' words.
struct DeviceSyncChoice: Identifiable {
    let mode: DeviceSyncMode
    var id: DeviceSyncMode { mode }

    static let all = DeviceSyncMode.allCases.map(DeviceSyncChoice.init)

    var title: String { mode.title }

    var detail: String? {
        switch mode {
        case .off: nil
        case .iCloud: "Works anywhere. End-to-end encrypted only with Advanced Data Protection on."
        case .nearby: "Directly between your iPhone and Mac. Nothing leaves them."
        }
    }

    /// Why it can't be chosen right now, if it can't.
    @MainActor static func note(for mode: DeviceSyncMode, sync: DeviceSyncController) -> String? {
        guard mode == .iCloud, sync.iCloudAvailable == false else { return nil }
        #if DEBUG
        if AppProfile.isSyncTest { return "Not in the sync test profile." }
        #endif
        return "Sign in to iCloud to use this."
    }
}

/// One way to sync, as a radio row, with what belongs under it (the pairing, under Nearby).
struct DeviceSyncModeRow<Extra: View>: View {
    let choice: DeviceSyncChoice
    let selected: Bool
    var note: String?
    let action: () -> Void
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Theme.accent : Theme.faint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.title).font(Typography.body).foregroundStyle(Theme.ink)
                        if let detail = choice.detail {
                            Text(detail).font(Typography.tiny).foregroundStyle(Theme.muted)
                        }
                        if let note {
                            Text(note).font(Typography.tiny).foregroundStyle(Theme.rust)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(note != nil && !selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(DeviceSyncID.mode(choice.mode))
            extra().padding(.leading, 27)
        }
    }
}

/// "Synced 2 minutes ago · Sync now", or what's wrong. Moves on by itself as time passes.
struct DeviceSyncStatusLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let sync = app.deviceSync
        // Nearby without a pairing has nothing to reach yet.
        let canSyncNow = !sync.isSyncing && !(sync.mode == .nearby && !sync.isPaired)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group {
                    if sync.isSyncing {
                        Text("Syncing\u{2026}").foregroundStyle(Theme.muted)
                    } else if let problem = sync.problem {
                        Text(problem).foregroundStyle(Theme.rust)
                    } else if sync.mode == .nearby && !sync.isPaired {
                        Text("Pair with your \(sync.otherDevice) to start syncing.").foregroundStyle(Theme.muted)
                    } else {
                        Text(DeviceSyncWording.lastSynced(sync.lastSyncedAt, now: context.date)).foregroundStyle(Theme.muted)
                    }
                }
                .font(Typography.sub)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(DeviceSyncID.status)
                if canSyncNow {
                    Text("\u{00B7}").font(Typography.sub).foregroundStyle(Theme.faint)
                    Button("Sync now") { Task { await sync.syncNow() } }
                        .font(Typography.sub.weight(.medium))
                        .buttonStyle(.borderless)
                        .tint(Theme.accent)
                        .accessibilityIdentifier(DeviceSyncID.syncNow)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// Debug: says the app runs in the sync test profile (`-syncTestStore`), so its made-up data is never taken for the
/// person's own. Nothing in release builds or the real profile.
struct DeviceSyncTestProfileBanner: View {
    var body: some View {
        if AppProfile.isSyncTest {
            Label("Sync test profile \u{00B7} made-up data", systemImage: "testtube.2")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.amber)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Theme.amberSoft, in: .capsule)
                .accessibilityIdentifier(DeviceSyncID.testProfile)
        }
    }
}

extension View {
    /// What the first sync did ("Your iPhone's version replaced …"), shown once as the app's toast, then dismissed.
    func deviceSyncFirstSyncToast() -> some View {
        modifier(DeviceSyncFirstSyncToast())
    }
}

private struct DeviceSyncFirstSyncToast: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: [app.deviceSync.firstSyncMessage ?? "", "\(phase)"]) {
            // Only where it can be seen: it's shown once.
            guard phase == .active, let message = app.deviceSync.firstSyncMessage else { return }
            app.show(message)
            app.deviceSync.dismissFirstSyncMessage()
        }
    }
}

#if os(iOS)
/// Settings › Sync with Mac (the spec's "What the person sees"): Off, iCloud or Nearby, the pairing, the status line,
/// and Undo first sync while it's offered.
struct DeviceSyncSection: View {
    @Environment(AppModel.self) private var app
    @State private var scanning = false
    @State private var confirmUnpair = false
    @State private var confirmUndo = false

    static let info = "Your iPhone links and refreshes your banks, and your Mac gets them from it. Categories, notes, rules and budgets you change on either one reach the other. Bank sign-ins and Plaid keys never leave this phone.\n\nNearby needs Finances open on your Mac, on the same Wi-Fi or close by. iCloud works anywhere. It's end-to-end encrypted only with Advanced Data Protection on."

    var body: some View {
        let sync = app.deviceSync
        Card("Sync with Mac", info: Self.info) {
            // "On" only once there's a Mac to sync with: Nearby without a pairing says "Not paired".
            if let pill = DeviceSyncWording.headerPill(mode: sync.mode, isPaired: sync.isPaired) {
                StatusTag(text: pill, tone: pill == "On" ? .good : .neutral)
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(DeviceSyncChoice.all) { choice in
                        DeviceSyncModeRow(choice: choice, selected: sync.mode == choice.mode,
                                          note: DeviceSyncChoice.note(for: choice.mode, sync: sync)) {
                            guard choice.mode != sync.mode else { return }
                            Task { await sync.setMode(choice.mode) }
                        } extra: {
                            if choice.mode == .nearby && sync.mode == .nearby { pairing(sync) }
                        }
                    }
                }
                .disabled(app.isDemo)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(DeviceSyncID.mode)
                if app.isDemo {
                    Text("Sync pauses during the demo and picks up when it ends.")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                } else if sync.isOn {
                    DeviceSyncStatusLine()
                }
                if let line = sync.iCloudCleanupLine, !app.isDemo {
                    Text(line).font(Typography.tiny).foregroundStyle(Theme.rust)
                }
                if sync.canUndoFirstSync && !app.isDemo {
                    Button("Undo first sync") { confirmUndo = true }
                        .buttonStyle(.pillGhost)
                        .accessibilityIdentifier(DeviceSyncID.undoFirstSync)
                }
                DeviceSyncTestProfileBanner()
            }
        }
        .task { await sync.checkICloud() }
        .sheet(isPresented: $scanning) { DeviceSyncScanner() }
        .confirmationDialog("Unpair your Mac?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { Task { await sync.unpair() } }
        } message: {
            Text("Sync turns off. Each device keeps what it has.")
        }
        .confirmationDialog("Undo the first sync?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo first sync", role: .destructive) { Task { await sync.undoFirstSync() } }
        } message: {
            Text("Puts back what this iPhone had before the first sync and turns sync off. Your own banks keep their newest transactions.")
        }
    }

    /// Under Nearby: who it's paired with, or the way to pair.
    @ViewBuilder private func pairing(_ sync: DeviceSyncController) -> some View {
        if sync.isPaired {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Paired with \(sync.peerName ?? sync.otherDevice)")
                        .font(Typography.sub).foregroundStyle(Theme.ink)
                    Text("\u{00B7}").font(Typography.sub).foregroundStyle(Theme.faint)
                    Button("Unpair") { confirmUnpair = true }
                        .font(Typography.sub.weight(.medium)).tint(Theme.accent)
                        .accessibilityIdentifier(DeviceSyncID.unpair)
                }
                Button("Pair with a new Mac") { scanning = true }
                    .font(Typography.tiny).tint(Theme.accent)
                    .accessibilityIdentifier(DeviceSyncID.pair)
            }
        } else {
            Button("Pair with Mac") { scanning = true }
                .buttonStyle(.pill)
                .accessibilityIdentifier(DeviceSyncID.pair)
        }
    }
}
#endif
