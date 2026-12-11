#if os(iOS)
import MoneyCore
import SwiftUI

// Settings › Sync › Recovery key (design §8), and "Restore with recovery key" on a new iPhone.
//
// The recovery key is a secret. It is shown once, on screen only: never copied, saved, logged or put in an
// accessibility label beyond what VoiceOver reads to the person. What the screen holds of it lives in `@State` that is
// cleared when the screen goes away , and the controller's copy is dropped then too
// (`discardPendingRecoveryKey`).

extension DeviceSyncController {
    /// The key made for "Turn on" or "Make a new key" but never confirmed goes: the old state stays as it was.
    func discardPendingRecoveryKey() { pendingRecoveryKey = nil }
}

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
                        Text(sync.isRecoveryOn ? "On" : "Off").font(Typography.body).foregroundStyle(Theme.muted)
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
                    if let progress = sync.restoreProgress {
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
                let key = sync.isRecoveryOn ? try await sync.newRecoveryKey() : try await sync.turnOnRecovery()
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
            await sync.turnOffRecovery()
            working = false
        }
    }

    /// The key leaves the screen and the controller's memory.
    private func clear() {
        shown = nil
        lastGroup = ""
        app.deviceSync.discardPendingRecoveryKey()
    }
}

/// "Restore with recovery key": type the key, and the old group's data and bank links come back on this iPhone.
struct DeviceSyncRestoreView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// What the person typed: cleared as soon as it's handed over, and when the screen goes.
    @State private var typed = ""
    @State private var restored = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let sync = app.deviceSync
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("Recovery key", text: $typed, axis: .vertical)
                        .font(.system(size: 15, design: .monospaced))
                        .autocaps(.characters)
                        .autocorrectionDisabled()
                        .lineLimit(2...5)
                        .padding(10)
                        .background(.white, in: .rect(cornerRadius: 10))
                        .privacySensitive()
                        .disabled(working)
                    Button(DeviceSyncWording.Keys.restoreTitle) { restore(sync) }
                        .buttonStyle(.pill)
                        .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working)
                        .accessibilityIdentifier(DeviceSyncID.restoreRow)
                    if working {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(DeviceSyncWording.Keys.restoring).font(Typography.sub).foregroundStyle(Theme.muted)
                            if let progress = sync.restoreProgress { ProgressView(value: progress) } else { ProgressView() }
                        }
                    }
                    if let error {
                        Text(error).font(Typography.sub).foregroundStyle(Theme.rust)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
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

    /// A key that doesn't match says so; a newer version says to update; anything else is the general line (the
    /// device sentences name the other device, which a restore doesn't have).
    private static func sentence(for error: Error) -> String {
        switch error as? DeviceSyncError {
        case .malformed?, .forged?: DeviceSyncWording.Keys.wrongRecoveryKey
        case .unsupportedVersion?: DeviceSyncController.sentence(for: error, during: .syncing)
        default: DeviceSyncWording.fallback
        }
    }
}
#endif
