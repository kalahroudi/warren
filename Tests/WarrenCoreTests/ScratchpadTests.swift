// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct SnippetSourceTests {
    private func prepared(_ code: String, _ language: ScratchLanguage) -> PreparedSnippet {
        SnippetSource.prepare(code, language: language)
    }

    private func lines(_ text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    @Test func phpLastExpressionIsReturnedAndLinesStayTheSame() {
        let code = "<?php\n$a = [1, 2];\n\ncount($a) + 1;\n"
        let result = prepared(code, .php)
        #expect(result.capturesValue)
        #expect(result.code == "     \n$a = [1, 2];\n\nreturn (count($a) + 1);;\n")
        #expect(lines(result.code) == lines(code))
        #expect(result.original == "     \n$a = [1, 2];\n\ncount($a) + 1;\n")
    }

    @Test func phpWithoutTrailingSemicolonOrWithComments() {
        #expect(prepared("$x = 2;\n$x * 21 // the answer", .php).code == "$x = 2;\nreturn ($x * 21); // the answer")
        #expect(prepared("$x = 2;\n$x /* still */ * 21; # done", .php).code
            == "$x = 2;\nreturn ($x /* still */ * 21);; # done")
    }

    @Test func phpStatementsThatAreNotExpressionsAreLeftAlone() {
        for code in [
            "echo 'hi';", "if (true) { $a = 1; }", "foreach ([1] as $x) { echo $x; }",
            "function twice($x) { return $x * 2; }", "class A {}", "use Foo\\Bar;", "static $count = 0;",
            "throw new Exception('x');", "#[Attribute]\nclass B {}",
        ] {
            let result = prepared(code, .php)
            #expect(!result.capturesValue, "\(code)")
            #expect(result.code == code)
        }
    }

    @Test func phpReturnIsTheValueAsWritten() {
        let result = prepared("$a = 1;\nreturn $a + 1;", .php)
        #expect(result.capturesValue)
        #expect(result.code == "$a = 1;\nreturn $a + 1;")
    }

    @Test func phpSemicolonsInsideStringsHeredocsAndClosuresDoNotSplit() {
        #expect(prepared("$s = 'a;b';\nstrlen($s)", .php).code == "$s = 'a;b';\nreturn (strlen($s));")
        let heredoc = "$t = <<<EOT\n  one; two }\n  EOT;\n$t"
        #expect(prepared(heredoc, .php).code == "$t = <<<EOT\n  one; two }\n  EOT;\nreturn ($t);")
        let closure = "$f = function ($x) { return $x; };\n$f(3)"
        #expect(prepared(closure, .php).code == "$f = function ($x) { return $x; };\nreturn ($f(3));")
        #expect(prepared("static::class", .php).capturesValue)
        #expect(prepared("App\\Models\\User::count()", .php).code == "return (App\\Models\\User::count());")
    }

    @Test func scriptLastExpressionIsAssignedAndAwaited() {
        let result = prepared("const a = [1, 2]\na.length", .javascript)
        #expect(result.capturesValue)
        #expect(result.code == "const a = [1, 2]\nglobalThis.__warrenValue = await (a.length);")
        #expect(prepared("const a = 1;\na + 1;\n", .typescript).code
            == "const a = 1;\nglobalThis.__warrenValue = await (a + 1);;\n")
    }

    @Test func scriptLinesThatContinueStayOneStatement() {
        let chain = "const a = [3, 1]\na\n  .sort()\n  .map((n) => n * 2)"
        #expect(prepared(chain, .javascript).code
            == "const a = [3, 1]\nglobalThis.__warrenValue = await (a\n  .sort()\n  .map((n) => n * 2));")
        let operatorAtEnd = "const a = 1\na +\n  2"
        #expect(prepared(operatorAtEnd, .javascript).code
            == "const a = 1\nglobalThis.__warrenValue = await (a +\n  2);")
        let increment = "let i = 0\ni++\ni"
        #expect(prepared(increment, .javascript).code == "let i = 0\ni++\nglobalThis.__warrenValue = await (i);")
    }

    @Test func scriptTemplatesRegexesAndCommentsAreSkipped() {
        let template = "const n = 2;\n`a ${ { x: n }.x } ; }`"
        #expect(prepared(template, .typescript).code
            == "const n = 2;\nglobalThis.__warrenValue = await (`a ${ { x: n }.x } ; }`);")
        let regex = "const r = /;}/g\n'a;}'.replace(r, '')"
        #expect(prepared(regex, .javascript).code
            == "const r = /;}/g\nglobalThis.__warrenValue = await ('a;}'.replace(r, ''));")
        #expect(prepared("1 + 1 // note;\n/* end; */", .javascript).code
            == "globalThis.__warrenValue = await (1 + 1); // note;\n/* end; */")
    }

    @Test func scriptDeclarationsAndBlocksAreLeftAlone() {
        for code in [
            "const a = 1", "let b = 2;", "function f() { return 1 }", "class A {}", "if (x) { y() }",
            "type T = { a: string }", "interface I { a: string }", "export const c = 1", "import x from 'y'",
            "{ a: 1 }", "async function g() {}", "for (const x of [1]) console.log(x)",
        ] {
            #expect(!prepared(code, .typescript).capturesValue, "\(code)")
        }
        #expect(prepared("await import('node:os')", .javascript).capturesValue)
        #expect(prepared("import.meta.url", .javascript).capturesValue)
        #expect(prepared("async () => 1", .javascript).capturesValue)
    }

    @Test func emptySnippetsCaptureNothing() {
        #expect(!prepared("", .php).capturesValue)
        #expect(!prepared("<?php\n// nothing\n", .php).capturesValue)
        #expect(!prepared("   \n", .typescript).capturesValue)
    }
}

