import SwiftUI
import KestrelCore

/// The board (PLAN fase 7): the features in view per status, in the columns Gepland, Bezig,
/// Wacht op jou, Review, and PR en klaar. A card opens its feature in the tree.
struct BoardView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    private static let spacing: CGFloat = 12

    var body: some View {
        let columns = workspace.board(nodes)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text("Features per status · klik een kaart om hem in de boom te openen")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            GeometryReader { proxy in
                let count = CGFloat(BoardColumn.allCases.count)
                let width = max(150, (proxy.size.width - 40 - Self.spacing * (count - 1)) / count)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(BoardColumn.allCases) { column in
                            columnView(column, cards: columns[column] ?? [])
                                .frame(width: width)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                    .frame(minHeight: proxy.size.height, alignment: .top)
                }
            }
        }
    }

    private var title: String {
        switch model.scope {
        case .toezicht, .inbox, .usage: String(localized: "Alle projecten")
        case .project(let id): workspace.project(id)?.project.name ?? ""
        case .area(let id): workspace.area(id)?.area.displayName ?? ""
        }
    }

    private var nodes: [AgentNode] {
        switch model.scope {
        case .toezicht, .inbox, .usage: workspace.projects.flatMap(\.nodes)
        case .project(let id): workspace.project(id)?.nodes ?? []
        case .area(let id): workspace.area(id)?.nodes ?? []
        }
    }

    private func columnView(_ column: BoardColumn, cards: [AgentNode]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(column.displayName).font(.callout.weight(.semibold))
                Spacer()
                Text("\(cards.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 4)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(cards) { node in
                        card(node)
                    }
                    if cards.isEmpty {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(height: 48)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func card(_ node: AgentNode) -> some View {
        Button {
            model.reveal(node)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    StateDot(state: node.state).padding(.top, 4)
                    Text(node.title).fontWeight(.medium).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                Text(subline(node))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(owner(node))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let model = node.model { ModelChip(model: model) }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(node.state == .waiting ? Color.signalOrange.opacity(0.6) : Color(nsColor: .separatorColor)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(node.branch ?? "")
    }

    /// "Users · ◌ Bash(npm test)" or "Users · PR open".
    private func subline(_ node: AgentNode) -> String {
        let area = workspace.area(node.areaId)?.area.displayName ?? ""
        return [area, node.now.map { "◌ " + $0 } ?? node.state.displayName].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func owner(_ node: AgentNode) -> String {
        if let goalId = node.goalId, let goal = workspace.node(id: "goal-\(goalId)") {
            return String(localized: "Doel: \(goal.title)")
        }
        return String(localized: "Eigen feature")
    }
}
