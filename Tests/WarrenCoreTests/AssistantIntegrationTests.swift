// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Asks a real OpenAI-compatible model server. Off unless `WARREN_ASSISTANT_MODEL` names a model; the server is
/// `WARREN_ASSISTANT_ENDPOINT` (default `http://127.0.0.1:8000/v1`) with the key in `WARREN_ASSISTANT_KEY`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_ASSISTANT_MODEL"] != nil), .serialized)
struct AssistantIntegrationTests {
    private var assistant: CodeAssistant {
        get throws {
            let environment = ProcessInfo.processInfo.environment
            var settings = AssistantSettings.standard
            settings.enabled = true
            settings.endpoint = environment["WARREN_ASSISTANT_ENDPOINT"] ?? AssistantSettings.defaultEndpoint
            settings.model = environment["WARREN_ASSISTANT_MODEL"]
            return try CodeAssistant(settings: settings, apiKey: environment["WARREN_ASSISTANT_KEY"])
        }
    }

    @Test func aRealServer() async throws {
        let assistant = try assistant
        #expect(try await assistant.models().contains(assistant.settings.model ?? ""))

        let code = "const users = [{ name: \"Ada\", age: 36 }];\nconst names = users."
        let suggestion = try #require(try await assistant.inlineSuggestion(
            code, at: code.utf16.count, context: AssistantContext(language: .typescript)
        ))
        #expect(suggestion.contains("map"))
        #expect(!suggestion.contains("users."))

        var written = ""
        for try await piece in try assistant.generate(
            "sum of the squares of 1 to 10", code: "", selection: nil, context: AssistantContext(language: .php)
        ) {
            written += piece
        }
        #expect(!CodeAssistant.stripFences(written).contains("```"))
        #expect(written.contains("10"))

        var explained = ""
        for try await piece in try assistant.explain(
            "$total = array_sum($numbers);\n$total", error: ScratchError(
                type: "ErrorException", message: "Undefined variable $numbers", line: 1
            ), output: [], context: AssistantContext(language: .php)
        ) {
            explained += piece
        }
        let fix = try #require(CodeAssistant.codeBlock(in: explained))
        #expect(fix.contains("$numbers ="))
    }
}
