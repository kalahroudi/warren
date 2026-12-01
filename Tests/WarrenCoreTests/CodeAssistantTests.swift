// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Answers requests from a table, so the client is tested without a server.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let (status, body) = Self.lock.withLock {
            Self.requests.append(request)
            return Self.responses[path] ?? (404, "{}")
        }
        // swiftlint:disable:next force_unwrapping
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

@Suite(.serialized)
struct ModelClientTests {
    @Test func onlyThisMacUnlessAllowed() throws {
        #expect(throws: Never.self) {
            try ModelClient(endpoint: "http://127.0.0.1:8000/v1/", apiKey: nil, allowRemote: false)
        }
        #expect(throws: Never.self) { try ModelClient(
            endpoint: "http://localhost:1234/v1",
            apiKey: nil,
            allowRemote: false
        ) }
        #expect(throws: Never.self) {
            try ModelClient(endpoint: "http://[::1]:8000/v1", apiKey: nil, allowRemote: false)
        }
        #expect(throws: ModelClientError.remoteNotAllowed("models.example.com")) {
            try ModelClient(endpoint: "https://models.example.com/v1", apiKey: nil, allowRemote: false)
        }
        #expect(throws: Never.self) {
            try ModelClient(endpoint: "https://models.example.com/v1", apiKey: nil, allowRemote: true)
        }
        #expect(throws: ModelClientError.badEndpoint("ftp://x")) { try ModelClient(
            endpoint: "ftp://x",
            apiKey: nil,
            allowRemote: true
        ) }
        let client = try ModelClient(endpoint: "http://127.0.0.1:8000/v1/", apiKey: "k", allowRemote: false)
        #expect(client.endpoint.absoluteString == "http://127.0.0.1:8000/v1")
        #expect(client.request("models", body: nil).value(forHTTPHeaderField: "Authorization") == "Bearer k")
        let anonymous = try ModelClient(endpoint: "http://127.0.0.1:8000/v1", apiKey: "", allowRemote: false)
        #expect(anonymous.request("models", body: nil).value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func modelsChatAndErrors() async throws {
        StubProtocol.lock.withLock {
            StubProtocol.responses = [
                "/v1/models": (200, #"{"data":[{"id":"b-model"},{"id":"a-model"}]}"#),
                "/v1/chat/completions": (200, #"{"choices":[{"message":{"role":"assistant","content":"done"}}]}"#),
                "/v1/completions": (401, #"{"error":{"message":"API key required"}}"#),
            ]
            StubProtocol.requests = []
        }
        let client = try ModelClient(endpoint: "http://127.0.0.1:8000/v1", apiKey: "secret", allowRemote: false,
                                     session: StubProtocol.session())
        #expect(try await client.models() == ["a-model", "b-model"])
        #expect(try await client.chat([.user("hi")], model: "a-model", maxTokens: 5) == "done")
        await #expect(throws: ModelClientError.unauthorized) {
            try await client.complete("x", model: "a-model", maxTokens: 5)
        }
        let chat = try #require(StubProtocol.lock
            .withLock { StubProtocol.requests.first { $0.url?.path == "/v1/chat/completions" } })
        #expect(chat.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(ModelClient.failure(status: 500, data: Data(#"{"detail":"boom"}"#.utf8)) == .http(500, "boom"))
    }

    @Test func streamLines() {
        #expect(ModelClient.streamPiece(#"data: {"choices":[{"delta":{"content":"Hel"}}]}"#)?.text == "Hel")
        #expect(ModelClient.streamPiece("data: [DONE]")?.done == true)
        #expect(ModelClient.streamPiece(": keep-alive") == nil)
        #expect(ModelClient.streamPiece(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#)?.text == "")
    }
}

struct CodeAssistantTests {
    @Test func fillInTheMiddleFormatsByModelName() {
        #expect(FillInTheMiddle.detect(model: "mlx-community/Qwen2.5-Coder-1.5B-4bit") == .qwen)
        #expect(FillInTheMiddle.detect(model: "starcoder2-3b") == .starcoder)
        #expect(FillInTheMiddle.detect(model: "deepseek-coder-1.3b-base") == .deepseek)
        #expect(FillInTheMiddle.detect(model: "Inkling-2-Mini-oQ4e-mtp") == nil)
        #expect(FillInTheMiddle.qwen.prompt(prefix: "a", suffix: "b") == "<|fim_prefix|>a<|fim_suffix|>b<|fim_middle|>")
        #expect(FillInTheMiddle.codestral.prompt(prefix: "a", suffix: "b") == "[SUFFIX]b[PREFIX]a")
    }

