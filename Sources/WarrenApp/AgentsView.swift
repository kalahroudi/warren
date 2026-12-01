// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

struct AgentsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var agents: AgentsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Agents",
                           subtitle: "Warren speaks MCP, so Claude Code, Cursor and friends can run your local stack.",
                           preview: !agents.enabled)
                if agents.enabled {
                    LiveAgents(agents: agents)
                } else {
                    DemoAgents(info: model.snapshot.agents)
                }
            }
            .padding(24)
        }
        .onAppear { agents.reload() }
        // Activity arrives from agent processes; refresh it only while this page is on screen.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                agents.reload()
            }
        }
    }
}

private struct LiveAgents: View {
    @ObservedObject var agents: AgentsModel

    var body: some View {
        if let message = agents.message {
            HStack {
                Text(message).font(.system(size: 12.5))
                Spacer()
                Button("Dismiss") { agents.message = nil }.buttonStyle(.borderless)
            }
            .padding(10)
            .background(Color.warrenCard, in: RoundedRectangle(cornerRadius: 8))
        }
        if !agents.pending.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Waiting for you").font(.system(size: 14.5, weight: .semibold))
                    ForEach(agents.pending) { request in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(request.title).font(.system(size: 13, weight: .medium))
                                Text("\(request.client) · \(request.tool)").font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Deny") { agents.answer(request, approved: false) }
                            Button("Allow") { agents.answer(request, approved: true) }
                        }
                    }
                }
            }
        }
        HStack(alignment: .top, spacing: 14) {
            ServerCard(agents: agents)
            PermissionsCard(agents: agents)
        }
        ActivityCard(entries: agents.activity)
    }
}

private struct ServerCard: View {
    @ObservedObject var agents: AgentsModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    StatusDot(running: agents.commandInstalled)
                    Text("MCP server").font(.system(size: 14.5, weight: .semibold))
                }
                Text("Agents start it when they need it; nothing runs in between.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                HStack {
                    Text(agents.command.line).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(agents.command.line, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy the command, for an agent app Warren does not set up itself")
                }
                if !agents.commandInstalled {
                    Text("The warren command is missing from this build, so agents cannot start the server.")
                        .font(.system(size: 11.5)).foregroundStyle(.orange)
                }
                SectionLabel(text: "Agent apps")
                ForEach(agents.clients) { client in
                    ClientRow(client: client, busy: agents.busy == client.kind,
                              setUp: { agents.setUp(client.kind) }, remove: { agents.setUp(client.kind, remove: true) })
                }
                if agents.clients.isEmpty {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }
}

private struct ClientRow: View {
    let client: AgentClientStatus
    let busy: Bool
    let setUp: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack {
            StatusDot(running: client.state == .setUp)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.kind.name).font(.system(size: 13))
                Text(client.location).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if busy {
                ProgressView().controlSize(.small)
            } else {
                switch client.state {
                case .notInstalled:
                    Text("not installed").font(.system(size: 12)).foregroundStyle(.secondary)
                case .notSetUp:
                    Button("Set up", action: setUp)
                case .setUp:
                    Menu("Set up") {
                        Button("Update", action: setUp)
                        Button("Remove from \(client.kind.name)", action: remove)
                    }
                    .fixedSize()
                case let .unreadable(reason):
                    Text(reason).font(.system(size: 12)).foregroundStyle(.orange)
                        .help("Warren will not edit this file. Add the server by hand with the command above.")
                }
            }
        }
    }
}

private struct PermissionsCard: View {
    @ObservedObject var agents: AgentsModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("What agents may do").font(.system(size: 14.5, weight: .semibold))
                Text("Reads are always on. Running a project's own commands asks until you trust the project.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(AgentToolGroup.allCases) { group in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(group.title).font(.system(size: 12.5, weight: .medium))
                            Text(AgentTool.all.filter { $0.group == group }.map(\.name).joined(separator: ", "))
                                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if group.choices.count > 1 {
                            Picker("", selection: Binding(
                                get: { agents.policies.policy(for: group) },
                                set: { agents.setPolicy($0, for: group) }
                            )) {
                                ForEach(group.choices, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        } else {
                            Chip(text: "Auto", tint: .warrenAccent)
                        }
                    }
                }
            }
        }
    }
}

private struct ActivityCard: View {
    let entries: [AgentActivityEntry]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Activity").font(.system(size: 14.5, weight: .semibold))
                if entries.isEmpty {
                    Text("No agent has changed anything yet. Reads are not listed.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 12) {
                        Text(entry.time, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .leading)
                        Text(entry.client).frame(width: 110, alignment: .leading).lineLimit(1)
                        Text(entry.call).font(.system(size: 12.5, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Text(entry.approved ? "approved · \(entry.outcome)" : entry.outcome)
                            .foregroundStyle(entry.outcome == "done" ? Color.secondary : Color.orange)
                    }
                    .font(.system(size: 12.5))
                }
            }
        }
    }
}

/// The design's demo data, shown with `WARREN_DEMO=1`.
private struct DemoAgents: View {
    let info: AgentsInfo

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { StatusDot(running: true); Text("MCP server").font(.system(
                        size: 14.5,
                        weight: .semibold
                    )) }
                    Text(info.endpoint).font(.system(size: 12.5, design: .monospaced))
                    SectionLabel(text: "Connected clients")
                    ForEach(info.clients) { client in
                        HStack {
                            StatusDot(running: client.connected)
                            Text(client.name)
                            Spacer()
                            Text(client.connected ? "connected" : "not set up").foregroundStyle(.secondary)
                        }
                        .font(.system(size: 13))
                    }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What agents may do").font(.system(size: 14.5, weight: .semibold))
                    Text("Reads are always on. Risky actions ask you first.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(info.permissions) { permission in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(permission.tool).font(.system(size: 12.5, design: .monospaced))
                                Text(permission.summary).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Chip(text: permission.asksFirst ? "Ask first" : "Auto",
                                 tint: permission.asksFirst ? .orange : .warrenAccent)
                        }
                    }
                }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Activity").font(.system(size: 14.5, weight: .semibold))
                ForEach(info.activity) { item in
                    HStack(spacing: 12) {
                        Text(item.time).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                        Text(item.client).frame(width: 100, alignment: .leading)
                        Text(item.call).font(.system(size: 12.5, design: .monospaced))
                        Spacer()
                        Text(item.result).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12.5))
                }
            }
        }
    }
}
