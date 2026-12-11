import AppKit
import Charts
import SwiftUI
import KestrelCore

/// Gebruik (Gebruik.html; spec, *Toezicht en Gebruik*): estimated costs or tokens per day and model, per project, the
/// heaviest agents apart, per agent with a main agent's agents and helper agents added up, the 5-hour and weekly limit
/// and what Kestrel does near them. CSV export.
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

        /// The same as text, inside other texts.
        var name: String {
            switch self {
            case .week: String(localized: "7 dagen")
            case .month: String(localized: "30 dagen")
            case .all: String(localized: "Alles")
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
    /// Rows of *Per agent* opened or closed by hand, against their default (the most expensive main agent is open).
    @State private var toggled: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                Text("Bedragen zijn geschat: wat het werk via de API gekost zou hebben, uit total_cost_usd van Claude Code. Met een abonnement betaal je dat niet per beurt, maar zo zie je wat zwaar en licht werk is.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let report, let today {
                    let projects = report.perAgent()
                    tiles(report, today: today)
                    chart(report)
                    HStack(alignment: .top, spacing: 16) {
                        places(report, projects: projects)
                        heaviest(report)
                    }
                    perAgent(projects)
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
                 detail: String(localized: "\(counts.projects) projecten · \(counts.agents) agents"))
            Tile(title: Text("Vandaag"), value: value(today.total(measure)),
                 detail: [String(localized: "\(model.workspace.busyCount) bezig"),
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

    /// Projects and agents (one per worktree) that cost something in this period.
    static func counts(_ report: CostReport) -> (projects: Int, agents: Int) {
        var projects = Set<Int64>(), agents = Set<Int64>()
        let sessions = Dictionary(report.data.sessions.compactMap { s in s.id.map { ($0, s) } }) { a, _ in a }
        for sessionId in Set(report.data.costs.map(\.sessionId)) {
            if let project = report.project(ofSession: sessionId) { projects.insert(project) }
            if let worktree = sessions[sessionId]?.worktreeId { agents.insert(worktree) }
        }
        return (projects.count, agents.count)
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

    private func places(_ report: CostReport, projects: [CostReport.ProjectCost]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Per project").fontWeight(.semibold)
                    Spacer()
                    Text(range.title).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(projects) { project in
                    place(project.name, detail: projectDetail(project), project.total.value(measure))
                }
                if measure == .cost, report.supervisorTotal > 0 {
                    place(String(localized: "Toezicht"), detail: String(localized: "overzicht en meldingen"), report.supervisorTotal)
                }
                let rest = report.unplaced(measure)
                if rest > 0 { place(String(localized: "Overig"), detail: String(localized: "agents zonder project"), rest) }
                if report.total(measure) == 0 { Text("Nog niets gemeten.").foregroundStyle(.secondary) }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
    }

    private func place(_ name: String, detail: String, _ amount: Double) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).fontWeight(.medium).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(value(amount)).monospacedDigit()
        }
        .font(.callout)
    }

    /// "10 agents · 3 bezig · 1 fout": the agents that used something, and how those that are still there are doing.
    private func projectDetail(_ project: CostReport.ProjectCost) -> String {
        let agents = (project.agents + project.earlier).reduce(0) { $0 + 1 + $1.agentCount }
        let states = model.workspace.project(project.projectId)?.nodes.map(\.state) ?? []
        let busy = states.filter { $0 == .running }.count
        let failed = states.filter { $0 == .failed }.count
        var parts = [agents == 1 ? String(localized: "1 agent") : String(localized: "\(agents) agents")]
        if busy > 0 { parts.append(String(localized: "\(busy) bezig")) }
        if failed > 0 { parts.append(String(localized: "\(failed) fout")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Heaviest agents

    private func heaviest(_ report: CostReport) -> some View {
        let agents = report.heaviestAgents(limit: 5)
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Zwaarste agents").fontWeight(.semibold)
                    Spacer()
                    Text("\(range.name), per agent apart").font(.callout).foregroundStyle(.secondary)
                }
                if agents.isEmpty {
                    Text("Nog niets gemeten.").foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        columnHeads
                        ForEach(agents) { agent in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(agent.name).lineLimit(1)
                                    Text([agent.projectName, agent.children.isEmpty ? state(agent)
                                          : String(localized: "zelf, zonder zijn agents")].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                models(agent.models)
                                Text(Money.format(agent.own.cost)).monospacedDigit()
                                Text(Self.tokens(Double(agent.own.tokens))).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }
                }
                if let helper = report.thriftyHelper() {
                    Text("Hulpagents op Haiku lezen veel voor weinig geld: \(helper.name) las \(Self.tokens(Double(helper.total.tokens))) tokens voor \(Money.format(helper.total.cost)).")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
    }

    private var columnHeads: some View {
        GridRow {
            Text("Agent"); Text("Model")
            Text("Kosten").gridColumnAlignment(.trailing)
            Text("Tokens").gridColumnAlignment(.trailing)
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func models(_ models: [ModelChoice]) -> some View {
        HStack(spacing: 3) { ForEach(models) { ModelChip(model: $0) } }
    }

    /// "bezig", "PR #42", "gemerged", "opgeruimd" for an agent; "hulpagent · klaar" for a helper agent.
    private func state(_ agent: CostReport.AgentCost) -> String {
        guard let worktreeId = agent.worktreeId else {
            guard case .helper(let sessionId, let taskId) = agent.kind else { return "" }
            let status = report?.data.agentRuns.first { $0.sessionId == sessionId && $0.taskId == taskId }?.status
            let text: String? = switch status {
            case .running: String(localized: "bezig")
            case .done: String(localized: "klaar")
            case .failed: String(localized: "fout")
            case .stopped: String(localized: "gestopt")
            case nil: nil
            }
            return [String(localized: "hulpagent"), text].compactMap { $0 }.joined(separator: " · ")
        }
        if agent.status == .removed { return String(localized: "opgeruimd") }
        guard let node = model.workspace.node(worktreeId: worktreeId) else { return "" }
        if let pr = node.prNumber, node.state == .prOpen || node.state == .done || node.state == .review {
            return String(localized: "PR #\(pr)")
        }
        return node.state.displayName.lowercased()
    }

    // MARK: Per agent

    private enum AgentRow: Identifiable {
        case project(CostReport.ProjectCost)
        case agent(CostReport.AgentCost, depth: Int, open: Bool)
        case earlier(CostReport.ProjectCost)

        var id: String {
            switch self {
            case .project(let project): "project:\(project.projectId)"
            case .agent(let agent, _, _): agent.id
            case .earlier(let project): "earlier:\(project.projectId)"
            }
        }
    }

    private func isOpen(_ id: String, default open: Bool) -> Bool { open != toggled.contains(id) }

    private func toggle(_ id: String) {
        if toggled.contains(id) { toggled.remove(id) } else { toggled.insert(id) }
    }

    /// The rows that show: a project, its main agents and what is opened below them, then its earlier agents.
    private func rows(_ projects: [CostReport.ProjectCost]) -> [AgentRow] {
        let first = projects.first?.agents.first?.id
        var rows: [AgentRow] = []
        func add(_ agent: CostReport.AgentCost, depth: Int) {
            let open = isOpen(agent.id, default: agent.id == first)
            rows.append(.agent(agent, depth: depth, open: open))
            guard open else { return }
            for child in agent.children { add(child, depth: depth + 1) }
        }
        for project in projects {
            rows.append(.project(project))
            for agent in project.agents { add(agent, depth: 1) }
            if !project.earlier.isEmpty {
                let row = AgentRow.earlier(project)
                rows.append(row)
                if isOpen(row.id, default: false) { for agent in project.earlier { add(agent, depth: 2) } }
            }
        }
        return rows
    }

    private func perAgent(_ projects: [CostReport.ProjectCost]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Per agent").fontWeight(.semibold)
                    Text("\(range.name) · een hoofdagent telt zijn agents en hulpagents mee")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if projects.isEmpty {
                    Text("Nog niets gemeten.").foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                        columnHeads
                        ForEach(rows(projects)) { row in
                            agentRow(row)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func agentRow(_ row: AgentRow) -> some View {
        switch row {
        case .project(let project):
            GridRow {
                Text(project.name).fontWeight(.semibold).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: 1, height: 1)
                Text(Money.format(project.total.cost)).fontWeight(.semibold).monospacedDigit()
                Text(Self.tokens(Double(project.total.tokens))).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.top, 4)
        case .agent(let agent, let depth, let open):
            GridRow {
                disclosure(id: agent.id, open: open, canOpen: !agent.children.isEmpty,
                           depth: depth, title: agent.name, detail: detail(agent))
                models(agent.models)
                Text(Money.format(agent.total.cost)).monospacedDigit()
                Text(Self.tokens(Double(agent.total.tokens))).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
        case .earlier(let project):
            GridRow {
                disclosure(id: row.id, open: isOpen(row.id, default: false), canOpen: true, depth: 1,
                           title: String(localized: "Eerdere agents · \(project.earlier.count)"),
                           detail: String(localized: "gemerged en opgeruimd"))
                models(project.earlierModels)
                Text(Money.format(project.earlierTotal.cost)).monospacedDigit()
                Text(Self.tokens(Double(project.earlierTotal.tokens))).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    private func disclosure(id: String, open: Bool, canOpen: Bool, depth: Int, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Group {
                if canOpen {
                    Button { toggle(id) } label: {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? Text("Inklappen") : Text("Uitklappen"))
                } else {
                    // Keeps the baseline of the row the same as one with an arrow.
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).hidden()
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.leading, CGFloat(depth - 1) * 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "bezig · zelf $6,40 · 2 agents, 3 hulpagents opgeteld".
    private func detail(_ agent: CostReport.AgentCost) -> String {
        var parts = [state(agent)]
        guard !agent.isHelper, !agent.children.isEmpty else { return parts.filter { !$0.isEmpty }.joined(separator: " · ") }
        parts.append(String(localized: "zelf \(Money.format(agent.own.cost))"))
        let agents = agent.agentCount == 1 ? String(localized: "1 agent") : String(localized: "\(agent.agentCount) agents")
        let helpers = agent.helperCount == 1 ? String(localized: "1 hulpagent") : String(localized: "\(agent.helperCount) hulpagents")
        switch (agent.agentCount, agent.helperCount) {
        case (0, _): parts.append(helpers)
        case (_, 0): parts.append(String(localized: "\(agents) opgeteld"))
        default: parts.append(String(localized: "\(agents), \(helpers) opgeteld"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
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
                        Text(settings.limitWarn ? "melding, en Toezicht noemt de zwaarste agents" : "uit: geen melding")
                            .foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Bij \(settings.limitHoldPercent)%").fontWeight(.medium)
                        Text(settings.limitHold ? "geen nieuwe agents starten; lopende maken hun beurt af" : "uit: nieuwe agents starten gewoon")
                            .foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Limiet bereikt").fontWeight(.medium)
                        Text(settings.atLimit == .waitForReset ? "agents wachten en gaan na de reset vanzelf verder"
                             : "alle agents pauzeren tot jij ze hervat")
                            .foregroundStyle(.secondary)
                    }
                    GridRow {
                        Text("Weeklimiet boven \(settings.weekHoldPercent)%").fontWeight(.medium)
                        Text("geen nieuwe agents starten").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                Text("De benutting komt uit de rate_limit_events van Claude Code. Dezelfde keuzes staan in Instellingen › Agents.")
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