    @Test func inlineAnswersAreCleaned() {
        // The model repeated the line it was finishing, and closed what was already closed.
        #expect(CodeAssistant.cleanInline("$users = User::where('active', true)->get();",
                                          prefix: "$users = User::where('active', true)", suffix: "") == "->get();")
        #expect(CodeAssistant
            .cleanInline("```ts\nmap(u => u.name)\n```", prefix: "users.", suffix: "") == "map(u => u.name)")
        #expect(CodeAssistant.cleanInline("name);", prefix: "console.log(user.", suffix: ");\n") == "name")
        #expect(CodeAssistant.cleanInline("sortBy(fn($d) => $d)\n</CURSOR>", prefix: "collect($x)->", suffix: "")
            == "sortBy(fn($d) => $d)")
        #expect(CodeAssistant.cleanInline("   \n", prefix: "x", suffix: "") == nil)
        let long = (1 ... 20).map { "line\($0)" }.joined(separator: "\n")
        #expect(CodeAssistant.cleanInline(long, prefix: "", suffix: "")?.split(separator: "\n").count == 8)
        // A model that loops is cut where a line repeats.
        #expect(CodeAssistant.cleanInline("$sorted;\n$sorted;\n$sorted;", prefix: "usort($s);\n", suffix: "")
            == "$sorted;")
        #expect(CodeAssistant.cleanInline("a();\nb();\na();", prefix: "", suffix: "") == "a();\nb();")
        // Overlap with the end of the line, not the whole line.
        #expect(CodeAssistant.cleanInline("where('id', 1)", prefix: "User::whe", suffix: "") == "re('id', 1)")
    }

    @Test func codeBlocksAndFences() {
        let answer = "The variable is undefined.\n\n```php\n$x = 1;\necho $x;\n```\n"
        #expect(CodeAssistant.codeBlock(in: answer) == "$x = 1;\necho $x;")
        #expect(CodeAssistant.codeBlock(in: "no code") == nil)
        #expect(CodeAssistant.stripFences("```\na\n```") == "a")
        #expect(CodeAssistant.stripFences("plain") == "plain")
    }

    @Test func promptsCarryTheContext() {
        let context = AssistantContext(language: .php, runtime: "PHP 8.5.11, Laravel app booted", siteName: "shop",
                                       laravel: true, models: ["App\\Models\\User"])
        let messages = CodeAssistant.generateMessages("count users", code: "", selection: nil, context: context)
        #expect(messages[0].content.contains("Laravel app is booted"))
        #expect(messages[0].content.contains("App\\Models\\User"))
        #expect(messages[0].content.contains("project shop"))
        #expect(messages[1].content == "Write a snippet that does this: count users")
        let rewrite = CodeAssistant.generateMessages("use a map", code: "x", selection: "for (;;) {}", context: context)
        #expect(rewrite[1].content.hasPrefix("Rewrite this code:"))
        let inline = CodeAssistant.inlineMessages(prefix: "a", suffix: "b", context: context)
        #expect(inline[1].content == "a<CURSOR>b")
        let explain = CodeAssistant.explainMessages(
            "x", error: ScratchError(type: "Error", message: "boom", line: 1), output: ["printed"], context: context
        )
        #expect(explain[1].content.contains("boom") && explain[1].content.contains("printed"))
    }

    @Test func modelNamesFromLaravelStubs() {
        let stubs = """
        namespace Illuminate\\Support\\Facades {
            class Cache {
            }
        }
        namespace App\\Models {
            /**
             * @property int $id
             */
            class User {
            }
        }
        namespace App\\Models\\Billing {
            class Invoice {
            }
        }
        """
        #expect(CodeAssistant.modelNames(inStubs: stubs) == ["App\\Models\\User", "App\\Models\\Billing\\Invoice"])
    }

    @Test func settingsAreKeptWithoutTheKey() throws {
        let root = try temporaryDirectory("assistant-settings")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScratchStore(paths: WarrenPaths(root: root))
        #expect(store.assistantSettings() == .standard)
        #expect(!AssistantSettings.standard.enabled)
        var settings = AssistantSettings.standard
        settings.enabled = true
        settings.model = "big"
        try store.setAssistantSettings(settings)
        #expect(store.assistantSettings() == settings)
        #expect(store.assistantSettings().modelForInline == "big")
        let file = root.appendingPathComponent("config/scratchpad/assistant.json")
        #expect(try !String(contentsOf: file, encoding: .utf8).lowercased().contains("key"))
        try Data(#"{"enabled": true}"#.utf8).write(to: file)
        #expect(store.assistantSettings().endpoint == AssistantSettings.defaultEndpoint)
        #expect(AssistantSettings.keyStore(for: "http://127.0.0.1:8000/v1").account == "127.0.0.1:8000")
    }
}
