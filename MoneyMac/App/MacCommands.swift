import MoneyCore
import SwiftUI

/// Menu bar commands. Everything the toolbar and sidebar do has a menu item and a shortcut.
struct MacCommands: Commands {
    let app: AppModel
    let lock: AppLock
    let router: MacRouter

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Statement…") { router.pickingStatement = true }
                .keyboardShortcut("o")
                // The demo never writes to your data, so importing waits until it ends.
                .disabled(lock.isLocked || app.isDemo)
            Button("Export Data\u{2026}") { router.exporting = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(lock.isLocked || app.ledger.accounts.isEmpty)
        }
        CommandGroup(after: .newItem) {
            Button("Sync Now") { Task { await app.refresh() } }
                .keyboardShortcut("r")
                // With device sync on, Sync Now reaches the iPhone, even before its banks have arrived.
                .disabled(lock.isLocked || app.isSyncing || !(app.hasLinkedItems || app.banksLiveOnPhone))
        }
        CommandMenu("Go") {
            ForEach(MacSection.allCases) { s in
                Button(s.menuTitle) { router.section = s }
                    .keyboardShortcut(s.shortcut)
            }
            .disabled(lock.isLocked)
            Divider()
            Button(router.showAsk ? "Hide Ask" : "Ask Finances") { router.showAsk.toggle() }
                .keyboardShortcut("k")
                .disabled(lock.isLocked)
        }
        CommandGroup(after: .appSettings) {
            // Locks the window and ends the command-line tool's unlock. Still there with the window's lock off, while
            // the CLI is unlocked.
            Button("Lock Finances") {
                lock.lockNow()
                CLIAccess.shared.lockNow()
            }
            .keyboardShortcut("l", modifiers: [.command, .control])
            .disabled((lock.isLocked || !lock.isEnabled) && !CLIAccess.shared.isUnlocked)
        }
    }
}

extension MacSection {
    /// Menu names stand alone, without the sidebar's group headings.
    var menuTitle: String {
        switch self {
        case .overview: "Spending"
        default: title
        }
    }
}
