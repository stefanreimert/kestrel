import AppKit
import Charts
import SwiftUI
import KestrelCore

/// Gebruik en limieten (Gebruik.html; PLAN fase 9 task 8): estimated costs or tokens per day and model, per project
/// and area, the heaviest agents, the 5-hour and weekly limit and what Kestrel does near them. CSV export.
struct UsageView: View {
    enum Range: Hashable, CaseIterable {
        case week, month, all

        var days: Int? {
            switch self {
            case .week: 7
            case .month: 30
            case .all: nil
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .week: "7 dagen"
            case .month: "30 dagen"
            case .all: "Alles"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var range = Range.month
    @State private var measure = CostReport.Measure.cost
    @State private var report: CostReport?
    @State private var today: CostReport?
    @State private var selectedDay: Date?
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                Text("Bedragen zijn geschat: wat het werk via de API gekost zou hebben, uit total_cost_usd van Claude Code. Met een abonnement betaal je dat niet per beurt, maar zo zie je wat zwaar en licht werk is.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let report, let today {
                    tiles(report, today: today)
                    chart(report)
                    HStack(alignment: .top, spacing: 16) {
                        places(report)
                        heaviest(report)
                    }
                    limits
                } else if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(24)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: Reload(range: range, total: model.costs.total)) { load() }
    }

    private struct Reload: Equatable {
        var range: Range
        var total: Double
    }

