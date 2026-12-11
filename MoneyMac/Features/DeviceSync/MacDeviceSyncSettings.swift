import AppKit
import MoneyCore
import SwiftUI

/// Finances › Settings › Sync: the iPhone's Sync with Mac card, for the Mac. The iPhone links and refreshes the banks;
/// this Mac gets them from it, by iCloud or Nearby. Pairing shows a join code for the iPhone to scan.
struct MacDeviceSyncSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmOff = false
    @State private var confirmUnpair = false
    @State private var confirmNewPhone = false
    @State private var confirmUndo = false
    @State private var showingCode = false
    @State private var error: String?
    /// The pane's height: the Settings window fits it, so the pairing sheet is never made taller than this.
    @State private var paneHeight: CGFloat = MacPairingCodeSheet.idealHeight

    var body: some View {
        let sync = app.deviceSync
        Form {
            Section {
                ForEach(DeviceSyncChoice.all) { choice in
                    DeviceSyncModeRow(choice: choice, selected: sync.mode == choice.mode,
                                      note: DeviceSyncChoice.note(for: choice.mode, sync: sync)) {
                        choose(choice.mode)
                    } extra: {
                        if choice.mode == .nearby && sync.mode == .nearby { pairing(sync) }
                    }
                }
            } header: {
                Text("Sync with iPhone")
            } footer: {
                Text("Your iPhone links and refreshes your banks, and this Mac gets them from it. Categories, notes, rules and budgets you change on either one reach the other. Bank sign-ins and Plaid keys stay on your iPhone.")
                    .settingsFooter()
            }
            .disabled(app.isDemo)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(DeviceSyncID.mode)

            if app.isDemo || sync.isOn || sync.canUndoFirstSync || error != nil || AppProfile.isSyncTest
                || sync.iCloudCleanupLine != nil {
                Section {
                    if app.isDemo {
                        Text("Sync pauses during the demo and picks up when it ends.").foregroundStyle(Theme.muted)
                    } else if sync.isOn {
                        DeviceSyncStatusLine()
                    }
                    if let line = sync.iCloudCleanupLine, !app.isDemo {
                        Text(line).foregroundStyle(Theme.rust)
                    }
                    if let error {
                        Text(error).foregroundStyle(Theme.rust)
                    }
                    if sync.canUndoFirstSync && !app.isDemo {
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
            Text("Your iPhone keeps everything either way.")
        }
        .confirmationDialog("Unpair your iPhone?", isPresented: $confirmUnpair) {
            offChoices(sync)
        } message: {
            Text("Sync turns off. Your iPhone keeps everything either way.")
        }
        .confirmationDialog("Show a new pairing code?", isPresented: $confirmNewPhone) {
            Button("Show Code") { showCode(sync) }
        } message: {
            Text("Pairing with a new iPhone starts sync over. Your data stays.")
        }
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

    /// Under Nearby: who it's paired with, or the way to pair. Once this Mac has synced with an iPhone (by iCloud or
    /// Nearby), a new code asks first: the same iPhone scanning it carries on, a different one starts sync over.
    @ViewBuilder private func pairing(_ sync: DeviceSyncController) -> some View {
        if sync.isPaired, let peer = sync.peerName {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Paired with \(peer)")
                    Text("\u{00B7}").foregroundStyle(Theme.faint)
                    Button("Unpair") { confirmUnpair = true }
                        .buttonStyle(.link)
                        .accessibilityIdentifier(DeviceSyncID.unpair)
                }
                Button("Pair a New iPhone\u{2026}") { newCode(sync) }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                    .accessibilityIdentifier(DeviceSyncID.pair)
            }
        } else if sync.isPaired {
            // Joined, and nothing synced with the iPhone yet.
            HStack(spacing: 8) {
                Text(DeviceSyncWording.Keys.joined).foregroundStyle(Theme.muted)
                Button(sync.hasSyncedBefore ? "Show New Code\u{2026}" : "Show New Code") { newCode(sync) }
                    .accessibilityIdentifier(DeviceSyncID.pair)
            }
        } else {
            // Synced before (an iPhone through iCloud, or one unpaired): asks first.
            Button(sync.hasSyncedBefore ? "Pair iPhone\u{2026}" : "Pair iPhone") { newCode(sync) }
                .accessibilityIdentifier(DeviceSyncID.pair)
        }
    }

    /// A new code, asking first once this Mac has synced with an iPhone.
    private func newCode(_ sync: DeviceSyncController) {
        if sync.hasSyncedBefore { confirmNewPhone = true } else { showCode(sync) }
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

/// The join code for the iPhone to scan, with its countdown. Closes by itself once the iPhone has added this Mac.
///
/// Fits any Settings window: its height is the pane's (`height(fitting:)`), at most `idealHeight`; the title, the
/// instructions, the code and the note scroll in what's left, and the buttons sit below the scroll area, so Done and
/// (Debug) Copy pairing code are always on screen.
private struct MacPairingCodeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Shows a new code in place of one that ran out or didn't go through.
    let showNew: () -> Void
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
        .onChange(of: sync.lastJoinedAt) { _, joined in if joined != nil { dismiss() } }
        .onChange(of: sync.isOn) { _, on in if !on { dismiss() } }
    }

    private var details: some View {
        let sync = app.deviceSync
        return VStack(spacing: 16) {
            Text("Pair iPhone").font(.system(size: 17, weight: .semibold))
            Text("On your iPhone, open Settings in Finances, choose Nearby under Sync with Mac, then tap Pair with Mac. Point it at this code.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let code = sync.joinCode {
                if let image = DeviceSyncQRCode.image(for: code.text) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .accessibilityElement()
                        .accessibilityLabel("Pairing code")
                        .accessibilityIdentifier(DeviceSyncID.qrCode)
                } else {
                    Text("Couldn't show the code. Close this and try again.").foregroundStyle(Theme.rust)
                }
                Text(DeviceSyncWording.Keys.worksOnce(secondsLeft: code.secondsLeft))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
            } else if sync.joinWaiting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(DeviceSyncWording.Keys.waiting(for: "iPhone")).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 240)
            } else {
                VStack(spacing: 10) {
                    Text(sync.joinProblem ?? DeviceSyncWording.Keys.codeExpired).foregroundStyle(Theme.rust)
                        .multilineTextAlignment(.center)
                    Button("Show New Code", action: showNew)
                        .accessibilityIdentifier(DeviceSyncID.pair)
                }
                .frame(minHeight: 240)
            }
            Text("Keep this Mac's Finances open while your iPhone connects. Anyone who scans this code can sync with this Mac, so show it only to your own iPhone.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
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