struct ScratchResolverTests {
    private func runtime(_ kind: RuntimeKind, _ version: String) -> InstalledRuntime {
        InstalledRuntime(kind: kind, version: version, path: URL(fileURLWithPath: "/r/\(kind.rawValue)/\(version)"),
                         bytes: 0)
    }

    private func need(_ kind: RuntimeKind, _ requested: String, installed: String?, proposed: Bool = false)
        -> ScratchResolver.SiteNeed
    {
        let requirement = RuntimeRequirement(kind: kind, requested: requested, source: .file(".tool-versions"))
        return ScratchResolver.SiteNeed(
            need: RuntimeNeed(requirement: requirement, installedVersion: installed,
                              installPath: installed.map { URL(fileURLWithPath: "/r/\(kind.rawValue)/\($0)") }),
            proposed: proposed
        )
    }

    private var laravel: FrameworkDetection {
        var detection = FrameworkDetection.unknown
        detection.id = "laravel"
        detection.kind = .php
        return detection
    }

    @Test func standaloneUsesTheNewestInstalled() throws {
        let inventory = [
            runtime(.php, "8.3.20"),
            runtime(.php, "8.5.1"),
            runtime(.php, "8.4.9"),
            runtime(.node, "24.1.0")
        ]
        let choice = try ScratchResolver.choose(
            .php, inventory: inventory, site: nil, detection: nil, fileExists: { _ in true }
        )
        #expect(choice.runtime.version == "8.5.1")
        #expect(choice.boot == .none)
        let node = try ScratchResolver.choose(
            .typescript, inventory: inventory, site: nil, detection: nil, fileExists: { _ in false }
        )
        #expect(node.runtime.kind == .node)
        #expect(node.runner == .node)
    }

