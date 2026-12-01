// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

/// Code being written from a description (⌘K), shown before it goes into the editor.
struct WritingRequest: Equatable {
    var instruction = ""
    /// What the model has written so far.
    var output = ""
    var running = false
    var error: String?
    /// The editor's selection when it was asked: replaced when it is not empty, else the code goes at the cursor.
    var selection: NSRange
}

/// An explanation of the last error, with a corrected snippet when the model gave one.
struct ErrorExplanation: Equatable {
    var text = ""
    var running = true
    var error: String?

    var fix: String? {
        running ? nil : CodeAssistant.codeBlock(in: text)
    }

    /// The explanation without the code block.
    var prose: String {
        guard let range = text.range(of: "```") else { return text }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The scratchpad's assistant: a model server the user chose (spec 050). Nothing is sent anywhere until it is turned
/// on in its settings.
extension ScratchpadModel {
    var assistantReady: Bool {
        assistant.enabled && assistant.model != nil
    }

    func setAssistant(_ settings: AssistantSettings) {
        assistant = settings
        try? ScratchStore(paths: paths).setAssistantSettings(settings)
    }

    /// The API key for the current endpoint: `WARREN_ASSISTANT_KEY` when set, else the Keychain, read once per window
    /// session.
    private var apiKey: String? {
        if let key = ProcessInfo.processInfo.environment["WARREN_ASSISTANT_KEY"], !key.isEmpty {
            return key
        }
        if let cached = cachedKey, cached.endpoint == assistant.endpoint {
            return cached.key
        }
        let key = AssistantSettings.keyStore(for: assistant.endpoint).read()
        cachedKey = (assistant.endpoint, key)
        return key
    }

    func saveAPIKey(_ key: String) {
        let store = AssistantSettings.keyStore(for: assistant.endpoint)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                store.delete()
            } else {
                try store.save(trimmed)
            }
            cachedKey = (assistant.endpoint, trimmed.isEmpty ? nil : trimmed)
            assistantStatus = trimmed.isEmpty ? "API key removed." : "API key saved in the Keychain."
        } catch {
            assistantStatus = error.localizedDescription
        }
    }

    var hasAPIKey: Bool {
        apiKey != nil
    }

    private func codeAssistant() throws -> CodeAssistant {
        try CodeAssistant(settings: assistant, apiKey: apiKey)
    }

    private var assistantContext: AssistantContext {
        AssistantContext.from(setup, language: language, stubs: LaravelStubs(paths: paths).file(for: context))
    }

    /// Asks the server for its models, to choose from.
    func loadModels() {
        assistantStatus = "Asking the server…"
        Task {
            do {
                let found = try await codeAssistant().models()
                availableModels = found
                if assistant.model == nil || !(found.contains(assistant.model ?? "")), let first = found.first {
                    var updated = assistant
                    updated.model = first
                    setAssistant(updated)
                }
                assistantStatus = found.isEmpty ? "The server has no models loaded."
                    : "\(found.count) model\(found.count == 1 ? "" : "s") available."
            } catch {
                availableModels = []
                assistantStatus = error.localizedDescription
            }
        }
    }

    // MARK: Suggestions while typing

    func inlineSuggestion(code: String, offset: Int) async -> String? {
        guard assistantReady, assistant.inlineSuggestions else { return nil }
        do {
            return try await codeAssistant().inlineSuggestion(code, at: offset, context: assistantContext)
        } catch is CancellationError {
            return nil
        } catch {
            // Shown once, not on every pause in typing.
            if completionStatus == nil {
                completionStatus = "Assistant: \(error.localizedDescription)"
            }
            return nil
        }
    }

    // MARK: Writing code (⌘K)

    func beginWriting() {
        guard writing == nil else { return }
        writing = WritingRequest(selection: editorSelection)
    }

    func sendWriting() {
        guard var request = writing, !request.running,
              !request.instruction.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let text = code as NSString
        let selection = request.selection
        let selected = selection.length > 0 && selection.location + selection.length <= text.length
            ? text.substring(with: selection) : nil
        request.output = ""
        request.error = nil
        request.running = true
        writing = request
        let context = assistantContext
        let code = code
        writingTask?.cancel()
        writingTask = Task {
            do {
                let stream = try codeAssistant().generate(
                    request.instruction, code: code, selection: selected, context: context
                )
                for try await piece in stream {
                    writing?.output += piece
                }
                writing?.output = CodeAssistant.stripFences(writing?.output ?? "")
            } catch is CancellationError {
            } catch {
                writing?.error = error.localizedDescription
            }
            writing?.running = false
        }
    }

    /// Puts the written code in the editor: over the selection, or on a line of its own at the cursor.
    func acceptWriting() {
        guard let request = writing, !request.running, !request.output.isEmpty else { return }
        let text = code as NSString
        var range = request.selection
        if range.location > text.length {
            range = NSRange(location: text.length, length: 0)
        }
        range.length = min(range.length, text.length - range.location)
        var insert = request.output
        if range.length == 0 {
            let lineStart = text.lineRange(for: NSRange(location: range.location, length: 0)).location
            let before = text.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
            if !before.trimmingCharacters(in: .whitespaces).isEmpty {
                insert = "\n" + insert
            }
        }
        code = text.replacingCharacters(in: range, with: insert)
        writing = nil
    }

    func cancelWriting() {
        writingTask?.cancel()
        writing = nil
    }

    // MARK: Explaining errors

    func explainError() {
        guard let error = result?.error, assistantReady else { return }
        explanation = ErrorExplanation()
        let (code, output, context) = (code, output, assistantContext)
        explainTask?.cancel()
        explainTask = Task {
            do {
                for try await piece in try codeAssistant().explain(code, error: error, output: output,
                                                                   context: context)
                {
                    explanation?.text += piece
                }
            } catch is CancellationError {
            } catch {
                explanation?.error = error.localizedDescription
            }
            explanation?.running = false
        }
    }

    /// Replaces the code with the corrected snippet (⌘Z takes it back).
    func applyFix() {
        guard let fix = explanation?.fix else { return }
        code = fix
        explanation = nil
    }

    func dismissExplanation() {
        explainTask?.cancel()
        explanation = nil
    }
}
