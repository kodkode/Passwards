import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// One value in large numbered characters, for reading it aloud or typing it on
/// another device. The window knows only which field to show, so it follows edits,
/// and closes when the field or the item is gone or the vault locks.
struct LargeTypeWindow: View {
    static let sceneID = "large-type"

    static func open(_ target: LargeTypeTarget) {
        AppWindows.shared.openWindow?(id: sceneID, value: target)
    }

    static func scene(appState: AppState) -> some Scene {
        WindowGroup("Large Type", id: sceneID, for: LargeTypeTarget.self) { target in
            LargeTypeWindow(appState: appState, target: target.wrappedValue)
        }
        .defaultSize(width: LargeTypeGrid.cell.width * 6 + 2 * LargeTypeGrid.margin, height: LargeTypeGrid.cell.height * 3 + 2 * LargeTypeGrid.margin)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }

    let appState: AppState
    let target: LargeTypeTarget?

    @State private var shown: (label: String, content: LargeTypeTarget.Content)?
    @State private var awake: NSObjectProtocol?
    @Environment(\.dismiss) private var dismiss

    private var summary: ItemSummary? {
        guard appState.phase == .unlocked, let target else { return nil }
        return appState.vaultStore?.summary(target.itemID)
    }

    var body: some View {
        ZStack {
            Theme.detailBackground.ignoresSafeArea()
            switch shown?.content {
            case .text(let text): LargeTypeGrid(text: text)
            case .oneTimePassword(let generator):
                TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { context in
                    VStack(spacing: 0) {
                        LargeTypeGrid(text: generator.code(at: context.date))
                        CountdownPill(remaining: generator.secondsRemaining(at: context.date), period: generator.period)
                            .padding(.bottom, 14)
                    }
                }
            case nil: Color.clear
            }
            // Esc closes it, like a panel.
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .frame(minWidth: LargeTypeGrid.cell.width * 3 + 2 * LargeTypeGrid.margin, minHeight: LargeTypeGrid.cell.height + 2 * LargeTypeGrid.margin)
        .background(ClosesOnLock(appState: appState))
        .navigationTitle(title)
        .task(id: summary) { await load() }
        .onLock(appState) {
            shown = nil
            dismiss()
        }
        // Someone is reading it, so the screen must not go dark.
        .onAppear {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "Large Type is open")
        }
        .onDisappear {
            shown = nil
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
        }
    }

    private var title: String {
        guard let summary, let shown else { return "Large Type" }
        return "\(summary.overview.title.isEmpty ? "Untitled" : summary.overview.title) – \(shown.label)"
    }

    private func load() async {
        guard summary != nil, let target, let store = appState.vaultStore else {
            shown = nil
            return dismiss()
        }
        let item = await store.item(id: target.itemID)
        guard !Task.isCancelled else { return }
        shown = item.flatMap { target.resolve(in: $0.details) }
        if shown == nil { dismiss() }
    }
}

/// As many characters in a row as fit, each with its number.
struct LargeTypeGrid: View {
    let text: String

    static let cell = CGSize(width: 82, height: 104)
    static let margin: CGFloat = 16

    var body: some View {
        let characters = Array(text)
        GeometryReader { area in
            let width = area.size.width - 2 * Self.margin
            let columns = max(1, Int(width / Self.cell.width))
            // Blank cells fill the last row; a short value has one row that isn't stretched.
            let count = (characters.count + columns - 1) / columns * columns
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        cell(index < characters.count ? characters[index] : nil, index: index,
                             isShaded: (index / columns + index % columns).isMultiple(of: 2))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
                .padding(Self.margin)
                .frame(minHeight: area.size.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(characters.map(String.init).joined(separator: " "))
    }

    private func cell(_ character: Character?, index: Int, isShaded: Bool) -> some View {
        VStack(spacing: 6) {
            Text(character.map(Self.visible) ?? " ")
                .font(.system(size: 50, weight: .medium, design: .monospaced))
                .foregroundStyle(character.map { $0.isWhitespace ? Color.secondary : Theme.characterColor($0) } ?? .clear)
                .minimumScaleFactor(0.4)
                .lineLimit(1)
            Text(character == nil ? " " : "\(index + 1)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.cell.height)
        .background(isShaded ? Color.primary.opacity(0.09) : Color.primary.opacity(0.03))
    }

    /// A space or a line break would look like a missing character.
    private static func visible(_ character: Character) -> String {
        character.isNewline ? "⏎" : character.isWhitespace ? "␣" : String(character)
    }
}
