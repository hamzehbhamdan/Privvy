import MoneyCore
import SwiftUI

/// Pages grouped the way money questions come up: today, where it went, the plan, what you own.
struct MacSidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(MacRouter.self) private var router

    var body: some View {
        List(selection: Binding(get: { router.section }, set: { if let s = $0 { router.section = s } })) {
            row(.home)
            Section("Spending") {
                row(.overview)
                row(.transactions)
                row(.recurring)
                row(.reports)
                row(.rules, badge: app.aiReview.count)
            }
            Section("Plan") {
                row(.budget)
            }
            Section("Wealth") {
                row(.investments)
                row(.accounts, badge: app.ledger.items.filter { $0.status != .ok }.count)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            Wordmark(size: 15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.top, 2).padding(.bottom, 10)
                .accessibilityHidden(true)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { status }
    }

    private func row(_ s: MacSection, badge: Int = 0) -> some View {
        Label(s.title, systemImage: s.icon)
            .badge(badge)
            .tag(s)
    }

    /// When the numbers were last brought up to date, and whether this is the demo.
    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            if app.isDemo {
                HStack(spacing: 6) {
                    Circle().fill(Theme.amber).frame(width: 6, height: 6)
                    Text("Demo data").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.amber)
                }
            }
            HStack(spacing: 6) {
                if app.isSyncing {
                    ProgressView().controlSize(.mini)
                    Text("Syncing…")
                } else if app.hasLinkedItems {
                    Text("Updated \(Fmt.ago(app.lastSyncAt))")
                } else if app.hasItems {
                    Text("From imported statements")
                } else {
                    Text("No accounts yet")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}