    @Test func nothingInstalledOffersTheLatest() {
        #expect(throws: ScratchSetupError.runtimeMissing(.node, nil)) {
            try ScratchResolver.choose(.javascript, inventory: [], site: nil, detection: nil,
                                       fileExists: { _ in false })
        }
        #expect(ScratchSetupError.runtimeMissing(.php, nil).install?.requested == "latest")
    }

    @Test func aSiteUsesItsOwnVersionAndBootsLaravel() throws {
        let inventory = [runtime(.php, "8.3.20"), runtime(.php, "8.5.1")]
        let files: Set = ["vendor/autoload.php", "bootstrap/app.php", "composer.json"]
        let choice = try ScratchResolver.choose(
            .php, inventory: inventory, site: [need(.php, "8.3", installed: "8.3.20")],
            detection: laravel, fileExists: files.contains
        )
        #expect(choice.runtime.version == "8.3.20")
        #expect(choice.boot == .laravel)

        let plain = try ScratchResolver.choose(
            .php, inventory: inventory, site: [], detection: .unknown,
            fileExists: files.contains
        )
        #expect(plain.boot == .autoload)

        let noVendor = try ScratchResolver.choose(
            .php, inventory: inventory, site: [], detection: laravel,
            fileExists: { $0 == "composer.json" }
        )
        #expect(noVendor.boot == .none)
        #expect(noVendor.notes.first?.contains("vendor/") == true)
    }

    @Test func aSiteVersionThatIsNotInstalledAsksForIt() throws {
        let inventory = [runtime(.php, "8.5.1")]
        #expect(throws: ScratchSetupError.self) {
            try ScratchResolver.choose(.php, inventory: inventory, site: [need(.php, "8.2", installed: nil)],
                                       detection: nil, fileExists: { _ in false })
        }
        // A version Warren only proposed (the project names none) falls back to what is installed.
        let choice = try ScratchResolver.choose(
            .php, inventory: inventory, site: [need(.php, "8.5", installed: nil, proposed: true)],
            detection: nil, fileExists: { _ in false }
        )
        #expect(choice.runtime.version == "8.5.1")
    }

    @Test func typeScriptNeedsANodeThatStripsTypesOrTheProjectsTsx() throws {
        let old = [runtime(.node, "20.11.0")]
        #expect(throws: ScratchSetupError.nodeTooOld("20.11.0")) {
            try ScratchResolver.choose(.typescript, inventory: old, site: nil, detection: nil,
                                       fileExists: { _ in false })
        }
        let tsx = try ScratchResolver.choose(
            .typescript, inventory: old, site: [], detection: nil,
            fileExists: { $0 == "node_modules/.bin/tsx" }
        )
        #expect(tsx.runner == .tsx)
        #expect(try ScratchResolver.choose(.javascript, inventory: old, site: nil, detection: nil,
                                           fileExists: { _ in false }).runner == .node)
        #expect(ScratchResolver.stripsTypes("22.18.0"))
        #expect(!ScratchResolver.stripsTypes("22.17.1"))
        #expect(!ScratchResolver.stripsTypes("23.5.0"))
        #expect(ScratchResolver.stripsTypes("23.6.0"))
        #expect(ScratchResolver.stripsTypes("26.13.1"))
    }

    @Test func aBunSiteRunsScriptsWithBun() throws {
        var detection = FrameworkDetection.unknown
        detection.packageManager = .bun
        let choice = try ScratchResolver.choose(
            .typescript, inventory: [runtime(.node, "24.0.0"), runtime(.bun, "1.3.0")], site: [],
            detection: detection, fileExists: { _ in false }
        )
        #expect(choice.runner == .bun)
        #expect(choice.runtime.kind == .bun)
    }

    @Test func theApprovalNamesWhatIsLoadedNotWarrensPaths() {
        let setup = ScratchSetup(
            language: .php, context: .site("shop"), runtime: .php, version: "8.5.1",
            executable: URL(fileURLWithPath: "/r/php"), folder: URL(fileURLWithPath: "/s"), environment: [:],
            boot: .laravel, runner: nil, notes: [], siteName: "Shop"
        )
        #expect(setup.needsApproval)
        #expect(setup.approvalCommand == ["php", "bootstrap/app.php", "<snippet>"])
        #expect(setup.approvalStep.title == "Run snippets with Shop's code loaded")
        #expect(setup.approvalStep.runsProjectCode)
    }
}

struct ScratchStoreTests {
    @Test func lastCodeIsKeptPerContextWithItsLanguage() throws {
        let root = try temporaryDirectory("scratch-store")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScratchStore(paths: WarrenPaths(root: root))
        #expect(store.last(.standalone) == nil)
        try store.setLast("1 + 1", language: .php, context: .standalone)
        try store.setLast("User::count()", language: .php, context: .site("shop"))
        #expect(store.last(.standalone)?.code == "1 + 1")
        #expect(store.last(.site("shop"))?.language == .php)
        // The same context in another language replaces the file.
        try store.setLast("1 + 1", language: .typescript, context: .standalone)
        #expect(store.last(.standalone)?.language == .typescript)
        let last = root.appendingPathComponent("config/scratchpad/last")
        #expect(try FileManager.default.contentsOfDirectory(atPath: last.path).sorted()
            == ["site-shop.php", "standalone.ts"])

