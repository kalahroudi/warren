// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct LanguageServerConnectionTests {
    @Test func framesAreSplitWhereverTheyEnd() {
        let first = LanguageServerConnection.frame(Data(#"{"id":1}"#.utf8))
        let second = LanguageServerConnection.frame(Data(#"{"id":2,"result":"é"}"#.utf8))
        var buffer = first + second.prefix(10)
        #expect(LanguageServerConnection.messages(from: &buffer) == [Data(#"{"id":1}"#.utf8)])
        buffer += second.dropFirst(10)
        #expect(LanguageServerConnection.messages(from: &buffer) == [Data(#"{"id":2,"result":"é"}"#.utf8)])
        #expect(buffer.isEmpty)
    }

    @Test func aRequestIsFramedWithItsParameters() throws {
        let message = LanguageServerConnection.message(id: 7, method: "textDocument/completion",
                                                       params: Data(#"{"a":1}"#.utf8))
        let text = try #require(String(data: message, encoding: .utf8))
        let body = #"{"jsonrpc":"2.0","id":7,"method":"textDocument/completion","params":{"a":1}}"#
        #expect(text == "Content-Length: \(body.utf8.count)\r\n\r\n\(body)")
    }

    /// A stand-in server: waits for the first byte of a request, then prints `responses` and exits.
    private func server(_ responses: [String]) throws -> (LanguageServerConnection, URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lsp-\(UUID().uuidString)")
        var data = Data()
        for response in responses {
            data += LanguageServerConnection.frame(Data(response.utf8))
        }
        try data.write(to: file)
        let connection = try LanguageServerConnection(
            command: ["/bin/sh", "-c", "head -c 1 >/dev/null; cat '\(file.path)'; sleep 2"],
            directory: FileManager.default.temporaryDirectory, environment: [:]
        )
        return (connection, file)
    }

    @Test func aResponseAnswersItsRequest() async throws {
        let (connection, file) = try server([
            #"{"jsonrpc":"2.0","id":"x","method":"workspace/configuration","params":{"items":[{}]}}"#,
            #"{"jsonrpc":"2.0","method":"window/showMessage","params":{"type":3,"message":"Done indexing"}}"#,
            #"{"jsonrpc":"2.0","id":1,"result":{"items":[{"label":"format"}]}}"#,
        ])
        defer {
            connection.stop()
            try? FileManager.default.removeItem(at: file)
        }
        let shown = Shown()
        connection.onShowMessage = { shown.add($0) }
        let result = try await connection.request("textDocument/completion", params: Data("{}".utf8))
        let json = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        #expect((json["items"] as? [[String: Any]])?.first?["label"] as? String == "format")
        #expect(shown.all == ["Done indexing"])
    }

    @Test func anErrorResponseThrows() async throws {
        let (connection, file) = try server([#"{"jsonrpc":"2.0","id":1,"error":{"code":-1,"message":"nope"}}"#])
        defer {
            connection.stop()
            try? FileManager.default.removeItem(at: file)
        }
        await #expect(throws: LanguageServerError.responseError("nope")) {
            try await connection.request("initialize", params: Data("{}".utf8))
        }
    }

    @Test func aServerThatExitsFailsItsRequests() async throws {
        let connection = try LanguageServerConnection(
            command: ["/bin/sh", "-c", "echo broken >&2; exit 3"],
            directory: FileManager.default.temporaryDirectory, environment: [:]
        )
        await #expect(throws: LanguageServerError.self) {
            try await connection.request("initialize", params: Data("{}".utf8), timeout: 5)
        }
    }

    @Test func noAnswerTimesOut() async throws {
        let connection = try LanguageServerConnection(
            command: ["/bin/sleep", "60"], directory: FileManager.default.temporaryDirectory, environment: [:]
        )
        defer { connection.stop() }
        await #expect(throws: LanguageServerError.timedOut("initialize")) {
            try await connection.request("initialize", params: Data("{}".utf8), timeout: 0.2)
        }
    }
}

private final class Shown: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    var all: [String] {
        lock.withLock { messages }
    }

    func add(_ message: String) {
        lock.withLock { messages.append(message) }
    }
}

struct ScratchCompletionTests {
    @Test func positionsCountUTF16AndShiftForTheAddedOpeningTag() {
        let php = CompletionDocument(code: "$a = 'é😀';\n$a->", language: .php)
        #expect(php.text.hasPrefix("<?php\n"))
        #expect(php.position(of: 0) == (1, 0))
        let end = "$a = 'é😀';\n$a->".utf16.count
        #expect(php.position(of: end) == (2, 4))
        #expect(php.offset(line: 2, character: 4) == end)
        #expect(php.offset(line: 0, character: 3) == nil)

        let tagged = CompletionDocument(code: "<?php\necho 1;", language: .php)
        #expect(tagged.lineShift == 0)
        let script = CompletionDocument(code: "const x = 1;\nx.", language: .typescript)
        #expect(script.position(of: 15) == (1, 2))
        // A column past the line's end stops at the end of the line.
        #expect(script.offset(line: 0, character: 99) == 12)
    }

    @Test func theWordBeforeTheCursor() {
        #expect(CompletionDocument.wordRange(in: "$user->na", at: 9, language: .php) == NSRange(location: 7, length: 2))
        #expect(CompletionDocument.wordRange(in: "echo $us", at: 8, language: .php) == NSRange(location: 5, length: 3))
        #expect(CompletionDocument.wordRange(in: "m.", at: 2, language: .typescript) == NSRange(location: 2, length: 0))
        #expect(CompletionDocument.wordRange(in: "café", at: 4, language: .javascript) == NSRange(
            location: 0,
            length: 4
        ))
    }

    @Test func itemsFromEitherResultShape() {
        let document = CompletionDocument(code: "$d->fo", language: .php)
        let list = document.parse(Data(#"""
        {"isIncomplete": true, "items": [
          {"label": "format", "kind": 2, "detail": "format(string $format): string",
           "textEdit": {"range": {"start": {"line": 1, "character": 4}, "end": {"line": 1, "character": 6}},
                        "newText": "format(${1:\\$format})$0"}, "insertTextFormat": 2},
          {"label": "$d", "kind": 6, "documentation": {"kind": "plaintext", "value": " A date "}},
          {"kind": 3}
        ]}
        """#.utf8))
        #expect(list.isIncomplete)
        #expect(list.items.count == 2)
        let format = list.items[0]
        #expect(format.kind == .method)
        #expect(format.insertText == "format($format)")
        #expect(format.cursorOffset == 7)
        #expect(format.selectionLength == 7)
        #expect(format.range == NSRange(location: 4, length: 2))
        #expect(format.detail == "format(string $format): string")
        #expect(list.items[1].kind == .variable)
        #expect(list.items[1].documentation == "A date")

        let bare = CompletionDocument(code: "m.", language: .typescript).parse(Data(#"""
        [{"label": "set", "kind": 2, "sortText": "11", "labelDetails": {"detail": "(key, value)"}},
         {"label": "size", "kind": 10, "insertText": "size", "filterText": "size"}]
        """#.utf8))
        #expect(!bare.isIncomplete)
        #expect(bare.items.map(\.label) == ["set", "size"])
        #expect(bare.items[0].sortText == "11")
        #expect(bare.items[0].detail == "(key, value)")
        #expect(bare.items[1].kind == .property)
        #expect(bare.items[0].range == nil)
    }

    @Test func snippetsBecomePlainText() {
        #expect(CompletionDocument.expand(snippet: "str_replace(${1:\\$search}, ${2:\\$replace})")
            == ("str_replace($search, $replace)", 12))
        #expect(CompletionDocument.expand(snippet: "count($1)$0") == ("count()", 6))
        #expect(CompletionDocument.expand(snippet: "name") == ("name", nil))
        #expect(CompletionDocument.expand(snippet: "fn() => ${0}") == ("fn() => ", nil))
        #expect(CompletionDocument.expand(snippet: "a${1|x,y|}b") == ("ab", 1))
        #expect(CompletionDocument.expand(snippet: "{ ${1:a {b}} }") == ("{ a {b} }", 2))
    }

    @Test func cliPositionsAreOneBased() {
        #expect(ScratchCompletionPosition.offset(in: "ab\ncd", line: 2, column: 2) == 4)
        #expect(ScratchCompletionPosition.offset(in: "ab\ncd", line: 9, column: 1) == 5)
    }
}

struct CompletionFilterTests {
    private func item(_ label: String, sort: String? = nil) -> ScratchCompletionItem {
        ScratchCompletionItem(
            id: 0, label: label, kind: .method, detail: nil, documentation: nil, insertText: label, cursorOffset: nil,
            range: nil, sortText: sort ?? label, filterText: label
        )
    }

    @Test func prefixesThenWordStartsThenLetters() {
        let items = ["getAttribute", "get", "forget", "toArray", "getAttributeValue", "GET", "gate_access"]
            .map { item($0) }
        #expect(CompletionFilter.apply(items, typed: "get").map(\.label)
            == ["get", "getAttribute", "getAttributeValue", "GET"])
        // A case-insensitive prefix ranks above word starts.
        #expect(CompletionFilter.apply(items, typed: "gA").map(\.label)
            == ["gate_access", "getAttribute", "getAttributeValue"])
        #expect(CompletionFilter.apply(items, typed: "tArr").map(\.label) == ["toArray"])
        #expect(CompletionFilter.apply(items, typed: "rget").isEmpty)
    }

    @Test func serverOrderWithinAGroupAndDollarSigns() {
        let items = [item("$users", sort: "2"), item("$user", sort: "1"), item("unset")]
        #expect(CompletionFilter.apply(items, typed: "$us").map(\.label) == ["$user", "$users", "unset"])
        #expect(CompletionFilter.apply(items, typed: "").map(\.label) == ["$user", "$users", "unset"])
        let magic = [item("__construct"), item("save"), item("__get")]
        #expect(CompletionFilter.apply(magic, typed: "").map(\.label) == ["save", "__construct", "__get"])
        #expect(CompletionFilter.apply(magic, typed: "__").map(\.label) == ["__construct", "__get"])
    }
}

struct CompletionServerTests {
    @Test func phpactorIsConfiguredByWarrenOnly() {
        let root = URL(fileURLWithPath: "/Users/me/Sites/shop")
        let workspace = PhpactorWorkspace(
            root: root, home: URL(fileURLWithPath: "/Users/me/Warren/cache/scratchpad/completion/phpactor/site-shop"),
            stubs: URL(fileURLWithPath: "/Users/me/Warren/cache/scratchpad/completion/stubs/site-shop.php")
        )
        let config = workspace.config()
        #expect(config["language_server_configuration.auto_config"] as? Bool == false)
        #expect(config["language_server.diagnostics_on_update"] as? Bool == false)
        #expect(config["composer.autoloader_path"] as? String
            == "/Users/me/Warren/cache/scratchpad/completion/phpactor/site-shop/autoload.php")
        #expect(config["indexer.enabled_watchers"] as? [String] == [])
        #expect(config["worse_reflection.additive_stubs"] as? [String]
            == ["../../Warren/cache/scratchpad/completion/stubs/site-shop.php"])
        #expect(workspace.environment["XDG_CONFIG_HOME"]?.hasSuffix("site-shop/config") == true)
        #expect(PhpactorWorkspace(root: root, home: root, stubs: nil)
            .config()["worse_reflection.additive_stubs"] == nil)
    }

    @Test func theClassLoaderComesFromComposerData() throws {
        let root = try temporaryDirectory("composer-loader")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"""
        {"autoload": {"psr-4": {"App\\": "app/", "Database\\Seeders\\": ["database/seeders/"]},
                      "files": ["app/helpers.php"]},
         "autoload-dev": {"psr-4": {"Tests\\": "tests/"}}}
        """#.utf8).write(to: root.appendingPathComponent("composer.json"))
        let composer = root.appendingPathComponent("vendor/composer")
        try FileManager.default.createDirectory(at: composer, withIntermediateDirectories: true)
        try Data(#"""
        {"packages": [
          {"name": "laravel/framework", "install-path": "../laravel/framework",
           "autoload": {"psr-4": {"Illuminate\\": "src/Illuminate/"}, "files": ["src/helpers.php"]}},
          {"name": "old/lib", "autoload": {"psr-0": {"Old_": "lib/"}}}
        ]}
        """#.utf8).write(to: composer.appendingPathComponent("installed.json"))

        let loader = ComposerAutoload.read(project: root)
        let base = root.standardizedFileURL.path
        #expect(loader.psr4.map(\.prefix) == ["App\\", "Database\\Seeders\\", "Tests\\", "Illuminate\\"])
        #expect(loader.psr4[0].paths == ["\(base)/app"])
        #expect(loader.psr4[3].paths == ["\(base)/vendor/laravel/framework/src/Illuminate"])
        #expect(loader.psr0.map(\.prefix) == ["Old_"])
        #expect(loader.psr0[0].paths == ["\(base)/vendor/old/lib/lib"])

        let source = loader.loaderSource()
        #expect(source.contains(#"$loader->setPsr4('App\\', ['\#(base)/app']);"#))
        #expect(!source.contains("helpers.php"))
        #expect(!source.contains("require"))
        #expect(ComposerAutoload.quote(#"it's a \ path"#) == #"'it\'s a \\ path'"#)
        #expect(ComposerAutoload.read(project: root.appendingPathComponent("missing")) == ComposerAutoload())
    }

    @Test func laravelAliasesOnlyForClassesTheProjectHas() throws {
        let root = try temporaryDirectory("laravel-aliases")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(LaravelAliases.defaults(in: root).isEmpty)
        let facades = root.appendingPathComponent("vendor/laravel/framework/src/Illuminate/Support/Facades")
        try FileManager.default.createDirectory(at: facades, withIntermediateDirectories: true)
        try Data().write(to: facades.appendingPathComponent("DB.php"))
        let found = LaravelAliases.defaults(in: root)
        #expect(found.map(\.alias) == ["DB"])
        #expect(LaravelAliases.source(found).contains(#"class DB extends \Illuminate\Support\Facades\DB {}"#))
    }

    @Test func relativePaths() {
        #expect(PhpactorWorkspace.relativePath(
            from: URL(fileURLWithPath: "/a/b/c"), to: URL(fileURLWithPath: "/a/x/y.php")
        ) == "../../x/y.php")
        #expect(CompletionServer.for(.php) == .phpactor)
        #expect(CompletionServer.for(.javascript) == .typescript)
    }
}
