import AppKit
import SwiftUI
import KestrelCore

/// Instellingen › Koppelingen (Besluiten, *Koppelingen en inloggen*): what Claude Code is connected to, for every agent
/// the same, and logging in without a terminal.
struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if let connections = model.connections {
                Section {
                    rows(connections)
                } header: {
                    HStack {
                        Text("Koppelingen")
                        Spacer()
                        if connections.isRefreshing { ProgressView().controlSize(.small) }
                        Button("Opnieuw controleren") { Task { await connections.checkAgain() } }
                            .controlSize(.small)
                            .disabled(connections.isRefreshing)
                    }
                } footer: {
                    Caption("Elke agent kan deze koppelingen gebruiken, behalve in een repo die je niet vertrouwt. Claude Code bewaart de logins; Kestrel ziet ze niet. Een nieuwe koppeling voeg je toe op claude.ai. Servers uit een repo zelf (.mcp.json) staan hier niet bij. De projectchat leest er alleen, en vraagt je eerst per project of dat mag.")
                }
                Section {
                    Button("Connectors beheren op claude.ai…") { NSWorkspace.shared.open(Self.claudeAI) }
                        .buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 460)
        .task { await model.connections?.refresh() }
    }

    static let claudeAI = URL(string: "https://claude.ai/settings/connectors")!

    @ViewBuilder private func rows(_ connections: Connections) -> some View {
        if let problem = connections.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.signalOrange)
        }
        if connections.isShellUnread {
            Label("Kestrel kon de omgeving van je shell niet lezen. Een server die daar een programma of sleutel uit nodig heeft, werkt nu misschien niet. Kijk de startbestanden van je shell na en controleer opnieuw.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.signalOrange)
        }
        if connections.all.isEmpty, connections.problem == nil {
            Text(connections.hasLoaded ? "Claude Code heeft nog geen koppelingen." : "Claude Code vragen…")
                .foregroundStyle(.secondary)
        }
        ForEach(connections.all) { connection in
            ConnectionRow(connection: connection, connections: connections)
        }
    }
}

private struct ConnectionRow: View {
    var connection: Connection
    var connections: Connections

    private var login: Connections.Login? { connections.logins[connection.name] }

    var body: some View {
        LabeledContent {
            if login?.isBusy == true {
                LoginProgress(name: connection.name, connections: connections)
            } else {
                switch connection.status {
                case .needsLogin:
                    Button("Inloggen") { connections.logIn(connection.name) }
                case .failed:
                    Button("Opnieuw proberen") { connections.logIn(connection.name) }
                case .connected where connection.canLogOut:
                    Button("Uitloggen") { Task { await connections.logOut(connection.name) } }
                case .connected, .pending, .disabled:
                    EmptyView()
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(verbatim: connection.displayName)
            }
            Text(verbatim: detail)
            if let confirmation = connections.confirmations[connection.name] {
                Text(verbatim: confirmation.text).foregroundStyle(.signalGreen)
            }
            if case .failed(let message) = login {
                Text(verbatim: message).foregroundStyle(.signalRed)
            }
        }
    }

    private var tint: Color {
        switch connection.status {
        case .connected: .signalGreen
        case .needsLogin: .signalOrange
        case .failed: .signalRed
        case .pending, .disabled: .secondary
        }
    }

    private var detail: String {
        var parts = [connection.status.displayName]
        if connection.status == .connected { parts.append(String(localized: "\(connection.toolCount) tools")) }
        if case .failed(let message?) = connection.status { parts.append(message) }
        parts.append(connection.isClaudeAI ? "claude.ai" : String(localized: "MCP-server"))
        return parts.joined(separator: " · ")
    }
}

/// "Wacht op je browser…", with *Opnieuw openen* and *Annuleren*.
private struct LoginProgress: View {
    var name: String
    var connections: Connections

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if case .inBrowser = connections.logins[name] {
                Text("Wacht op je browser…").foregroundStyle(.secondary)
                Button("Opnieuw openen") { connections.reopenLogin(name) }
            } else {
                Text("Verbinden…").foregroundStyle(.secondary)
            }
            Button("Annuleren") { connections.cancelLogin(name) }
        }
    }
}

/// An agent that waits for a login (tool `connect`): log in here, or let it go on without.
struct LoginCard: View {
    var session: Session
    var request: LoginRequest

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(Color.signalOrange).frame(width: 8, height: 8)
                Text("Inloggen bij \(request.displayName)").fontWeight(.semibold)
                Text(request.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
            }
            Text(session.isProjectChat
                ? "De projectchat heeft deze koppeling nodig. Je logt in via je browser; daarna gaat hij vanzelf verder."
                : "De agent heeft deze koppeling nodig. Je logt in via je browser; daarna gaat hij vanzelf verder.")
                .fixedSize(horizontal: false, vertical: true)
            if let connections = model.connections {
                if case .failed(let message) = connections.logins[request.connection] {
                    Text(verbatim: message).foregroundStyle(.signalRed).fixedSize(horizontal: false, vertical: true)
                }
                FlowLayout(spacing: 8) {
                    if connections.logins[request.connection]?.isBusy == true {
                        LoginProgress(name: request.connection, connections: connections)
                    } else {
                        Button("Inloggen") { connections.logIn(request.connection, sessionId: session.id) }
                            .buttonStyle(.borderedProminent)
                        Button("Zonder verdergaan") {
                            if let id = session.id { model.sessions?.declineLogin(id) }
                        }
                        .help("Claude hoort dat je nu niet inlogt en gaat verder zonder deze koppeling")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.signalOrange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.signalOrange.opacity(0.35)))
        .padding(.top, 4)
    }
}