        #expect(store.selection() == .init(language: .php, context: .standalone))
        try store.setSelection(.init(language: .typescript, context: .site("shop")))
        #expect(store.selection().scratchContext == .site("shop"))
        #expect(store.selection().language == .typescript)
    }

    @Test func snippetsAreSavedByNameAndSorted() throws {
        let root = try temporaryDirectory("scratch-saved")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScratchStore(paths: WarrenPaths(root: root))
        try store.save("b()", name: "users/report", language: .php)
        try store.save("a()", name: "Alpha", language: .typescript)
        try store.save("b2()", name: "users/report", language: .php)
        let saved = store.saved()
        #expect(saved.map(\.name) == ["Alpha", "users-report"])
        #expect(try store.load(saved[1]) == "b2()")
        #expect(saved[0].language == .typescript)
        try store.delete(saved[0])
        #expect(store.saved().map(\.name) == ["users-report"])
        #expect(throws: (any Error).self) { try store.save("x", name: "///", language: .php) }
    }

    @Test func contextKeysRoundTrip() {
        #expect(ScratchContext(key: ScratchContext.site("my-site").key) == .site("my-site"))
        #expect(ScratchContext(key: "standalone") == .standalone)
        #expect(ScratchLanguage(name: "mts") == .typescript)
        #expect(ScratchLanguage(name: "rb") == nil)
    }
}

/// Stands in for the runtime: records the command and writes the result file the real runner would write.
private final class FakeScratchExecutor: CommandExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [[String]] = []
    private var snippets: [String] = []
    let output: [String]
    let report: (Int) -> String?
    let status: Int32
    let hang: Bool

    init(output: [String] = [], status: Int32 = 0, hang: Bool = false, report: @escaping (Int) -> String?) {
        self.output = output
        self.status = status
        self.hang = hang
        self.report = report
    }

    var recorded: [[String]] {
        lock.withLock { commands }
    }

    var snippetTexts: [String] {
        lock.withLock { snippets }
    }

    func run(
        _ command: [String], directory _: URL, environment: [String: String],
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        let attempt = lock.withLock {
            commands.append(command)
            let file = environment["WARREN_SCRATCH_CODE"] ?? command.last ?? ""
            snippets.append((try? String(contentsOfFile: file, encoding: .utf8)) ?? "")
            return commands.count
        }
        if hang {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            return 143
        }
        output.forEach(onLine)
        if let text = report(attempt), let path = environment["WARREN_SCRATCH_RESULT"] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        }
        return status
    }
}

struct ScratchRunnerTests {
    private func setup(_ language: ScratchLanguage, root: URL, context: ScratchContext = .standalone) -> ScratchSetup {
        ScratchSetup(
            language: language, context: context, runtime: language == .php ? .php : .node, version: "1.0.0",
            executable: URL(fileURLWithPath: "/r/bin/\(language == .php ? "php" : "node")"), folder: root,
            environment: ["PATH": "/usr/bin"], boot: .none, runner: language == .php ? nil : .node, notes: [],
            siteName: nil
        )
    }

