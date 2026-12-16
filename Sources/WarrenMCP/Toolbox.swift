// SPDX-License-Identifier: Apache-2.0

import Foundation
import MCP
import WarrenCore

/// A tool call that cannot go ahead; its message goes back to the agent as an error result.
struct ToolFailure: Error, LocalizedError {
    let message: String
    /// What the activity log records.
    var outcome = "failed"

    init(_ message: String, outcome: String = "failed") {
        self.message = message
        self.outcome = outcome
    }

    var errorDescription: String? {
        message
    }
}

/// Runs Warren's MCP tools against the same core code the app and CLI use. It knows nothing about the transport, so
/// tests call it directly.
public struct Toolbox: Sendable {
    public typealias Approver = @Sendable (AgentApprovalRequest) async -> AgentApprovalOutcome

    public let paths: WarrenPaths
    let approver: Approver
    let log: AgentActivityLog

    /// `approver` asks the user; the server's default sends the request to the app.
    public init(paths: WarrenPaths, approver: @escaping Approver) {
        self.paths = paths
        self.approver = approver
        log = AgentActivityLog(paths: paths)
    }

    /// Calls one tool and records it in the activity log.
    public func call(_ name: String, arguments: [String: Value], client: String) async -> CallTool.Result {
        guard let tool = AgentTool.named(name) else {
            return .init(content: [.text("Unknown tool \(name).")], isError: true)
        }
        let call = Call(tool: tool, arguments: arguments, client: client)
        do {
            let text = try await run(call)
            if tool.writes {
                log.append(AgentActivityEntry(client: client, tool: name, target: call.target, outcome: "done",
                                              approved: call.approval.wasAsked))
            }
            return .init(content: [.text(text)], isError: false)
        } catch {
            let failure = error as? ToolFailure ?? ToolFailure(error.localizedDescription)
            if tool.writes {
                log.append(AgentActivityEntry(client: client, tool: name, target: call.target,
                                              outcome: failure.outcome))
            }
            return .init(content: [.text(failure.message)], isError: true)
        }
    }

    private func run(_ call: Call) async throws -> String {
        switch call.tool.name {
        case "list_sites": try listSites()
        case "get_site": try getSite(call.string("site"))
        case "site_logs": try siteLogs(call)
        case "site_plan": try sitePlan(call.string("site"))
        case "list_services": listServices()
        case "service_connection": try serviceConnection(call.string("service"))
        case "service_logs": try serviceLogs(call)
        case "list_runtimes": try listRuntimes()
        case "list_templates": listTemplates()
        case "share_status": try shareStatus()
        case "setup_status": setupStatus()
        case "mail_status": mailStatus()
        case "mail_list": try await mailList(call)
        case "mail_show": try await mailShow(call)
        case "mail_links": try await mailLinks(call)
        case "mail_html_check": try await mailHTMLCheck(call)
        case "mail_spam": try await mailSpam(call)
        default: try await runWrite(call)
        }
    }

    // MARK: Read tools

    struct SiteLine: Encodable {
        let id: String
        let address: String
        let domains: [String]
        let path: String
        let framework: String
        let state: String
        let port: Int?
        let exitCode: Int32?
        let shareURL: String?
    }

    func siteLine(_ site: ResolvedSite, processes: SiteProcesses, sharing: SiteSharing) -> SiteLine {
        let detection = FrameworkDetector.detect(site: site)
        let state = processes.state(of: site, detection: detection)
        var exitCode: Int32?
        if case let .crashed(code) = state {
            exitCode = code
        }
        return SiteLine(
            id: site.id, address: "https://\(site.domains.first ?? site.id)", domains: site.domains, path: site.path,
            framework: detection.displayName, state: state.word,
            port: site.port ?? processes.ports.assigned(for: site.id), exitCode: exitCode,
            shareURL: sharing.status(of: site.id).url
        )
    }

    func listSites() throws -> String {
        let processes = SiteProcesses(paths: paths)
        let sharing = SiteSharing(paths: paths)
        let sites = try SiteRegistry(paths: paths).list()
        if sites.isEmpty {
            return "No sites are registered. Create one with create_site, or ask the user to add a folder in Warren."
        }
        return json(sites.map { siteLine($0, processes: processes, sharing: sharing) })
    }

