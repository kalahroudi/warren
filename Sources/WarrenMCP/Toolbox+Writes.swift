// SPDX-License-Identifier: Apache-2.0

import Foundation
import MCP
import WarrenCore

/// Tools that change something. Each goes through `gate`: the group's policy decides whether it runs, asks the user
/// in the app, or is refused. Commands from a project still need the consent 012 asks for, whatever the policy.
extension Toolbox {
    func runWrite(_ call: Call) async throws -> String {
        switch call.tool.name {
        case "start_site", "restart_site": try await startSite(call)
        case "stop_site": try await stopSite(call)
        case "start_service", "stop_service": try await setService(call)
        case "stop_share": try await stopShare(call)
        case "setup_site": try await setupSite(call)
        case "create_site": try await createSite(call)
        case "install_service": try await installService(call)
        case "install_runtime": try await installRuntime(call)
        case "share_site": try await shareSite(call)
        case "run_snippet": try await runSnippet(call)
        case "mail_share": try await mailShare(call)
        case "mail_stop_share": try await mailStopShare(call)
        case "mail_release": try await mailRelease(call)
        case "mail_pop3": try await mailPOP3(call)
        default: throw ToolFailure("Unknown tool \(call.tool.name).")
        }
    }

    // MARK: The gate

    /// Applies the group's policy. `mustAsk` asks even under Auto (used when a project's code would run untrusted).
    func gate(
        _ call: Call, title: String, detail: String, commands: [String] = [], canTrust: Bool = false,
        mustAsk: Bool = false
    ) async throws {
        let group = call.tool.group
        switch AgentPolicies.load(paths).policy(for: group) {
        case .off:
            throw ToolFailure(
                "\(call.tool.name) is turned off in Warren (Agents, \"\(group.title)\"). Ask the user to do it in "
                    + "Warren, or to allow it there.",
                outcome: "off"
            )
        case .auto where !mustAsk:
            return
        case .auto, .ask:
            try await ask(call, title: title, detail: detail, commands: commands, canTrust: canTrust)
        }
    }

    @discardableResult
    func ask(_ call: Call, title: String, detail: String, commands: [String], canTrust: Bool) async throws -> Bool {
        let request = AgentApprovalRequest(
            client: call.client, tool: call.tool.name, title: title, detail: detail, commands: commands,
            canTrust: canTrust
        )
        switch await approver(request) {
        case let .approved(trust):
            call.approval = .approved(trust: trust)
            return trust
        case .denied:
            throw ToolFailure("The user declined \"\(title)\" in Warren. Nothing was done.", outcome: "denied")
        case .timedOut:
            throw ToolFailure(
                "Nobody answered \"\(title)\" in Warren within \(Int(AgentApprovals.defaultTimeout / 60)) minutes, "
                    + "so nothing was done. Ask the user to look at Warren, then try again.",
                outcome: "no answer"
            )
        case .noApp:
            throw ToolFailure(
                "\"\(title)\" needs the user's approval in the Warren app, which could not be opened. Ask the user "
                    + "to open Warren, then try again.",
                outcome: "app not open"
            )
        }
    }

    /// The approval core code asks for before it runs a project's commands. An approval already given for this call
    /// covers them; otherwise the user is asked now, with the exact commands.
    func projectApproval(_ call: Call, title: String, detail: String) -> PlanRunner.Approval {
        { steps in
            if case let .approved(trust) = call.approval {
                return PlanApproval(approved: Set(steps.map(\.id)), trust: trust)
            }
            do {
                let trust = try await ask(call, title: title, detail: detail,
                                          commands: steps.map { $0.commandLine ?? $0.title }, canTrust: true)
                return PlanApproval(approved: Set(steps.map(\.id)), trust: trust)
            } catch {
                call.failure = error as? ToolFailure
                return .none
            }
        }
    }

    // MARK: Sites

    func startSite(_ call: Call) async throws -> String {
        let site = try site(call.string("site"))
        let processes = SiteProcesses(paths: paths)
        let detection = FrameworkDetector.detect(site: site)
        let restart = call.tool.name == "restart_site"
        let verb = restart ? "Restart" : "Start"
        let untrusted = processes.approvalStep(for: site, detection: detection)
        try await gate(
            call, title: "\(verb) \(site.id)",
            detail: "Runs the site's start command in \(site.path) and serves it at https://\(site.domains.first ?? site.id).",
            commands: [untrusted?.commandLine ?? detection.startLine], canTrust: untrusted != nil
        )
        if restart {
            try processes.stop(site)
        }
        do {
            try await processes.start(site, approve: projectApproval(
                call, title: "\(verb) \(site.id)",
                detail: "The start command comes from the project, so Warren asks before running it."
            ))
        } catch {
            throw call.failure ?? ToolFailure(error.localizedDescription)
        }
        let line = siteLine(site, processes: processes, sharing: SiteSharing(paths: paths))
        return json(line)
    }

    func stopSite(_ call: Call) async throws -> String {
        let site = try site(call.string("site"))
        try await gate(call, title: "Stop \(site.id)", detail: "Stops the site and the processes beside it.")
        try SiteProcesses(paths: paths).stop(site)
        return "Stopped \(site.id)."
    }

