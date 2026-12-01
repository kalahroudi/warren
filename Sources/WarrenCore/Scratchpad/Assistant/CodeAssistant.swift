// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What the assistant is told about where the snippet runs, so it writes code that fits.
public struct AssistantContext: Equatable, Sendable {
    public var language: ScratchLanguage
    /// "PHP 8.5.11", with notes such as "Laravel app booted".
    public var runtime: String?
    public var siteName: String?
    public var laravel: Bool
    /// The app's Eloquent models, when known.
    public var models: [String]

    public init(language: ScratchLanguage, runtime: String? = nil, siteName: String? = nil, laravel: Bool = false,
                models: [String] = [])
    {
        self.language = language
        self.runtime = runtime
        self.siteName = siteName
        self.laravel = laravel
        self.models = models
    }

    /// From a resolved setup, with model names from the site's Laravel stubs when they were read.
    public static func from(_ setup: ScratchSetup?, language: ScratchLanguage, stubs: URL?) -> AssistantContext {
        let laravel = setup?.boot == .laravel
        var models: [String] = []
        if laravel, let stubs, let text = try? String(contentsOf: stubs, encoding: .utf8) {
            models = CodeAssistant.modelNames(inStubs: text)
        }
        let runtime = setup.map { ([$0.label] + $0.notes).joined(separator: ", ") }
        return AssistantContext(language: language, runtime: runtime, siteName: setup?.siteName, laravel: laravel,
                                models: models)
    }
}

/// How a code model expects a fill-in-the-middle prompt, recognised from its name. Models without one are asked
/// through chat.
public enum FillInTheMiddle: String, Sendable, CaseIterable {
    case qwen, starcoder, codellama, deepseek, codestral

    public static func detect(model: String) -> FillInTheMiddle? {
        let name = model.lowercased()
        if name.contains("qwen"), name.contains("coder") {
            return .qwen
        }
        if name.contains("codegemma") {
            return .qwen
        }
        if name.contains("starcoder") {
            return .starcoder
        }
        if name.contains("codellama") || name.contains("code-llama") {
            return .codellama
        }
        if name.contains("deepseek"), name.contains("coder") {
            return .deepseek
        }
        if name.contains("codestral") {
            return .codestral
        }
        return nil
    }

    func prompt(prefix: String, suffix: String) -> String {
        switch self {
        case .qwen: "<|fim_prefix|>\(prefix)<|fim_suffix|>\(suffix)<|fim_middle|>"
        case .starcoder: "<fim_prefix>\(prefix)<fim_suffix>\(suffix)<fim_middle>"
        case .codellama: "<PRE> \(prefix) <SUF>\(suffix) <MID>"
        case .deepseek: "<｜fim▁begin｜>\(prefix)<｜fim▁hole｜>\(suffix)<｜fim▁end｜>"
        case .codestral: "[SUFFIX]\(suffix)[PREFIX]\(prefix)"
        }
    }

    var stops: [String] {
        ["<|endoftext|>", "<|file_separator|>", "<|fim_pad|>", "<EOT>", "</s>", "\n\n\n"]
    }
}

/// Suggestions at the cursor, code written from a description, and error explanations, from the model server in
/// the assistant settings. Prompts and the clean-up of answers are pure functions, tested on their own. See spec 050.
public struct CodeAssistant: Sendable {
    public let settings: AssistantSettings
    let client: ModelClient

    public init(settings: AssistantSettings, apiKey: String?, session: URLSession = .shared) throws {
        self.settings = settings
        client = try ModelClient(endpoint: settings.endpoint, apiKey: apiKey, allowRemote: settings.allowRemote,
                                 session: session)
    }

    public func models() async throws -> [String] {
        try await client.models()
    }

    // MARK: Suggestions at the cursor