    struct ProcessLine: Encodable {
        let name: String
        let title: String
        let command: String
        let enabled: Bool
        let state: String
    }

    struct SiteDetail: Encodable {
        let site: SiteLine
        let settings: ResolvedSite
        let startsWith: String
        let packageManager: String?
        let notes: [String]
        let processes: [ProcessLine]
    }

    func site(_ id: String) throws -> ResolvedSite {
        do {
            return try SiteRegistry(paths: paths).show(id: id)
        } catch {
            throw ToolFailure("No site '\(id)'. list_sites shows the registered sites.")
        }
    }

    func getSite(_ id: String) throws -> String {
        let site = try site(id)
        let processes = SiteProcesses(paths: paths)
        let detection = FrameworkDetector.detect(site: site)
        return json(SiteDetail(
            site: siteLine(site, processes: processes, sharing: SiteSharing(paths: paths)),
            settings: site,
            startsWith: detection.startLine,
            packageManager: detection.packageManager?.rawValue,
            notes: detection.notes,
            processes: processes.companions(of: site, detection: detection).map {
                ProcessLine(name: $0.id, title: $0.companion.title, command: $0.companion.command,
                            enabled: $0.enabled, state: $0.state.word)
            }
        ))
    }

    func siteLogs(_ call: Call) throws -> String {
        let site = try site(call.string("site"))
        let count = call.lineCount
        let processes = SiteProcesses(paths: paths)
        let lines = if let process = call.optionalString("process") {
            processes.companionLines(site.id, process, count: count)
        } else {
            processes.lastLines(site.id, count: count)
        }
        return lines.isEmpty ? "\(site.id) has no log lines yet." : lines.joined(separator: "\n")
    }

    func sitePlan(_ target: String) throws -> String {
        let registry = SiteRegistry(paths: paths)
        let manager = RuntimeManager(paths: paths)
        let inventory = (try? manager.inventory()) ?? []
        let tools = (try? manager.installedTools()) ?? []
        let planner = SetupPlanner(paths: paths)
        let folder = URL(fileURLWithPath: target).standardizedFileURL.path
        let known = (try? registry.show(id: target)) ?? (try? registry.list())?.first {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == folder
        }
        if let site = known {
            return json(planner.plan(for: site, registered: true, inventory: inventory, tools: tools))
        }
        var isDirectory: ObjCBool = false
        guard target.hasPrefix("/"), FileManager.default.fileExists(atPath: target, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw ToolFailure("'\(target)' is neither a registered site nor an absolute folder path.")
        }
        let site = try registry.preview(path: target)
        return json(planner.plan(for: site, registered: false, inventory: inventory, tools: tools))
    }

    struct ServiceLine: Encodable {
        let id: String
        let kind: String
        let version: String
        let state: String
        let port: Int
        let url: String?
        let databases: [String: String]
    }

    func listServices() -> String {
        let manager = ServiceManager(paths: paths)
        let services = manager.currentServices()
        if services.isEmpty {
            return "No services are installed. install_service adds one."
        }
        return json(services.map {
            ServiceLine(id: $0.id, kind: manager.store.get($0.id)?.kind.rawValue ?? "", version: $0.version,
                        state: $0.runState.rawValue, port: $0.port, url: $0.webURL ?? $0.url, databases: $0.databases)
        })
    }

    struct ConnectionLine: Encodable {
        let host: String
        let port: Int
        let user: String?
        let url: String?
        let secret: String?
        let console: String?
    }

    func installedService(_ id: String, manager: ServiceManager) throws -> InstalledService {
        do {
            return try manager.service(id)
        } catch {
            throw ToolFailure("No service '\(id)'. list_services shows the installed ones.")
        }
    }

    func serviceConnection(_ id: String) throws -> String {
        let manager = ServiceManager(paths: paths)
        let recipe = try manager.recipe(installedService(id, manager: manager))
        let connection = recipe.connection
        return json(ConnectionLine(host: connection.host, port: connection.port, user: connection.user,
                                   url: connection.url, secret: connection.secret, console: recipe.webConsole))
    }

