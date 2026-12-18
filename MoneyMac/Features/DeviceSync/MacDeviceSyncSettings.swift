import AppKit
import MoneyCore
import SwiftUI

/// Finances › Settings › Sync: the iPhone's Sync with Mac card, for the Mac. The iPhone links and refreshes the banks;
/// this Mac gets them from it, by iCloud or Nearby. Joining shows a code for the iPhone to scan, in either mode.
struct MacDeviceSyncSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmOff = false
    @State private var confirmUndo = false
    @State private var showingCode = false
    @State private var error: String?
    /// The pane's height: the Settings window fits it, so the pairing sheet is never made taller than this.
    @State private var paneHeight: CGFloat = MacPairingCodeSheet.idealHeight
    /// This Mac's own "Sync Ask conversations": never synced.
    @AppStorage(AskChatStore.syncKey) private var syncAsk = true

    var body: some View {
        let sync = app.deviceSync
        let rows = sync.settingsRows(isDemo: app.isDemo)
        Form {
            Section {
                ForEach(DeviceSyncChoice.all(recoveryOn: sync.isRecoveryOn)) { choice in
                    DeviceSyncModeRow(choice: choice, selected: sync.mode == choice.mode,
                                      note: DeviceSyncChoice.note(for: choice.mode, sync: sync)) {
                        choose(choice.mode)
                    } extra: {
                        EmptyView()
                    }
                }
            } header: {
                Text("Sync with iPhone")
            } footer: {
                // This Mac can't tell whether the iPhone's recovery key is on (with sync off it has no group), so the line
                // says when the sign-ins go to iCloud.
                Text("Your iPhone links and refreshes your banks, and this Mac gets them from it. Categories, notes, rules and budgets you change on either one reach the other. " + DeviceSyncWording.Keys.signInsOnIPhone)
                    .settingsFooter()
            }
            .disabled(app.isDemo)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(DeviceSyncID.mode)

            if !rows.isEmpty || error != nil || AppProfile.isSyncTest {
                Section {
                    switch rows.status {
                    case .demo:
                        Text(DeviceSyncWording.pausedForDemo).foregroundStyle(Theme.muted)
                    case .on:
                        DeviceSyncStatusLine()
                    case .problem(let problem):
                        Text(problem).foregroundStyle(Theme.rust)
                            .accessibilityIdentifier(DeviceSyncID.status)
                    case nil:
                        EmptyView()
                    }
                    if let line = rows.cleanupLine {
                        Text(line).foregroundStyle(Theme.rust)
                    }
                    if let error {
                        Text(error).foregroundStyle(Theme.rust)
                    }
                    if rows.offersUndo {
                        LabeledContent {
                            Button("Undo First Sync") { confirmUndo = true }
                                .accessibilityIdentifier(DeviceSyncID.undoFirstSync)
                        } label: {
                            Text("First sync")
                            Text("Put back what this Mac had before it, for 7 days.")
                        }
                    }
                    DeviceSyncTestProfileBanner()
                }
            }

            if rows.showsDevices {
                // Join works in either mode: the devices, "Pair iPhone…", Leave sync….
                Section {
                    DeviceSyncDevices(addDevice: { showCode(sync) }, leaveSync: { confirmOff = true })
                } footer: {
                    Text(DeviceSyncWording.Keys.encryptedNote(recoveryOn: sync.isRecoveryOn)).settingsFooter()
                }
            }

            if sync.isOn {
                Section {
                    Toggle(AskConversationsNote.syncTitle, isOn: Binding(get: { syncAsk }, set: { AskChatStore.setSync($0) }))
                        .accessibilityIdentifier(DeviceSyncID.askSync)
                } footer: {
                    Text(AskConversationsNote.syncNote(other: sync.otherDevice)).settingsFooter()
                }
                .disabled(app.isDemo)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paneHeight = $0 }
        .overlay(alignment: .top) { MacToast() }
        .task { await sync.checkICloud() }
        .onChange(of: sync.mode) { error = nil }
        .confirmationDialog("Turn off sync?", isPresented: $confirmOff) {
            offChoices(sync)
        } message: {
            Text(DeviceSyncWording.macOffMessage(setUpAgain: sync.groupStatus == .setUpAgain))
        }
        // "Add?" shows over whichever is on top: the code sheet has its own.
        .deviceSyncAddPrompt(active: !showingCode)
        .confirmationDialog("Undo the first sync?", isPresented: $confirmUndo) {
            Button("Undo First Sync", role: .destructive) { Task { await sync.undoFirstSync() } }
        } message: {
            Text("Puts back what this Mac had before the first sync and turns sync off. Statements you imported here keep their newest rows.")
        }
        // Never taller than the window it's shown over (508 pt with Nearby chosen and not paired): what doesn't fit
        // scrolls, and the buttons stay pinned below (F3).
        .sheet(isPresented: $showingCode, onDismiss: { sync.endJoin() }) {
            MacPairingCodeSheet(showNew: { Task { await sync.showJoinCode() } })
                .frame(width: 420, height: MacPairingCodeSheet.height(fitting: paneHeight))
        }
    }

    /// Turning sync off (or unpairing) on the Mac asks what happens to the banks that came from the iPhone.
    @ViewBuilder private func offChoices(_ sync: DeviceSyncController) -> some View {
        Button("Keep data on this Mac") { Task { await sync.turnOff(removeSyncedBanks: false) } }
        Button("Remove synced bank data", role: .destructive) { Task { await sync.turnOff(removeSyncedBanks: true) } }
        Button("Cancel", role: .cancel) {}
    }

    private func choose(_ mode: DeviceSyncMode) {
        let sync = app.deviceSync
        guard mode != sync.mode else { return }
        error = nil
        if mode == .off { confirmOff = true } else { Task { await sync.setMode(mode) } }
    }

    private func showCode(_ sync: DeviceSyncController) {
        error = nil
        Task {
            await sync.showJoinCode()
            if sync.joinCode != nil {
                showingCode = true
            } else {
                error = sync.joinProblem
            }
        }
    }
}

