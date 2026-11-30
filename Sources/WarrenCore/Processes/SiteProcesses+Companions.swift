// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A companion and how it is doing.
public struct CompanionStatus: Equatable, Sendable, Identifiable {
    public let companion: Companion
    public let enabled: Bool
    public let state: SiteRunState

    public var id: String {
        companion.id
    }
}

public extension WarrenPaths {
    func companionLog(_ siteID: String, _ name: String) -> URL {
        logsDirectory.appendingPathComponent("site-\(siteID)-\(name).log")
    }

    /// Present while a site's Reverb runs: its port, so the proxy sends WebSocket traffic for the site to it.
    func realtimeMarker(_ siteID: String) -> URL {
        runDirectory.appendingPathComponent("realtime-\(siteID).port")
    }
}

/// Companions run as launchd jobs like the site's server: started with the site, stopped with it, never restarted
/// and never at login. Each command runs the project's code, so it is approved once, like the start command.
public extension SiteProcesses {
    static func companionLabel(_ siteID: String, _ name: String) -> String {
        "dev.warren.proc.\(siteID).\(name)"
    }

    private static func companionStem(_ siteID: String, _ name: String) -> String {
        "proc-\(siteID)-\(name)"
    }

    func companions(of site: ResolvedSite, detection: FrameworkDetection? = nil) -> [CompanionStatus] {
        let settings = CompanionSettings(paths: paths)
        return Companions.detect(site: site, detection: detection).map { companion in
            CompanionStatus(
                companion: companion, enabled: settings.isEnabled(companion, site: site.id),
                state: companionState(site.id, companion.id)
            )
        }
    }

    private func companionState(_ siteID: String, _ name: String) -> SiteRunState {
        guard host.hasPlist(stem: Self.companionStem(siteID, name)),
              let info = host.info(label: Self.companionLabel(siteID, name)) else { return .stopped }
        return info.running ? .running(managed: true) : .crashed(exitCode: info.lastExit)
    }

    /// What approving shows for a companion: its command, exactly.
    static func approvalStep(for companion: Companion, site: ResolvedSite) -> PlanStep {
        PlanStep(
            id: "companion-\(companion.id)", kind: .application, title: "Run \(companion.title) for \(site.name)",
            detail: companion.detail, command: ["/bin/sh", "-c", companion.command], runsProjectCode: true,
            state: .todo, waitsFor: [], enabledByDefault: true
        )
    }

    /// Starts the switched-on companions that are not running, asking once for any command not trusted yet. A
    /// companion that fails shows as stopped unexpectedly on its own row; it does not fail the site's start.
    func startCompanions(
        _ site: ResolvedSite, only names: Set<String>? = nil, approve: PlanRunner.Approval,
        environment given: [String: String]? = nil
    ) async throws {
        let statuses = companions(of: site).filter { status in
            names.map { $0.contains(status.id) } ?? status.enabled
        }
        let waiting = statuses.filter {
            if case .running = $0.state {
                false
            } else {
                true
            }
        }.map(\.companion)
        guard !waiting.isEmpty else { return }
        let registry = SiteRegistry(paths: paths)
        let trusted = (try? registry.trustedCommands(id: site.id)) ?? []
        let steps = waiting.map { Self.approvalStep(for: $0, site: site) }
        var approved = Set(steps.filter { step in step.command.map(trusted.contains) ?? false }.map(\.id))
        let asking = steps.filter { !approved.contains($0.id) }
        if !asking.isEmpty {
            let decision = await approve(asking)
            approved.formUnion(decision.approved)
            if decision.trust {
                let added = asking.filter { decision.approved.contains($0.id) }.compactMap(\.command)
                try? registry.setTrustedCommands(id: site.id, trusted + added.filter { !trusted.contains($0) })
            }
        }
        let environment = try given ?? siteEnvironment(site)
        for companion in waiting where approved.contains("companion-\(companion.id)") {
            try start(companion, site: site, environment: environment)
        }
    }

    func stopCompanion(_ site: ResolvedSite, name: String) throws {
        try host.stop(label: Self.companionLabel(site.id, name), stem: Self.companionStem(site.id, name))
        if name == "reverb" {
            try? FileManager.default.removeItem(at: paths.realtimeMarker(site.id))
            routesChanged()
        }
    }