    func serviceLogs(_ call: Call) throws -> String {
        let manager = ServiceManager(paths: paths)
        let service = try installedService(call.string("service"), manager: manager)
        let text = try (try? String(contentsOf: manager.logs(of: service.id), encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").suffix(call.lineCount)
        return lines.isEmpty ? "\(service.id) has no log lines yet." : lines.joined(separator: "\n")
    }

    struct RuntimeLine: Encodable {
        let runtime: String
        let version: String
        let path: String
        let bytes: Int64
    }

    func listRuntimes() throws -> String {
        let installed = try RuntimeManager(paths: paths).inventory()
        if installed.isEmpty {
            return "No runtimes are installed. install_runtime adds one."
        }
        return json(installed.map {
            RuntimeLine(runtime: $0.kind.rawValue, version: $0.version, path: $0.path.path, bytes: $0.bytes)
        })
    }

    struct TemplateLine: Encodable {
        let id: String
        let name: String
        let summary: String
        let runtime: String
    }

    struct Templates: Encodable {
        let templates: [TemplateLine]
        let blank: [String]
    }

    func listTemplates() -> String {
        json(Templates(
            templates: ProjectTemplate.all.map {
                TemplateLine(id: $0.id, name: $0.name, summary: $0.summary, runtime: $0.runtime.rawValue)
            },
            blank: BlankKind.allCases.map(\.rawValue)
        ))
    }

    struct ShareLine: Encodable {
        let site: String
        let kind: String?
        let status: String
        let url: String?
    }

    func shareStatus() throws -> String {
        let sharing = SiteSharing(paths: paths)
        let lines = try SiteRegistry(paths: paths).list().compactMap { site -> ShareLine? in
            let record = sharing.record(for: site.id)
            let status = sharing.status(of: site.id)
            guard record != nil || status.url != nil else { return nil }
            return ShareLine(site: site.id, kind: record?.kind.rawValue, status: status.word,
                             url: status.url ?? record?.url)
        }
        return lines.isEmpty ? "No site is shared." : json(lines)
    }

    struct SetupLine: Encodable {
        let step: String
        let state: String
        let detail: String?
    }

    struct SetupSummary: Encodable {
        let complete: Bool
        let steps: [SetupLine]
    }

    func setupStatus() -> String {
        let status = SetupAssessor(paths: paths).assess()
        let steps = [SetupStep.https, .trust, .domains].map { step -> SetupLine in
            switch status.state(of: step) {
            case .done: SetupLine(step: step.title, state: "done", detail: nil)
            case .pending: SetupLine(step: step.title, state: "not done", detail: nil)
            case let .attention(text): SetupLine(step: step.title, state: "needs attention", detail: text)
            }
        }
        return json(SetupSummary(complete: status.isComplete, steps: steps))
    }

    // MARK: Helpers

    func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(bytes: data, encoding: .utf8) ?? "{}"
    }
}

/// One call's arguments, and whether the user was asked.
final class Call: @unchecked Sendable {
    let tool: AgentTool
    let arguments: [String: Value]
    let client: String
    var approval = Approval.notAsked
    /// Set when the user declined inside core code, which only sees "not approved".
    var failure: ToolFailure?

    enum Approval {
        case notAsked
        case approved(trust: Bool)

        var wasAsked: Bool {
            if case .approved = self {
                return true
            }
            return false
        }
    }

    init(tool: AgentTool, arguments: [String: Value], client: String) {
        self.tool = tool
        self.arguments = arguments
        self.client = client
    }

    /// The main argument, for the activity log. Never the snippet's code.
    var target: String? {
        for key in ["site", "service", "name", "kind", "runtime", "message", "share"] {
            if let value = optionalString(key) {
                return value
            }
        }
        return tool.name == "run_snippet" ? "standalone" : nil
    }

    func optionalString(_ key: String) -> String? {
        guard let value = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let value = optionalString(key) else { throw ToolFailure("Missing '\(key)'.") }
        return value
    }

    func integer(_ key: String) -> Int? {
        if let value = arguments[key]?.intValue {
            return value
        }
        if let value = arguments[key]?.doubleValue {
            return Int(value)
        }
        return arguments[key]?.stringValue.flatMap { Int($0) }
    }

    var lineCount: Int {
        min(max(integer("lines") ?? 60, 1), 500)
    }
}