    private func load() {
        guard let database = model.database else { return }
        let calendar = Calendar.current
        let start = range.days.flatMap { calendar.date(byAdding: .day, value: -($0 - 1), to: calendar.startOfDay(for: Date())) }
        do {
            report = CostReport(try database.costData(since: start))
            today = CostReport(try database.costData(since: calendar.startOfDay(for: Date())))
            loadError = nil
        } catch {
            report = nil
            loadError = String(localized: "Kestrel kon de kosten niet lezen: \(error.localizedDescription)")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Crumb(parts: [String(localized: "Alle projecten")])
                Text("Gebruik").font(.title2.weight(.semibold))
            }
            Spacer()
            Picker("Periode", selection: $range) {
                ForEach(Range.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Picker("Eenheid", selection: $measure) {
                Text("Kosten").tag(CostReport.Measure.cost)
                Text("Tokens").tag(CostReport.Measure.tokens)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("CSV…", action: exportCSV)
                .help("Alle kosten van deze periode als CSV, per beurt, agent en model")
                .disabled(report == nil)
        }
    }

    private func value(_ number: Double) -> String {
        measure == .cost ? Money.format(number) : Self.tokens(number)
    }

    /// "4,1M", "850k", "120".
    static func tokens(_ value: Double) -> String {
        if value >= 1_000_000 { return (value / 1_000_000).formatted(.number.precision(.fractionLength(1))) + "M" }
        if value >= 1_000 { return (value / 1_000).formatted(.number.precision(.fractionLength(0))) + "k" }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    // MARK: Tiles

    private func tiles(_ report: CostReport, today: CostReport) -> some View {
        let counts = Self.counts(report)
        let limit = model.sessions?.rateLimit
        return HStack(alignment: .top, spacing: 12) {
            Tile(title: Text(range.title), value: value(report.total(measure)),
                 detail: String(localized: "\(counts.projects) projecten · \(counts.goals) doelen · \(counts.features) eigen features"))
            Tile(title: Text("Vandaag"), value: value(today.total(measure)),
                 detail: [String(localized: "\(model.workspace.busyCount) agents bezig"),
                          String(localized: "Toezicht \(Money.format(today.supervisorTotal))")].joined(separator: " · "))
            Tile(title: Text("5-uurslimiet"), value: limit?.fiveHourUtilization.map(Self.percent) ?? "—",
                 detail: limit?.fiveHourResetsAt.map(Self.reset) ?? String(localized: "nog geen gegevens van Claude Code"),
                 tint: tint(limit?.fiveHourUtilization, warn: model.settings.supervision.limitWarnPercent))
            Tile(title: Text("Weeklimiet"), value: limit?.sevenDayUtilization.map(Self.percent) ?? "—",
                 detail: limit?.sevenDayResetsAt.map { String(localized: "reset \($0.formatted(.dateTime.weekday(.wide).hour().minute()))") }
                     ?? String(localized: "nog geen gegevens van Claude Code"),
                 tint: tint(limit?.sevenDayUtilization, warn: model.settings.supervision.weekHoldPercent))
        }
    }

    private func tint(_ used: Double?, warn: Int) -> Color? {
        guard let used, used * 100 >= Double(warn) else { return nil }
        return .signalOrange
    }

    static func percent(_ used: Double) -> String { "\(Int((used * 100).rounded()))%" }

    /// "reset over 2 u 10 min · om 14:00".
    static func reset(_ date: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSinceNow / 60))
        let wait = minutes >= 60 ? String(localized: "\(minutes / 60) u \(minutes % 60) min") : String(localized: "\(minutes) min")
        return String(localized: "reset over \(wait) · om \(date.formatted(date: .omitted, time: .shortened))")
    }

    /// Projects, goals and own features that cost something in this period.
    static func counts(_ report: CostReport) -> (projects: Int, goals: Int, features: Int) {
        var projects = Set<Int64>(), goals = Set<Int64>(), features = Set<Int64>()
        let sessions = Dictionary(report.data.sessions.compactMap { s in s.id.map { ($0, s) } }) { a, _ in a }
        let goalWorktrees = Set(report.data.tasks.compactMap(\.worktreeId))
        for sessionId in Set(report.data.costs.map(\.sessionId)) {
            let place = report.place(ofSession: sessionId)
            if let project = place.projectId { projects.insert(project) }
            if let goal = place.goalId {
                goals.insert(goal)
            } else if let worktree = sessions[sessionId]?.worktreeId, !goalWorktrees.contains(worktree) {
                features.insert(worktree)
            }
        }
        return (projects.count, goals.count, features.count)
    }

    // MARK: Chart

    private struct Segment: Identifiable {
        var day: Date
        var model: ModelChoice
        var start: Double
        var end: Double
        var value: Double
        var id: String { "\(day.timeIntervalSince1970)-\(model.rawValue)" }
    }

    /// Stacked per day, Opus at the bottom, with a small gap between the parts.
    private func segments(_ perDay: [Date: [ModelChoice: Double]], gap: Double) -> [Segment] {
        var result: [Segment] = []
        for (day, values) in perDay {
            var base = 0.0
            for model in ModelChoice.allCases {
                let value = values[model] ?? 0
                guard value > 0 else { continue }
                let end = base + value
                result.append(Segment(day: day, model: model, start: base, end: max(base, end - gap), value: value))
                base = end
            }
        }
        return result
    }

    private func chart(_ report: CostReport) -> some View {
        let perDay = report.perDay(measure)
        let totals = report.perModel(measure)
        let highest = perDay.values.map { $0.values.reduce(0, +) }.max() ?? 0
        let parts = segments(perDay, gap: highest * 0.006)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(measure == .cost ? "Kosten per dag, per model" : "Tokens per dag, per model").fontWeight(.semibold)
                    Text(range == .all ? String(localized: "alles") : String(localized: "laatste \(range.days ?? 0) dagen"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    // The legend, with the totals: the table view of the chart.
                    ForEach(ModelChoice.allCases) { choice in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(choice.chartColor).frame(width: 10, height: 10)
                            Text(choice.shortName)
                            Text(value(totals[choice] ?? 0)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
                if perDay.isEmpty {
                    Text("Nog niets gemeten in deze periode.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Chart {
                        ForEach(parts) { part in
                            BarMark(x: .value("Dag", part.day, unit: .day),
                                    yStart: .value("Van", part.start), yEnd: .value("Tot", part.end), width: .ratio(0.7))
                                .foregroundStyle(part.model.chartColor)
                                .cornerRadius(2)
                        }
                        if let selectedDay {
                            RuleMark(x: .value("Dag", selectedDay, unit: .day))
                                .foregroundStyle(Color.secondary.opacity(0.35))
                                .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                    tooltip(day: selectedDay, values: perDay[Calendar.current.startOfDay(for: selectedDay)] ?? [:])
                                }
                        }
                    }
                    .chartXSelection(value: $selectedDay)
                    .chartYAxis {
                        AxisMarks(position: .leading) { mark in
                            AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                            AxisValueLabel {
                                if let number = mark.as(Double.self) { Text(value(number)) }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: range == .week ? 1 : 5)) {
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    }
                    .frame(height: 220)
                }
            }
            .padding(14)
        }
    }

    private func tooltip(day: Date, values: [ModelChoice: Double]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(day.formatted(date: .abbreviated, time: .omitted)).fontWeight(.semibold)
            ForEach(ModelChoice.allCases) { choice in
                if let amount = values[choice], amount > 0 {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(choice.chartColor).frame(width: 8, height: 8)
                        Text(choice.shortName)
                        Spacer(minLength: 12)
                        Text(value(amount)).monospacedDigit()
                    }
                }
            }
            Divider()
            HStack {
                Text("Samen")
                Spacer(minLength: 12)
                Text(value(values.values.reduce(0, +))).monospacedDigit()
            }
        }
        .font(.caption)
        .padding(8)
        .frame(minWidth: 150)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    // MARK: Places

    private func places(_ report: CostReport) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Per project en onderdeel").fontWeight(.semibold).padding(.bottom, 4)
                ForEach(model.projects) { project in
                    let total = project.id.map { report.project($0, measure) } ?? 0
                    if total > 0 {
                        row(project.name, total, bold: true)
                        ForEach(model.areas.filter { $0.projectId == project.id }) { area in
                            let amount = area.id.map { report.area($0, measure) } ?? 0
                            if amount > 0 { row(area.displayName, amount).padding(.leading, 14) }
                        }
                    }
                }
                if measure == .cost, report.supervisorTotal > 0 { row(String(localized: "Toezicht"), report.supervisorTotal, bold: true) }
                let rest = report.unplaced(measure)
                if rest > 0 { row(String(localized: "Overig"), rest, bold: true) }
                if report.total(measure) == 0 { Text("Nog niets gemeten.").foregroundStyle(.secondary) }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ name: String, _ amount: Double, bold: Bool = false) -> some View {
        HStack {
            Text(name).fontWeight(bold ? .medium : .regular).lineLimit(1)
            Spacer()
            Text(value(amount)).monospacedDigit().foregroundStyle(bold ? .primary : .secondary)
        }
        .font(.callout)
    }

    // MARK: Heaviest agents

    private func heaviest(_ report: CostReport) -> some View {
        let agents = report.heaviestAgents(limit: 6)
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Zwaarste agents").fontWeight(.semibold)
                    Spacer()
                    Text(range.title).font(.callout).foregroundStyle(.secondary)
                }
                if agents.isEmpty {
                    Text("Nog niets gemeten.").foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        GridRow {
                            Text("Agent"); Text("Model")
                            Text("Kosten").gridColumnAlignment(.trailing)
                            Text("Tokens").gridColumnAlignment(.trailing)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(agents) { agent in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(agent.name).lineLimit(1)
                                    if !agent.context.isEmpty {
                                        Text(agent.context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Text(agent.models.map(\.shortName).joined(separator: " → ")).foregroundStyle(.secondary)
                                Text(Money.format(agent.costUsd)).monospacedDigit()
                                Text(Self.tokens(Double(agent.tokens))).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Limits

    private var limits: some View {
        let settings = model.settings.supervision
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Bij het limiet").fontWeight(.semibold)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Bij \(settings.limitWarnPercent)% van het 5-uurslimiet").fontWeight(.medium)
                        Text("melding, en Toezicht noemt de zwaarste agents").foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Bij \(settings.limitHoldPercent)%").fontWeight(.medium)
                        Text("geen nieuwe agents starten; lopende maken hun beurt af").foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Limiet bereikt").fontWeight(.medium)
                        Text("agents wachten en gaan na de reset vanzelf verder").foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Weeklimiet boven \(settings.weekHoldPercent)%").fontWeight(.medium)
                        Text("alleen doelen die je vastzet laten doorgaan").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                Text("De benutting komt uit de rate_limit_events van Claude Code. De grenzen stel je in bij Instellingen › Toezicht.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        }
    }

    // MARK: Export

    private func exportCSV() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "kestrel-gebruik.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.csv().write(to: url, atomically: true, encoding: .utf8)
            model.show(String(localized: "Gebruik bewaard in \(url.lastPathComponent)."))
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

/// One figure in the row at the top: a title, a big value and a line under it.
private struct Tile: View {
    var title: Text
    var value: String
    var detail: String
    var tint: Color?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                title.font(.callout).foregroundStyle(.secondary)
                Text(value).font(.title.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(tint ?? .primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
    }
}

extension ModelChoice {
    /// The colour of the model in Gebruik: validated for colour blindness on the light and dark surface.
    var chartColor: Color {
        switch self {
        case .opus: .dynamic(light: 0xB03AA8, dark: 0xD672CC)
        case .sonnet: .dynamic(light: 0x2A78D8, dark: 0x3070DC)
        case .haiku: .dynamic(light: 0x109A78, dark: 0x2DB592)
        }
    }
}
