import SwiftUI
import PasswardsCore

enum DeveloperPage: Hashable {
    case home, sshAgent, commandLine, activity

    var title: String {
        switch self {
        case .home: "Developer"
        case .sshAgent: "SSH Agent"
        case .commandLine: "Command Line"
        case .activity: "Activity"
        }
    }
}

/// The sidebar's Developer page: a landing page of cards, each opening its own page.
struct DeveloperView: View {
    let appState: AppState
    @Environment(\.interface) private var interface
    private var page: DeveloperPage {
        get { appState.vaultStore?.developerPage ?? .home }
        nonmutating set { appState.vaultStore?.developerPage = newValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: interface(18)) {
                if page != .home { breadcrumb }
                switch page {
                case .home: DeveloperHome(appState: appState) { page = $0 }
                case .sshAgent: SSHAgentPage(appState: appState)
                case .commandLine: CommandLinePage(appState: appState)
                case .activity:
                    DeveloperPageHeader(symbol: "clock.fill", title: "Activity",
                                        subtitle: "Which programs used your keys and items.") {}
                    ActivityList(appState: appState)
                }
            }
            .padding(.horizontal, interface(28))
            .padding(.vertical, interface(24))
            .frame(maxWidth: interface(860))
            .frame(maxWidth: .infinity)
        }
        .id(page) // each page starts at the top
        .background(Theme.detailBackground)
    }

    private var breadcrumb: some View {
        HStack(spacing: interface(7)) {
            Button("Developer") { page = .home }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.link)
                .keyboardShortcut(.cancelAction)
                .help("Back to Developer (esc)")
            Image(systemName: "chevron.right")
                .font(interface.font(9, .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(page.title).foregroundStyle(.secondary)
        }
        .font(interface.font(13))
    }
}

private struct DeveloperHome: View {
    let appState: AppState
    let open: (DeveloperPage) -> Void
    @Environment(\.interface) private var interface

    private var keyCount: Int {
        (appState.vaultStore?.summaries ?? []).count {
            $0.overview.category == .sshKey && $0.trashedAt == nil && !$0.overview.isArchived
        }
    }

    var body: some View {
        let sshStatus = appState.sshAgent?.status ?? .off
        let commandLineStatus = appState.cliControl?.status ?? .off
        let entries = DeveloperActivityStore.shared.entries

        DeveloperPageHeader(symbol: "chevron.left.forwardslash.chevron.right", title: "Developer",
                            subtitle: "Use the keys and secrets in your vault from Terminal, Git, and scripts.") {}
        LazyVGrid(columns: [GridItem(.adaptive(minimum: interface(300)), spacing: interface(14), alignment: .top)], spacing: interface(14)) {
            DeveloperCard(symbol: "key.horizontal.fill", title: "SSH Agent",
                          text: "Sign in to servers and push to Git without keeping private keys on disk. You approve each use with Touch ID.",
                          status: sshStatus,
                          detail: sshStatus == .off ? nil : keyCount == 1 ? "1 key" : "\(keyCount) keys",
                          link: sshStatus == .off ? "Set up the SSH agent" : "Manage the SSH agent") { open(.sshAgent) }
            DeveloperCard(symbol: "terminal.fill", title: "Command Line",
                          text: "Read passwords, one-time passwords, and any other field from Terminal, or point a script at them instead of writing them into it.",
                          status: commandLineStatus,
                          link: commandLineStatus == .off ? "Set up the command line" : "See how to use it") { open(.commandLine) }
            DeveloperCard(symbol: "clock.fill", title: "Activity",
                          text: "See which programs used your SSH keys or read your items, and what you answered.",
                          detail: entries.isEmpty ? nil : entries.count == 1 ? "1 request" : "\(entries.count) requests",
                          link: "View activity") { open(.activity) }
        }
        .task { await DeveloperActivityStore.shared.load(appState.core) }
    }
}

struct DeveloperCard: View {
    let symbol: String
    let title: String
    let text: String
    var status: ServiceStatus?
    var detail: String?
    let link: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.interface) private var interface

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: interface(11)) {
                    DeveloperIcon(symbol: symbol)
                    Text(title).font(interface.font(15, .bold))
                    Spacer()
                    if let status { StatusPill(status: status) }
                }
                Text(text)
                    .font(interface.font(13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(interface(2))
                    .multilineTextAlignment(.leading)
                    .padding(.top, interface(12))
                Spacer(minLength: interface(16))
                Theme.fieldCardBorder.frame(height: 1)
                HStack(spacing: interface(5)) {
                    Text(link).underline()
                    Image(systemName: "arrow.right").font(interface.font(11, .semibold))
                    Spacer()
                    if let detail { Text(detail).foregroundStyle(Color.secondary) }
                }
                .font(interface.font(13))
                .foregroundStyle(Theme.link)
                .padding(.top, interface(12))
            }
            .padding(interface(16))
            .frame(maxWidth: .infinity, minHeight: interface(184), alignment: .topLeading)
            .background { if hovering { RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)) } }
            .developerCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint(link)
    }
}
