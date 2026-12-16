// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How Warren answers an agent's call to one group of tools.
public enum AgentPolicy: String, Codable, CaseIterable, Sendable {
    /// Runs without asking.
    case auto
    /// Shows an approval in the app and waits for the user.
    case ask
    /// Refused.
    case off

    public var label: String {
        switch self {
        case .auto: "Auto"
        case .ask: "Ask first"
        case .off: "Off"
        }
    }
}

/// Tools are grouped by what they risk, and the user sets one policy per group.
public enum AgentToolGroup: String, Codable, CaseIterable, Sendable, Identifiable {
    case inspect
    case lifecycle
    case create
    case runtime
    case share
    case mail
    case code

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .inspect: "Inspect what is running"
        case .lifecycle: "Start and stop"
        case .create: "Create and set up"
        case .runtime: "Download a runtime"
        case .share: "Share a site on the internet"
        case .mail: "Send caught mail or open it to mail clients"
        case .code: "Run code"
        }
    }

    public var defaultPolicy: AgentPolicy {
        switch self {
        case .inspect, .lifecycle: .auto
        case .create, .runtime, .share, .mail, .code: .ask
        }
    }

    /// The policies the user may pick. Reads are always on; a public link and arbitrary code always ask.
    public var choices: [AgentPolicy] {
        switch self {
        case .inspect: [.auto]
        case .lifecycle, .create, .runtime: [.auto, .ask, .off]
        case .share, .mail, .code: [.ask, .off]
        }
    }
}

/// One MCP tool, as the app's Agents page and the server both describe it.
public struct AgentTool: Sendable, Identifiable, Hashable {
    public let name: String
    public let summary: String
    public let group: AgentToolGroup

    public var id: String {
        name
    }

    public var writes: Bool {
        group != .inspect
    }

    public init(_ name: String, _ group: AgentToolGroup, _ summary: String) {
        self.name = name
        self.group = group
        self.summary = summary
    }

    /// Every tool the server offers, in the order it lists them.
    public static let all: [AgentTool] = [
        AgentTool("list_sites", .inspect, "Registered sites with their address, framework and state."),
        AgentTool("get_site", .inspect, "One site: folder, domains, how it starts, its state, processes and share."),
        AgentTool("site_logs", .inspect, "The last lines of a site's log, or of one of its processes."),
        AgentTool("site_plan", .inspect, "What it takes to run a site or a folder: runtimes, packages, services."),
        AgentTool("list_services", .inspect, "Installed services (PostgreSQL, MySQL, Redis, ...) with state and port."),
        AgentTool("service_connection", .inspect, "How to connect to a service: host, port, user, URL."),
        AgentTool("service_logs", .inspect, "The last lines of a service's log."),
        AgentTool("list_runtimes", .inspect, "Installed Node, Bun, PHP and Python versions."),
        AgentTool("list_templates", .inspect, "The starters create_site can make."),
        AgentTool("share_status", .inspect, "Which sites are shared on the internet, and their links."),
        AgentTool(
            "mail_status",
            .inspect,
            "Mail testing: Mailpit, per-site inboxes, spam scoring, relay, POP3, shared links."
        ),
        AgentTool("mail_list", .inspect, "Caught messages, newest first; give a site to see only its inbox."),
        AgentTool(
            "mail_show",
            .inspect,
            "One message: headers, text, HTML or source. Includes X-Sugar-* inspector headers."
        ),
        AgentTool("mail_links", .inspect, "Opens every link in a message and reports which ones fail."),
        AgentTool("mail_html_check", .inspect, "How well mail clients support the message's HTML and CSS."),
        AgentTool(
            "mail_spam",
            .inspect,
            "The message's spam score and the rules that matched (needs spam scoring on)."
        ),
        AgentTool(
            "setup_status",
            .inspect,
            "Whether local HTTPS, the trusted certificate and local domains are set up."
        ),
        AgentTool(
            "start_site",
            .lifecycle,
            "Start a site. Its start command asks first unless the project is trusted."
        ),
        AgentTool("stop_site", .lifecycle, "Stop a site."),
        AgentTool("restart_site", .lifecycle, "Stop and start a site."),
        AgentTool("start_service", .lifecycle, "Start an installed service."),
        AgentTool("stop_service", .lifecycle, "Stop a service."),
        AgentTool("stop_share", .lifecycle, "Stop sharing a site."),
        AgentTool("mail_stop_share", .lifecycle, "End a shared mail link."),
        AgentTool("setup_site", .create, "Run a site's setup plan (install packages, create a database, ...)."),
        AgentTool("create_site", .create, "Create a project from a template and register it as a site."),
        AgentTool("install_service", .create, "Install a service such as PostgreSQL or Redis."),
        AgentTool("install_runtime", .runtime, "Download a Node, Bun, PHP or Python version."),
        AgentTool("share_site", .share, "Give a site a public link on the internet."),
        AgentTool("mail_share", .share, "Share messages or one site's inbox as a read-only link on the internet."),
        AgentTool("mail_release", .mail, "Send one caught message to addresses you name, through the user's relay."),
        AgentTool("mail_pop3", .mail, "Turn Mailpit's POP3 server on or off. The password is never returned."),
        AgentTool("run_snippet", .code, "Run a PHP, TypeScript or JavaScript snippet, alone or inside a site."),
    ]

    public static func named(_ name: String) -> AgentTool? {
        all.first { $0.name == name }
    }
}

/// The user's policy per group, in `config/agents.json`.
public struct AgentPolicies: Codable, Equatable, Sendable {
    public var groups: [String: AgentPolicy] = [:]

    public init(groups: [String: AgentPolicy] = [:]) {
        self.groups = groups
    }

    /// The policy that applies, never one the group does not allow.
    public func policy(for group: AgentToolGroup) -> AgentPolicy {
        guard let chosen = groups[group.rawValue], group.choices.contains(chosen) else { return group.defaultPolicy }
        return chosen
    }

    public mutating func set(_ policy: AgentPolicy, for group: AgentToolGroup) {
        guard group.choices.contains(policy) else { return }
        groups[group.rawValue] = policy
    }

    public static func file(_ paths: WarrenPaths) -> URL {
        paths.configDirectory.appendingPathComponent("agents.json")
    }

    /// Defaults when the file is missing or unreadable.
    public static func load(_ paths: WarrenPaths) -> AgentPolicies {
        guard let data = try? Data(contentsOf: file(paths)),
              let policies = try? JSONDecoder().decode(AgentPolicies.self, from: data) else { return AgentPolicies() }
        return policies
    }

    public func save(_ paths: WarrenPaths) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.file(paths), options: .atomic)
    }
}
