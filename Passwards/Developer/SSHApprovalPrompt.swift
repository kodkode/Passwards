import AppKit
import LocalAuthentication
import SwiftUI
import PasswardsCore

/// The small window that asks before a program may use an SSH key. It names the
/// app and the key, offers to remember the answer, and then asks for Touch ID.
/// It floats over the asking app and leaves the main window where it is.
@MainActor
final class SSHApprovalPrompt {
    struct Key {
        let title: String
        let type: String
        let fingerprint: String
    }

    private var panel: NSPanel?
    private var answer: CheckedContinuation<SSHApprovalScope?, Never>?
    private var watcher: Task<Void, Never>?
    private var touchID: LAContext?

    /// What to remember about the approval, or nil if it was denied. Ask one at a time.
    func ask(key: Key, app: RequestingApp, peer: SocketPeer) async -> SSHApprovalScope? {
        finish(nil)
        let panel = Panel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.onCancel = { [weak self] in self?.finish(nil) }
        panel.title = "SSH Key Request"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.appearance = Self.appearance
        let hosting = NSHostingView(rootView: SSHApprovalView(
            key: key, app: app, duration: DeveloperSettings.shared.approvalDuration, scope: DeveloperSettings.shared.approvalScope
        ) { [weak self, weak panel] scope in
            guard let self, let panel, self.panel === panel else { return }
            guard let scope else { return finish(nil) }
            let touchID = LAContext()
            self.touchID = touchID
            let approved = await LocalAuthorization.request(
                reason: "let \(app.name) use the SSH key “\(key.title.singleLine)”", context: touchID)
            // An answer counts only for the request it was given to. Cancelling goes back to the question.
            if approved, self.panel === panel { finish(scope) }
        })
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        panel.center()
        self.panel = panel
        return await withCheckedContinuation { continuation in
            answer = continuation
            panel.makeKeyAndOrderFront(nil)
            watcher = peer.onHangUp { [weak self] in self?.finish(nil) }
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ scope: SSHApprovalScope?) {
        watcher?.cancel()
        watcher = nil
        touchID?.invalidate()
        touchID = nil
        panel?.orderOut(nil)
        panel?.contentView = nil // drops the key's name
        panel = nil
        answer?.resume(returning: scope)
        answer = nil
    }

    /// The app's theme setting reaches SwiftUI windows only, so set it here.
    private static var appearance: NSAppearance? {
        switch UserDefaults.standard.string(forKey: "appTheme") {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
    }
}

struct SSHApprovalView: View {
    let key: SSHApprovalPrompt.Key
    let app: RequestingApp
    let duration: ApprovalDuration
    @State var scope: SSHApprovalScope
    /// nil denies. Returns once Touch ID has been answered.
    let decide: (SSHApprovalScope?) async -> Void

    @State private var isAuthorizing = false

    var body: some View {
        VStack(spacing: 0) {
            icons.padding(.bottom, 16)
            Text("Use your SSH key?")
                .font(.system(size: 17, weight: .bold))
                .padding(.bottom, 6)
            Text("\(Text(app.name).fontWeight(.semibold)) wants to sign in with a key from your vault.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !app.command.isEmpty {
                Text(app.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    .padding(.top, 8)
                    .accessibilityLabel("Command: \(app.command)")
            }
            keyBox.padding(.vertical, 18)
            HStack {
                Text("Allow")
                    .font(.system(size: 13))
                Spacer()
                Picker("Allow", selection: $scope) {
                    ForEach(choices, id: \.self) { Text(title(of: $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2, reservesSpace: true) // the window keeps its size
                .padding(.top, 6)
            HStack {
                Button("Deny") { Task { await decide(nil) } }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(FlatButtonStyle())
                Spacer()
                Button(action: approve) {
                    Label("Approve", systemImage: "touchid")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(FlatButtonStyle(prominent: true))
                .disabled(isAuthorizing)
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(width: 400)
        .background(Theme.detailBackground)
        .onAppear { if !choices.contains(scope) { scope = .everyRequest } }
    }

    private var icons: some View {
        HStack(spacing: 10) {
            Image(nsImage: app.icon).resizable().frame(width: 52, height: 52)
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.secondary)
            AppIconImage(size: 52)
        }
        .accessibilityHidden(true)
    }

    private var keyBox: some View {
        HStack(spacing: 11) {
            CategoryIconView(category: .sshKey, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(key.title.isEmpty ? "Untitled" : key.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(key.type)  \(key.fingerprint)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .developerCard()
        .accessibilityElement(children: .combine)
    }

    /// Without knowing which app asked, only "every time" and "all apps" mean anything.
    private var choices: [SSHApprovalScope] {
        SSHApprovalScope.allCases.filter { scope in
            switch scope {
            case .everyRequest, .allApps: true
            case .session: app.identity != nil && app.hasTerminal
            case .app: app.identity != nil
            }
        }
    }

    private func title(of scope: SSHApprovalScope) -> String {
        switch scope {
        case .everyRequest: "Just this once"
        case .session: "In this terminal window"
        case .app: "From \(app.name)"
        case .allApps: "From any app"
        }
    }

    private var note: String {
        if scope == .everyRequest { return "This approval is good for one use." }
        let end = duration == .untilLock ? "until Passwards locks" : "for \(duration.title), or until Passwards locks"
        return "This key can then be used without asking \(end)."
    }

    private func approve() {
        isAuthorizing = true
        Task {
            await decide(scope)
            isAuthorizing = false
        }
    }
}
