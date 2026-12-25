import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PasswardsCore

/// Recent uses of the SSH agent and the command line, newest first.
struct ActivityList: View {
    let appState: AppState
    /// nil shows both tools.
    var tool: DeveloperActivity.Tool?
    @Environment(\.interface) private var interface

    private var store: DeveloperActivityStore { .shared }
    private var entries: [DeveloperActivity] { store.entries.filter { tool == nil || $0.tool == tool } }

    var body: some View {
        @Bindable var settings = DeveloperSettings.shared
        VStack(alignment: .leading, spacing: interface(12)) {
            HStack(spacing: interface(14)) {
                DeveloperNote("What programs asked for, kept on this Mac only. Passwords and keys are never recorded.")
                Spacer(minLength: 16)
                Toggle("Record", isOn: $settings.recordsActivity)
                    .toggleStyle(.checkbox)
                    .font(interface.font(13))
                    .fixedSize()
                Button("Clear All") { store.clear() }
                    .buttonStyle(FlatButtonStyle())
                    .disabled(store.entries.isEmpty)
            }
            if entries.isEmpty {
                DeveloperEmptyState(symbol: "clock", title: "Nothing yet",
                                    message: settings.recordsActivity
                                        ? "When a program uses a key or reads an item, it shows up here."
                                        : "Recording is off.") {}
            } else {
                ActivityTable(entries: entries)
            }
        }
        .task { await store.load(appState.core) }
    }
}

struct ActivityTable: View {
    let entries: [DeveloperActivity]
    @Environment(\.interface) private var interface

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(entries) { entry in
                if entry.id != entries.first?.id { Theme.fieldCardBorder.frame(height: 1) }
                HStack(spacing: interface(12)) {
                    Image(nsImage: Self.icon(entry.appBundleID))
                        .resizable()
                        .frame(width: interface(32), height: interface(32))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: interface(4)) {
                        HStack(spacing: interface(7)) {
                            Text(entry.app).font(interface.font(13, .medium)).lineLimit(1)
                            if !entry.command.isEmpty {
                                Text(entry.command)
                                    .font(interface.font(11).monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, interface(6))
                                    .padding(.vertical, interface(1.5))
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                        if let subject = entry.subject {
                            Text(subject.isEmpty ? "Untitled" : subject)
                                .font(interface.font(12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: interface(4)) {
                        Text(Self.title(entry.outcome))
                            .font(interface.font(12, .medium))
                            .foregroundStyle(Self.color(entry.outcome))
                        Text(entry.date, format: .relative(presentation: .named))
                            .font(interface.font(12))
                            .foregroundStyle(.secondary)
                            .help(entry.date.formatted(date: .abbreviated, time: .standard))
                    }
                }
                .padding(.horizontal, interface(13))
                .padding(.vertical, interface(10))
                .accessibilityElement(children: .combine)
            }
        }
        .developerCard()
    }

    private static func icon(_ bundleID: String?) -> NSImage {
        bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }

    private static func title(_ outcome: DeveloperActivity.Outcome) -> String {
        switch outcome {
        case .approved: "Approved"
        case .remembered: "Approved earlier"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .failed: "Failed"
        }
    }

    private static func color(_ outcome: DeveloperActivity.Outcome) -> Color {
        switch outcome {
        case .approved, .remembered: Theme.strengthColor(.excellent)
        case .allowed: .secondary
        case .denied, .failed: Theme.strengthColor(.terrible)
        }
    }
}
