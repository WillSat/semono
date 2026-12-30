import SwiftUI

struct ToolsView: View {
    private enum Tool: String, CaseIterable {
        case corners = "Screen Corners"
        case storage = "Storage Viewer"

        var icon: String { self == .corners ? "rectangle.roundedbottom" : "rectangle.split.3x3" }
        var tint: Color { self == .corners ? .indigo : .teal }
    }

    @ObservedObject private var locale = LocaleManager.shared
    @StateObject private var storage = StorageModel()
    @State private var selection: Tool? = {
        #if DEBUG
            if CommandLine.arguments.contains("--open-storage") { return .storage }
        #endif
        return .corners
    }()

    var body: some View {
        NavigationSplitView {
            List(Tool.allCases, id: \.self, selection: $selection) { tool in
                SidebarItemLabel(icon: tool.icon, tint: tool.tint, title: locale.localized(tool.rawValue))
                    .tag(tool)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 240)
        } detail: {
            if let tool = selection {
                switch tool {
                case .corners:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            DetailHeading(
                                icon: tool.icon, tint: tool.tint, title: locale.localized(tool.rawValue),
                                subtitle: locale.localized(
                                    "Rounds the bottom two corners of the built-in display, above all windows."))
                            ScreenCornersToolView()
                        }
                        .padding(.horizontal, 28).padding(.vertical, 22)
                        .frame(maxWidth: 900, alignment: .leading)
                    }
                case .storage:
                    StorageToolView(model: storage)
                }
            } else {
                ContentUnavailableView(locale.localized("Tools"), systemImage: "wrench.and.screwdriver")
            }
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(locale.localized("Tools"))
        .frame(minWidth: 860, minHeight: 550)
        .background(WindowRegistration(window: .tools))
        .onDisappear { storage.close() }
    }
}
