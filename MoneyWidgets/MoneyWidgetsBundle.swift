import SwiftUI
import WidgetKit

@main
struct MoneyWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SafeToSpendWidget()
        NetWorthWidget()
        AtAGlanceWidget()
    }
}
