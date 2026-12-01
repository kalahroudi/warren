// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The command an agent runs to reach Warren: `~/Warren/bin/warren mcp`. The link in Warren's own `bin` folder points
/// at the `warren` binary inside the app, so client settings survive app updates and moves.
public struct AgentCommand: Sendable, Equatable {
    public let command: String
    public let arguments: [String]
    /// Set only when Warren's folder is not the default, so the server finds the same state as the app.
    public let environment: [String: String]

    public init(paths: WarrenPaths, environment: [String: String] = ProcessInfo.processInfo.environment) {
        command = AgentCommand.link(paths).path
        arguments = ["mcp"]
        let custom = environment["WARREN_HOME"].map { !$0.isEmpty } ?? false
        self.environment = custom ? ["WARREN_HOME": paths.root.path] : [:]
    }

    public var line: String {
        ([command] + arguments).joined(separator: " ")
    }

    public static func link(_ paths: WarrenPaths) -> URL {
        paths.binDirectory.appendingPathComponent("warren")
    }

    /// Points the link at `binary` (the CLI inside the app). Does nothing when it already does.
    public static func installLink(to binary: URL, paths: WarrenPaths) throws {
        let link = link(paths)
        let manager = FileManager.default
        if let current = try? manager.destinationOfSymbolicLink(atPath: link.path), current == binary.path {
            return
        }
        try manager.createDirectory(at: paths.binDirectory, withIntermediateDirectories: true)
        try? manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: binary)
    }

    /// Whether the link leads to a program that can run.
    public static func isInstalled(_ paths: WarrenPaths) -> Bool {
        FileManager.default.isExecutableFile(atPath: link(paths).path)
    }
}

/// An agent app Warren can set up to use its MCP server.
public enum AgentClientKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case claudeCode = "claude-code"
    case claudeDesktop = "claude-desktop"
    case cursor
    case vscode
    case codex

    public var id: String {
        rawValue
    }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .vscode: "VS Code"
        case .codex: "Codex CLI"
        }
    }
}

public enum AgentClientState: Equatable, Sendable {
    /// The client is not on this Mac.
    case notInstalled
    case notSetUp
    case setUp
    /// The client's settings could not be read (for example a file with comments), so Warren will not touch them.
    case unreadable(String)

    public var word: String {
        switch self {
        case .notInstalled: "not installed"
        case .notSetUp: "not set up"
        case .setUp: "set up"
        case .unreadable: "settings unreadable"
        }
    }
}

public struct AgentClientStatus: Identifiable, Equatable, Sendable {
    public let kind: AgentClientKind
    public let state: AgentClientState
    /// Where the setting lives, shown in the app.
    public let location: String

    public var id: String {
        kind.rawValue
    }
}

public enum AgentClientError: Error, LocalizedError, Equatable {
    case notInstalled(String)
    case unreadable(String, String)
    case commandFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case let .notInstalled(name): "\(name) is not installed on this Mac."
        case let .unreadable(file, reason):
            "Warren did not change \(file) because it could not read it (\(reason)). Add the server by hand."
        case let .commandFailed(command, output): "\(command) failed: \(output)"
        }
    }
}

/// Reads and writes each client's MCP settings. Clients with their own command (`claude mcp add`, `codex mcp add`)
/// are set up through it; the others through the JSON file their documentation names. Other entries in those files
/// are kept, and a copy of the original is saved as `<file>.warren-backup` before the first change.
public struct AgentClients: Sendable {
    public static let serverName = "warren"

    public let home: URL
    /// Where apps are installed; tests point it elsewhere.
    let applications: URL
    public let command: AgentCommand
    /// Folders searched for `claude` and `codex`, besides `PATH`.
    let searchPath: [String]
    let environment: [String: String]

    public init(
        paths: WarrenPaths,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        applications: URL = URL(fileURLWithPath: "/Applications"),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.home = home
        self.applications = applications
        self.environment = environment
        command = AgentCommand(paths: paths, environment: environment)
        searchPath = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".claude/local").path,
            home.appendingPathComponent(".npm-global/bin").path,
            home.appendingPathComponent(".bun/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
    }

    // MARK: Where each client keeps its settings

    func file(_ kind: AgentClientKind) -> URL {
        let support = home.appendingPathComponent("Library/Application Support")
        return switch kind {
        case .claudeCode: home.appendingPathComponent(".claude.json")
        case .claudeDesktop: support.appendingPathComponent("Claude/claude_desktop_config.json")
        case .cursor: home.appendingPathComponent(".cursor/mcp.json")
        case .vscode: support.appendingPathComponent("Code/User/mcp.json")
        case .codex: home.appendingPathComponent(".codex/config.toml")
        }
    }

    /// The JSON key that holds the servers.
    static func serversKey(_ kind: AgentClientKind) -> String {
        kind == .vscode ? "servers" : "mcpServers"
    }