    func setupSite(_ call: Call) async throws -> String {
        let site = try site(call.string("site"))
        let manager = RuntimeManager(paths: paths)
        let plan = SetupPlanner(paths: paths).plan(
            for: site, registered: true, inventory: (try? manager.inventory()) ?? [],
            tools: (try? manager.installedTools()) ?? []
        )
        let steps = PlanRunner.selectedSteps(plan)
        guard !steps.isEmpty else { return "Nothing to do: \(site.id) is set up." }
        let projectCode = steps.contains(where: \.runsProjectCode)
        try await gate(
            call, title: "Set up \(site.id)",
            detail: "Runs \(steps.count) setup step\(steps.count == 1 ? "" : "s") for \(site.path).",
            commands: steps.map { $0.commandLine ?? $0.title }, canTrust: projectCode
        )
        return try await execute(plan, site: site, call: call, title: "Set up \(site.id)")
    }

    struct StepLine: Encodable {
        let step: String
        let result: String
        let detail: String?
    }

    struct RunReport: Encodable {
        let site: String
        let succeeded: Bool
        let steps: [StepLine]
        let lastLines: [String]
    }

    /// Runs a plan with the call's approval, values filled the way the app offers them, and a short report.
    func execute(_ plan: SetupPlan, site: ResolvedSite, call: Call, title: String) async throws -> String {
        let output = OutputTail()
        let summary = await PlanRunner(paths: paths, site: site).run(
            plan: plan,
            approve: projectApproval(call, title: title,
                                     detail: "These commands come from the project, so Warren asks before running them."),
            values: { prompts in Self.offeredValues(prompts, site: site) },
            onEvent: { event in
                if case let .output(_, line) = event {
                    output.append(line)
                }
            }
        )
        if let failure = call.failure {
            throw failure
        }
        let titles = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.id, $0.title) })
        let steps = summary.order.compactMap { id -> StepLine? in
            guard let result = summary.results[id] else { return nil }
            let title = titles[id] ?? id
            return switch result {
            case .done: StepLine(step: title, result: "done", detail: nil)
            case let .skipped(reason): StepLine(step: title, result: "skipped", detail: reason)
            case .cancelled: StepLine(step: title, result: "stopped", detail: nil)
            case let .failed(code, lines):
                StepLine(
                    step: title,
                    result: "failed",
                    detail: "exit \(code): " + lines.suffix(5).joined(separator: "\n")
                )
            }
        }
        let report = RunReport(site: site.id, succeeded: summary.succeeded, steps: steps, lastLines: output.lines)
        guard summary.succeeded else { throw ToolFailure(json(report)) }
        return json(report)
    }

    /// The site's address and generated secrets, as the app offers them; values with no offer stay empty.
    static func offeredValues(_ prompts: [EnvPrompt], site: ResolvedSite) -> [String: String] {
        var values: [String: String] = [:]
        for prompt in prompts {
            switch prompt.offer {
            case .siteURL: values[prompt.name] = EnvPrompts.siteURL(domain: site.domains.first ?? "\(site.id).test")
            case .generate: values[prompt.name] = EnvPrompts.generatedSecret()
            case .none: break
            }
        }
        return values
    }

    func createSite(_ call: Call) async throws -> String {
        let name = try call.string("name")
        let source: NewProjectSource
        let label: String
        if let id = call.optionalString("template") {
            guard let template = ProjectTemplate.named(id) else {
                throw ToolFailure("No template '\(id)'. list_templates shows them.")
            }
            (source, label) = (.template(template), template.name)
        } else if let kind = call.optionalString("blank") {
            guard let blank = BlankKind(rawValue: kind) else { throw ToolFailure("No blank kind '\(kind)'.") }
            (source, label) = (.blank(blank), "a blank \(blank.rawValue) project")
        } else {
            throw ToolFailure("Give a template (list_templates) or a blank kind.")
        }
        let location = ProjectCreator.defaultLocation
        try await gate(
            call, title: "Create \(name)",
            detail: "Creates \(location.appendingPathComponent(name).path) from \(label), registers it as a site and "
                + "runs its setup (downloads the template and installs its packages)."
        )
        let site = try ProjectCreator(paths: paths)
            .create(NewProjectRequest(name: name, location: location, source: source))
        _ = NetworkServices(paths: paths).applyRegistryChange()
        let manager = RuntimeManager(paths: paths)
        if case let .template(template) = source {
            let plan = TemplatePlanner.plan(template, site: site, inventory: (try? manager.inventory()) ?? [])
            _ = try await execute(plan, site: site, call: call, title: "Create \(name)")
        }
        let plan = SetupPlanner(paths: paths).plan(
            for: site, registered: true, inventory: (try? manager.inventory()) ?? [],
            tools: (try? manager.installedTools()) ?? []
        )
        if !PlanRunner.selectedSteps(plan).isEmpty {
            _ = try await execute(plan, site: site, call: call, title: "Set up \(name)")
        }
        return json(siteLine(site, processes: SiteProcesses(paths: paths), sharing: SiteSharing(paths: paths)))
    }

    // MARK: Services, runtimes, sharing

    func setService(_ call: Call) async throws -> String {
        let manager = ServiceManager(paths: paths)
        let service = try installedService(call.string("service"), manager: manager)
        let start = call.tool.name == "start_service"
        try await gate(call, title: "\(start ? "Start" : "Stop") \(service.id)",
                       detail: start ? "Starts the service on port \(service.port)." : "Stops the service.")
        if start {
            try await manager.start(service.id)
            return "\(service.id) is running on port \(service.port)."
        }
        try await manager.stop(service.id)
        return "Stopped \(service.id)."
    }

    func installService(_ call: Call) async throws -> String {
        let name = try call.string("kind")
        guard let kind = ServiceKind(rawValue: name) else { throw ToolFailure("No service kind '\(name)'.") }
        let line = call.optionalString("line")
        guard let release = ServiceCatalog.release(kind: kind, line: line) else {
            throw ToolFailure("Warren does not offer \(kind.displayName) \(line ?? "").")
        }
        try await gate(
            call, title: "Install \(kind.displayName) \(release.version)",
            detail: "Downloads about \(release.downloadMB) MB from \(release.source) and sets it up on free ports."
        )
        let service = try await ServiceManager(paths: paths).install(kind, line: line)
        return "Installed \(service.id) on port \(service.port). start_service starts it."
    }

    func installRuntime(_ call: Call) async throws -> String {
        let name = try call.string("runtime")
        guard let kind = RuntimeKind(rawValue: name) else { throw ToolFailure("No runtime '\(name)'.") }
        let version = call.optionalString("version") ?? "latest"
        try await gate(call, title: "Install \(kind.rawValue) \(version)",
                       detail: "Downloads \(kind.rawValue) \(version) into Warren's runtimes folder.")
        try await RuntimeManager(paths: paths).install(kind, version: version)
        return try "Installed. Now installed: "
            + RuntimeManager(paths: paths).inventory().filter { $0.kind == kind }.map(\.version)
            .joined(separator: ", ")
    }

    func shareSite(_ call: Call) async throws -> String {
        let site = try site(call.string("site"))
        try await gate(
            call, title: "Share \(site.id) on the internet",
            detail: "Anyone with the link can open \(site.id) while it is shared. Uses a Cloudflare quick link "
                + "(trycloudflare.com, no account). stop_share ends it.",
            mustAsk: true
        )
        let record = try await SiteSharing(paths: paths).share(site, ShareRequest(kind: .cloudflareQuick))
        return record.url.map { "\(site.id) is shared at \($0)." } ?? "\(site.id) is being shared; share_status shows the link."
    }

    func stopShare(_ call: Call) async throws -> String {
        let site = try site(call.string("site"))
        let sharing = SiteSharing(paths: paths)
        guard sharing.record(for: site.id) != nil else { return "\(site.id) is not shared." }
        try await gate(call, title: "Stop sharing \(site.id)", detail: "The public link stops working.")
        try await sharing.stop(site.id)
        return "Stopped sharing \(site.id)."
    }

    // MARK: Snippets

    func runSnippet(_ call: Call) async throws -> String {
        let code = try call.string("code")
        let language = call.optionalString("language").flatMap(ScratchLanguage.init(name:))
            ?? ScratchLanguage.guess(code) ?? .php
        let siteID = call.optionalString("site")
        if let siteID {
            _ = try site(siteID)
        }
        let context: ScratchContext = siteID.map(ScratchContext.site) ?? .standalone
        let setup: ScratchSetup
        do {
            setup = try ScratchResolver(paths: paths).resolve(language, context: context)
        } catch {
            throw ToolFailure(error.localizedDescription)
        }
        let place = siteID.map { " inside \($0)" } ?? ""
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = lines.prefix(80).joined(separator: "\n") + (lines.count > 80 ? "\n…" : "")
        try await gate(
            call, title: "Run a \(setup.label) snippet\(place)",
            detail: siteID == nil ? "Runs the code below on its own." :
                "Runs the code below with \(siteID!)'s code loaded (its packages, and a Laravel app booted).",
            commands: [shown], mustAsk: true
        )
        let consented = await ScratchConsent(paths: paths).confirm(setup, approve: projectApproval(
            call, title: "Run a snippet\(place)", detail: "Loads the site's code."
        ))
        guard consented else { throw call.failure ?? ToolFailure("Running the site's code was not approved.") }
        let timeout = TimeInterval(min(max(call.integer("timeout") ?? 30, 1), 300))
        let result = try await ScratchRunner(paths: paths).run(code, setup: setup, timeout: timeout)
        return json(result)
    }
}

/// The last lines a plan printed, kept for the report.
final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []

    func append(_ line: String) {
        lock.withLock {
            kept.append(line)
            if kept.count > 30 {
                kept.removeFirst(kept.count - 30)
            }
        }
    }

    var lines: [String] {
        lock.withLock { kept }
    }
}
