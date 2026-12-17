import SwiftUI

struct ToolsView: View {
    @ObservedObject private var locale = LocaleManager.shared

    var body: some View {
        ScrollView {
            ScreenCornersToolView().padding(24)
        }
        .frame(minWidth: 580, minHeight: 400)
        .navigationTitle(locale.localized("Screen Corners"))
        .background(WindowRegistration(window: .tools))
    }
}