    @Test func aPHPRunReportsTheValueAndCleansTheEvalWording() async throws {
        let root = try temporaryDirectory("scratch-run")
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FakeScratchExecutor(
            output: ["Warning: Undefined variable $x in /w/cache/scratchpad/runner.php(42) : eval()'d code on line 2"]
        ) { _ in #"{"hasValue":true,"value":"42","error":null,"durationMs":1.5,"memoryBytes":2097152}"# }
        let runner = ScratchRunner(paths: WarrenPaths(root: root), executor: executor)
        let result = try await runner.run("<?php\necho $x;\n42", setup: setup(.php, root: root))
        #expect(result.value == "42")
        #expect(result.output == ["Warning: Undefined variable $x in snippet on line 2"])
        #expect(result.durationMs == 1.5)
        #expect(result.memoryBytes == 2_097_152)
        #expect(result.succeeded)
        let command = try #require(executor.recorded.first)
        #expect(command.first == "/r/bin/php")
        #expect(command.last?.hasSuffix("cache/scratchpad/runner.php") == true)
        #expect(executor.snippetTexts.first == "     \necho $x;\nreturn (42);")
        // Only the runner script stays behind.
        let left = try FileManager.default
            .contentsOfDirectory(atPath: root.appendingPathComponent("cache/scratchpad").path)
        #expect(left == ["runner.php"])
    }

    @Test func aScriptRunImportsThePreludeOnItsFirstLine() async throws {
        let root = try temporaryDirectory("scratch-js")
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FakeScratchExecutor { _ in
            #"{"hasValue":false,"value":null,"error":{"type":"TypeError","message":"bad","line":3},"durationMs":2}"#
        }
        let runner = ScratchRunner(paths: WarrenPaths(root: root), executor: executor)
        let result = try await runner.run(
            "const a = 1\n\nthrow new TypeError('bad')",
            setup: setup(.typescript, root: root)
        )
        #expect(result.error == ScratchError(type: "TypeError", message: "bad", line: 3))
        #expect(!result.succeeded)
        let snippet = try #require(executor.snippetTexts.first)
        #expect(snippet.hasPrefix("import \""))
        #expect(snippet.contains("prelude.mjs\"; const a = 1\n\nthrow"))
        #expect(executor.recorded.first?.contains("--disable-warning=ExperimentalWarning") == true)
        #expect(executor.recorded.first?.last?.hasSuffix(".mts") == true)
    }

    @Test func aRewriteThatDoesNotParseRunsTheOriginal() async throws {
        let root = try temporaryDirectory("scratch-retry")
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FakeScratchExecutor(
            output: ["snippet-x.mjs:1", "SyntaxError: Unexpected token ':'"], status: 1
        ) { attempt in
            attempt == 1 ? nil : #"{"hasValue":false,"value":null,"error":null,"durationMs":1,"memoryBytes":null}"#
        }
        let runner = ScratchRunner(paths: WarrenPaths(root: root), executor: executor)
        _ = try await runner.run("label: 1", setup: setup(.javascript, root: root))
        #expect(executor.recorded.count == 2)
        #expect(executor.snippetTexts.first?.contains("__warrenValue") == true)
        #expect(executor.snippetTexts.last?.contains("__warrenValue") == false)
    }

    @Test func theTimeLimitStopsTheRun() async throws {
        let root = try temporaryDirectory("scratch-timeout")
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = ScratchRunner(
            paths: WarrenPaths(root: root),
            executor: FakeScratchExecutor(hang: true) { _ in nil }
        )
        let result = try await runner.run("while (true) {}", setup: setup(.javascript, root: root), timeout: 0.2)
        #expect(result.timedOut)
        #expect(!result.stopped)
        #expect(!result.succeeded)
    }

    @Test func cancellingTheTaskStopsTheRun() async throws {
        let root = try temporaryDirectory("scratch-stop")
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = ScratchRunner(
            paths: WarrenPaths(root: root),
            executor: FakeScratchExecutor(hang: true) { _ in nil }
        )
        let snippetSetup = setup(.javascript, root: root)
        let task = Task { try await runner.run("for (;;) {}", setup: snippetSetup, timeout: 30) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let result = try await task.value
        #expect(result.stopped)
        #expect(!result.timedOut)
    }

    @Test func aScriptInASiteRunsFromAHiddenFolderThatIsRemovedAfterwards() async throws {
        let root = try temporaryDirectory("scratch-site")
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FakeScratchExecutor { _ in #"{"hasValue":true,"value":"1","error":null,"durationMs":1}"# }
        let runner = ScratchRunner(paths: WarrenPaths(root: root.appendingPathComponent("warren")), executor: executor)
        let site = root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        _ = try await runner.run("1", setup: setup(.typescript, root: site, context: .site("s")))
        #expect(executor.recorded.first?.last?.hasPrefix(site.appendingPathComponent(".warren-scratch").path) == true)
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent(".warren-scratch").path))
    }

    @Test func errorsFromOutputNameTheLine() {
        let lines = [
            "snippet.ts:2", "let b = (;", "         ^",
            "SyntaxError [ERR_INVALID_TYPESCRIPT_SYNTAX]: Expression expected",
        ]
        #expect(ScratchRunner.errorFromOutput(lines, snippetName: "snippet.ts")
            == ScratchError(type: "SyntaxError", message: "Expression expected", line: 2))
        #expect(ScratchError(type: "Error", message: "x", line: 4, location: "app/A.php:9").summary
            == "Error on line 4: x (app/A.php:9)")
    }
}
