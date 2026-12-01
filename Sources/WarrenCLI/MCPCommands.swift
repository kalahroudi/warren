// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore
import WarrenMCP

let mcpUsage = """
usage: warren mcp                         serve MCP on standard input and output (agents start this)
       warren mcp tools [--json]          the tools and whether each runs, asks first or is off
       warren mcp policy <group> auto|ask|off   change what a group of tools may do
       warren mcp clients                 agent apps on this Mac and whether they are set up
       warren mcp setup <client>          add Warren to an agent app (claude-code, claude-desktop, cursor, vscode,
                                          codex)
       warren mcp remove <client>         take Warren out of an agent app
       warren mcp activity [-n N]         the latest tool calls

  Write tools that ask first show an approval in the Warren app; it is opened if it is not running.
"""

private struct ToolLine: Encodable {
    let name: String
    let group: String
    let policy: String
    let summary: String
}

func runMCP(_ arguments: [String], paths: WarrenPaths) async throws {
    let rest = arguments.filter { !$0.hasPrefix("--") }
    switch (rest.first, rest.dropFirst().first) {
    case (nil, _):
        try await WarrenMCPServer.run(paths: paths)
    case ("tools", _):
        printTools(json: arguments.contains("--json"), paths: paths)
    case ("policy", _):
        try setPolicy(Array(rest.dropFirst()), paths: paths)
    case ("clients", _):
        let clients = AgentClients(paths: paths)
        print("server command: \(clients.command.line)")
        if !AgentCommand.isInstalled(paths) {
            print("  (the link is made when Warren opens, or by `warren mcp setup <client>`)")
        }
        for status in clients.statuses() {
            print("\(status.kind.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0))"
                + "\(status.state.word.padding(toLength: 22, withPad: " ", startingAt: 0))\(status.location)")
        }
    case let ("setup", name?), let ("remove", name?):
        guard let kind = AgentClientKind(rawValue: name) else {
            throw CLIError("clients: \(AgentClientKind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let clients = AgentClients(paths: paths)
        if rest[0] == "setup" {
            try installCommandLink(paths: paths)
            try clients.setUp(kind)
            print("\(kind.name) now starts Warren's MCP server with: \(clients.command.line)")
            print("Restart \(kind.name) (or start a new session) to load it.")
        } else {
            try clients.remove(kind)
            print("removed Warren from \(kind.name)")
        }
    case ("activity", _):
        let count = arguments.firstIndex(of: "-n")
            .flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 20
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        for entry in AgentActivityLog(paths: paths).recent(count).reversed() {
            print("\(formatter.string(from: entry.time))  \(entry.client)  \(entry.call)  "
                + "\(entry.approved ? "approved, " : "")\(entry.outcome)")
        }
    default:
        throw CLIError(mcpUsage)
    }
}

private func printTools(json: Bool, paths: WarrenPaths) {
    let policies = AgentPolicies.load(paths)
    let lines = AgentTool.all.map {
        ToolLine(name: $0.name, group: $0.group.rawValue, policy: policies.policy(for: $0.group).rawValue,
                 summary: $0.summary)
    }
    if json {
        printJSON(lines)
        return
    }
    for line in lines {
        print("\(line.name.padding(toLength: 20, withPad: " ", startingAt: 0))"
            + "\(line.policy.padding(toLength: 6, withPad: " ", startingAt: 0))\(line.summary)")
    }
}

private func setPolicy(_ arguments: [String], paths: WarrenPaths) throws {
    guard arguments.count == 2, let group = AgentToolGroup(rawValue: arguments[0]),
          let policy = AgentPolicy(rawValue: arguments[1])
    else {
        throw CLIError("groups: \(AgentToolGroup.allCases.map(\.rawValue).joined(separator: ", ")); "
            + "policies: auto, ask, off\n\n\(mcpUsage)")
    }
    guard group.choices.contains(policy) else {
        throw CLIError("\(group.rawValue) can be: \(group.choices.map(\.rawValue).joined(separator: ", "))")
    }
    var policies = AgentPolicies.load(paths)
    policies.set(policy, for: group)
    try policies.save(paths)
    print("\(group.title): \(policy.label)")
}

/// Points `~/Warren/bin/warren` at this binary when no app has done it yet, so client settings have a stable path.
private func installCommandLink(paths: WarrenPaths) throws {
    guard !AgentCommand.isInstalled(paths) else { return }
    // The running binary's real path, also when it was started through PATH or a link.
    guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
    try AgentCommand.installLink(to: binary, paths: paths)
}