    /// What to insert at `offset` (UTF-16), or nil when the model has nothing that fits.
    public func inlineSuggestion(_ code: String, at offset: Int, context: AssistantContext) async throws -> String? {
        guard let model = settings.modelForInline else { return nil }
        let (prefix, suffix) = Self.split(code, at: offset)
        let answer: String = if let fim = FillInTheMiddle.detect(model: model) {
            try await client.complete(
                fim.prompt(prefix: String(prefix.suffix(4000)), suffix: String(suffix.prefix(1500))),
                model: model, maxTokens: 96, stop: fim.stops
            )
        } else {
            try await client.chat(
                Self.inlineMessages(prefix: prefix, suffix: suffix, context: context), model: model, maxTokens: 96
            )
        }
        return Self.cleanInline(answer, prefix: prefix, suffix: suffix)
    }

    static func split(_ code: String, at offset: Int) -> (String, String) {
        let text = code as NSString
        let cut = min(max(0, offset), text.length)
        return (text.substring(to: cut), text.substring(from: cut))
    }

    static func inlineMessages(prefix: String, suffix: String, context: AssistantContext) -> [ChatMessage] {
        [
            .system("""
            You are a code completion engine for a \(context.language.displayName) scratchpad. \(facts(context))
            The user's code is below with the cursor marked <CURSOR>. Reply with only the text to insert at \
            <CURSOR>: no explanation, no code fences, and do not repeat code that is already before or after the \
            cursor. Finish the current statement or write the next one or two lines. If nothing fits, reply with \
            nothing.
            """),
            .user(String(prefix.suffix(4000)) + "<CURSOR>" + String(suffix.prefix(1500))),
        ]
    }

