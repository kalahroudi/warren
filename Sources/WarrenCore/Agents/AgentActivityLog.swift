// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One tool call, as the Agents page lists it.
public struct AgentActivityEntry: Codable, Equatable, Sendable {
    public let time: Date
    public let client: String
    public let tool: String
    /// The call's main argument, such as the site's id. Never a snippet's code or a secret.
    public let target: String?
    /// "done", "failed", "denied", "no answer", "off".
    public let outcome: String
    public let approved: Bool

    public init(
        time: Date = Date(),
        client: String,
        tool: String,
        target: String?,
        outcome: String,
        approved: Bool = false
    ) {
        self.time = time
        self.client = client
        self.tool = tool
        self.target = target
        self.outcome = outcome
        self.approved = approved
    }

    public var call: String {
        target.map { "\(tool) \($0)" } ?? tool
    }
}

/// `logs/agents.jsonl`: one line per call, newest last, trimmed to the last 500 lines.
public struct AgentActivityLog: Sendable {
    public let file: URL
    static let keep = 500

    public init(paths: WarrenPaths) {
        file = paths.root.appendingPathComponent("logs/agents.jsonl")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public func append(_ entry: AgentActivityEntry) {
        guard let line = try? Self.encoder.encode(entry) else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line + Data("\n".utf8))
        if let size = try? handle.offset(), size > 256 * 1024 {
            trim()
        }
    }

    /// The newest `count` entries, newest first.
    public func recent(_ count: Int = 20) -> [AgentActivityEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(count).reversed().compactMap {
            try? decoder.decode(AgentActivityEntry.self, from: Data($0.utf8))
        }
    }

    private func trim() {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").suffix(Self.keep)
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    }
}
