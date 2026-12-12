import MoneyCore
import SwiftUI

// What Settings › Sync shows about the group, on both devices (design §11): the devices, the way to add one or leave,
// the banners that need an action, and the prompts bound to the controller (Add?, remove, the old iCloud copy). Views
// read the controller and change sync only through its actions: showJoinCode, scanned, answerAdd, removeDevice, leave,
// deleteOldCopy, keepOldCopy.

extension DeviceSyncController {
    /// This device's ID in its group, from the keyring as last read.
    var thisDeviceID: SyncDeviceID? { keyring?.identity.deviceID }

    /// "Add a device…" is offered: sync is on, this device may lead (the main, or an iPhone with no group yet) and the
    /// group isn't full. A full group still lets the person remove an entry (a member's detail), so the list stays.
    var mayAddDevice: Bool {
        guard isOn, groupStatus == .alone || groupStatus == .joined, core.mayLead(keyring) else { return false }
        return keyring?.group?.mayAddDevice ?? true
    }

    /// "Restore with recovery key" is offered: sync is off (a device that can hold bank links makes its group as soon as
    /// iCloud is on), nothing is linked here, there's no group, and the keyring has been read (not before the first
    /// unlock).
    var canOfferRestore: Bool { mode == .off && canRestore && core.keyringIsRead }

    /// What Settings › Sync shows under the mode choices, the same on either device.
    func settingsRows(isDemo: Bool) -> DeviceSyncSettingsRows {
        DeviceSyncSettingsRows(isDemo: isDemo, isOn: isOn, problem: problem, cleanupLine: iCloudCleanupLine,
                               canUndoFirstSync: canUndoFirstSync)
    }
}

extension View {
    /// Primary or ghost pill on the iPhone; the Mac's own buttons stay as they are.
    @ViewBuilder fileprivate func syncAction(primary: Bool = false) -> some View {
        #if os(iOS)
        if primary { buttonStyle(.pill) } else { buttonStyle(.pillGhost) }
        #else
        self
        #endif
    }

    /// "Add '<name>'?" with Add and Cancel, wherever the main is showing (a scanner, a code, or Settings), bound to
    /// `pendingAdd`. `active` is false where another screen over this one shows it.
    func deviceSyncAddPrompt(active: Bool = true) -> some View {
        modifier(DeviceSyncAddPrompt(active: active))
    }

    /// The old iCloud copy: "Delete it now?" after a restore, or "Delete it?" for one this device can't read.
    func deviceSyncOldCopyPrompt(active: Bool = true) -> some View {
        modifier(DeviceSyncOldCopyPrompt(active: active))
    }
}

private struct DeviceSyncAddPrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    let active: Bool

    func body(content: Content) -> some View {
        let sync = app.deviceSync
        content.alert(sync.pendingAdd.map { DeviceSyncWording.Keys.addPrompt(name: $0.name) } ?? "",
                      isPresented: Binding(get: { active && sync.pendingAdd != nil }, set: { _ in })) {
            Button("Add") { sync.answerAdd(true) }
                .accessibilityIdentifier(DeviceSyncID.addConfirm)
            Button("Cancel", role: .cancel) { sync.answerAdd(false) }
        }
    }
}

private struct DeviceSyncOldCopyPrompt: ViewModifier {
    @Environment(AppModel.self) private var app
    let active: Bool

    func body(content: Content) -> some View {
        let sync = app.deviceSync
        let title: String = switch sync.oldCopyPrompt {
        case .afterRestore?: DeviceSyncWording.Keys.oldCopyStillThere
        case .unreadable?: DeviceSyncWording.Keys.unreadableOldCopy
        case nil: ""
        }
        content.alert(title, isPresented: Binding(get: { active && sync.oldCopyPrompt != nil }, set: { _ in })) {
            Button("Delete", role: .destructive) { Task { await sync.deleteOldCopy() } }
            Button("Keep", role: .cancel) { sync.keepOldCopy() }
        }
    }
}

/// Devices, then what the person can do about them: add one, remove one, or leave. The status line
/// (`DeviceSyncStatusLine`) carries the controller's problem line under it, so the banners' sentences show there.
struct DeviceSyncDevices: View {
    @Environment(AppModel.self) private var app
    /// "Add a device…" / "Pair iPhone": the iPhone opens its scanner, the Mac shows a code.
    let addDevice: () -> Void
    /// "Leave sync…" on a member: the caller asks first.
    let leaveSync: () -> Void
    @State private var detail: MemberRef?

    private struct MemberRef: Identifiable { let id: SyncDeviceID }

