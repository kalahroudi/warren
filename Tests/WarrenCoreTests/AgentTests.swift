// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct AgentPolicyTests {
    @Test func defaultsReadsAndLifecycleAutoTheRestAsk() {
        let policies = AgentPolicies()
        #expect(policies.policy(for: .inspect) == .auto)
        #expect(policies.policy(for: .lifecycle) == .auto)
        for group in [AgentToolGroup.create, .runtime, .share, .code] {
            #expect(policies.policy(for: group) == .ask)
        }
    }

    @Test func aGroupCannotBeSetToAPolicyItDoesNotAllow() throws {
        let root = try temporaryDirectory("agent-policy")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = WarrenPaths(root: root)
        var policies = AgentPolicies()
        policies.set(.auto, for: .share)
        policies.set(.off, for: .inspect)
        policies.set(.off, for: .runtime)
        try policies.save(paths)
        let loaded = AgentPolicies.load(paths)
        #expect(loaded.policy(for: .share) == .ask)
        #expect(loaded.policy(for: .inspect) == .auto)
        #expect(loaded.policy(for: .runtime) == .off)
    }

    @Test func everyToolHasAGroupAndAUniqueName() {
        #expect(Set(AgentTool.all.map(\.name)).count == AgentTool.all.count)
        #expect(AgentTool.all.filter { !$0.writes }.allSatisfy { $0.group == .inspect })
    }
}

struct AgentApprovalTests {
    @Test func theAppSeesARequestAndItsAnswerReachesTheServer() async throws {
        let root = try temporaryDirectory("agent-approvals")
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = AgentApprovals(paths: WarrenPaths(root: root))
        let request = AgentApprovalRequest(client: "claude-code", tool: "share_site", title: "Share shop",
                                           detail: "Anyone with the link", commands: [], canTrust: false)
        async let outcome = approvals.ask(request, pollEvery: .milliseconds(20)) { true }

        // The app's side: wait for the request, then answer it.
        var pending: [AgentApprovalRequest] = []
        for _ in 0 ..< 100 where pending.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            pending = approvals.pending()
        }
        #expect(pending.map(\.id) == [request.id])
        try approvals.answer(request.id, with: AgentApprovalDecision(approved: true, trust: true))
        #expect(await outcome == .approved(trust: true))
        // Both files are gone once the server has its answer.
        #expect(approvals.pending().isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: approvals.directory.path))?.isEmpty == true)
    }

    @Test func aDenialAndATimeOut() async throws {
        let root = try temporaryDirectory("agent-approvals-deny")
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = AgentApprovals(paths: WarrenPaths(root: root))
        let quick = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Stop", detail: "", timeout: 0.1)
        #expect(await approvals.ask(quick, pollEvery: .milliseconds(20)) { true } == .timedOut)

        let request = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Stop", detail: "")
        async let outcome = approvals.ask(request, pollEvery: .milliseconds(20)) { true }
        try await Task.sleep(for: .milliseconds(60))
        try approvals.answer(request.id, with: AgentApprovalDecision(approved: false))
        #expect(await outcome == .denied)
    }

    @Test func noAppWithdrawsTheRequestAtOnce() async throws {
        let root = try temporaryDirectory("agent-approvals-noapp")
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = AgentApprovals(paths: WarrenPaths(root: root))
        let request = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Stop", detail: "")
        #expect(await approvals.ask(request) { false } == .noApp)
        #expect(approvals.pending().isEmpty)
    }

    @Test func requestsFromAServerThatQuitOrExpiredAreDropped() throws {
        let root = try temporaryDirectory("agent-approvals-stale")
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = AgentApprovals(paths: WarrenPaths(root: root))
        try FileManager.default.createDirectory(at: approvals.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let gone = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Gone", detail: "", pid: 999_999)
        let old = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Old", detail: "",
                                       created: Date().addingTimeInterval(-600))
        let live = AgentApprovalRequest(client: "a", tool: "stop_site", title: "Live", detail: "")
        for request in [gone, old, live] {
            try encoder.encode(request).write(to: approvals.directory.appendingPathComponent("\(request.id).json"))
        }
        #expect(approvals.pending(isAlive: { $0 != 999_999 }).map(\.title) == ["Live"])
        #expect(!FileManager.default.fileExists(
            atPath: approvals.directory.appendingPathComponent("\(gone.id).json").path
        ))
    }
}

struct AgentActivityLogTests {
    @Test func entriesComeBackNewestFirstAndTheLogIsTrimmed() throws {
        let root = try temporaryDirectory("agent-activity")
        defer { try? FileManager.default.removeItem(at: root) }
        let log = AgentActivityLog(paths: WarrenPaths(root: root))
        #expect(log.recent().isEmpty)
        for index in 0 ..< 3 {
            log.append(AgentActivityEntry(client: "c", tool: "stop_site", target: "s\(index)", outcome: "done"))
        }
        #expect(log.recent(2).map(\.call) == ["stop_site s2", "stop_site s1"])

        let padding = String(repeating: "x", count: 1000)
        for index in 0 ..< 400 {
            log.append(AgentActivityEntry(client: padding, tool: "t", target: "\(index)", outcome: "done"))
        }
        let lines = try String(contentsOf: log.file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count <= 500)
        #expect(log.recent(1).first?.target == "399")
    }
}

