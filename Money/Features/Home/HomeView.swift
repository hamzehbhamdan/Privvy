import MoneyCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Binding var tab: Tab

    var body: some View {
        Page(title: "HomeView") { Text("Coming soon") }
    }
}