    var body: some View {
        let sync = app.deviceSync
        VStack(alignment: .leading, spacing: 10) {
            switch sync.groupStatus {
            case .off:
                EmptyView()
            case .unavailable:
                Text(DeviceSyncController.filesUnavailableMessage)
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            case .alone, .joined:
                devices(sync)
                if sync.groupStatus == .joined, !sync.isMain {
                    Text(DeviceSyncWording.Keys.addOrRemoveOnMain(device: sync.mainDevice))
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
                if sync.mayAddDevice {
                    Button("Add a device\u{2026}", action: addDevice)
                        .syncAction(primary: sync.groupStatus == .alone)
                        .accessibilityIdentifier(DeviceSyncID.pair)
                }
                if !sync.isMain {
                    Button("Leave sync\u{2026}", action: leaveSync)
                        .syncAction()
                        .accessibilityIdentifier(DeviceSyncID.unpair)
                }
            case .setUpAgain:
                // The problem line says to turn sync off and on: nothing to pair until then.
                EmptyView()
            case .waitingToJoin:
                Button("Pair \(sync.otherDevice)\u{2026}", action: addDevice)
                    .syncAction(primary: true)
                    .accessibilityIdentifier(DeviceSyncID.pair)
            case .removed, .closed:
                Button("Leave") { Task { await sync.leave() } }
                    .syncAction(primary: true)
                    .accessibilityIdentifier(DeviceSyncID.unpair)
            }
        }
        .sheet(item: $detail) { ref in
            if let member = sync.members.first(where: { $0.deviceID == ref.id }) {
                DeviceSyncMemberDetail(member: member)
            }
        }
    }

    @ViewBuilder private func devices(_ sync: DeviceSyncController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Devices").font(Typography.sub.weight(.semibold)).foregroundStyle(Theme.muted)
            if sync.members.isEmpty {
                // No group yet: the iPhone will lead it, so it's the main.
                if sync.mayAddDevice { Text("This \(Device.model) \u{00B7} main").font(Typography.body).foregroundStyle(Theme.ink) }
            }
            ForEach(sync.members, id: \.deviceID) { member in
                let line = Self.line(for: member, in: sync)
                // The main removes another device; it can always do so, "Add a device…" hidden or not.
                if sync.isMain, member.deviceID != sync.thisDeviceID {
                    Button { detail = MemberRef(id: member.deviceID) } label: {
                        HStack {
                            Text(line).font(Typography.body).foregroundStyle(Theme.ink)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(line).font(Typography.body).foregroundStyle(Theme.ink)
                }
            }
        }
    }

    /// "This iPhone · main", "Jordan's iPhone · main", "This Mac" or "Jordan's MacBook Pro · added Dec 10".
    static func line(for member: SyncMember, in sync: DeviceSyncController) -> String {
        let isThis = member.deviceID == sync.thisDeviceID
        let name = isThis ? "This \(Device.model)" : member.name
        if member.deviceID == sync.keyring?.group?.mainID { return "\(name) \u{00B7} main" }
        if isThis { return name }
        return "\(name) \u{00B7} added \(member.joinedAt.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

/// A device in the group: when it was added, and Remove (on the main), which asks first.
private struct DeviceSyncMemberDetail: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let member: SyncMember
    @State private var confirmRemove = false

    var body: some View {
        let sync = app.deviceSync
        VStack(alignment: .leading, spacing: 14) {
            Text(member.name).font(Typography.cardTitle).foregroundStyle(Theme.ink)
            Text("\(member.role == .phone ? "iPhone" : "Mac") \u{00B7} added \(member.joinedAt.formatted(.dateTime.month(.abbreviated).day()))")
                .font(Typography.sub).foregroundStyle(Theme.muted)
            if sync.isMain {
                Button("Remove", role: .destructive) { confirmRemove = true }
                    .syncAction()
                    .accessibilityIdentifier(DeviceSyncID.removeDevice)
            } else {
                Text(DeviceSyncWording.Keys.addOrRemoveOnMain(device: sync.mainDevice))
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macSheet(width: 380, height: 220)
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
        .alert(DeviceSyncWording.Keys.removePrompt(name: member.name), isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                Task {
                    await sync.removeDevice(member.deviceID)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// The code a device without a camera (the Mac) shows for the iPhone to scan, with its countdown. Says what happens
/// next at each point: "Works once", waiting for the main to confirm, joined, or why the code went and a new one.
/// Closing it is the caller's.
struct DeviceSyncJoinCode: View {
    @Environment(AppModel.self) private var app
    /// This device just joined (`lastJoinedAt` moved): "Joined. Syncing…".
    let joined: Bool
    let showNew: () -> Void

    var body: some View {
        let sync = app.deviceSync
        VStack(spacing: 16) {
            Text(DeviceSyncWording.Keys.scanThis(onYour: sync.otherDevice))
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if joined {
                Text(DeviceSyncWording.Keys.joined).foregroundStyle(Theme.muted)
                    .frame(minHeight: 240)
            } else if let code = sync.joinCode {
                if let image = DeviceSyncQRCode.image(for: code.text) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .accessibilityElement()
                        .accessibilityLabel("Pairing code")
                        .accessibilityIdentifier(DeviceSyncID.qrCode)
                } else {
                    Text(DeviceSyncWording.Keys.codeNotShown).foregroundStyle(Theme.rust)
                }
                Text(DeviceSyncWording.Keys.worksOnce(secondsLeft: code.secondsLeft))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
            } else if sync.joinWaiting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(DeviceSyncWording.Keys.waiting(for: sync.otherDevice)).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 240)
            } else {
                // The code ran out, didn't go through, or was spent: Cancel on "Add?" leaves no line, so no "expired".
                VStack(spacing: 10) {
                    if let problem = sync.joinProblem {
                        Text(problem).foregroundStyle(Theme.rust).multilineTextAlignment(.center)
                    }
                    Button("Show a new code", action: showNew)
                        .syncAction(primary: true)
                        .accessibilityIdentifier(DeviceSyncID.pair)
                }
                .frame(minHeight: 240)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(DeviceSyncID.joinCode)
    }
}
