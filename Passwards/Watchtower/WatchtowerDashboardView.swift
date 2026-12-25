import SwiftUI
import PasswardsCore

/// The Watchtower pages, wired to the store: the overview, the pages inside it, and
/// what stands beside the list once a card is open.
struct WatchtowerDashboardView: View {
    @Bindable var store: VaultStore

    private var watchtower: WatchtowerState { store.watchtower }

    var body: some View {
        Group {
            if let check = watchtower.focus {
                WatchtowerFocusPane(
                    check: check,
                    report: store.watchtowerReport,
                    items: store.summaries, // also what an item shares its password with elsewhere
                    back: { watchtower.focus = nil },
                    select: { id in
                        // One outside the collection opens where it can be found again.
                        if store.summary(id).map(store.isInScope) == false { store.open(id) } else { store.selectedItemID = id }
                    },
                    removeCopies: { Task { await watchtower.trashExtraCopies(store: store) } }
                )
            } else {
                switch watchtower.subpage {
                case .ignored:
                    WatchtowerIgnoredPage(
                        alerts: WatchtowerState.ignored(in: store.scopedSummaries),
                        back: { watchtower.subpage = nil },
                        restore: { item, check in Task { await watchtower.restore(check: check, summary: item, store: store) } }
                    )
                case .strength(let score):
                    let ids = store.watchtowerReport.strengths[score] ?? []
                    WatchtowerStrengthPage(
                        score: score,
                        items: store.scopedSummaries.filter { ids.contains($0.id) },
                        back: { watchtower.subpage = nil },
                        select: { store.selectedItemID = $0 }
                    )
                case nil:
                    WatchtowerPage(
                        report: store.watchtowerReport,
                        scopeName: store.activeCollection?.name,
                        checks: watchtower.checks,
                        isRunning: watchtower.isRunning,
                        failed: watchtower.failed,
                        ignoredCount: WatchtowerState.ignored(in: store.scopedSummaries).count,
                        checkNow: { Task { await watchtower.run() } },
                        open: { check in
                            store.selectedItemID = nil
                            watchtower.focus = check
                        },
                        openStrength: { watchtower.subpage = .strength($0) },
                        showIgnored: { watchtower.subpage = .ignored }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.detailBackground)
        .task { await watchtower.runIfStale() }
        // An item opened from a page inside comes back to it; another sidebar row doesn't.
        .onDisappear { if store.sidebarSelection != .watchtower { watchtower.subpage = nil } }
    }
}

// MARK: - Overview

struct WatchtowerPage: View {
    let report: WatchtowerReport
    /// The collection the report is limited to, if any.
    var scopeName: String?
    let checks: Set<WatchtowerCheck>
    let isRunning: Bool
    let failed: Bool
    let ignoredCount: Int
    let checkNow: () -> Void
    let open: (WatchtowerCheck) -> Void
    let openStrength: (PasswordStrength.Score) -> Void
    let showIgnored: () -> Void
    @Environment(\.interface) private var interface

    private static let spacing: CGFloat = 14

    /// Before the first check ends there's nothing to show yet.
    private var hasReport: Bool { report.generatedAt != .distantPast }
    private var alerts: [WatchtowerCheck] {
        WatchtowerCheck.allCases.filter { !report.items(for: $0).isEmpty }
    }
    private var quiet: [WatchtowerCheck] {
        WatchtowerCheck.allCases.filter { checks.contains($0) && report.items(for: $0).isEmpty }
    }

    var body: some View {
        GeometryReader { area in
            let margin: CGFloat = area.size.width < 600 ? 20 : 32
            let width = min(area.size.width - margin * 2, interface(1180))
            let fit = width / interface.zoom // zoomed cards need more room
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(gauge: interface(fit < 520 ? 138 : 180))
                    if !isRunning {
                        if failed {
                            notice("Your items could not be checked", symbol: "exclamationmark.triangle",
                                   hasReport ? "Below is what the check before this one found." : "Something went wrong while reading them. Try again.")
                        } else if !report.incomplete.isEmpty {
                            notice(report.incomplete.count == 1 ? "One check could not be completed"
                                       : "\(report.incomplete.count) checks could not be completed",
                                   symbol: "wifi.exclamationmark",
                                   "\(incompleteNames) \(report.incomplete.count == 1 ? "needs" : "need") a connection to the Have I Been Pwned service. Check your internet connection and try again.")
                        }
                    }
                    if report.passwordCount > 0 { StrengthBreakdown(strengths: report.strengths, open: openStrength) }
                    if hasReport {
                        if report.isAllClear { allClear }
                        if !alerts.isEmpty { grid(alerts, columns: fit < 420 ? 1 : fit < 600 ? 2 : fit < 960 ? 3 : 4) }
                        if !quiet.isEmpty { quietGrid(columns: fit < 420 ? 1 : fit < 620 ? 2 : fit < 960 ? 3 : 4) }
                    } else if !failed || isRunning {
                        ProgressView("Checking your items…")
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                    footer
                }
                .frame(width: max(width, 0), alignment: .leading)
                .padding(.vertical, 26)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.detailBackground)
    }

    private func header(gauge: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    TowerMark().frame(width: interface(27), height: interface(30)).accessibilityHidden(true)
                    Text("Watchtower")
                        .font(interface.font(27, .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text(scopeName.map { "Only what is in the collection “\($0)”. Choose the account at the top left to see everything." }
                     ?? "Keeps an eye on your passwords and the websites you use, and shows what to fix first.")
                    .font(interface.font(13.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .frame(maxWidth: interface(380), alignment: .leading)
                    .padding(.top, 10)
                HStack(spacing: 10) {
                    Button(action: checkNow) {
                        HStack(spacing: 6) {
                            if isRunning {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise").font(interface.font(11, .semibold))
                            }
                            Text(isRunning ? "Checking…" : "Check Now").font(interface.font(12.5, .medium))
                        }
                        .padding(.horizontal, 11)
                        .frame(height: interface(27))
                        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isRunning)
                    if hasReport && !isRunning {
                        Text("Checked \(lastChecked)")
                            .font(interface.font(12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .padding(.top, 16)
            }
            Spacer(minLength: 0)
            ScoreGauge(score: report.score, rating: report.rating, size: gauge, unrated: hasReport ? "No passwords" : failed && !isRunning ? "Not checked" : "Checking")
        }
    }

    private var lastChecked: String {
        let date = report.generatedAt
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? "today at \(time)" : "\(date.formatted(date: .abbreviated, time: .omitted)), \(time)"
    }

    private func notice(_ title: String, symbol: String, _ text: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(interface.font(16))
                .foregroundStyle(Theme.color(token: "orange"))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(interface.font(13, .semibold))
                Text(text)
                    .font(interface.font(12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Try Again", action: checkNow)
        }
        .padding(13)
        .card()
    }

    private var incompleteNames: String {
        WatchtowerCheck.allCases.filter(report.incomplete.contains).map(\.displayName).formatted(.list(type: .and))
    }

    private var allClear: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.shield.fill")
                .font(interface.font(30))
                .foregroundStyle(Theme.color(token: "green"))
            VStack(alignment: .leading, spacing: 2) {
                Text("All clear").font(interface.font(15, .semibold))
                Text(checks.isEmpty ? "All checks are turned off in Settings." : "No problems were found in your items.")
                    .font(interface.font(13)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .card()
        .accessibilityElement(children: .combine)
    }

    private func grid(_ alerts: [WatchtowerCheck], columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns), spacing: Self.spacing) {
            ForEach(alerts) { check in
                AlertCard(check: check, count: report.items(for: check).count) { open(check) }
            }
        }
    }

    private func quietGrid(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns), spacing: 10) {
            ForEach(quiet) { check in
                let unknown = report.incomplete.contains(check)
                HStack(spacing: 8) {
                    if unknown && isRunning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: unknown ? "questionmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(Theme.color(token: unknown ? "orange" : "green"))
                    }
                    // The notice above says why it's unknown.
                    Text(unknown ? check.displayName : check.clearTitle)
                        .font(interface.font(12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: interface(38))
                .card()
                .accessibilityElement()
                .accessibilityLabel(unknown ? "\(check.displayName): \(isRunning ? "checking" : "not checked")" : check.clearTitle)
                .help(unknown && !isRunning ? "Not checked" : "")
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                let off = WatchtowerCheck.allCases.count - checks.count
                if off > 0 { Text(off == 1 ? "1 check is turned off in Settings." : "\(off) checks are turned off in Settings.") }
                Link("Breach data from Have I Been Pwned", destination: URL(string: "https://haveibeenpwned.com")!)
            }
            .font(interface.font(11.5))
            .foregroundStyle(.secondary)
            .tint(.secondary)
            Spacer(minLength: 0)
            if ignoredCount > 0 {
                Button(action: showIgnored) {
                    HStack(spacing: 5) {
                        Text(ignoredCount == 1 ? "1 ignored alert" : "\(ignoredCount) ignored alerts")
                        Image(systemName: "chevron.right").font(interface.font(9, .bold))
                    }
                    .font(interface.font(12.5, .medium))
                    .foregroundStyle(Theme.link)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }
}

extension View {
    fileprivate func card() -> some View {
        background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }
}

/// One check with something to fix. Opens its items.
private struct AlertCard: View {
    let check: WatchtowerCheck
    let count: Int
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.interface) private var interface

    /// The most serious card is solid red.
    private var isSolid: Bool { check == .compromisedWebsites }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text("\(count)").font(interface.font(30, .bold))
                    Spacer()
                    Image(systemName: check.symbol)
                        .font(interface.font(34, .thin))
                        .foregroundStyle(isSolid ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(check.color.opacity(0.75)))
                        .frame(height: interface(40))
                        .accessibilityHidden(true)
                }
                Text(check.title(count: count))
                    .font(interface.font(14, .semibold))
                    .padding(.top, 12)
                Text(check.explanation(count: count))
                    .font(interface.font(12))
                    .foregroundStyle(isSolid ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Spacer(minLength: 12)
                Rectangle()
                    .fill(isSolid ? Color.white.opacity(0.3) : Theme.fieldCardBorder)
                    .frame(height: 1)
                HStack {
                    Text(count == 1 ? "Show item" : "Show items").font(interface.font(12.5, .medium))
                    Spacer()
                    Image(systemName: "arrow.right").font(interface.font(12, .medium))
                        .offset(x: hovering ? 2 : 0)
                }
                .foregroundStyle(isSolid ? .white : Theme.link)
                .padding(.top, 10)
            }
            .foregroundStyle(isSolid ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: interface(208), maxHeight: .infinity, alignment: .topLeading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10)
                if isSolid {
                    shape.fill(check.color)
                } else {
                    shape.fill(Theme.fieldCard)
                    shape.fill(LinearGradient(colors: [check.color.opacity(0.13), .clear], startPoint: .top, endPoint: .center))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSolid ? .clear : hovering ? check.color.opacity(0.6) : Theme.fieldCardBorder, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The horseshoe gauge, 0–1000.
struct ScoreGauge: View {
    let score: Int?
    let rating: PasswordStrength.Score?
    var size: CGFloat = 180
    /// Shown when there's no score.
    var unrated = "No passwords"

    private var line: CGFloat { size * 0.125 }
    private var fraction: Double { min(max(Double(score ?? 0) / 1000, 0), 1) }

    var body: some View {
        ZStack {
            arc(1).stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: line, lineCap: .round))
            if score != nil {
                arc(max(fraction, 0.001)).stroke(
                    // Starts a little early, so the round end doesn't wrap to green.
                    AngularGradient(colors: [Theme.accent, Theme.color(token: "teal"), Theme.color(token: "green")],
                                    center: .center, startAngle: .degrees(120), endAngle: .degrees(405)),
                    style: StrokeStyle(lineWidth: line, lineCap: .round)
                )
                // Points at the score from inside the arc.
                Pointer()
                    .fill(.primary.opacity(0.85))
                    .frame(width: size * 0.07, height: size * 0.055)
                    .offset(y: -(size / 2 - line - size * 0.05))
                    .rotationEffect(.degrees(-135 + 270 * fraction))
            }
        }
        .overlay {
            VStack(spacing: 1) {
                Text(verbatim: score.map(String.init) ?? "–")
                    .font(.system(size: size * 0.205, weight: .bold))
                    .monospacedDigit()
                Text((rating?.label ?? unrated).uppercased())
                    .font(.system(size: max(size * 0.058, 9), weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .padding(.bottom, -size * 0.12) // the arc is open at the bottom
        .accessibilityElement()
        .accessibilityLabel("Security score")
        .accessibilityValue(score.map { "\($0) of 1000, \(rating?.label ?? "")" } ?? unrated)
    }

    private func arc(_ end: Double) -> some Shape {
        Circle().inset(by: line / 2).trim(from: 0, to: 0.75 * end).rotation(.degrees(135))
    }

    private nonisolated struct Pointer: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}

/// All passwords by strength in one bar, strongest first. Each part opens its items.
private struct StrengthBreakdown: View {
    let strengths: [PasswordStrength.Score: Set<String>]
    let open: (PasswordStrength.Score) -> Void
    @Environment(\.interface) private var interface

    private var parts: [(score: PasswordStrength.Score, count: Int)] {
        PasswordStrength.Score.allCases.reversed().compactMap { score in
            let count = strengths[score]?.count ?? 0
            return count > 0 ? (score, count) : nil
        }
    }

    var body: some View {
        let parts = parts
        let total = parts.reduce(0) { $0 + $1.count }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Overall password strength").font(interface.font(14, .semibold))
                Spacer()
                Text(total == 1 ? "1 password" : "\(total) passwords").font(interface.font(12.5)).foregroundStyle(.secondary)
            }
            GeometryReader { area in
                // Each part reaches back to the start, so the ends overlap; every one
                // stays wide enough to click.
                let least: CGFloat = 26
                let spare = max(area.size.width - least * CGFloat(parts.count), 0)
                let ends = parts.indices.map { index in
                    parts[...index].reduce(CGFloat(0)) { $0 + least + spare * CGFloat($1.count) / CGFloat(total) }
                }
                ZStack(alignment: .leading) {
                    ForEach(Array(parts.enumerated().reversed()), id: \.element.score) { index, part in
                        Button { open(part.score) } label: {
                            Capsule().fill(Theme.strengthColor(part.score))
                                .frame(width: ends[index], height: interface(18))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(label(part))
                        .accessibilityHidden(true) // the buttons below do the same
                    }
                }
            }
            .frame(height: interface(18))
            HStack(spacing: 14) {
                ForEach(parts, id: \.score) { part in
                    Button { open(part.score) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.strengthColor(part.score)).frame(width: interface(8), height: interface(8))
                            Text(part.score.label)
                            Text("\(part.count)").foregroundStyle(.secondary)
                        }
                        .font(interface.font(12.5))
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(part))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .card()
    }

    private func label(_ part: (score: PasswordStrength.Score, count: Int)) -> String {
        "Show \(part.count) \(part.score.label.lowercased()) \(part.count == 1 ? "password" : "passwords")"
    }
}

/// The sidebar's tower, redrawn for large sizes.
private struct TowerMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 14, y: size.height / 16)
            let stone = Color(.sRGB, red: 0.56, green: 0.62, blue: 0.69)
            context.fill(Path { path in
                for x in [0.6, 5.5, 10.4] { path.addRect(CGRect(x: x, y: 0, width: 3, height: 3)) }
                path.addRect(CGRect(x: 0.6, y: 2.6, width: 12.8, height: 3.2))
                path.move(to: CGPoint(x: 2.8, y: 5.7))
                path.addLine(to: CGPoint(x: 11.2, y: 5.7))
                path.addLine(to: CGPoint(x: 13.2, y: 16))
                path.addLine(to: CGPoint(x: 0.8, y: 16))
                path.closeSubpath()
            }, with: .color(stone))
            context.fill(Path { path in
                path.addArc(center: CGPoint(x: 7, y: 11.4), radius: 2, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                path.addLine(to: CGPoint(x: 9, y: 16))
                path.addLine(to: CGPoint(x: 5, y: 16))
                path.closeSubpath()
            }, with: .color(Color(.sRGB, red: 0.13, green: 0.17, blue: 0.22)))
        }
    }
}

// MARK: - Sub-pages

private struct BackButton: View {
    let action: () -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(interface.font(11, .semibold))
                Text("Watchtower").font(interface.font(13, .medium))
            }
            .foregroundStyle(Theme.link)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to Watchtower")
    }
}

/// Beside the list of an opened card: what's wrong, and for reused and duplicate
/// items which ones belong together.
struct WatchtowerFocusPane: View {
    let check: WatchtowerCheck
    let report: WatchtowerReport
    let items: [ItemSummary]
    let back: () -> Void
    let select: (String) -> Void
    let removeCopies: () -> Void
    @State private var confirmsRemoval = false
    @Environment(\.interface) private var interface

    private var count: Int { report.items(for: check).count }
    /// Nothing found, but the check also didn't finish.
    private var isUnknown: Bool { count == 0 && report.incomplete.contains(check) }

    private var title: String {
        isUnknown ? check.displayName : count == 0 ? check.clearTitle : "\(count) \(check.title(count: count))"
    }

    private var message: String {
        isUnknown ? "This check has not been completed." : count == 0 ? "There’s nothing left to fix here." : check.explanation(count: count)
    }

    private var groups: [[ItemSummary]] {
        let ids = switch check {
        case .reusedPasswords: report.reusedGroups
        case .duplicateItems: report.duplicateGroups
        default: [[String]]()
        }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        return ids
            .filter { !report.items(for: check).isDisjoint(with: $0) }
            .map { $0.compactMap { byID[$0] }.sorted { $0.overview.title.localizedCaseInsensitiveCompare($1.overview.title) == .orderedAscending } }
            .sorted { ($0.count, $1.first?.overview.title ?? "") > ($1.count, $0.first?.overview.title ?? "") }
    }

    var body: some View {
        let groups = groups
        ScrollView {
            // Lazy: there can be hundreds of groups.
            LazyVStack(alignment: .leading, spacing: interface(16)) {
                BackButton(action: back)
                HStack(alignment: .top, spacing: 14) {
                    icon
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(interface.font(20, .bold)).accessibilityAddTraits(.isHeader)
                        Text(message)
                            .font(interface.font(13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if count > 0 && groups.isEmpty {
                            Text("Choose an item from the list to see it.")
                                .font(interface.font(13))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if check == .duplicateItems, count > 0 {
                    Button("Remove Extra Copies…") { confirmsRemoval = true }
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(groupTitle(group))
                            .font(interface.font(11.5, .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.id) { row, item in
                                if row > 0 { Theme.fieldCardBorder.frame(height: 1).padding(.leading, 24 + interface(28)) }
                                Button { select(item.id) } label: { ItemLine(item: item) { ItemChevron() } }.buttonStyle(.plain)
                            }
                        }
                        .card()
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: interface(680), alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.detailBackground)
        .confirmationDialog("Remove the extra copies?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Move to Recently Deleted", role: .destructive, action: removeCopies)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("One of each stays: your favorite, or else the oldest. The others stay in Recently Deleted for 30 days.")
        }
    }

    private var icon: some View {
        Image(systemName: isUnknown ? "questionmark" : count == 0 ? "checkmark" : check.symbol)
            .font(interface.font(20))
            .foregroundStyle(.white)
            .frame(width: interface(44), height: interface(44))
            .background(isUnknown ? Theme.color(token: "orange") : count == 0 ? Theme.color(token: "green") : check.color,
                        in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private func groupTitle(_ group: [ItemSummary]) -> String {
        check == .reusedPasswords ? "\(group.count) ITEMS SHARE A PASSWORD" : "\(group.count) IDENTICAL ITEMS"
    }
}

private struct ItemChevron: View {
    @Environment(\.interface) private var interface

    var body: some View {
        Image(systemName: "chevron.right").font(interface.font(10, .semibold)).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

private struct ItemLine<Trailing: View>: View {
    let item: ItemSummary
    var detail: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 12) {
            ItemIconView(summary: item, size: interface(28)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.overview.title.isEmpty ? "Untitled" : item.overview.title)
                    .font(interface.font(14))
                    .lineLimit(1)
                let second = detail ?? item.overview.subtitle
                if !second.isEmpty {
                    Text(second).font(interface.font(12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(height: interface(50))
        .contentShape(Rectangle())
    }
}

/// Alerts the user chose to ignore, each with a way back.
struct WatchtowerIgnoredPage: View {
    let alerts: [(item: ItemSummary, check: WatchtowerCheck)]
    let back: () -> Void
    let restore: (ItemSummary, WatchtowerCheck) -> Void

    var body: some View {
        Subpage(
            title: "Ignored Alerts",
            message: alerts.isEmpty ? "You aren’t ignoring any alerts."
                : "Watchtower keeps quiet about these. Restore one to be told again if the problem is still there.",
            count: alerts.count, back: back
        ) { index in
            let alert = alerts[index]
            ItemLine(item: alert.item, detail: alert.check.title(count: 1)) {
                Button("Restore") { restore(alert.item, alert.check) }
                    .accessibilityLabel("Restore \(alert.check.title(count: 1)) for \(alert.item.overview.title)")
            }
        }
    }
}

/// All passwords of one strength, opened from the bar.
struct WatchtowerStrengthPage: View {
    let score: PasswordStrength.Score
    let items: [ItemSummary]
    let back: () -> Void
    let select: (String) -> Void

    var body: some View {
        let items = items.sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
        Subpage(
            title: items.isEmpty ? "No \(score.label.lowercased()) passwords"
                : "\(items.count) \(score.label) \(items.count == 1 ? "Password" : "Passwords")",
            message: items.isEmpty ? "" : score >= .good ? "Hard to guess." : "A generated password would be harder to guess.",
            count: items.count, back: back
        ) { index in
            Button { select(items[index].id) } label: { ItemLine(item: items[index]) { ItemChevron() } }.buttonStyle(.plain)
        }
    }
}

/// A page inside Watchtower: a way back, a title, and rows in one card.
private struct Subpage<Row: View>: View {
    let title: String
    let message: String
    let count: Int
    let back: () -> Void
    @ViewBuilder let row: (Int) -> Row
    @Environment(\.interface) private var interface

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton(action: back)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(interface.font(20, .bold)).accessibilityAddTraits(.isHeader)
                    Text(message)
                        .font(interface.font(13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if count > 0 {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { index in
                            if index > 0 { Theme.fieldCardBorder.frame(height: 1).padding(.leading, 24 + interface(28)) }
                            row(index)
                        }
                    }
                    .card()
                }
            }
            .padding(24)
            .frame(maxWidth: interface(680), alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.detailBackground)
    }
}
