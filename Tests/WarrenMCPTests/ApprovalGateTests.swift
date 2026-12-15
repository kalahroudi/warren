// SPDX-License-Identifier: Apache-2.0

import Foundation
import MCP
import Testing
import WarrenCore
@testable import WarrenMCP

struct ApprovalGateTests {
    @Test func autoGroupsRunWithoutAsking() async throws {
        let sandbox = try Sandbox("auto")
        defer { sandbox.remove() }
        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        let result = await toolbox.call("stop_site", arguments: ["site": "shop"], client: "Cursor")
        #expect(result.isError == false)
        #expect(approver.requests.isEmpty)
        let entry = try #require(AgentActivityLog(paths: sandbox.paths).recent().first)
        #expect(entry.call == "stop_site shop")
        #expect(entry.outcome == "done")
        #expect(entry.client == "Cursor")
    }

    @Test func askGroupsWaitForTheUserAndADenialChangesNothing() async throws {
        let sandbox = try Sandbox("ask")
        defer { sandbox.remove() }
        var policies = AgentPolicies()
        policies.set(.ask, for: .lifecycle)
        try policies.save(sandbox.paths)

        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        let result = await toolbox.call("stop_site", arguments: ["site": "shop"], client: "claude-code")
        #expect(result.isError == true)
        #expect(text(result).contains("declined"))
        let request = try #require(approver.requests.first)
        #expect(request.title == "Stop shop")
        #expect(request.client == "claude-code")
        #expect(AgentActivityLog(paths: sandbox.paths).recent().first?.outcome == "denied")
    }

    @Test func approvedCallsRunAndAreLoggedAsApproved() async throws {
        let sandbox = try Sandbox("approved")
        defer { sandbox.remove() }
        var policies = AgentPolicies()
        policies.set(.ask, for: .lifecycle)
        try policies.save(sandbox.paths)
        let toolbox = Toolbox(paths: sandbox.paths, approver: FakeApprover(.approved(trust: false)).approver)
        let result = await toolbox.call("stop_site", arguments: ["site": "shop"], client: "test")
        #expect(result.isError == false)
        #expect(AgentActivityLog(paths: sandbox.paths).recent().first?.approved == true)
    }

    @Test func offGroupsAreRefusedWithAReason() async throws {
        let sandbox = try Sandbox("off")
        defer { sandbox.remove() }
        var policies = AgentPolicies()
        policies.set(.off, for: .runtime)
        try policies.save(sandbox.paths)
        let approver = FakeApprover(.approved(trust: false))
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        let result = await toolbox.call("install_runtime", arguments: ["runtime": "node"], client: "test")
        #expect(result.isError == true)
        #expect(text(result).contains("turned off"))
        #expect(approver.requests.isEmpty)
        #expect(AgentActivityLog(paths: sandbox.paths).recent().first?.outcome == "off")
    }

    @Test func sharingAndSnippetsAlwaysAskEvenIfTheFileSaysAuto() async throws {
        let sandbox = try Sandbox("always")
        defer { sandbox.remove() }
        try FileManager.default.createDirectory(at: sandbox.paths.configDirectory, withIntermediateDirectories: true)
        try Data(#"{"groups":{"share":"auto","code":"auto"}}"#.utf8).write(to: AgentPolicies.file(sandbox.paths))
        #expect(AgentPolicies.load(sandbox.paths).policy(for: .share) == .ask)

        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        _ = await toolbox.call("share_site", arguments: ["site": "shop"], client: "test")
        #expect(approver.requests.map(\.tool) == ["share_site"])
    }

    @Test func aSnippetApprovalShowsTheCode() async throws {
        let sandbox = try Sandbox("snippet")
        defer { sandbox.remove() }
        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        let result = await toolbox.call("run_snippet", arguments: ["code": "<?php echo 1 + 1;"], client: "test")
        // Without PHP installed the resolver fails before asking; with it, the request carries the code.
        if let request = approver.requests.first {
            #expect(request.commands == ["<?php echo 1 + 1;"])
        } else {
            #expect(result.isError == true)
        }
        // The activity log never records a snippet's code.
        #expect(AgentActivityLog(paths: sandbox.paths).recent().allSatisfy { !($0.target ?? "").contains("echo") })
    }

    @Test func noAnswerAndNoAppTellTheAgentWhatToDo() async throws {
        let sandbox = try Sandbox("timeout")
        defer { sandbox.remove() }
        for (outcome, phrase) in [(AgentApprovalOutcome.timedOut, "Nobody answered"), (.noApp, "could not be opened")] {
            let toolbox = Toolbox(paths: sandbox.paths, approver: FakeApprover(outcome).approver)
            let result = await toolbox.call("share_site", arguments: ["site": "shop"], client: "test")
            #expect(text(result).contains(phrase))
        }
    }

    @Test func startingAnUntrustedSiteShowsItsCommandAndCanTrustIt() async throws {
        let sandbox = try Sandbox("start")
        defer { sandbox.remove() }
        var policies = AgentPolicies()
        policies.set(.ask, for: .lifecycle)
        try policies.save(sandbox.paths)
        let approver = FakeApprover(.denied)
        let toolbox = Toolbox(paths: sandbox.paths, approver: approver.approver)
        _ = await toolbox.call("start_site", arguments: ["site": "shop"], client: "test")
        let request = try #require(approver.requests.first)
        #expect(request.title == "Start shop")
        #expect(!request.commands.isEmpty)
    }

    @Test func offeredValuesFillTheAddressAndSecrets() throws {
        let sandbox = try Sandbox("values")
        defer { sandbox.remove() }
        let prompts = try JSONDecoder().decode([EnvPrompt].self, from: Data("""
        [{"name": "APP_URL", "isSecret": false, "offer": "siteURL"},
         {"name": "APP_KEY", "isSecret": true, "offer": "generate"},
         {"name": "STRIPE_KEY", "isSecret": true, "offer": "none"}]
        """.utf8))
        try NetworkSettings(httpPort: 8080, httpsPort: 9443).save(sandbox.paths)
        let values = Toolbox.offeredValues(prompts, site: sandbox.site, paths: sandbox.paths)
        #expect(values["APP_URL"] == "https://\(sandbox.site.domains[0]):9443")
        #expect(values["APP_KEY"]?.isEmpty == false)
        #expect(values["STRIPE_KEY"] == nil)
    }
}