    func executable(_ name: String) -> String? {
        searchPath.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func isInstalled(_ kind: AgentClientKind) -> Bool {
        let manager = FileManager.default
        switch kind {
        case .claudeCode:
            return executable("claude") != nil
        case .codex:
            return executable("codex") != nil
        case .claudeDesktop:
            return manager.fileExists(atPath: applications.appendingPathComponent("Claude.app").path)
                || manager.fileExists(atPath: file(kind).deletingLastPathComponent().path)
        case .cursor:
            return manager.fileExists(atPath: applications.appendingPathComponent("Cursor.app").path)
                || manager.fileExists(atPath: file(kind).deletingLastPathComponent().path)
        case .vscode:
            return manager.fileExists(atPath: applications.appendingPathComponent("Visual Studio Code.app").path)
                || manager.fileExists(atPath: file(kind).deletingLastPathComponent().path)
        }
    }

    // MARK: Status

    public func statuses() -> [AgentClientStatus] {
        AgentClientKind.allCases.map(status)
    }

    public func status(_ kind: AgentClientKind) -> AgentClientStatus {
        let location = file(kind).path.replacingOccurrences(of: home.path, with: "~")
        let configured: Result<Bool, AgentClientError> = kind == .codex ? codexConfigured() : jsonConfigured(kind)
        let state: AgentClientState = switch configured {
        case .success(true): .setUp
        case let .failure(.unreadable(_, reason)): .unreadable(reason)
        default: isInstalled(kind) ? .notSetUp : .notInstalled
        }
        return AgentClientStatus(kind: kind, state: state, location: location)
    }

    func jsonConfigured(_ kind: AgentClientKind) -> Result<Bool, AgentClientError> {
        guard let data = try? Data(contentsOf: file(kind)), !data.isEmpty else { return .success(false) }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.unreadable(file(kind).path, "not plain JSON"))
        }
        let servers = root[Self.serversKey(kind)] as? [String: Any]
        return .success(servers?[Self.serverName] != nil)
    }

    func codexConfigured() -> Result<Bool, AgentClientError> {
        guard let text = try? String(contentsOf: file(.codex), encoding: .utf8) else { return .success(false) }
        let header = "[mcp_servers.\(Self.serverName)]"
        return .success(text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == header })
    }

    // MARK: Setting up and removing

    /// Adds Warren to the client, or brings its entry up to date.
    public func setUp(_ kind: AgentClientKind) throws {
        guard isInstalled(kind) else { throw AgentClientError.notInstalled(kind.name) }
        switch kind {
        case .claudeCode:
            let claude = executable("claude")!
            _ = try? Shell.run(claude, ["mcp", "remove", "--scope", "user", Self.serverName])
            let env = command.environment.flatMap { ["-e", "\($0.key)=\($0.value)"] }
            try run(claude, ["mcp", "add", "--scope", "user"] + env + [Self.serverName, "--", command.command]
                + command.arguments)
        case .codex:
            let codex = executable("codex")!
            _ = try? Shell.run(codex, ["mcp", "remove", Self.serverName])
            let env = command.environment.flatMap { ["--env", "\($0.key)=\($0.value)"] }
            try run(codex, ["mcp", "add"] + env + [Self.serverName, "--", command.command] + command.arguments)
        case .claudeDesktop, .cursor, .vscode:
            try editJSON(kind) { servers in
                var entry: [String: Any] = ["command": command.command, "args": command.arguments]
                if kind == .vscode {
                    entry["type"] = "stdio"
                }
                if !command.environment.isEmpty {
                    entry["env"] = command.environment
                }
                servers[Self.serverName] = entry
            }
        }
    }

    public func remove(_ kind: AgentClientKind) throws {
        switch kind {
        case .claudeCode:
            guard let claude = executable("claude") else { throw AgentClientError.notInstalled(kind.name) }
            try run(claude, ["mcp", "remove", "--scope", "user", Self.serverName])
        case .codex:
            guard let codex = executable("codex") else { throw AgentClientError.notInstalled(kind.name) }
            try run(codex, ["mcp", "remove", Self.serverName])
        case .claudeDesktop, .cursor, .vscode:
            guard FileManager.default.fileExists(atPath: file(kind).path) else { return }
            try editJSON(kind) { $0.removeValue(forKey: Self.serverName) }
        }
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let result = try Shell.run(executable, arguments)
        guard result.status == 0 else {
            let name = URL(fileURLWithPath: executable).lastPathComponent
            throw AgentClientError.commandFailed(
                "\(name) \(arguments.prefix(2).joined(separator: " "))",
                result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    /// Changes only the servers object, keeping every other setting in the file.
    func editJSON(_ kind: AgentClientKind, _ change: (inout [String: Any]) -> Void) throws {
        let url = file(kind)
        let manager = FileManager.default
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AgentClientError.unreadable(url.path, "not plain JSON")
            }
            root = parsed
            let backup = url.appendingPathExtension("warren-backup")
            if !manager.fileExists(atPath: backup.path) {
                try data.write(to: backup)
            }
        }
        let key = Self.serversKey(kind)
        var servers = root[key] as? [String: Any] ?? [:]
        change(&servers)
        root[key] = servers
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }
}
