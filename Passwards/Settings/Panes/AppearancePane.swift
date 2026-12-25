import SwiftUI
import PasswardsOrchestration

struct AppearancePane: View {
    @AppStorage(SettingsKeys.theme) private var theme = "system"
    @AppStorage(SettingsKeys.density) private var density = "comfortable"
    @AppStorage(SettingsKeys.interfaceZoom) private var zoom = 1.0
    @AppStorage(SettingsKeys.sidebarShowsCategories) private var showsCategories = false
    @AppStorage(SettingsKeys.sidebarShowsTags) private var showsTags = true
    @AppStorage(SettingsKeys.sidebarShowsDeveloper) private var showsDeveloper = true

    var body: some View {
        SettingsSection("Theme") {
            HStack(spacing: 16) {
                ThemeTile(title: "Match System", kind: .system, isSelected: theme == "system") { theme = "system" }
                ThemeTile(title: "Light", kind: .light, isSelected: theme == "light") { theme = "light" }
                ThemeTile(title: "Dark", kind: .dark, isSelected: theme == "dark") { theme = "dark" }
            }
        }

        SettingsSection("Size") {
            SettingsPopup("Density", selection: $density, choices: ["comfortable", "compact"]) { $0 == "compact" ? "Compact" : "Comfortable" }
            SettingsPopup("Zoom", selection: $zoom, choices: InterfaceMetrics.zoomSteps) { "\(Int(($0 * 100).rounded()))%" }
            SettingsNote("Compact fits more rows in the sidebar and the item list. ⌘+ and ⌘− change the zoom of the main window at any time.")
        }

        SettingsSection("Sidebar") {
            SettingsCheckbox("Show Categories", isOn: $showsCategories)
            SettingsCheckbox("Show Tags", isOn: $showsTags)
            SettingsCheckbox("Show Developer", isOn: $showsDeveloper)
        }
    }
}

/// A miniature window in the theme's own colors.
private struct ThemeTile: View {
    enum Kind { case system, light, dark }
    let title: String
    let kind: Kind
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                picture
                    .frame(width: 142, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                    .padding(3)
                    .overlay { if isSelected { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.accent, lineWidth: 2.5) } }
                Text(title).font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        switch kind {
        case .light: miniature.environment(\.colorScheme, .light)
        case .dark: miniature.environment(\.colorScheme, .dark)
        case .system:
            miniature.environment(\.colorScheme, .light)
                .overlay {
                    miniature.environment(\.colorScheme, .dark)
                        .mask(alignment: .trailing) { Rectangle().frame(width: 71) }
                }
        }
    }

    private var miniature: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(Theme.sidebarSelection).frame(height: 9)
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.searchFieldBorder).frame(width: 24, height: 4) }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 46)
            .background(Theme.sidebarBackground)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.accent).frame(width: 14, height: 14)
                    Capsule().fill(Theme.searchFieldBorder).frame(width: 42, height: 5)
                }
                RoundedRectangle(cornerRadius: 4).fill(Theme.fieldCard)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.detailBackground)
        }
    }
}
