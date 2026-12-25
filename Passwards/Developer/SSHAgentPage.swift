import AppKit
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct SSHAgentPage: View {
    enum Tab: String, CaseIterable {
        case keys = "Keys"
        case setup = "Set Up"
        case approval = "Approval"
        case bookmarks = "Bookmarks"
        case activity = "Activity"
    }

    let appState: AppState
    @State private var tab = Tab.keys
    /// nil until they have been read.
    @State private var keys: [AgentKey]?
    @Environment(\.interface) private var interface

    private var settings: DeveloperSettings { .shared }
    private var status: ServiceStatus { appState.sshAgent?.status ?? .off }

    var body: some View {
        VStack(alignment: .leading, spacing: interface(18)) {
            DeveloperPageHeader(symbol: "key.horizontal.fill", title: "SSH Agent",
                                subtitle: "Sign in to servers and push to Git with the SSH keys in your vault.") {
                StatusPill(status: status)
                Toggle("SSH Agent", isOn: Binding(
                    get: { settings.sshAgentEnabled },
                    set: { appState.sshAgent?.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            ServiceProblem(status: status) { appState.sshAgent?.startIfEnabled() }
            DeveloperTabs(tabs: Tab.allCases, selection: $tab)
            switch tab {
            case .keys: keyList
            case .setup: SSHSetupSteps(socketPath: SSHAgentController.socketPath())
            case .approval: SSHApprovalOptions(appState: appState)
            case .bookmarks: SSHBookmarks(bookmarks: bookmarks, socketPath: SSHAgentController.socketPath(), open: open, remove: remove)
            case .activity: ActivityList(appState: appState, tool: .ssh)
            }
        }
        .task(id: appState.vaultStore?.summaries) { keys = await appState.sshAgent?.keys() ?? [] }
    }

    // MARK: Keys

    private var keyList: some View {
        VStack(alignment: .leading, spacing: interface(12)) {
            HStack(alignment: .center) {
                DeveloperNote(settings.sshAgentEnabled
                    ? "ssh and Git can use these keys while Passwards is unlocked. The private keys never leave the app."
                    : "Turn on the SSH agent to use these keys in ssh and Git.")
                Spacer(minLength: 16)
                Button("New SSH Key", action: newKey).buttonStyle(FlatButtonStyle())
            }
            if let keys, keys.isEmpty {
                DeveloperEmptyState(symbol: "key.horizontal", title: "No SSH keys yet",
                                    message: "Add an SSH Key item to your vault and it shows up here.") {
                    Button("New SSH Key", action: newKey).buttonStyle(FlatButtonStyle(prominent: true))
                }
            } else if let keys {
                SSHKeyTable(keys: keys, open: open)
            }
        }
    }

    private func newKey() {
        guard let store = appState.vaultStore else { return }
        // A new item would replace unsaved changes, so go back to them instead.
        if store.editorHasChanges { store.show(.allItems) } else { store.beginNewItem(category: .sshKey) }
    }

    private func open(itemID: String) {
        appState.vaultStore?.show(.allItems)
        appState.vaultStore?.selectedItemID = itemID
    }

    /// Takes the address off the key's item. The item's history still has it.
    private func remove(_ bookmark: SSHBookmark) {
        Task {
            guard let store = appState.vaultStore, let item = await store.item(id: bookmark.itemID) else { return }
            var edited = item
            for index in edited.details.sections.indices {
                edited.details.sections[index].fields.removeAll {
                    $0.kind == .url && SSHBookmark(address: $0.value, itemID: item.id, keyTitle: "")?.url == bookmark.url
                }
            }
            await store.save(edited, previous: item) // says so itself if it fails
        }
    }

    /// The ssh:// addresses saved on SSH Key items.
    private var bookmarks: [SSHBookmark] {
        var seen = Set<String>()
        return (appState.vaultStore?.summaries ?? [])
            .filter { $0.overview.category == .sshKey && $0.trashedAt == nil && !$0.overview.isArchived }
            .flatMap { item in
                item.overview.allWebsites.compactMap { SSHBookmark(address: $0, itemID: item.id, keyTitle: item.overview.title) }
            }
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.command.localizedStandardCompare($1.command) == .orderedAscending }
    }
}

struct SSHKeyTable: View {
    let keys: [AgentKey]
    let open: (String) -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: 0) {
            ForEach(keys) { key in
                if key.id != keys.first?.id { Theme.fieldCardBorder.frame(height: 1) }
                HStack(spacing: interface(12)) {
                    CategoryIconView(category: .sshKey, size: interface(32))
                    VStack(alignment: .leading, spacing: interface(3)) {
                        HStack(spacing: interface(7)) {
                            Text(key.title.isEmpty ? "Untitled" : key.title)
                                .font(interface.font(14, .medium))
                                .lineLimit(1)
                            if !key.type.isEmpty {
                                Text(key.type)
                                    .font(interface.font(11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                    .padding(.horizontal, interface(6))
                                    .padding(.vertical, interface(1.5))
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                        if let problem = key.problem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .font(interface.font(12))
                                .foregroundStyle(Theme.strengthColor(.weak))
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(key.fingerprint)
                                .font(interface.font(11).monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(key.fingerprint)
                        }
                    }
                    Spacer(minLength: 8)
                    if key.problem == nil {
                        CopyButton(title: "Copy Public Key", text: key.publicKey).accessibilityHint(key.title)
                    }
                    Button("View Item") { open(key.id) }
                        .buttonStyle(FlatButtonStyle())
                        .accessibilityLabel("View item \(key.title)")
                }
                .padding(.horizontal, interface(13))
                .padding(.vertical, interface(11))
            }
        }
        .developerCard()
    }
}

// MARK: - Setup

struct SSHSetupSteps: View {
    enum Method: String, CaseIterable {
        case config = "ssh and Git"
        case shell = "Every tool in Terminal"
    }

    let socketPath: String
    @State var method = Method.config
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: interface(12)) {
            SetupStep(number: 1, title: "Turn on the agent") {
                DeveloperNote("Use the switch at the top of this page. Keep Passwards open and unlocked when you want to use a key.")
            }
            SetupStep(number: 2, title: "Tell your tools where it is") {
                Picker("Set up for", selection: $method) {
                    ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                switch method {
                case .config:
                    DeveloperNote("Add these lines at the top of the file `~/.ssh/config`. Create the file if you don’t have one.")
                    CodeBox(code: ShellText.sshConfig(socketPath: socketPath))
                case .shell:
                    DeveloperNote("Add this line to the file `~/.zshrc`, then open a new Terminal window.")
                    CodeBox(code: ShellText.agentExport(socketPath: socketPath))
                }
            }
            SetupStep(number: 3, title: "Add your public key where you sign in") {
                DeveloperNote("Copy it from the Keys tab. On GitHub it goes under Settings, then SSH and GPG keys. On your own server, add it as a new line in `~/.ssh/authorized_keys`.")
            }
            SetupStep(number: 4, title: "Try it") {
                DeveloperNote("This lists the keys the agent offers. You should see the ones from the Keys tab.")
                CodeBox(code: "SSH_AUTH_SOCK=\(ShellText.quoted(socketPath)) ssh-add -l")
                DeveloperNote("This signs in to GitHub, and Passwards asks you to approve it.")
                CodeBox(code: "ssh -T git@github.com")
            }
        }
    }
}

// MARK: - Approval

struct SSHApprovalOptions: View {
    let appState: AppState
    @Environment(\.interface) private var interface

    var body: some View {
        @Bindable var settings = DeveloperSettings.shared
        VStack(alignment: .leading, spacing: interface(14)) {
            row("Ask for approval") {
                Picker("Ask for approval", selection: $settings.approvalScope) {
                    ForEach(SSHApprovalScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            if settings.approvalScope != .everyRequest {
                Theme.fieldCardBorder.frame(height: 1)
                row("Remember an approval for") {
                    Picker("Remember an approval for", selection: $settings.approvalDuration) {
                        ForEach(ApprovalDuration.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
        }
        .padding(interface(14))
        .developerCard()
        .onChange(of: settings.approvalScope) { appState.sshAgent?.clearApprovals() }
        .onChange(of: settings.approvalDuration) { appState.sshAgent?.clearApprovals() }
        VStack(alignment: .leading, spacing: interface(8)) {
            DeveloperNote("When a program wants to use a key, Passwards shows which program and which key, and asks for Touch ID. You can pick a different answer each time; this is the one suggested.")
            DeveloperNote("If the program isn’t in front, its request waits: the menu bar icon gets a dot, and its menu opens the question. Without the menu bar icon, Passwards asks right away.")
            DeveloperNote("Each key is approved separately. Locking Passwards ends every approval, and quitting an app ends that app’s.")
        }
    }

    private func row(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title).font(interface.font(13))
            Spacer()
            picker().labelsHidden().fixedSize()
        }
    }
}

// MARK: - Bookmarks

struct SSHBookmarks: View {
    let bookmarks: [SSHBookmark]
    let socketPath: String
    let open: (String) -> Void
    let remove: (SSHBookmark) -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(alignment: .leading, spacing: interface(12)) {
            if bookmarks.isEmpty {
                DeveloperEmptyState(symbol: "bookmark", title: "No servers yet",
                                    message: "Edit an SSH Key item and add a website such as ssh://me@example.com. The server shows up here, ready to connect.") {}
            } else {
                DeveloperNote("Servers saved on your SSH Key items as ssh:// addresses.")
                VStack(spacing: 0) {
                    ForEach(bookmarks) { bookmark in
                        if bookmark.id != bookmarks.first?.id { Theme.fieldCardBorder.frame(height: 1) }
                        HStack(spacing: interface(12)) {
                            DeveloperIcon(symbol: "server.rack", size: 32)
                            VStack(alignment: .leading, spacing: interface(3)) {
                                Text(bookmark.command)
                                    .font(interface.font(13).monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(bookmark.command)
                                Text(bookmark.keyTitle)
                                    .font(interface.font(12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            CopyButton(text: bookmark.command)
                            Button("Connect") {
                                if !TestMode.isOn { NSWorkspace.shared.open(bookmark.url) }
                            }
                            .buttonStyle(FlatButtonStyle(prominent: true))
                            .disabled(TestMode.isOn)
                            .help(TestMode.isOn ? "Off in the test app" : "Open in Terminal")
                            .accessibilityLabel("Connect to \(bookmark.command)")
                            Menu {
                                Button("Copy Lines for ~/.ssh/config") {
                                    ClipboardManager.copy(bookmark.config(socketPath: socketPath))
                                }
                                Button("View Item") { open(bookmark.itemID) }
                                Divider()
                                Button("Remove Bookmark", role: .destructive) { remove(bookmark) }
                            } label: {
                                Image(systemName: "ellipsis").frame(height: interface(14))
                            }
                            .menuStyle(.button)
                            .menuIndicator(.hidden)
                            .buttonStyle(FlatButtonStyle())
                            .fixedSize()
                            .accessibilityLabel("More for \(bookmark.command)")
                        }
                        .padding(.horizontal, interface(13))
                        .padding(.vertical, interface(11))
                    }
                }
                .developerCard()
            }
        }
    }
}
