// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Asks real language servers for suggestions: phpactor on Warren's PHP and TypeScript's own server, installed into a
/// temporary Warren folder, standalone and in a new Laravel project. Off by default.
/// Run with `WARREN_INTEGRATION=1 swift test --filter ScratchCompletionIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_INTEGRATION"] == "1"), .serialized)
struct ScratchCompletionIntegrationTests {
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wci-\(UUID().uuidString.prefix(8))")
    private static let paths = WarrenPaths(root: root.appendingPathComponent("warren"))

    private func installed(_ kind: RuntimeKind) async throws {
        let manager = RuntimeManager(paths: Self.paths)
        if try !manager.inventory().contains(where: { $0.kind == kind }) {
            try await manager.install(kind, version: "latest")
        }
    }

    private func labels(
        _ code: String, line: Int, column: Int, _ language: ScratchLanguage, context: ScratchContext = .standalone,
        completer: ScratchCompleter
    ) async throws -> [String] {
        let offset = ScratchCompletionPosition.offset(in: code, line: line, column: column)
        let list = try await completer.complete(code, at: offset, language: language, context: context,
                                                waitForIndex: true)
        let typed = (code as NSString).substring(with: list.wordRange)
        return CompletionFilter.apply(list.items, typed: typed).map(\.label)
    }

    @Test func standalone() async throws {
        try await installed(.php)
        try await installed(.node)
        let completer = ScratchCompleter(paths: Self.paths)
        defer { Task { await completer.stop() } }

        #expect(try await labels("str_rep", line: 1, column: 8, .php, completer: completer).contains("str_replace"))
        let date = try await labels("$d = new DateTime();\n$d->form", line: 2, column: 9, .php, completer: completer)
        #expect(date.first == "format")

        let map = try await labels(
            "const m = new Map<string, number>();\nm.", line: 2, column: 3, .typescript, completer: completer
        )
        #expect(map.contains("set") && map.contains("forEach"))
        let imported = try await labels(
            "import { readFile } from \"node:fs/promises\";\nawait readF", line: 2, column: 12, .javascript,
            completer: completer
        )
        #expect(imported.first == "readFile")
    }

    @Test func insideALaravelSite() async throws {
        try await installed(.php)
        try await installed(.node)
        let template = try #require(ProjectTemplate.named("laravel"))
        let site = try ProjectCreator(paths: Self.paths).create(NewProjectRequest(
            name: "complete-laravel", location: Self.root.appendingPathComponent("Sites"), source: .template(template)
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
        let failures = Failures()
        let setupRun = await runner.run(plan: setupPlan, approve: { .all($0) }, onEvent: { event in
            if case let .stepFinished(step, .failed(_, lines)) = event {
                failures.add("\(step): \(lines.suffix(5).joined(separator: " | "))")
            }
        })
        #expect(setupRun.succeeded, "\(failures.all)")
        let folder = URL(fileURLWithPath: site.path)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

        let setup = try ScratchResolver(paths: Self.paths).resolve(.php, context: .site(site.id))
        let summary = try await LaravelStubs(paths: Self.paths).generate(setup: setup)
        #expect(summary.contains("models"))
        let stubs = try String(contentsOf: LaravelStubs(paths: Self.paths).file(for: .site(site.id)), encoding: .utf8)
        #expect(stubs.contains("@property string $email"))

        let completer = ScratchCompleter(paths: Self.paths)
        defer { Task { await completer.stop() } }
        let context = ScratchContext.site(site.id)
        let cache = try await labels(
            "Illuminate\\Support\\Facades\\Cache::reme", line: 1, column: 40, .php, context: context,
            completer: completer
        )
        #expect(cache.contains("remember"))
        let statics = try await labels(
            "App\\Models\\User::whe", line: 1, column: 21, .php, context: context, completer: completer
        )
        #expect(statics.contains("where"))
        let columns = try await labels(
            "$u = new App\\Models\\User();\n$u->ema", line: 2, column: 8, .php, context: context,
            completer: completer
        )
        #expect(columns.contains("email"))

        // Nothing was left in the project.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
    }
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] {
        lock.withLock { lines }
    }

    func add(_ line: String) {
        lock.withLock { lines.append(line) }
    }
}
