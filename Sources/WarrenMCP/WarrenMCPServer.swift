// SPDX-License-Identifier: Apache-2.0

import AppKit
import Foundation
import MCP
import System
import WarrenCore

/// Warren's MCP server over standard input and output. An agent client starts it as `warren mcp` and it lives as long
/// as the client keeps it, so nothing of it runs while no agent is connected.
public enum WarrenMCPServer {
    public static let appBundleID = "dev.warren.app"

    /// Serves until the client closes the connection.
    public static func run(paths: WarrenPaths) async throws {
        // The protocol owns the original input and output. Programs Warren starts (and any stray print) get
        // /dev/null as input and standard error as output, so they can never read or corrupt a message.
        let input = FileDescriptor(rawValue: dup(STDIN_FILENO))
        let output = FileDescriptor(rawValue: dup(STDOUT_FILENO))
        let null = open("/dev/null", O_RDONLY)
        dup2(null, STDIN_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        close(null)

        let approvals = AgentApprovals(paths: paths)
        let toolbox = Toolbox(paths: paths) { request in
            await approvals.ask(request, openApp: openApp)
        }
        let server = try await serve(toolbox, input: input, output: output)
        await server.waitUntilCompleted()
    }

    /// Starts a server for `toolbox` on the given descriptors and returns it running.
    public static func serve(_ toolbox: Toolbox, input: FileDescriptor, output: FileDescriptor) async throws -> Server {
        let client = ClientName()
        let server = Server(
            name: "warren",
            version: Warren.version,
            capabilities: .init(tools: .init(listChanged: false))
        )
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: ToolDefinitions.all)
        }
        await server.withMethodHandler(CallTool.self) { params in
            await toolbox.call(params.name, arguments: params.arguments ?? [:], client: client.value)
        }
        try await server.start(transport: StdioTransport(input: input, output: output)) { info, _ in
            client.set(info.name)
        }
        return server
    }

    /// Makes sure the app runs, so it can show an approval. Opens it in the background if it is not running.
    @Sendable
    static func openApp() -> Bool {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID).isEmpty {
            return true
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-b", appBundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// The client's name from its `initialize` request, for approvals and the activity log.
final class ClientName: @unchecked Sendable {
    private let lock = NSLock()
    private var name = "agent"

    var value: String {
        lock.withLock { name }
    }

    func set(_ value: String) {
        lock.withLock { name = value.isEmpty ? "agent" : value }
    }
}