struct AgentClientTests {
    private func clients(_ root: URL, environment: [String: String] = [:]) -> AgentClients {
        let home = root.appendingPathComponent("home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return AgentClients(paths: WarrenPaths(root: root.appendingPathComponent("Warren")), home: home,
                            applications: root.appendingPathComponent("Applications"),
                            environment: environment
                                .merging(["PATH": root.appendingPathComponent("bin").path]) { first, _ in first })
    }

    @Test func cursorIsSetUpByEditingOnlyItsServersAndKeepingABackup() throws {
        let root = try temporaryDirectory("agent-clients-cursor")
        defer { try? FileManager.default.removeItem(at: root) }
        let clients = clients(root)
        let file = clients.file(.cursor)
        #expect(clients.status(.cursor).state == .notInstalled)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"other":{"command":"x"}},"theme":"dark"}"#.utf8).write(to: file)
        #expect(clients.status(.cursor).state == .notSetUp)

        try clients.setUp(.cursor)
        #expect(clients.status(.cursor).state == .setUp)
        let root1 = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let servers = try #require(root1["mcpServers"] as? [String: Any])
        #expect(servers["other"] != nil)
        #expect(root1["theme"] as? String == "dark")
        let warren = try #require(servers["warren"] as? [String: Any])
        #expect(warren["command"] as? String == clients.command.command)
        #expect(warren["args"] as? [String] == ["mcp"])
        #expect(warren["env"] == nil)
        #expect(FileManager.default.fileExists(atPath: file.path + ".warren-backup"))

        try clients.remove(.cursor)
        #expect(clients.status(.cursor).state == .notSetUp)
    }

    @Test func vsCodeUsesItsOwnKeyAndACustomFolderIsPassedOn() throws {
        let root = try temporaryDirectory("agent-clients-vscode")
        defer { try? FileManager.default.removeItem(at: root) }
        let clients = clients(root, environment: ["WARREN_HOME": root.appendingPathComponent("Warren").path])
        try FileManager.default.createDirectory(
            at: clients.file(.vscode).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try clients.setUp(.vscode)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: clients.file(.vscode)))
            as? [String: Any])
        let warren = try #require((json["servers"] as? [String: Any])?["warren"] as? [String: Any])
        #expect(warren["type"] as? String == "stdio")
        #expect((warren["env"] as? [String: String])?["WARREN_HOME"] == root.appendingPathComponent("Warren").path)
    }

    @Test func aFileWithCommentsIsNeverOverwritten() throws {
        let root = try temporaryDirectory("agent-clients-comments")
        defer { try? FileManager.default.removeItem(at: root) }
        let clients = clients(root)
        let file = clients.file(.vscode)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "// my servers\n{\"servers\": {}}"
        try Data(original.utf8).write(to: file)
        #expect(clients.status(.vscode).state == .unreadable("not plain JSON"))
        #expect(throws: AgentClientError.self) { try clients.setUp(.vscode) }
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test func claudeCodeIsSetUpThroughItsOwnCommand() throws {
        let root = try temporaryDirectory("agent-clients-claude")
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        // A stand-in `claude` that records its arguments.
        let record = root.appendingPathComponent("calls.txt")
        let script = bin.appendingPathComponent("claude")
        try Data("#!/bin/sh\necho \"$@\" >> '\(record.path)'\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let clients = clients(root)
        #expect(clients.status(.claudeCode).state == .notSetUp)
        try clients.setUp(.claudeCode)
        let calls = try String(contentsOf: record, encoding: .utf8).split(separator: "\n")
        #expect(calls.last == "mcp add --scope user warren -- \(clients.command.command) mcp")

        // Claude Code keeps user servers in ~/.claude.json.
        try Data(#"{"mcpServers":{"warren":{"command":"x"}}}"#.utf8).write(to: clients.file(.claudeCode))
        #expect(clients.status(.claudeCode).state == .setUp)
    }

    @Test func codexIsSetUpWhenItsConfigHasTheServerTable() throws {
        let root = try temporaryDirectory("agent-clients-codex")
        defer { try? FileManager.default.removeItem(at: root) }
        let clients = clients(root)
        let file = clients.file(.codex)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("model = \"o4\"\n\n[mcp_servers.warren]\ncommand = \"x\"\n".utf8).write(to: file)
        #expect(clients.status(.codex).state == .setUp)
    }

    @Test func theCommandLinkPointsAtTheBundledBinary() throws {
        let root = try temporaryDirectory("agent-command")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = WarrenPaths(root: root.appendingPathComponent("Warren"))
        let binary = root.appendingPathComponent("warren-cli")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        #expect(!AgentCommand.isInstalled(paths))
        try AgentCommand.installLink(to: binary, paths: paths)
        try AgentCommand.installLink(to: binary, paths: paths)
        #expect(AgentCommand.isInstalled(paths))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: AgentCommand.link(paths).path) == binary.path)
        #expect(AgentCommand(paths: paths, environment: [:]).line == AgentCommand.link(paths).path + " mcp")
    }
}
