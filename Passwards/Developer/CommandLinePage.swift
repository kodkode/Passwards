import SwiftUI
import PasswardsCore

struct CommandLinePage: View {
    enum Tab: String, CaseIterable {
        case start = "Get Started"
        case activity = "Activity"
    }

    let appState: AppState
    @State private var tab = Tab.start
    @Environment(\.interface) private var interface

    private var status: ServiceStatus { appState.cliControl?.status ?? .off }

    var body: some View {
        VStack(alignment: .leading, spacing: interface(18)) {
            DeveloperPageHeader(symbol: "terminal.fill", title: "Command Line",
                                subtitle: "Read passwords and codes from Terminal and from scripts.") {
                StatusPill(status: status)
                Toggle("Command Line", isOn: Binding(
                    get: { DeveloperSettings.shared.commandLineEnabled },
                    set: { appState.cliControl?.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            ServiceProblem(status: status) { appState.cliControl?.startIfEnabled() }
            DeveloperTabs(tabs: Tab.allCases, selection: $tab)
            switch tab {
            case .start: CommandLineSteps(toolPath: Bundle.main.executablePath ?? "")
            case .activity: ActivityList(appState: appState, tool: .commandLine)
            }
        }
    }
}

struct CommandLineSteps: View {
    enum Method: String, CaseIterable {
        case alias = "In Terminal"
        case install = "In Terminal and scripts"
    }

    let toolPath: String
    @State var method = Method.alias
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: interface(12)) {
            SetupStep(number: 1, title: "Turn on command-line access") {
                DeveloperNote("Use the switch at the top of this page. Passwards has to be open and unlocked, and every read asks for Touch ID.")
            }
            SetupStep(number: 2, title: "Set up the passwards command") {
                Picker("Use it", selection: $method) {
                    ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                switch method {
                case .alias:
                    DeveloperNote("Add this line to the file `~/.zshrc`, then open a new Terminal window.")
                    CodeBox(code: ShellText.alias(toolPath: toolPath))
                case .install:
                    DeveloperNote("Run this once in Terminal. It asks for your Mac password. Run it again if you move the app.")
                    CodeBox(code: ShellText.installScript(toolPath: toolPath))
                }
            }
            SetupStep(number: 3, title: "Try it") {
                example("List your items.", "passwards item list")
                example("Read a username and password.", "passwards item get \"GitHub\" --fields username,password")
                example("Get the current one-time password.", "passwards item get \"GitHub\" --otp")
                example("Read one field by its reference, for use in scripts.", "passwards read \"op://Personal/GitHub/password\"")
                example("See everything it can do.", "passwards help")
            }
        }
    }

    @ViewBuilder
    private func example(_ text: LocalizedStringKey, _ code: String) -> some View {
        DeveloperNote(text)
        CodeBox(code: code).padding(.bottom, interface(3))
    }
}
