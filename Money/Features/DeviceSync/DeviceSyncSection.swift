import MoneyCore
import SwiftUI

// Settings › Sync on both devices. Views read the controller's state and change sync only through its actions:
// setMode, turnOff, scanned, showJoinCode, answerAdd, removeDevice, leave, syncNow, undoFirstSync (and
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
    static let joinCode = "deviceSync.joinCode"
    static let addConfirm = "deviceSync.addConfirm"
    static let removeDevice = "deviceSync.removeDevice"
    static let recoveryRow = "deviceSync.recoveryRow"
    static let restoreRow = "deviceSync.restoreRow"
    static let askSync = "deviceSync.askSync"
}

/// The three ways to sync, in Settings' words.
struct DeviceSyncChoice: Identifiable {
    let mode: DeviceSyncMode
    /// The group's recovery key is on: the iCloud line says it opens the copy too.
    var recoveryOn = false
    var id: DeviceSyncMode { mode }

    static func all(recoveryOn: Bool) -> [DeviceSyncChoice] {
        DeviceSyncMode.allCases.map { DeviceSyncChoice(mode: $0, recoveryOn: recoveryOn) }
    }

    var title: String { mode.title }

    var detail: String? {
        switch mode {
        case .off: nil
        case .iCloud: DeviceSyncWording.Keys.iCloudChoiceDetail(recoveryOn: recoveryOn)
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
/// Settings › Sync with Mac (design §11): Off, iCloud or Nearby, the devices and how to add or remove one, the
/// recovery key, the status line, and Undo first sync while it's offered.
struct DeviceSyncSection: View {
    @Environment(AppModel.self) private var app
    @State private var scanning = false
    @State private var confirmLeave = false
    @State private var confirmUndo = false
    @State private var recovering = false
    @State private var restoring = false
    @State private var confirmOff = false
    /// This iPhone's own "Sync Ask conversations": never synced.
    @AppStorage(AskChatStore.syncKey) private var syncAsk = true

    /// The card's info. With the recovery key on, the bank sign-ins also go to iCloud, sealed to it (design §8).
    static func info(recoveryOn: Bool) -> String {
        "Your iPhone links and refreshes your banks, and your Mac gets them from it. Categories, notes, rules and budgets you change on either one reach the other. "
            + DeviceSyncWording.Keys.signIns(recoveryOn: recoveryOn, this: "phone")
            + "\n\nNearby needs Finances open on your Mac, on the same Wi-Fi or close by. "
            + DeviceSyncWording.Keys.iCloudInfo(recoveryOn: recoveryOn)
    }

    /// What Off does on the main, if there's anything to say (`DeviceSyncWording.Keys.turnOffMainNote`).
    private func offNote(_ sync: DeviceSyncController) -> String? {
        guard sync.isOn, sync.isMain else { return nil }
        return DeviceSyncWording.Keys.turnOffMainNote(otherAdded: sync.members.count > 1, recoveryOn: sync.isRecoveryOn,
                                                      this: Device.model, other: sync.otherDevice)
    }

    var body: some View {
        let sync = app.deviceSync
        let rows = sync.settingsRows(isDemo: app.isDemo)
        Card("Sync with Mac", info: Self.info(recoveryOn: sync.isRecoveryOn)) {
            // "On" only once there's a Mac to sync with: Nearby without a pairing says "Not paired", and a device where
            // sync has to be set up again says so, as the section does.
            if let pill = DeviceSyncWording.headerPill(mode: sync.mode, isPaired: sync.isPaired,
                                                       setUpAgain: sync.groupStatus == .setUpAgain) {
                StatusTag(text: pill, tone: pill == "On" ? .good : .neutral)
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(DeviceSyncChoice.all(recoveryOn: sync.isRecoveryOn)) { choice in
                        DeviceSyncModeRow(choice: choice, selected: sync.mode == choice.mode,
                                          note: DeviceSyncChoice.note(for: choice.mode, sync: sync)) {
                            guard choice.mode != sync.mode else { return }
                            // Off on the main asks first, as the Mac's does: it closes the group.
                            if choice.mode == .off, offNote(sync) != nil {
                                confirmOff = true
                            } else {
                                Task { await sync.setMode(choice.mode) }
                            }
                        } extra: {
                            EmptyView()
                        }
                    }
                }
                .disabled(app.isDemo)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(DeviceSyncID.mode)
                switch rows.status {
                case .demo:
                    Text(DeviceSyncWording.pausedForDemo).font(Typography.tiny).foregroundStyle(Theme.muted)
                case .on:
                    DeviceSyncStatusLine()
                case .problem(let problem):
                    Text(problem).font(Typography.sub).foregroundStyle(Theme.rust)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(DeviceSyncID.status)
                case nil:
                    EmptyView()
                }
                if let line = rows.cleanupLine {
                    Text(line).font(Typography.tiny).foregroundStyle(Theme.rust)
                }
                if rows.showsDevices {
                    // Join works in either mode: the devices, "Add a device…", Leave.
                    DeviceSyncDevices(addDevice: { scanning = true }, leaveSync: { confirmLeave = true })
                    if sync.mode == .iCloud && sync.isMain { recoveryRow(sync) }
                    Text(DeviceSyncWording.Keys.encryptedNote(recoveryOn: sync.isRecoveryOn))
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if sync.isOn {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(AskConversationsNote.syncTitle, isOn: Binding(get: { syncAsk }, set: { AskChatStore.setSync($0) }))
                            .font(Typography.body).tint(Theme.accent)
                            .accessibilityIdentifier(DeviceSyncID.askSync)
                        Text(AskConversationsNote.syncNote(other: sync.otherDevice))
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(app.isDemo)
                }
                if sync.canOfferRestore {
                    Button(DeviceSyncWording.Keys.restoreTitle) { restoring = true }
                        .buttonStyle(.pillGhost)
                        .accessibilityIdentifier(DeviceSyncID.restoreRow)
                }
                if rows.offersUndo {
                    Button("Undo first sync") { confirmUndo = true }
                        .buttonStyle(.pillGhost)
                        .accessibilityIdentifier(DeviceSyncID.undoFirstSync)
                }
                DeviceSyncTestProfileBanner()
            }
        }
        .task {
            sync.readKeyringIfNeeded()
            await sync.checkICloud()
        }
        .sheet(isPresented: $scanning) { DeviceSyncScanner() }
        .sheet(isPresented: $recovering) { DeviceSyncRecoveryView() }
        .sheet(isPresented: $restoring) { DeviceSyncRestoreView() }
        // The scanner shows "Add?" itself while it's up.
        .deviceSyncAddPrompt(active: !scanning)
        .deviceSyncOldCopyPrompt(active: !restoring)
        .confirmationDialog("Leave sync?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { await sync.leave() } }
        }
        .confirmationDialog("Turn off sync?", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("Turn off", role: .destructive) { Task { await sync.setMode(.off) } }
        } message: {
            Text(offNote(sync) ?? "")
        }
        .confirmationDialog("Undo the first sync?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo first sync", role: .destructive) { Task { await sync.undoFirstSync() } }
        } message: {
            Text("Puts back what this iPhone had before the first sync and turns sync off. Your own banks keep their newest transactions.")
        }
    }

    /// "Recovery key  Off ›" (or On), iCloud mode on the main only; after a restore it also offers a new key.
    @ViewBuilder private func recoveryRow(_ sync: DeviceSyncController) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { recovering = true } label: {
                HStack {
                    Text("Recovery key").font(Typography.body).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    Text(DeviceSyncWording.Keys.recoveryState(on: sync.isRecoveryOn, saved: sync.recoverySaved))
                        .font(Typography.body).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(DeviceSyncID.recoveryRow)
            if sync.offerNewRecoveryKey {
                Text(DeviceSyncWording.Keys.newRecoveryKeyOffer)
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
    }
}
#endif
