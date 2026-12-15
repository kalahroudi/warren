// SPDX-License-Identifier: Apache-2.0

import Foundation
import MCP
import System
import Testing
import WarrenCore
@testable import WarrenMCP

/// A temporary Warren folder with one registered site.
struct Sandbox {
    let root: URL
    let paths: WarrenPaths
    let site: ResolvedSite

    init(_ name: String) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("warren-mcp-\(name)-\(UUID().uuidString)")
        paths = WarrenPaths(root: root.appendingPathComponent("warren"))
        let folder = root.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<h1>shop</h1>".utf8).write(to: folder.appendingPathComponent("index.html"))
        site = try SiteRegistry(paths: paths).add(path: folder.path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Records each approval request and answers with a fixed outcome.
final class FakeApprover: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [AgentApprovalRequest] = []
    let outcome: AgentApprovalOutcome

    init(_ outcome: AgentApprovalOutcome) {
        self.outcome = outcome
    }

    var requests: [AgentApprovalRequest] {
        lock.withLock { seen }
    }

    var approver: Toolbox.Approver {
        { request in
            self.lock.withLock { self.seen.append(request) }
            return self.outcome
        }
    }
}

func text(_ result: CallTool.Result) -> String {
    result.content.compactMap { content -> String? in
        if case let .text(text, _, _) = content {
            return text
        }
        return nil
    }.joined()
}

struct MCPServerTests {
    /// The SDK's own client talks to the server over two pipes, as an agent would over standard input and output.
    @Test func aClientListsToolsAndCallsAReadToolOverStdio() async throws {
        let sandbox = try Sandbox("stdio")
        defer { sandbox.remove() }
        let toClient = try FileDescriptor.pipe()
        let toServer = try FileDescriptor.pipe()
        let toolbox = Toolbox(paths: sandbox.paths, approver: FakeApprover(.denied).approver)
        let server = try await WarrenMCPServer.serve(toolbox, input: toServer.readEnd, output: toClient.writeEnd)

        let client = Client(name: "test-agent", version: "1.0")
        try await client.connect(transport: StdioTransport(input: toClient.readEnd, output: toServer.writeEnd))
        let tools = try await client.listTools().tools
        #expect(tools.map(\.name) == AgentTool.all.map(\.name))
        #expect(tools.first { $0.name == "list_sites" }?.annotations.readOnlyHint == true)
        #expect(tools.first { $0.name == "share_site" }?.annotations.readOnlyHint == false)

        let (content, isError) = try await client.callTool(name: "list_sites")
        #expect(isError == false)
        guard case let .text(json, _, _) = content.first else {
            Issue.record("no text")
            return
        }
        #expect(json.contains("\"id\" : \"shop\""))
        #expect(json.contains("\"state\" : \"stopped\""))

        // The client's name reaches the activity log.
        let stop = try await client.callTool(name: "stop_site", arguments: ["site": "shop"])
        #expect(stop.isError == false)
        #expect(AgentActivityLog(paths: sandbox.paths).recent().first?.client == "test-agent")

        await client.disconnect()
        await server.stop()
    }

    @Test func readToolsAnswerWithoutAsking() async throws {
        let sandbox = try Sandbox("reads")
        defer { sandbox.remove() }
        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        // The service tools need an installed service; they are covered by their error below.
        for tool in AgentTool.all where !tool.writes && !tool.name.hasPrefix("service_") {
            let arguments: [String: Value] = ["site": "shop"]
            let result = await toolbox.call(tool.name, arguments: arguments, client: "test")
            #expect(result.isError == false, "\(tool.name): \(text(result))")
        }
        #expect(approver.requests.isEmpty)
        // Reads are not logged as activity.
        #expect(AgentActivityLog(paths: sandbox.paths).recent().isEmpty)

        let detail = await text(toolbox.call("get_site", arguments: ["site": "shop"], client: "test"))
        #expect(detail.contains("\"framework\""))
        let plan = await toolbox.call("site_plan", arguments: ["site": .string(sandbox.site.path)], client: "test")
        #expect(plan.isError == false, "\(text(plan))")
        let noService = await toolbox.call("service_logs", arguments: ["service": "redis"], client: "test")
        #expect(text(noService).contains("list_services"))
    }

    @Test func addressesCarryTheProxysHTTPSPort() async throws {
        let sandbox = try Sandbox("address")
        defer { sandbox.remove() }
        let toolbox = Toolbox(paths: sandbox.paths, approver: FakeApprover(.denied).approver)
        try NetworkSettings(httpPort: 80, httpsPort: 443).save(sandbox.paths)
        let standard = await text(toolbox.call("get_site", arguments: ["site": "shop"], client: "test"))
        #expect(standard.contains("\"address\" : \"https://shop.test\""), "\(standard)")
        try NetworkSettings(httpPort: 8080, httpsPort: 9443).save(sandbox.paths)
        for tool in ["get_site", "list_sites"] {
            let answer = await text(toolbox.call(tool, arguments: ["site": "shop"], client: "test"))
            #expect(answer.contains("\"address\" : \"https://shop.test:9443\""), "\(tool): \(answer)")
        }
    }

    @Test func unknownSitesAndToolsAreErrorsTheAgentCanAct_on() async throws {
        let sandbox = try Sandbox("errors")
        defer { sandbox.remove() }
        let toolbox = Toolbox(paths: sandbox.paths, approver: FakeApprover(.denied).approver)
        let missing = await toolbox.call("get_site", arguments: ["site": "nope"], client: "test")
        #expect(missing.isError == true)
        #expect(text(missing).contains("list_sites"))
        let unknown = await toolbox.call("format_disk", arguments: [:], client: "test")
        #expect(unknown.isError == true)
        let noArgument = await toolbox.call("site_logs", arguments: [:], client: "test")
        #expect(text(noArgument) == "Missing 'site'.")
    }
}
