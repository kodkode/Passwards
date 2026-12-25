import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Earlier versions of an item: the dates on the left, the chosen one on the right.
struct ItemHistorySheet: View {
    let store: VaultStore
    let item: VaultItem

    @State private var versions: [ItemRepository.DecryptedVersion]?
    @State private var selected: Int64? = Self.current
    @State private var reveal = RevealState()
    @State private var isRestoring = false
    @AppStorage(SettingsKeys.alwaysShowPasswords) private var alwaysShowPasswords = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interface) private var interface

    private static let current: Int64 = -1
    private var version: ItemRepository.DecryptedVersion? { versions?.first { $0.id == selected } }

    var body: some View {
        TransferPage(title: "Item History", close: { dismiss() }) {
            HStack(spacing: 0) {
                list.frame(width: interface(210))
                Theme.contentEdge.frame(width: 1)
                VStack(spacing: 0) {
                    strip
                    Theme.contentEdge.frame(height: 1)
                    ScrollView {
                        ItemPageContent(item: shownItem, store: store, reveal: $reveal)
                            .padding(interface(20))
                    }
                    .id(selected)
                }
                .background(Theme.detailBackground)
            }
        } footer: {
            Button("Close") { dismiss() }.buttonStyle(.transferSecondary)
            Button("Restore This Version", action: restore)
                .buttonStyle(.transferPrimary)
                .disabled(version == nil || isRestoring)
        }
        .frame(width: interface(800), height: interface(600))
        .overlay(alignment: .bottom) { ToastHost(store: store, itemWindow: true) }
        .task(id: item.updatedAt) {
            let found = await store.versions(itemID: item.id)
            guard !Task.isCancelled else { return }
            let isFirstLoad = versions == nil
            versions = found.sorted { ($0.editedAt, $0.versionNumber) > ($1.editedAt, $1.versionNumber) }
            // Whoever comes here is after an earlier one.
            if isFirstLoad { selected = versions?.first?.id ?? Self.current } else if version == nil { selected = Self.current }
        }
        .onChange(of: selected, initial: true) { reveal = RevealState(all: alwaysShowPasswords) }
    }

    private var shownItem: VaultItem {
        guard let version else { return item }
        var old = item
        old.overview = version.overview
        old.details = version.details
        old.updatedAt = version.editedAt
        return old
    }

    // MARK: Versions

    private var years: [(year: Int, versions: [ItemRepository.DecryptedVersion])] {
        Dictionary(grouping: versions ?? []) { Calendar.current.component(.year, from: $0.editedAt) }
            .sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    private var list: some View {
        List(selection: $selected) {
            row(item.updatedAt, "Current version").tag(Self.current)
            ForEach(years, id: \.year) { year, versions in
                Section(year.formatted(.number.grouping(.never))) {
                    ForEach(versions) { version in
                        row(version.editedAt, version.editedAt.formatted(date: .omitted, time: .standard)).tag(version.id)
                    }
                }
            }
            if versions?.isEmpty == true {
                Text("Every edit you save from now on is kept here.")
                    .font(interface.font(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectionDisabled()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebarBackground)
        .accessibilityLabel("Versions")
    }

    private func row(_ date: Date, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(date.formatted(.dateTime.month(.wide).day())).font(interface.font(13, .medium))
            Text(detail).font(interface.font(11.5)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var strip: some View {
        HStack {
            Text(version == nil ? "As it is now" : "As it was on \(shownItem.updatedAt.formatted(date: .long, time: .shortened))")
                .font(interface.font(12.5, .medium))
            Spacer()
            Toggle("Show passwords", isOn: Binding { reveal.all } set: { reveal.all = $0 })
                .toggleStyle(.checkbox)
                .font(interface.font(12.5))
        }
        .padding(.horizontal, interface(20))
        .frame(height: interface(40))
    }

    private func restore() {
        guard let version else { return }
        isRestoring = true
        Task {
            await store.restoreVersion(version, itemID: item.id)
            // Restoring counts as an edit. If it failed, the main window says so, once
            // this sheet is out of its way.
            if let now = store.summary(item.id)?.updatedAt, now != item.updatedAt { store.showToast("Earlier version restored") }
            dismiss()
        }
    }
}
