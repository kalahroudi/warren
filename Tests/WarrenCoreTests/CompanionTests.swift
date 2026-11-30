// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct CompanionTests {
    private let root: URL
    private let paths: WarrenPaths

    init() throws {
        root = try temporaryDirectory("companions")
        paths = WarrenPaths(root: root.appendingPathComponent("home"))
    }

    private func laravel(_ extra: [String: String] = [:], composer: [String] = []) throws -> ResolvedSite {
        let directory = root.appendingPathComponent("app-\(UUID().uuidString.prefix(6))")
        let packages = (["laravel/framework"] + composer).map { "\"\($0)\":\"*\"" }.joined(separator: ",")
        var files = [
            "composer.json": #"{"require":{"php":"^8.3","# + packages + "}}",
            "artisan": "",
            "package.json": #"{"scripts":{"dev":"vite","build":"vite build"},"devDependencies":{"vite":"^8"}}"#,
            ".env.example": "QUEUE_CONNECTION=database\n",
        ]
        files.merge(extra) { _, new in new }
        for (name, text) in files {
            let file = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return try SiteRegistry(paths: paths).add(path: directory.path)
    }

    // MARK: Detection

    @Test func laravelGetsViteAQueueWorkerAndTheScheduler() throws {
        let found = try Companions.detect(site: laravel())
        #expect(found.map(\.id) == ["vite", "queue", "schedule"])
        #expect(found[0].command == "npm run dev -- --host 127.0.0.1")
        #expect(found[1].command == "php artisan queue:listen --tries=1" && found[1].enabledByDefault)
        // No scheduled tasks in the app, so the scheduler starts off.
        #expect(!found[2].enabledByDefault)
    }

    @Test func aSyncQueueNeedsNoWorker() throws {
        let found = try Companions.detect(site: laravel([".env": "QUEUE_CONNECTION=sync\n"]))
        #expect(found.first { $0.id == "queue" }?.enabledByDefault == false)
    }

    @Test func scheduledTasksSwitchTheSchedulerOn() throws {
        let site = try laravel(["routes/console.php": "<?php\nSchedule::command('inspire')->hourly();\n"])
        #expect(Companions.detect(site: site).first { $0.id == "schedule" }?.enabledByDefault == true)
    }

    @Test func horizonAndReverbAreUsedWhenInstalled() throws {
        let site = try laravel([".env": "QUEUE_CONNECTION=redis\n"], composer: ["laravel/horizon", "laravel/reverb"])
        let found = Companions.detect(site: site)
        #expect(found.first { $0.id == "queue" }?.kind == .horizon)
        #expect(found.first { $0.id == "queue" }?.enabledByDefault == true)
        let reverb = try #require(found.first { $0.id == "reverb" })
        #expect(reverb.needsPort && reverb.command.contains("--host=127.0.0.1"))
    }

    @Test func theLockfileChoosesThePackageManager() throws {
        #expect(try Companions.detect(site: laravel(["pnpm-lock.yaml": ""]))[0]
            .command == "pnpm run dev --host 127.0.0.1")
        #expect(try Companions.detect(site: laravel(["bun.lock": ""]))[0].command == "bun run dev --host 127.0.0.1")
        #expect(try Companions.detect(site: laravel(["yarn.lock": ""]))[0].command == "yarn dev --host 127.0.0.1")
    }

    @Test func warrenTomlAddsProcessesAndSwitchesDetectedOnesOff() throws {
        let site =
            try laravel(
                [".warren.toml": "[processes]\nvite = \"\"\nmail = \"php artisan mail:watch\"\nBad_Name = \"x\"\n"]
            )
        let found = Companions.detect(site: site)
        #expect(!found.contains { $0.id == "vite" })
        #expect(found.first { $0.id == "mail" }?.command == "php artisan mail:watch")
        #expect(!found.contains { $0.id == "Bad_Name" })
        let config = try ProjectConfig.parse("[processes]\nworker = \"node worker.js\"\n")
        #expect(config.processes == ["worker": "node worker.js"] && config.warnings.isEmpty)
    }

    @Test func aNodeSiteHasOnlyWhatItNames() throws {
        let directory = root.appendingPathComponent("node")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"{"scripts":{"dev":"node server.js"}}"#
            .write(to: directory.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let site = try SiteRegistry(paths: paths).add(path: directory.path)
        #expect(Companions.detect(site: site).isEmpty)
    }

    @Test func switchesAreRememberedPerSite() throws {
        let site = try laravel()
        let settings = CompanionSettings(paths: paths)
        let schedule = try #require(Companions.detect(site: site).first { $0.id == "schedule" })
        #expect(!settings.isEnabled(schedule, site: site.id))
        try settings.set(true, companion: "schedule", site: site.id)
        #expect(CompanionSettings(paths: paths).isEnabled(schedule, site: site.id))
        settings.forget(site: site.id)
        #expect(!settings.isEnabled(schedule, site: site.id))
    }

    // MARK: Running

    @Test func companionsStartAfterOneApprovalAndStopWithTheSite() async throws {
        let site = try laravel()
        let launch = FakeLaunch()
        let processes = SiteProcesses(paths: paths, launch: launch, routesChanged: {})
        let asked = Asked()
        try await processes.startCompanions(site, approve: { steps in
            asked.record(steps.map(\.id))
            return PlanApproval(approved: Set(steps.map(\.id)), trust: true)
        }, environment: ["PATH": "/usr/bin"])
        #expect(asked.calls == [["companion-vite", "companion-queue"]])
        #expect(launch.calls.filter { $0.hasPrefix("bootstrap") }.count == 2)
        let plist = paths.runDirectory.appendingPathComponent("proc-\(site.id)-vite.plist")
        let job = try #require(NSDictionary(contentsOf: plist))
        let variables = try #require(job["EnvironmentVariables"] as? [String: String])
        #expect(variables["__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"] == site.domains.joined(separator: ","))
        #expect((job["StandardOutPath"] as? String)?.hasSuffix("site-\(site.id)-vite.log") == true)
        // Trusted now: a second start asks nothing.
        try processes.stopCompanions(site)
        try await processes.startCompanions(site, approve: { steps in
            asked.record(steps.map(\.id))
            return .none
        }, environment: ["PATH": "/usr/bin"])
        #expect(asked.calls.count == 1)
        try processes.stopCompanions(site)
        let left = try FileManager.default.contentsOfDirectory(atPath: paths.runDirectory.path)
        #expect(!left.contains { $0.hasPrefix("proc-") })
    }

    @Test func aDeclinedCompanionDoesNotStart() async throws {
        let site = try laravel()
        let launch = FakeLaunch()
        let processes = SiteProcesses(paths: paths, launch: launch, routesChanged: {})
        try await processes.startCompanions(site, approve: { _ in .none }, environment: [:])
        #expect(launch.calls.isEmpty)
    }

    @Test func reverbGetsTheSitesWebSocketPathsInTheProxy() throws {
        let site = try laravel()
        // The proxy's admin socket must fit macOS's socket path limit, so this one needs a short folder.
        let short = WarrenPaths(root: URL(fileURLWithPath: "/tmp/wc-\(UUID().uuidString.prefix(6))"))
        defer { try? FileManager.default.removeItem(at: short.root) }
        try FileManager.default.createDirectory(at: short.runDirectory, withIntermediateDirectories: true)
        try Data("4321".utf8).write(to: short.realtimeMarker(site.id))
        try Data().write(to: short.runDirectory.appendingPathComponent("php-\(site.id).plist"))
        let plan = try CaddyConfig.plan(sites: [site], ports: ProxyPorts(), paths: short)
        #expect(plan.routes.first?.realtimePort == 4321)
        #expect(plan.configJSON.contains("\"/app/*\"") && plan.configJSON.contains("localhost:4321"))
    }

    // MARK: Certificates

    @Test func aDevServerCertificateIsSignedForTheSiteAndLoopback() throws {
        let site = try laravel()
        let authority = paths.caddyRootCertificate.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: authority, withIntermediateDirectories: true)
        let key = authority.appendingPathComponent("root.key").path
        #expect(try Shell.run("/usr/bin/openssl", ["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
            .status == 0)
        #expect(try Shell.run("/usr/bin/openssl", [
            "req", "-x509", "-new", "-key", key, "-subj", "/CN=Test", "-days", "2",
            "-out", paths.caddyRootCertificate.path,
        ]).status == 0)
        let files = try #require(try SiteCertificate.ensure(for: site, paths: paths))
        let text = try Shell.run("/usr/bin/openssl", ["x509", "-in", files.certificate.path, "-noout", "-text"]).output
        #expect(text.contains("DNS:\(site.domains[0])") && text.contains("IP Address:127.0.0.1"))
        let keyText = try Shell.run("/usr/bin/openssl", ["pkey", "-in", files.key.path, "-noout", "-text"]).output
        #expect(keyText.contains("prime256v1") || keyText.contains("P-256"))
        let attributes = try FileManager.default.attributesOfItem(atPath: files.key.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        // Reused while fresh, replaced near its end.
        let stamp = try FileManager.default.attributesOfItem(atPath: files.certificate.path)[.modificationDate] as? Date
        _ = try SiteCertificate.ensure(for: site, paths: paths)
        #expect(try FileManager.default
            .attributesOfItem(atPath: files.certificate.path)[.modificationDate] as? Date == stamp)
        _ = try SiteCertificate.ensure(for: site, paths: paths, now: Date().addingTimeInterval(25 * 86400))
        #expect(try FileManager.default
            .attributesOfItem(atPath: files.certificate.path)[.modificationDate] as? Date != stamp)
    }

    @Test func noAuthorityMeansNoCertificate() throws {
        #expect(try SiteCertificate.ensure(for: laravel(), paths: paths) == nil)
    }

    // MARK: Plan and paths

    @Test func aLaravelFrontEndGetsNodeAndItsPackages() throws {
        let site = try laravel(["package.json": #"{"scripts":{"dev":"vite"},"devDependencies":{"vite":"^8"}}"#])
        let plan = SetupPlanner(paths: paths).plan(for: site, registered: true, inventory: [])
        #expect(plan.runtimes.contains { $0.requirement.kind == .node })
        let front = try #require(plan.steps.first { $0.id == "frontend" })
        #expect(front.command == ["npm", "install"] && front.state == .todo && front.runsProjectCode)
    }

    @Test func aLongWarrenFolderMovesThePHPSocket() {
        let long = WarrenPaths(root: URL(fileURLWithPath: "/" + String(repeating: "x", count: 90)))
        #expect(long.phpSocket("shop").path == "/tmp/warren-\(getuid())-php-shop.sock")
        #expect(WarrenPaths(root: URL(fileURLWithPath: "/w")).phpSocket("shop").path == "/w/run/php-shop.sock")
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String]] = []

    var calls: [[String]] {
        lock.withLock { stored }
    }

    func record(_ ids: [String]) {
        lock.withLock { stored.append(ids) }
    }
}
