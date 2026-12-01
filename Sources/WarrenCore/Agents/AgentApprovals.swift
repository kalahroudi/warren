// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What an agent wants to do, shown to the user in the app before it happens.
public struct AgentApprovalRequest: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    /// The agent's name, as its client reported it ("claude-code", "Cursor").
    public let client: String
    public let tool: String
    /// One line: "Start shop".
    public let title: String
    /// What happens if the user allows it.
    public let detail: String
    /// The exact commands that will run, when there are any.
    public let commands: [String]
    /// Offers "Trust this project", which remembers the commands as 012's trust does.
    public let canTrust: Bool
    public let created: Date
    public let expires: Date
    /// The MCP server process that waits for the answer. A request whose process is gone is dropped.
    public let pid: Int32

    public init(
        id: String = UUID().uuidString,
        client: String,
        tool: String,
        title: String,
        detail: String,
        commands: [String] = [],
        canTrust: Bool = false,
        created: Date = Date(),
        timeout: TimeInterval = AgentApprovals.defaultTimeout,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier
    ) {
        self.id = id
        self.client = client
        self.tool = tool
        self.title = title
        self.detail = detail
        self.commands = commands
        self.canTrust = canTrust
        self.created = created
        expires = created.addingTimeInterval(timeout)
        self.pid = pid
    }

    public var group: AgentToolGroup? {
        AgentTool.named(tool)?.group
    }
}

/// The user's answer.
public struct AgentApprovalDecision: Codable, Equatable, Sendable {
    public let approved: Bool
    /// Remember the commands as trusted for the site.
    public let trust: Bool

    public init(approved: Bool, trust: Bool = false) {
        self.approved = approved
        self.trust = trust
    }
}

public enum AgentApprovalOutcome: Equatable, Sendable {
    case approved(trust: Bool)
    case denied
    /// Nobody answered in time.
    case timedOut
    /// The app could not be opened to ask.
    case noApp

    public var word: String {
        switch self {
        case .approved: "approved"
        case .denied: "denied"
        case .timedOut: "no answer"
        case .noApp: "app not open"
        }
    }
}

/// A small file queue between the MCP server (a `warren mcp` process an agent started) and the app, which shows the
/// approvals. The server writes `<id>.json` and waits for `<id>.answer.json`; the app watches the folder. Nothing
/// polls while no approval is waiting.
public struct AgentApprovals: Sendable {
    public static let defaultTimeout: TimeInterval = 120

    public let directory: URL

    public init(paths: WarrenPaths) {
        directory = paths.runDirectory.appendingPathComponent("agents/approvals", isDirectory: true)
    }

    private func requestURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private func answerURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).answer.json")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Asks and waits. `openApp` makes sure the app is running to show the request; when it returns false the
    /// request is withdrawn at once. Cancelling the task withdraws the request too.
    public func ask(
        _ request: AgentApprovalRequest,
        pollEvery interval: Duration = .milliseconds(250),
        openApp: @Sendable () -> Bool
    ) async -> AgentApprovalOutcome {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.encoder.encode(request).write(to: requestURL(request.id), options: .atomic)
        } catch {
            return .noApp
        }
        defer { withdraw(request.id) }
        guard openApp() else { return .noApp }
        while Date() < request.expires {
            if let decision = answer(for: request.id) {
                return decision.approved ? .approved(trust: decision.trust) : .denied
            }
            do {
                try await Task.sleep(for: interval)
            } catch {
                return .denied
            }
        }
        return answer(for: request.id).map { $0.approved ? .approved(trust: $0.trust) : .denied } ?? .timedOut
    }

    func answer(for id: String) -> AgentApprovalDecision? {
        guard let data = try? Data(contentsOf: answerURL(id)) else { return nil }
        return try? Self.decoder.decode(AgentApprovalDecision.self, from: data)
    }

    public func withdraw(_ id: String) {
        try? FileManager.default.removeItem(at: requestURL(id))
        try? FileManager.default.removeItem(at: answerURL(id))
    }

    /// Requests still waiting for an answer, oldest first. Expired ones and ones whose server has quit are removed.
    public func pending(now: Date = Date(),
                        isAlive: (Int32) -> Bool = AgentApprovals.processIsAlive) -> [AgentApprovalRequest]
    {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var requests: [AgentApprovalRequest] = []
        for name in names where name.hasSuffix(".json") && !name.hasSuffix(".answer.json") {
            let id = String(name.dropLast(".json".count))
            guard let data = try? Data(contentsOf: requestURL(id)),
                  let request = try? Self.decoder.decode(AgentApprovalRequest.self, from: data)
            else {
                continue
            }
            if request.expires < now || !isAlive(request.pid) {
                withdraw(id)
                continue
            }
            if answer(for: id) == nil {
                requests.append(request)
            }
        }
        return requests.sorted { $0.created < $1.created }
    }

    /// Records the user's answer for the waiting server.
    public func answer(_ id: String, with decision: AgentApprovalDecision) throws {
        guard FileManager.default.fileExists(atPath: requestURL(id).path) else { return }
        try Self.encoder.encode(decision).write(to: answerURL(id), options: .atomic)
    }

    public static func processIsAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}
