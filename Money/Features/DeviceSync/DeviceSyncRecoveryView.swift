#if os(iOS)
import MoneyCore
import SwiftUI

// Settings › Sync › Recovery key (design §8), and "Restore with recovery key" on a new iPhone.
//
// The recovery key is a secret. It is shown once, on screen only: never copied, saved, logged or put in an
// accessibility label beyond what VoiceOver reads to the person. What the screen holds of it lives in `@State` that is
// cleared when the screen goes away, and the coordinator's copy (`pendingRecoveryKey`) is dropped then too.

/// The recovery key's own screen: off, on, the key shown once with its confirmation, "Make a new key" and "Turn off".
struct DeviceSyncRecoveryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The key as shown, until it's confirmed or the screen goes. Never stored anywhere else.
    @State private var shown: String?
    @State private var lastGroup = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let sync = app.deviceSync
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Recovery key").font(Typography.body).foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        Text(DeviceSyncWording.Keys.recoveryState(on: sync.isRecoveryOn, saved: sync.recoverySaved))
                            .font(Typography.body).foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.trailing)
                    }
                    if let key = shown {
                        keyAndConfirmation(key, sync)
                    } else {
                        actions(sync)
                    }
                    if let error {
                        Text(error).font(Typography.sub).foregroundStyle(Theme.rust)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let progress = sync.core.restoreProgress {
                        ProgressView(value: progress)
                    }
                }
                .padding(20)
            }
            .background(Theme.fill)
            .navigationTitle("Recovery key")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .interactiveDismissDisabled(working)
        .onDisappear { clear() }
    }

    /// The key, once, with the warning and the last group to type back.
    @ViewBuilder private func keyAndConfirmation(_ key: String, _ sync: DeviceSyncController) -> some View {
        WarningBox(text: DeviceSyncWording.Keys.recoveryWarning)
        Text(key)
            .font(.system(size: 17, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: .rect(cornerRadius: 12))
            .privacySensitive()
        Text(DeviceSyncWording.Keys.confirmLastGroup)
            .font(Typography.sub).foregroundStyle(Theme.muted)
        TextField("Last group", text: $lastGroup)
            .font(.system(size: 17, design: .monospaced))
            .autocaps(.characters)
            .autocorrectionDisabled()
            .padding(10)
            .background(.white, in: .rect(cornerRadius: 10))
            .privacySensitive()
        HStack(spacing: 10) {
            Button("Confirm") { confirm(sync) }
                .buttonStyle(.pill)
                .disabled(lastGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
            Button("Cancel") { clear() }
                .buttonStyle(.pillGhost)
                .disabled(working)
        }
    }

    @ViewBuilder private func actions(_ sync: DeviceSyncController) -> some View {
        if sync.isRecoveryOn {
            HStack(spacing: 10) {
                Button("Make a new key") { make(sync) }
                    .buttonStyle(.pillGhost)
                Button("Turn off") { turnOff(sync) }
                    .buttonStyle(.pillGhost)
            }
            .disabled(working)
        } else {
            Button("Turn on") { make(sync) }
                .buttonStyle(.pill)
                .disabled(working)
        }
    }

    /// Makes a key and shows it. Nothing changes in sync until the last group is confirmed.
    private func make(_ sync: DeviceSyncController) {
        error = nil
        working = true
        Task {
            defer { working = false }
            do {
                let key = try sync.core.makeRecoveryKey()
                shown = key.displayText
            } catch {
                self.error = DeviceSyncController.sentence(for: error, during: .syncing)
            }
        }
    }

    private func confirm(_ sync: DeviceSyncController) {
        error = nil
        working = true
        let typed = lastGroup
        Task {
            defer { working = false }
            do {
                if try await sync.confirmRecovery(lastGroup: typed) {
                    clear()
                } else {
                    error = DeviceSyncWording.Keys.wrongRecoveryKey
                }
            } catch {
                self.error = DeviceSyncController.sentence(for: error, during: .syncing)
            }
        }
    }

    private func turnOff(_ sync: DeviceSyncController) {
        error = nil
        working = true
        Task {
            await sync.core.turnOffRecovery()
            working = false
        }
    }

    /// The key leaves the screen and the controller's memory.
    private func clear() {
        shown = nil
        lastGroup = ""
        // A key made for "Turn on" or "Make a new key" but never confirmed goes: the old state stays as it was.
        app.deviceSync.core.pendingRecoveryKey = nil
    }
}

/// "Restore with recovery key": type the key, and the old group's data and bank links come back on this iPhone. The
/// import replaces what's here (`StoreActor.importPayload`), so the sheet says so, and asks first when there's data here.
struct DeviceSyncRestoreView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// What the person typed: cleared as soon as it's handed over, and when the screen goes.
    @State private var typed = ""
    @State private var restored = false
    @State private var working = false
    @State private var error: String?
    @State private var confirmReplace = false

    /// Something here the import would replace: a bank, account, transaction, rule, budget, asset or merchant match.
    private var hasData: Bool {
        let l = app.ledger
        return !(l.items.isEmpty && l.accounts.isEmpty && l.transactions.isEmpty && l.rules.isEmpty && l.budgets.isEmpty
                 && l.manualAssets.isEmpty && l.merchantMap.isEmpty)
    }

    var body: some View {
        let sync = app.deviceSync
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(DeviceSyncWording.Keys.restoreReplaces(this: Device.model))
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("Recovery key", text: $typed, axis: .vertical)
                        .font(.system(size: 15, design: .monospaced))
                        .autocaps(.characters)
                        .autocorrectionDisabled()
                        .lineLimit(2...5)
                        .padding(10)
                        .background(.white, in: .rect(cornerRadius: 10))
                        .privacySensitive()
                        .disabled(working)
                    Button(DeviceSyncWording.Keys.restoreTitle) {
                        if hasData { confirmReplace = true } else { restore(sync) }
                    }
                        .buttonStyle(.pill)
                        .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                        .accessibilityIdentifier(DeviceSyncID.restoreRow)
                    if working {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(DeviceSyncWording.Keys.restoring).font(Typography.sub).foregroundStyle(Theme.muted)
                            if let progress = sync.core.restoreProgress { ProgressView(value: progress) } else { ProgressView() }
                        }
                    }
                    if let error {
                        Text(error).font(Typography.sub).foregroundStyle(Theme.rust)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
                .alert(DeviceSyncWording.Keys.replacePrompt(this: Device.model), isPresented: $confirmReplace) {
                    Button("Replace", role: .destructive) { restore(sync) }
                    Button("Cancel", role: .cancel) {}
                }
            }
            .background(Theme.fill)
            .navigationTitle(DeviceSyncWording.Keys.restoreTitle)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
            }
        }
        .interactiveDismissDisabled(working)
        // "Your old synced copy is still in iCloud. Delete it now?" is asked here, over this sheet (the Section can't
        // present over it); the sheet closes once it's answered.
        .deviceSyncOldCopyPrompt()
        .onChange(of: sync.oldCopyPrompt) { _, prompt in if prompt == nil && restored { dismiss() } }
        .onDisappear { typed = "" }
    }

    private func restore(_ sync: DeviceSyncController) {
        error = nil
        working = true
        let text = typed
        typed = ""
        Task {
            defer { working = false }
            do {
                try await sync.restore(withRecoveryKey: text)
                restored = true
                if sync.oldCopyPrompt == nil { dismiss() }
            } catch {
                self.error = Self.sentence(for: error)
                // A key that doesn't match stays to be corrected; it's cleared when the screen goes.
                if case .malformed? = error as? DeviceSyncError { typed = text }
                if case .forged? = error as? DeviceSyncError { typed = text }
            }
        }
    }

    /// Why the restore stopped, in a sentence of its own: a key that doesn't match, no iCloud account, iCloud not
    /// reached, a copy closed or gone, no copy of the old main's data, a restore not offered here any more, a newer
    /// version, a locked iPhone. Anything else is the general line (the device sentences name the other device, which a
    /// restore doesn't have).
    private static func sentence(for error: Error) -> String {
        typealias K = DeviceSyncWording.Keys
        switch error as? DeviceSyncCoordinator.RestoreFailure {
        case .signedOut?: return K.restoreSignIn
        case .noMainCopy?: return K.restoreNoMainCopy(device: Device.model)
        case .partlySaved?: return K.restorePartlySaved(device: Device.model)
        case nil: break
        }
        if error is DeviceSyncController.ControllerError { return DeviceSyncController.sentence(for: error, during: .syncing) }
        switch error as? DeviceSyncError {
        case .malformed?, .forged?: return K.wrongRecoveryKey
        case .groupClosed?: return K.restoreCopyClosed
        case .notInGroup?: return K.restoreUnavailable(this: Device.model)
        case .connectionFailed?, .timedOut?: return K.iCloudUnreachable
        case .unsupportedVersion?, .filesUnavailable?: return DeviceSyncController.sentence(for: error, during: .syncing)
        default: return DeviceSyncWording.fallback
        }
    }
}
#endif
