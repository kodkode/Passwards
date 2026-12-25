import SwiftUI
import PasswardsCore

/// The password generator: actions on top, the password with its strength, then
/// the type and its options, and the passwords used last. Remembers its settings.
struct GeneratorPopover: View {
    enum Context {
        case standalone
        case filling((String) -> Void)
    }

    let context: Context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The raw values are saved in the settings.
    private enum Mode: String, CaseIterable, Identifiable {
        case smart = "Smart"
        case random = "Random"
        case memorable = "Memorable"
        case pin = "PIN"
        var id: String { rawValue }
        var title: String { self == .pin ? "PIN" : "\(rawValue) Password" }
    }

    @AppStorage("generatorMode") private var modeRaw = Mode.random.rawValue
    @AppStorage("generatorLength") private var length = 20
    @AppStorage("generatorNumbers") private var includeNumbers = true
    @AppStorage("generatorSymbols") private var includeSymbols = true
    @AppStorage("generatorWordCount") private var wordCount = 5
    @AppStorage("generatorSeparator") private var separatorRaw = PasswordGenerator.Separator.hyphens.rawValue
    @AppStorage("generatorCapitalize") private var capitalize = false
    @AppStorage("generatorFullWords") private var fullWords = true
    @AppStorage("generatorPinLength") private var pinLength = 6

    @State private var password = ""
    @State private var copied: String?
    @State private var showsHistory = false
    @FocusState private var numberFocused: Bool
    /// Off while the popover opens, or macOS puts the cursor in the number box and
    /// Return no longer uses the password.
    @State private var acceptsNumber = false

    private var history: GeneratorHistory { .shared }
    private var mode: Mode { Mode(rawValue: modeRaw) ?? .random }

    /// Everything that shapes the password, so any change makes a new one.
    private var recipe: [String] {
        [modeRaw, separatorRaw, "\(length)", "\(includeNumbers)", "\(includeSymbols)", "\(wordCount)",
         "\(capitalize)", "\(fullWords)", "\(pinLength)"]
    }

