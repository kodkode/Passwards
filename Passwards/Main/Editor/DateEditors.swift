import PasswardsCore
import SwiftUI

/// A calendar day. Empty until one is added, so it never shows a date that isn't saved.
struct DateEditor: View {
    @Binding var value: String
    let name: String
    @Environment(\.interface) private var interface

    var body: some View {
        if let date = DateValue.date(from: value) {
            HStack(spacing: 4) {
                DatePicker(name, selection: Binding(get: { date }, set: { value = DateValue.string(from: $0) }), displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.calendar, DateValue.calendar())
                    .environment(\.timeZone, .current)
                    .fixedSize()
                ClearButton(name: name) { value = "" }
            }
        } else if value.isEmpty {
            AddValueButton(title: "Add a date") { value = DateValue.string(from: .now) }
        } else {
            UnreadableValue(value: $value, name: name)
        }
    }
}

struct MonthYearEditor: View {
    @Binding var value: String
    let name: String

    var body: some View {
        if let current = MonthYear(value) {
            HStack(spacing: 6) {
                Picker("Month of \(name)", selection: Binding(get: { current.month }, set: { value = MonthYear(year: current.year, month: $0).value })) {
                    ForEach(1...12, id: \.self) { Text(Self.months[$0 - 1]).tag($0) }
                }
                Picker("Year of \(name)", selection: Binding(get: { current.year }, set: { value = MonthYear(year: $0, month: current.month).value })) {
                    ForEach(years(including: current.year), id: \.self) { Text(String($0)).tag($0) }
                }
                ClearButton(name: name) { value = "" }
            }
            .labelsHidden()
            .fixedSize()
        } else if value.isEmpty {
            AddValueButton(title: "Add a month") { value = MonthYear(.now).value }
        } else {
            UnreadableValue(value: $value, name: name)
        }
    }

    private static let months: [String] = {
        var calendar = DateValue.calendar()
        calendar.locale = .current // without one the months are called M01, M02…
        return calendar.standaloneMonthSymbols
    }()

    private func years(including year: Int) -> [Int] {
        let now = MonthYear(.now).year
        return Array(min(now - 60, year)...max(now + 30, year))
    }
}

/// Text from an import or an older version that isn't a date: kept as it is.
private struct UnreadableValue: View {
    @Binding var value: String
    let name: String
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 4) {
            TextField(name, text: $value).textFieldStyle(.plain).font(interface.font(14))
            ClearButton(name: name) { value = "" }
        }
    }
}

private struct AddValueButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(interface.font(14))
            .foregroundStyle(Theme.link)
    }
}

private struct ClearButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { EditorIconLabel(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain)
            .help("Clear")
            .accessibilityLabel("Clear \(name)")
    }
}

/// The reminder ahead of a date. An item has one, so setting it here moves it.
struct ExpiryReminderMenu: View {
    @Binding var item: VaultItem
    let field: ItemField
    @Environment(\.interface) private var interface

    private var alert: ExpiryAlert? { item.details.expiryAlert }
    private var isHere: Bool { alert?.fieldID == field.id }
    /// Watchtower's own reminder, which one set on another date replaces.
    private var isAutomatic: Bool { ExpiryReminder.isAutomatic(field) && (alert == nil || isHere) }
    private var defaultDays: Int { ExpiryReminder.defaultDays(for: item.overview.category) }

    private var title: String {
        if let alert, isHere { return "Reminder \(ExpiryReminder.title(days: alert.leadDays))" }
        return isAutomatic ? "Reminder \(ExpiryReminder.title(days: defaultDays)) (automatic)" : "Add a reminder"
    }

    var body: some View {
        if !field.value.isEmpty {
            Menu {
                Picker("Reminder", selection: selection) {
                    Text(isAutomatic ? "Automatic (\(ExpiryReminder.title(days: defaultDays)))" : "No reminder").tag(0)
                    ForEach(ExpiryReminder.choices, id: \.days) { Text($0.title).tag($0.days) }
                    if let alert, isHere, !ExpiryReminder.choices.contains(where: { $0.days == alert.leadDays }) {
                        Text(ExpiryReminder.title(days: alert.leadDays)).tag(alert.leadDays)
                    }
                }
                .pickerStyle(.inline)
                if let alert, !isHere, let other = item.details.field(alert.fieldID) {
                    Text("Replaces the reminder on “\(other.label.isEmpty ? other.kind.displayName : other.label)”")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isHere ? "bell.fill" : "bell")
                    Text(title)
                }
                .font(interface.font(12))
                .foregroundStyle(isHere ? AnyShapeStyle(Theme.link) : AnyShapeStyle(.secondary))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.top, 3)
            .accessibilityLabel("Reminder for \(field.label.isEmpty ? "this date" : field.label)")
            .accessibilityValue(title)
        }
    }

    private var selection: Binding<Int> {
        Binding(
            get: { isHere ? alert?.leadDays ?? 0 : 0 },
            set: { days in
                if days > 0 {
                    item.details.expiryAlert = ExpiryAlert(fieldID: field.id, leadDays: days)
                } else if isHere {
                    item.details.expiryAlert = nil
                }
            }
        )
    }
}
