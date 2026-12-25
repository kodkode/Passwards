import Combine
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct SecurityPane: View {
    let appState: AppState
    @State private var touchID = TouchIDState()
    @State private var sheet: AccountSheet?

    var body: some View {
        SecurityPaneContent(
            touchID: touchID.isAvailable ? touchID.isOn : nil, touchIDProblem: touchID.problem,
            setTouchID: { isOn in Task { await touchID.set(isOn, appState: appState) } },
            hasRecoveryCode: appState.hasRecoveryCode, isLocked: appState.phase != .unlocked,
            openRecoveryCode: { sheet = .recoveryCode })
        .onAppear(perform: touchID.refresh)
        .accountSheet($sheet, appState: appState)
    }
}

@Observable
private final class TouchIDState {
    private(set) var isAvailable = false
    private(set) var isOn = false
    private(set) var problem: String?

    func refresh() {
        isAvailable = BiometricUnlock.isAvailable
        isOn = BiometricUnlock.isOn
    }

    func set(_ wanted: Bool, appState: AppState) async {
        problem = nil
        if wanted {
            // `whileUnlocked` so a lock meanwhile can't leave a key behind unnoticed.
            let result: Result<Void, any Error>? = await appState.core.whileUnlocked {
                guard let key = await appState.keyStore.masterKey, appState.phase == .unlocked else { return .success(()) }
                return Result { try BiometricUnlock.enroll(masterKey: key) }
            }
            if case .failure(let error)? = result {
                problem = "Touch ID couldn’t be turned on: \(error.localizedDescription)"
            }
        } else {
            BiometricUnlock.disable()
        }
        refresh() // what really happened, not what was asked for
    }
}

struct SecurityPaneContent: View {
    /// nil if this Mac has no Touch ID.
    let touchID: Bool?
    let touchIDProblem: String?
    let setTouchID: (Bool) -> Void
    let hasRecoveryCode: Bool
    let isLocked: Bool
    let openRecoveryCode: () -> Void

    @State private var lock = LockSettings()
    @State private var presetShown = false
    @AppStorage(SettingsKeys.holdOptionToReveal) private var holdsOption = false
    @AppStorage(SettingsKeys.alwaysShowPasswords) private var alwaysShows = false
    @AppStorage(SettingsKeys.alwaysShowWiFiQR) private var alwaysShowsWiFiQR = false

    var body: some View {
        if isLocked { SettingsLockedNote(text: "Unlock Passwards to change how it’s protected.") }
        Group {
            SettingsSection("Unlock") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(UnlockPreset.matching(lock)?.title ?? "Your own mix").font(.system(size: 13, weight: .semibold))
                        SettingsNote(UnlockPreset.matching(lock)?.summary ?? "The settings below don’t match a preset.")
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button("Choose Preset…") { presetShown = true }.buttonStyle(FlatButtonStyle())
                }
                .padding(12)
                .transferCard()

                if let touchID {
                    SettingsCheckbox("Unlock with Touch ID", isOn: Binding(get: { touchID }, set: { setTouchID($0) }))
                } else {
                    SettingsNote("Touch ID isn’t available on this Mac right now.")
                }
                if let touchIDProblem { SettingsProblem(touchIDProblem) }
                VStack(alignment: .leading, spacing: 6) {
                    SettingsPopup("Ask for the account password every", selection: $lock.requirePasswordAfterHours,
                                  choices: [8, 24, 72, 168, 336, 720, 0], name: SettingsTime.hours)
                    SettingsNote("Touch ID stops working after this long, until you type the password once. That helps you remember it.")
                }
                if lock.requirePasswordAfterHours == 0, !hasRecoveryCode, !isLocked { recoveryReminder }
            }

            SettingsSection("Lock automatically") {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsPopup("When this Mac hasn’t been used for", selection: $lock.idleMinutes,
                                  choices: [1, 5, 10, 30, 60, 240, 480, 0], name: SettingsTime.minutes)
                    SettingsPopup("When you’ve been in other apps for", selection: $lock.backgroundMinutes,
                                  choices: [1, 5, 15, 60, 0], name: SettingsTime.minutes)
                }
                SettingsCheckbox("When this Mac goes to sleep", isOn: $lock.onSleep)
                SettingsCheckbox("When the screen is locked", isOn: $lock.onScreenLock)
                SettingsCheckbox("When the screen saver starts", isOn: $lock.onScreensaver)
                SettingsNote("Your browser extension locks together with the app.")
            }

            SettingsSection("Showing passwords") {
                SettingsCheckbox("Show passwords while I hold down Option", isOn: $holdsOption)
                SettingsCheckbox("Always show passwords", note: "Anyone who can see your screen can read them.", isOn: $alwaysShows)
                SettingsCheckbox("Always show Wi-Fi QR codes", note: "A phone that can see the code can join that network.", isOn: $alwaysShowsWiFiQR)
            }

            SettingsSection("Recovery code") {
                SettingsNote(hasRecoveryCode
                    ? "On. If you forget your account password, the code lets you set a new one."
                    : "If you forget your account password, a recovery code lets you set a new one. Without it, nobody can open your vault, and that includes us.")
                Button(hasRecoveryCode ? "Manage Recovery Code…" : "Set Up Recovery Code…", action: openRecoveryCode)
                    .buttonStyle(FlatButtonStyle())
            }
        }
        .disabled(isLocked)
        .onChange(of: lock) { if !isLocked, lock != LockSettings() { lock.save() } }
        // An open menu or the preset dialog must not change anything once locked.
        .onChange(of: isLocked) {
            presetShown = false
            lock = LockSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            let stored = LockSettings()
            if stored != lock { lock = stored }
        }
        .sheet(isPresented: $presetShown) {
            UnlockPresetSheet(current: lock, apply: { lock = $0 }, close: { presetShown = false })
        }
    }

    private var recoveryReminder: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("A password you never type is easy to forget. Set up a recovery code so you can’t be locked out.")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Set Up Recovery Code…", action: openRecoveryCode).buttonStyle(FlatButtonStyle(prominent: true))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transferCard()
    }
}