    var body: some View {
        VStack(spacing: 0) {
            actions.padding(.bottom, 12)
            preview.padding(.bottom, 6)
            options
            recent
        }
        .padding(14)
        .frame(width: 330)
        .onAppear(perform: regenerate)
        .onChange(of: recipe) { regenerate() }
        .task { await history.load() }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            acceptsNumber = true
        }
    }

    // MARK: Actions

    private var actions: some View {
        ZStack {
            HStack {
                Button(isFilling ? "Cancel" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    // Return in the number box only confirms the number.
                    .keyboardShortcut(numberFocused ? nil : .defaultAction)
            }
            Button(action: regenerate) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 30, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: .command)
            .help("New Password (⌘R)")
            .accessibilityLabel("New password")
        }
    }

    private var isFilling: Bool { if case .filling = context { true } else { false } }
    private var primaryTitle: String { isFilling ? "Use" : copied == password ? "Copied" : "Copy" }

    private func primaryAction() {
        if case .filling(let fill) = context {
            history.add(password)
            fill(password)
            dismiss()
        } else {
            copy(password)
            history.add(password)
        }
    }

    private func copy(_ value: String) {
        ClipboardManager.copy(value, concealed: true)
        copied = value
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == value { copied = nil }
        }
    }

    // MARK: Password

    private var preview: some View {
        let score = PasswordStrength.score(password)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(Theme.coloredPassword(breakable, font: .system(size: 15, design: .monospaced)))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Generated password")
                    .accessibilityValue(password)
                if isFilling { copyButton(password, size: 13) { history.add(password) } }
            }
            .padding(11)
            .frame(minHeight: 58, alignment: .top)
            .background(Theme.searchField)
            // A thin line that fills and colors with the strength. A PIN is only as
            // safe as the lock that counts the tries, so it isn't rated.
            GeometryReader { area in
                ZStack(alignment: .leading) {
                    Color.primary.opacity(0.12)
                    if mode != .pin {
                        Theme.strengthColor(score)
                            .frame(width: area.size.width * CGFloat(score.rawValue + 1) / CGFloat(PasswordStrength.Score.allCases.count))
                    }
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
        .overlay(alignment: .bottomTrailing) {
            Text(mode == .pin ? "Common PINs are left out" : score.label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .offset(y: 18)
        }
        .padding(.bottom, 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: score)
    }

    /// For display only: random characters may wrap anywhere, not just after a symbol.
    private var breakable: String {
        mode == .memorable ? password : password.map(String.init).joined(separator: "\u{200B}")
    }

    private func copyButton(_ value: String, size: CGFloat, then: @escaping () -> Void = {}) -> some View {
        Button {
            copy(value)
            then()
        } label: {
            Image(systemName: copied == value ? "checkmark" : "doc.on.doc")
                .font(.system(size: size))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy")
        .accessibilityLabel(copied == value ? "Copied" : "Copy password")
    }

    // MARK: Options

    @ViewBuilder
    private var options: some View {
        row("Type") {
            Picker("Type", selection: $modeRaw) {
                ForEach(Mode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .labelsHidden()
            .fixedSize()
        }
        switch mode {
        case .smart:
            Text("Strong, and accepted by nearly every website.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        case .random:
            slider("Characters", value: $length, in: 8...100)
            toggle("Numbers", $includeNumbers)
            toggle("Symbols", $includeSymbols)
        case .memorable:
            slider("Words", value: $wordCount, in: 3...15)
            row("Separator") {
                Picker("Separator", selection: $separatorRaw) {
                    ForEach(PasswordGenerator.Separator.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }
            toggle("Capitalize", $capitalize)
            toggle("Full words", $fullWords)
        case .pin:
            slider("Digits", value: $pinLength, in: 3...12)
        }
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 13))
                Spacer(minLength: 0)
                control()
            }
            .frame(height: 38)
            Theme.fieldCardBorder.frame(height: 1)
        }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        row(title) {
            Toggle(title, isOn: value).toggleStyle(.switch).controlSize(.mini).tint(Theme.accent).labelsHidden()
        }
    }

    private func slider(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>) -> some View {
        // A typed number outside the range snaps to its nearest end.
        let clamped = Binding(
            get: { min(max(value.wrappedValue, range.lowerBound), range.upperBound) },
            set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }
        )
        return row(title) {
            Slider(value: Binding(get: { Double(clamped.wrappedValue) }, set: { clamped.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound))
                .controlSize(.small)
                .tint(Theme.accent)
                .frame(width: 148)
                .accessibilityLabel(title)
                .accessibilityValue("\(clamped.wrappedValue)")
            TextField(title, value: clamped, format: .number)
                .textFieldStyle(.plain)
                .labelsHidden()
                .font(.system(size: 13).monospacedDigit())
                .multilineTextAlignment(.center)
                .focused($numberFocused)
                .disabled(!acceptsNumber)
                .onSubmit { numberFocused = false } // the next Return uses the password
                .frame(width: 40, height: 24)
                .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
        }
    }

    // MARK: History

    private var recent: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    showsHistory.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(showsHistory ? 90 : 0))
                        Text("Recently used").font(.system(size: 13))
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsHistory ? "Expanded" : "Collapsed")
                if showsHistory && !history.entries.isEmpty {
                    Button("Clear") { history.erase() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.link)
                        .accessibilityLabel("Clear recently used passwords")
                }
            }
            .frame(height: 38)
            if showsHistory {
                if history.entries.isEmpty {
                    Text("Passwords you use or copy from here are kept, encrypted, in case you need one again.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(history.entries) { entry in
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(Theme.coloredPassword(entry.value, font: .system(size: 12, design: .monospaced)))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(entry.date.formatted(.relative(presentation: .named)))
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    copyButton(entry.value, size: 12)
                                }
                                .frame(height: 38)
                            }
                        }
                    }
                    .frame(height: min(CGFloat(history.entries.count) * 38, 152))
                }
            }
        }
        .padding(.bottom, showsHistory ? 0 : -8)
    }

    private func regenerate() {
        switch mode {
        case .smart:
            password = PasswordGenerator.smart()
        case .random:
            password = PasswordGenerator.random(.init(length: length, includeNumbers: includeNumbers, includeSymbols: includeSymbols))
        case .memorable:
            let separator = PasswordGenerator.Separator(rawValue: separatorRaw) ?? .hyphens
            password = PasswordGenerator.memorable(.init(wordCount: wordCount, separator: separator, capitalize: capitalize, fullWords: fullWords))
        case .pin:
            password = PasswordGenerator.pin(length: pinLength)
        }
    }
}
