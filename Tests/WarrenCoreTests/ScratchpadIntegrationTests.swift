// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Runs real snippets with Warren's own PHP and Node, standalone and inside a new Laravel project. Downloads PHP,
/// Node and Laravel's packages into a temporary Warren folder. Off by default.
/// Run with `WARREN_INTEGRATION=1 swift test --filter ScratchpadIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_INTEGRATION"] == "1"), .serialized)
struct ScratchpadIntegrationTests {
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wsi-\(UUID().uuidString.prefix(8))")
    private static let paths = WarrenPaths(root: root.appendingPathComponent("warren"))

    private func installed(_ kind: RuntimeKind) async throws {
        let manager = RuntimeManager(paths: Self.paths)
        if try !manager.inventory().contains(where: { $0.kind == kind }) {
            try await manager.install(kind, version: "latest")
        }
    }

    private func run(_ code: String, _ language: ScratchLanguage, context: ScratchContext = .standalone,
                     timeout: TimeInterval = 30) async throws -> ScratchResult
    {
        let setup = try ScratchResolver(paths: Self.paths).resolve(language, context: context)
        return try await ScratchRunner(paths: Self.paths).run(code, setup: setup, timeout: timeout)
    }

    @Test func phpStandalone() async throws {
        try await installed(.php)
        let result = try await run("<?php\n$a = [1, 2, 3];\necho 'sum ', array_sum($a), \"\\n\";\nmax($a) * 14", .php)
        #expect(result.output == ["sum 6"])
        #expect(result.value == "42")
        #expect(result.error == nil)
        #expect(result.memoryBytes != nil)

        let failure = try await run("<?php\n$a = 1;\n\nthrow new RuntimeException('boom');", .php)
        #expect(failure.error == ScratchError(type: "RuntimeException", message: "boom", line: 4))
        let parse = try await run("<?php\n$a = 1;\n$b = ;", .php)
        #expect(parse.error?.type == "ParseError")
        #expect(parse.error?.line == 3)

        // Warren's own Pint, installed with Warren's Composer on first use.
        let setup = try ScratchResolver(paths: Self.paths).resolve(.php, context: .standalone)
        let formatter = ScratchFormatter(paths: Self.paths)
        #expect(formatter.tool(for: setup) == .pint(project: false))
        let formatted = try await formatter.format("$a=[1,2];\nif($a){echo   \"x\";}", setup: setup)
        #expect(formatted == "$a = [1, 2];\nif ($a) {\n    echo 'x';\n}\n")
        await #expect(throws: FormatError.self) { try await formatter.format("$a = ;", setup: setup) }
    }

    @Test func scriptsStandalone() async throws {
        try await installed(.node)
        let typed = try await run(
            "type Pair = { a: number; b: number };\nconst p: Pair = { a: 20, b: 22 };\nconsole.log('hi')\n"
                + "await Promise.resolve(p.a + p.b)", .typescript
        )
        #expect(typed.output == ["hi"])
        #expect(typed.value == "42")
        let failure = try await run("const a: number = 1;\n\nthrow new TypeError(`bad ${a}`);", .typescript)
        #expect(failure.error == ScratchError(type: "TypeError", message: "bad 1", line: 3))
        let syntax = try await run("const a = 1\nlet b = (;", .javascript)
        #expect(syntax.error?.type == "SyntaxError")
        #expect(syntax.error?.line == 2)
        // A label looks like an expression; the rewrite fails to parse and the original runs.
        let label = try await run("console.log('ran')\nlabel: 1", .javascript)
        #expect(label.output == ["ran"])
        #expect(label.error == nil)
        #expect(label.value == nil)
        let map = try await run("new Map([['a', 1]])", .javascript)
        #expect(map.value == "Map(1) { 'a' => 1 }")

        // Warren's own Prettier, installed with Warren's npm on first use.
        let setup = try ScratchResolver(paths: Self.paths).resolve(.typescript, context: .standalone)
        let formatted = try await ScratchFormatter(paths: Self.paths).format(
            "const a:number[]=[1,2]\na.map(x=>x*2)", setup: setup
        )
        #expect(formatted == "const a: number[] = [1, 2];\na.map((x) => x * 2);\n")
    }

    @Test func theTimeLimitEndsALoop() async throws {
        try await installed(.node)
        let started = Date()
        let result = try await run("while (true) {}", .javascript, timeout: 1)
        #expect(result.timedOut)
        #expect(Date().timeIntervalSince(started) < 8)
    }

    @Test func insideALaravelSite() async throws {
        try await installed(.php)
        let template = try #require(ProjectTemplate.named("laravel"))
        let site = try ProjectCreator(paths: Self.paths).create(NewProjectRequest(
            name: "scratch-laravel", location: Self.root.appendingPathComponent("Sites"), source: .template(template)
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

        let setup = try ScratchResolver(paths: Self.paths).resolve(.php, context: .site(site.id))
        #expect(setup.boot == .laravel)
        let result = try await ScratchRunner(paths: Self.paths).run(
            "echo config('app.name'), \"\\n\";\nApp\\Models\\User::query()->where('id', 1)->toSql()", setup: setup
        )
        #expect(result.output == ["Laravel"])
        #expect(result.value == "\"select * from \"users\" where \"id\" = ?\"")
        let database = try await ScratchRunner(paths: Self.paths).run(
            "DB::select('select 41 + 1 as answer')[0]->answer",
            setup: setup
        )
        #expect(database.value == "42")
        let failure = try await ScratchRunner(paths: Self.paths).run("\nApp\\Models\\Nope::first()", setup: setup)
        #expect(failure.error?.type == "Error")
        #expect(failure.error?.line == 2)

        // The project's own Pint (every new Laravel app has it), with the project's preset.
        let formatter = ScratchFormatter(paths: Self.paths)
        #expect(formatter.tool(for: setup) == .pint(project: true))
        let formatted = try await formatter.format("$u=App\\Models\\User::query()->where(\"id\",1);", setup: setup)
        #expect(formatted.contains("User::query()->where('id', 1);"))
    }
}
