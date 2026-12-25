import PasswardsCore
import ServiceManagement
import SwiftUI

/// Whether macOS opens Passwards at login. The user can also change it in System
/// Settings, so ask again whenever the app comes to the front.
@Observable
final class LoginItem {
    enum Status: Equatable { case off, on, needsApproval }

    private(set) var status = Status.off
    private(set) var problem: String?

    func refresh() {
        // The test app must not register itself with macOS; it only remembers the choice.
        if TestMode.isOn { return }
        status = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    func set(_ isOn: Bool) {
        problem = nil
        if TestMode.isOn { return status = isOn ? .on : .off }
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = "macOS didn’t allow the change: \(error.localizedDescription)"
        }
        refresh()
        // Waiting for approval is reported as an error too, but isn't one.
        if status == .needsApproval { problem = nil }
    }
}

struct LoginItemRow: View {
    let status: LoginItem.Status
    let problem: String?
    let set: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsCheckbox("Start Passwards when I log in", isOn: Binding(get: { status != .off }, set: { set($0) }))
            if status == .needsApproval {
                HStack(spacing: 10) {
                    SettingsNote("macOS is waiting for you to allow this under Login Items.")
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(FlatButtonStyle())
                }
                .padding(.leading, 20)
            }
            if let problem { SettingsProblem(problem).padding(.leading, 20) }
        }
    }
}