/// The join code for the iPhone to scan, with its countdown. Says "Joined. Syncing…" and closes once the iPhone has
/// added this Mac.
///
/// Fits any Settings window: its height is the pane's (`height(fitting:)`), at most `idealHeight`; the title, the
/// instructions, the code and the note scroll in what's left, and the buttons sit below the scroll area, so Done and
/// (Debug) Copy pairing code are always on screen.
private struct MacPairingCodeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Shows a new code in place of one that ran out, was cancelled or didn't go through.
    let showNew: () -> Void
    @State private var joined = false
    #if DEBUG
    @State private var copied = false
    #endif

    /// Tall enough for everything without scrolling.
    static let idealHeight: CGFloat = 560
    /// The least it's ever made: the buttons and a little of the code.
    static let leastHeight: CGFloat = 200

    /// The sheet's height over a pane `pane` points tall: as tall as needed, never taller than the pane.
    static func height(fitting pane: CGFloat) -> CGFloat {
        max(leastHeight, min(idealHeight, pane))
    }

    var body: some View {
        let sync = app.deviceSync
        VStack(spacing: 0) {
            ScrollView {
                details
                    .padding(24)
                    .frame(maxWidth: .infinity)
            }
            Divider()
            buttons
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .onChange(of: sync.lastJoinedAt) { _, at in
            guard at != nil else { return }
            joined = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                dismiss()
            }
        }
        .onChange(of: sync.isOn) { _, on in if !on { dismiss() } }
        // "Add?" over this sheet: the main may be this Mac's own, so it's answered here.
        .deviceSyncAddPrompt()
    }

    private var details: some View {
        VStack(spacing: 16) {
            Text("Pair iPhone").font(.system(size: 17, weight: .semibold))
            DeviceSyncJoinCode(joined: joined, showNew: showNew)
            Text(DeviceSyncWording.Keys.keepOpenWhileJoining)
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        HStack {
            #if DEBUG
            // Debug only: the code as text, for the Simulator (no camera).
            // On this Mac's pasteboard only: never handed to other devices through Universal Clipboard.
            Button(copied ? "Copied" : "Copy pairing code") {
                guard let joinCode = app.deviceSync.joinCode else { return }
                NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
                NSPasteboard.general.setString(joinCode.text, forType: .string)
                copied = true
            }
            .disabled(app.deviceSync.joinCode == nil)
            .accessibilityIdentifier(DeviceSyncID.copyCode)
            #endif
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}
