// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct LanguageGuessTests {
    @Test func phpIsRecognised() {
        for code in [
            "<?php echo 1;",
            "$users = User::all();\n$users->count();",
            "use App\\Models\\User;\n\nUser::first()",
            "array_map(fn ($x) => $x * 2, [1, 2])",
            "function twice(int $x) { return $x * 2; }",
            "echo 'hello' . $name;",
        ] {
            #expect(ScratchLanguage.guess(code) == .php, "\(code)")
        }
    }

    @Test func typeScriptIsRecognised() {
        for code in [
            "interface User { name: string }\nconst u: User = { name: 'a' }",
            "type Pair = [number, number];\nconst p: Pair = [1, 2]",
            "function twice(x: number): number { return x * 2 }",
            "const ids = [1, 2] as const\nconsole.log(ids)",
            "enum Color { Red, Green }",
        ] {
            #expect(ScratchLanguage.guess(code) == .typescript, "\(code)")
        }
    }

    @Test func javaScriptIsRecognised() {
        for code in [
            "const a = [1, 2, 3];\nconsole.log(a.map((x) => x * 2))",
            "import fs from 'node:fs'\nfs.readdirSync('.')",
            "const { join } = require('node:path')\njoin('a', 'b')",
        ] {
            #expect(ScratchLanguage.guess(code) == .javascript, "\(code)")
        }
    }

    @Test func unclearCodeKeepsTheCurrentChoice() {
        for code in ["", "1 + 1", "foo()", "// a comment", "[1, 2, 3]"] {
            #expect(ScratchLanguage.guess(code) == nil, "\(code)")
        }
    }
}

struct SyntaxHighlighterTests {
    private func kinds(_ code: String, _ language: ScratchLanguage) -> [String] {
        let text = code as NSString
        return SyntaxHighlighter.tokens(code, language: language).map {
            "\($0.kind.rawValue):\(text.substring(with: $0.range))"
        }
    }

    @Test func phpTokens() {
        #expect(kinds("<?php\n$a = strlen('x'); // n\nreturn new User(42);", .php) == [
            "tag:<?php", "variable:$a", "function:strlen", "string:'x'", "comment:// n", "keyword:return",
            "keyword:new", "function:User", "number:42",
        ])
        #expect(kinds("# note\n#[Attr]\nnull", .php) == ["comment:# note", "type:Attr", "keyword:null"])
    }

    @Test func scriptTokens() {
        #expect(kinds("const n: number = 1.5 /* c */\nconsole.log(`t ${n}`)", .typescript) == [
            "keyword:const", "keyword:number", "number:1.5", "comment:/* c */", "function:log", "string:`t ${n}`",
        ])
        // A property named like a keyword is not a keyword.
        #expect(kinds("a.default", .javascript).isEmpty)
    }

    @Test func rangesAreUTF16() {
        let tokens = SyntaxHighlighter.tokens("const é = 'ü'", language: .javascript)
        #expect(tokens.last?.range == NSRange(location: 10, length: 3))
    }
}

struct ScratchFormatterTests {
    @Test func theProjectsFormatterIsPreferred() {
        let pint: Set = ["vendor/bin/pint", "vendor/bin/php-cs-fixer", "node_modules/.bin/prettier"]
        #expect(ScratchFormatter.choose(.php, inSite: true, fileExists: pint.contains) == .pint(project: true))
        #expect(ScratchFormatter.choose(.php, inSite: true, fileExists: { $0 == "vendor/bin/php-cs-fixer" })
            == .phpCsFixer)
        #expect(ScratchFormatter.choose(.php, inSite: true, fileExists: { _ in false }) == .pint(project: false))
        #expect(ScratchFormatter.choose(.php, inSite: false, fileExists: pint.contains) == .pint(project: false))
        #expect(ScratchFormatter.choose(.typescript, inSite: true, fileExists: pint.contains)
            == .prettier(project: true))
        #expect(ScratchFormatter.choose(.javascript, inSite: false, fileExists: pint.contains)
            == .prettier(project: false))
        #expect(FormatterTool.phpCsFixer.isProjects)
        #expect(!FormatterTool.pint(project: false).isProjects)
    }

    @Test func phpSnippetsGetAnOpeningTagOnlyForFormatting() {
        let wrapped = ScratchFormatter.wrap("$a=1;", language: .php)
        #expect(wrapped == "<?php\n\n$a=1;")
        #expect(ScratchFormatter.unwrap("<?php\n\n$a = 1;\n", original: "$a=1;", language: .php) == "$a = 1;\n")
        #expect(ScratchFormatter.wrap("<?php $a=1;", language: .php) == "<?php $a=1;")
        #expect(ScratchFormatter.unwrap("<?php\n\n$a = 1;\n", original: "<?php $a=1;", language: .php)
            == "<?php\n\n$a = 1;\n")
        #expect(ScratchFormatter.wrap("a", language: .typescript) == "a")
    }

    @Test func aFailureMessageHidesTheTemporaryFile() {
        let file = URL(fileURLWithPath: "/w/cache/scratchpad/format-abc.php")
        let lines = ["  ──────── Laravel", "!", "  ! format-abc.php Parse error: syntax error on line 3", ""]
        #expect(ScratchFormatter.message(lines, file: file) == "! snippet Parse error: syntax error on line 3")
        #expect(ScratchFormatter.message([], file: file) == "it exited with an error")
    }

    /// A formatter that fails leaves the code alone (the caller gets an error, never an empty text).
    @Test func aFailingFormatterThrows() async throws {
        let root = try temporaryDirectory("scratch-format")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("site")
        try FileManager.default.createDirectory(
            at: site.appendingPathComponent("vendor/bin"), withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: site.appendingPathComponent("vendor/bin/pint").path, contents: nil)
        let setup = ScratchSetup(
            language: .php, context: .site("s"), runtime: .php, version: "8.5.1",
            executable: URL(fileURLWithPath: "/usr/bin/false"), folder: site, environment: ["PATH": "/usr/bin:/bin"],
            boot: .autoload, runner: nil, notes: [], siteName: "s"
        )
        let formatter = ScratchFormatter(paths: WarrenPaths(root: root.appendingPathComponent("warren")))
        await #expect(throws: FormatError.self) { try await formatter.format("$a=1;", setup: setup) }
    }
}

struct EditorSettingsTests {
    @Test func settingsAreKeptAndOlderFilesStillRead() throws {
        let root = try temporaryDirectory("scratch-settings")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScratchStore(paths: WarrenPaths(root: root))
        #expect(store.editorSettings() == .standard)
        var settings = EditorSettings.standard
        settings.fontFamily = "Menlo"
        settings.fontSize = 15
        settings.theme = "dusk"
        settings.formatOnRun = true
        settings.completeAsYouType = false
        try store.setEditorSettings(settings)
        #expect(store.editorSettings() == settings)

        let file = root.appendingPathComponent("config/scratchpad/editor.json")
        try Data(#"{"fontSize": 11}"#.utf8).write(to: file)
        let older = store.editorSettings()
        #expect(older.fontSize == 11)
        #expect(older.theme == EditorSettings.automaticTheme)
        #expect(older.detectLanguage)
        #expect(older.completeAsYouType)
    }
}