    /// The model's answer made ready to show at the cursor: no fences, no repeated text before or after the cursor,
    /// at most eight lines.
    static func cleanInline(_ answer: String, prefix: String, suffix: String) -> String? {
        var text = stripFences(answer).replacingOccurrences(of: "</?CURSOR>", with: "", options: .regularExpression)
        let lineBefore = String(prefix.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        let typed = lineBefore.trimmingCharacters(in: .whitespaces)
        // A chat model often repeats the line it was asked to finish.
        if !typed.isEmpty {
            let leading = text.drop { $0 == " " || $0 == "\t" }
            if leading.hasPrefix(typed) {
                text = String(leading.dropFirst(typed.count))
            } else if let overlap = longestOverlap(end: lineBefore, start: text), overlap >= 3 {
                text = String(text.dropFirst(overlap))
            }
        }
        // And the rest of the line after the cursor.
        let lineAfter = String(suffix.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespaces)
        if !lineAfter.isEmpty {
            var firstLine = String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
            let rest = text.dropFirst(firstLine.count)
            for length in stride(from: lineAfter.count, through: 1, by: -1) {
                let tail = String(lineAfter.prefix(length))
                if firstLine.hasSuffix(tail) {
                    firstLine.removeLast(tail.count)
                    break
                }
            }
            text = firstLine + rest
        }
        // Stop where a line repeats one already shown or the line before the cursor: small models loop.
        var lines: [Substring] = []
        let previous = prefix.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !lines.isEmpty || trimmed != typed,
               lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == trimmed })
               || (!lines.isEmpty && trimmed == previous)
            {
                break
            }
            lines.append(line)
        }
        let joined = lines.joined(separator: "\n").replacingOccurrences(
            of: "\\s+$", with: "", options: .regularExpression
        )
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }

    /// The longest end of `end` that `start` begins with.
    static func longestOverlap(end: String, start: String) -> Int? {
        let maximum = min(end.count, start.count)
        guard maximum > 0 else { return nil }
        for length in stride(from: maximum, through: 1, by: -1) where start.hasPrefix(String(end.suffix(length))) {
            return length
        }
        return nil
    }

    // MARK: Writing code

    /// Code for an instruction, written as it arrives. With `selection`, the instruction rewrites that code.
    public func generate(
        _ instruction: String, code: String, selection: String?, context: AssistantContext
    ) throws -> AsyncThrowingStream<String, Error> {
        guard let model = settings.model else { throw ModelClientError.emptyAnswer }
        return client.streamChat(
            Self.generateMessages(instruction, code: code, selection: selection, context: context), model: model,
            maxTokens: 1200
        )
    }

    static func generateMessages(
        _ instruction: String, code: String, selection: String?, context: AssistantContext
    ) -> [ChatMessage] {
        let system = """
        You write \(context.language.displayName) for a scratchpad that runs short snippets. \(facts(context))
        Reply with only code: no explanation before or after it, no code fences.
        """
        let user = if let selection, !selection.isEmpty {
            "Rewrite this code:\n\n\(selection)\n\nInstruction: \(instruction)"
        } else if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            "Write a snippet that does this: \(instruction)"
        } else {
            "The snippet so far:\n\n\(String(code.suffix(6000)))\n\nWrite the code to add after it, for: \(instruction)"
        }
        return [.system(system), .user(user)]
    }

    // MARK: Explaining errors

    /// An explanation of the error, then the corrected snippet in one fenced block, as it arrives.
    public func explain(_ code: String, error: ScratchError, output: [String], context: AssistantContext) throws
        -> AsyncThrowingStream<String, Error>
    {
        guard let model = settings.model else { throw ModelClientError.emptyAnswer }
        return client.streamChat(Self.explainMessages(code, error: error, output: output, context: context),
                                 model: model, maxTokens: 1500)
    }

    static func explainMessages(_ code: String, error: ScratchError, output: [String], context: AssistantContext)
        -> [ChatMessage]
    {
        let printed = output.suffix(20).joined(separator: "\n")
        return [
            .system("""
            You help fix \(context.language.displayName) snippets in a scratchpad. \(facts(context))
            Explain what went wrong in two or three short sentences. Then give the whole corrected snippet in one \
            fenced code block. Keep the user's intent; change only what is needed.
            """),
            .user("""
            Snippet:
            ```
            \(String(code.suffix(6000)))
            ```
            Error: \(error.summary)\(printed.isEmpty ? "" : "\n\nOutput before the error:\n\(printed)")
            """),
        ]
    }

    /// The last fenced code block in an answer: the corrected snippet.
    public static func codeBlock(in answer: String) -> String? {
        let pattern = #"```[A-Za-z0-9_+-]*[ \t]*\n([\s\S]*?)```"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = answer as NSString
        guard let match = regex.matches(in: answer, range: NSRange(location: 0, length: text.length)).last else {
            return nil
        }
        let code = text.substring(with: match.range(at: 1))
        return code.hasSuffix("\n") ? String(code.dropLast()) : code
    }

    // MARK: Shared

    /// Code fences around a whole answer removed.
    public static func stripFences(_ answer: String) -> String {
        var lines = answer.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") else {
            return answer
        }
        lines.removeFirst()
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    static func facts(_ context: AssistantContext) -> String {
        var facts: [String] = []
        if let site = context.siteName {
            facts.append("It runs inside the project \(site)" + (context.runtime.map { " (\($0))" } ?? "") + ".")
        } else if let runtime = context.runtime {
            facts.append("It runs with \(runtime).")
        }
        switch context.language {
        case .php:
            facts.append("""
            The snippet has no opening <?php tag unless the user wrote one. The value of the last expression is \
            shown, so a snippet can end with the expression to see.
            """)
        case .typescript, .javascript:
            facts.append("""
            It runs as an ES module on Node, so import and top-level await work. The value of the last expression \
            is shown.
            """)
        }
        if context.laravel {
            facts.append("The Laravel app is booted: models, facades, helpers such as config() and the database work.")
            if !context.models.isEmpty {
                facts.append("Its Eloquent models: " + context.models.prefix(60).joined(separator: ", ") + ".")
            }
        }
        return facts.joined(separator: " ")
    }

    /// Model class names in a Laravel stubs file (spec 049): the classes under the app's model namespace.
    static func modelNames(inStubs text: String) -> [String] {
        var names: [String] = []
        var namespace = ""
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("namespace ") {
                namespace = String(trimmed.dropFirst(10).prefix { $0 != " " && $0 != "{" })
            } else if trimmed.hasPrefix("class "), namespace.hasPrefix("App\\"), !namespace.contains("Facades") {
                let name = trimmed.dropFirst(6).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                names.append(namespace + "\\" + name)
            }
        }
        return names
    }
}
