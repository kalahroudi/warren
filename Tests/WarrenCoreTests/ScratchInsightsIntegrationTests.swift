// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Runs real snippets and checks what spec 051 adds to a result: line values, the value tree, and in a new Laravel
/// app its queries, logs and a rendered view. Off by default.
/// Run with `WARREN_INTEGRATION=1 swift test --filter ScratchInsightsIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_INTEGRATION"] == "1"), .serialized)
struct ScratchInsightsIntegrationTests {
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wsx-\(UUID().uuidString.prefix(8))")
    private static let paths = WarrenPaths(root: root.appendingPathComponent("warren"))

    private func installed(_ kind: RuntimeKind) async throws {
        let manager = RuntimeManager(paths: Self.paths)
        if try !manager.inventory().contains(where: { $0.kind == kind }) {
            try await manager.install(kind, version: "latest")
        }
    }

    private func run(_ code: String, _ language: ScratchLanguage, context: ScratchContext = .standalone) async throws
        -> ScratchResult
    {
        let setup = try ScratchResolver(paths: Self.paths).resolve(language, context: context)
        return try await ScratchRunner(paths: Self.paths).run(code, setup: setup)
    }

    @Test func standalone() async throws {
        try await installed(.php)
        try await installed(.node)
        let php = try await run(
            "$a = 5;\n$b = ['x' => 1];\n[['id' => 1, 'name' => 'Ada'], ['id' => 2, 'name' => 'Lin']]",
            .php
        )
        #expect(php.lines == [ScratchLineValue(line: 1, value: "5"), ScratchLineValue(line: 2, value: #"{"x":1}"#)])
        #expect(php.structured?.table?.columns == ["id", "name"])
        let script = try await run("const a = [1, 2];\na.length;\nconsole.log('x');\nnew Map([['k', { n: 1 }]])",
                                   .typescript)
        #expect(script.lines == [ScratchLineValue(line: 2, value: "2")])
        #expect(script.structured?.label == "Map")
        #expect(script.output == ["x"])
        let page = try await run("'<!doctype html><p>hi</p>'", .javascript)
        #expect(page.html == "<!doctype html><p>hi</p>")
        // A rewrite that does not parse still runs once, without line values.
        let broken = try await run("label: 1;\n2", .javascript)
        #expect(broken.error == nil)
    }

    @Test func insideALaravelSite() async throws {
        try await installed(.php)
        try await installed(.node)
        let template = try #require(ProjectTemplate.named("laravel"))
        let site = try ProjectCreator(paths: Self.paths).create(NewProjectRequest(
            name: "insights-laravel", location: Self.root.appendingPathComponent("Sites"), source: .template(template)
        ))
        var base = ProcessInfo.processInfo.environment
        base["HOME"] = Self.root.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: base["HOME"] ?? "", withIntermediateDirectories: true)
        let runner = PlanRunner(paths: Self.paths, site: site, baseEnvironment: base)
        let plan = try TemplatePlanner.plan(template, site: site, inventory: runner.inventoryForTesting())
        #expect(await runner.run(plan: plan, approve: { .all($0) }, onEvent: { _ in }).succeeded)
        let manager = RuntimeManager(paths: Self.paths)
        let setupPlan = try SetupPlanner(paths: Self.paths).plan(
            for: site, registered: true, inventory: manager.inventory(), tools: manager.installedTools()
        )
        #expect(await runner.run(plan: setupPlan, approve: { .all($0) }, onEvent: { _ in }).succeeded)

        let context = ScratchContext.site(site.id)
        let result = try await run("""
        Log::info('counting users', ['why' => 'test']);
        App\\Models\\User::query()->where('id', '>', 0)->count();
        DB::select('select 1 as one');
        collect([['id' => 1], ['id' => 2]])
        """, .php, context: context)
        #expect(result.error == nil)
        #expect(result.logs.first?.message == "counting users")
        #expect(result.logs.first?.context?.contains("test") == true)
        #expect(result.queries.count == 2)
        #expect(result.queries.first?.sql.contains("count(*)") == true)
        #expect(result.queries.first?.bindings == ["0"])
        #expect(result.lines.map(\.line) == [2, 3])
        #expect(result.structured?.label == "Illuminate\\Support\\Collection")
        #expect(result.structured?.table?.columns == ["id"])

        let view = try await run("view('welcome')", .php, context: context)
        #expect(view.html?.contains("<html") == true)
    }
}
