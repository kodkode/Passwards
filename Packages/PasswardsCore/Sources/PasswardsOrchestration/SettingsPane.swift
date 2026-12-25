/// The pages of the Mac's Settings window. The raw values are stored under
/// "settingsTab", which other views set to open Settings on a page.
public enum SettingsPane: String, CaseIterable, Sendable {
    case account, general, appearance, security, privacy, browser, shortcuts
    case developer, advanced, about

    /// These come after the divider in the list.
    public static let technical: [SettingsPane] = [.developer, .advanced, .about]

    public init(stored: String) {
        self = stored == "ssh agent" ? .developer : SettingsPane(rawValue: stored) ?? .general
    }
}