    /// Stops every companion job of the site, including ones no longer detected.
    func stopCompanions(_ site: ResolvedSite) throws {
        let prefix = "proc-\(site.id)-"
        let plists = (try? FileManager.default.contentsOfDirectory(atPath: paths.runDirectory.path)) ?? []
        for file in plists where file.hasPrefix(prefix) && file.hasSuffix(".plist") {
            let name = String(file.dropFirst(prefix.count).dropLast(".plist".count))
            try stopCompanion(site, name: name)
        }
    }

    func setCompanion(_ name: String, enabled: Bool, site: ResolvedSite, approve: PlanRunner.Approval) async throws {
        try CompanionSettings(paths: paths).set(enabled, companion: name, site: site.id)
        if enabled {
            if case .running = state(of: site) {
                try await startCompanions(site, only: [name], approve: approve)
            }
        } else {
            try stopCompanion(site, name: name)
        }
    }

    func companionLines(_ siteID: String, _ name: String, count: Int) -> [String] {
        let text = (try? String(contentsOf: paths.companionLog(siteID, name), encoding: .utf8)) ?? ""
        return Array(text.split(separator: "\n").suffix(count).map(String.init))
    }

    // MARK: Starting one

    private func start(_ companion: Companion, site: ResolvedSite, environment: [String: String]) throws {
        var variables = environment
        var line = companion.command
        if companion.needsPort {
            let port = try ports.keep(for: "\(site.id).\(companion.id)")
            line = line.replacingOccurrences(of: "{port}", with: String(port))
            if companion.kind == .reverb {
                try variables.merge(prepareRealtime(site, port: port)) { _, new in new }
            }
        }
        if companion.kind == .vite {
            try variables.merge(viteEnvironment(site)) { _, new in new }
        }
        let job = ManagedJob(
            label: Self.companionLabel(site.id, companion.id), stem: Self.companionStem(site.id, companion.id),
            program: "/bin/sh", arguments: ["-c", line], environment: variables, directory: site.path,
            logFile: paths.companionLog(site.id, companion.id)
        )
        try host.start(job)
    }

    private var httpsPort: Int {
        NetworkSettings.load(paths).httpsPort
    }

    /// Vite serves HTTPS on the site's own name with a certificate from Warren's authority, so the page's scripts
    /// and hot reload share its trusted origin. Laravel's Vite plugin reads these variables.
    private func viteEnvironment(_ site: ResolvedSite) throws -> [String: String] {
        guard let domain = site.domains.first else { return [:] }
        var variables = ["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS": site.domains.joined(separator: ",")]
        if let files = try SiteCertificate.ensure(for: site, paths: paths) {
            variables["VITE_DEV_SERVER_KEY"] = files.key.path
            variables["VITE_DEV_SERVER_CERT"] = files.certificate.path
            variables["APP_URL"] = "https://\(domain)" + (httpsPort == 443 ? "" : ":\(httpsPort)")
        }
        return variables
    }

    /// Reverb listens on a loopback port; the proxy sends the site's `/app` and `/apps` paths to it, so browsers
    /// reach it as `wss://<site>.test`, and the app's own server-side calls go to it directly.
    private func prepareRealtime(_ site: ResolvedSite, port: Int) throws -> [String: String] {
        try FileManager.default.createDirectory(at: paths.runDirectory, withIntermediateDirectories: true)
        try Data(String(port).utf8).write(to: paths.realtimeMarker(site.id), options: .atomic)
        routesChanged()
        if let domain = site.domains.first {
            let directory = URL(fileURLWithPath: site.path, isDirectory: true)
            let example = EnvFile.exampleNames.map { directory.appendingPathComponent($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            try? EnvEditor.point([
                "REVERB_HOST": "127.0.0.1", "REVERB_PORT": String(port), "REVERB_SCHEME": "http",
                "VITE_REVERB_HOST": domain, "VITE_REVERB_PORT": String(httpsPort), "VITE_REVERB_SCHEME": "https",
            ], file: directory.appendingPathComponent(".env"), example: example, defaults: Self.realtimeDefaults)
        }
        return ["REVERB_SERVER_HOST": "127.0.0.1", "REVERB_SERVER_PORT": String(port)]
    }

    static let realtimeDefaults: [String: Set<String>] = [
        "REVERB_HOST": ["localhost", "127.0.0.1", "0.0.0.0"],
        "REVERB_PORT": ["8080"],
        "REVERB_SCHEME": ["http", "https"],
        "VITE_REVERB_HOST": ["${reverb_host}", "localhost"],
        "VITE_REVERB_PORT": ["${reverb_port}", "8080"],
        "VITE_REVERB_SCHEME": ["${reverb_scheme}", "http"],
    ]
}
