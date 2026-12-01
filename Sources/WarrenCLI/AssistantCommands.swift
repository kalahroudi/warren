// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

let assistantUsage = """
usage: warren scratch models [--endpoint <url>]
       warren scratch suggest [--site <id>] [--lang php|ts|js] --at <line>:<column> [--model <id>] [<file> | -]
       warren scratch write "<instruction>" [--site <id>] [--lang php|ts|js] [--model <id>] [<file> | -]

  Asks the model server set in the Scratchpad's assistant settings (an OpenAI-compatible server such as one on
  this Mac). models lists its models; suggest prints what it would insert at a position; write prints code for an
  instruction, after the code in the file (or standard input, when one is given).
  --endpoint, --model   override the settings for this command
  The API key comes from WARREN_ASSISTANT_KEY, else the Keychain item saved from the app.
"""

private struct AssistantOptions {
    var site: String?
    var language: ScratchLanguage?
    var position: (line: Int, column: Int)?
    var endpoint: String?
    var model: String?
    var file: String?
    var words: [String] = []

    init(_ arguments: ArraySlice<String>) throws {
        var rest = arguments
        while let argument = rest.popFirst() {
            switch argument {
            case "--site": site = rest.popFirst()
            case "--lang":
                guard let name = rest.popFirst(), let parsed = ScratchLanguage(name: name) else {
                    throw CLIError("--lang takes php, ts or js")
                }
                language = parsed
            case "--at":
                let parts = (rest.popFirst() ?? "").split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
                    throw CLIError("--at takes <line>:<column>, both from 1")
                }
                position = (parts[0], parts[1])
            case "--endpoint": endpoint = rest.popFirst()
            case "--model": model = rest.popFirst()
            case "-": file = "-"
            default:
                guard !argument.hasPrefix("--")
                else { throw CLIError("unknown option \(argument)\n\n\(assistantUsage)") }
                words.append(argument)
            }
        }
    }
}

func runAssistant(_ arguments: [String], paths: WarrenPaths) async throws {
    guard let command = arguments.first else { throw CLIError(assistantUsage) }
    var options = try AssistantOptions(arguments.dropFirst())
    var settings = ScratchStore(paths: paths).assistantSettings()
    if let endpoint = options.endpoint {
        settings.endpoint = endpoint
    }
    if let model = options.model {
        settings.model = model
        settings.inlineModel = model
    }
    let key = ProcessInfo.processInfo.environment["WARREN_ASSISTANT_KEY"]
        ?? AssistantSettings.keyStore(for: settings.endpoint).read()
    let assistant = try CodeAssistant(settings: settings, apiKey: key)
    if command == "models" {
        try await assistant.models().forEach { print($0) }
        return
    }
    guard settings.model != nil else {
        throw CLIError("no model chosen: pick one in the Scratchpad's assistant settings, or pass --model")
    }
    let code = try readCode(command, options: &options)
    let language = options.language ?? ScratchLanguage.guess(code) ?? .php
    let contextName: ScratchContext = options.site.map(ScratchContext.site) ?? .standalone
    let setup = try? ScratchResolver(paths: paths).resolve(language, context: contextName)
    let context = AssistantContext.from(
        setup, language: language, stubs: ScratchCompleter(paths: paths).stubsFile(for: contextName)
    )
    switch command {
    case "suggest":
        guard let position = options.position else { throw CLIError("suggest needs --at <line>:<column>") }
        let offset = ScratchCompletionPosition.offset(in: code, line: position.line, column: position.column)
        if let suggestion = try await assistant.inlineSuggestion(code, at: offset, context: context) {
            print(suggestion)
        }
    case "write":
        guard let instruction = options.words.first else { throw CLIError("write needs an instruction") }
        var written = ""
        for try await piece in try assistant.generate(instruction, code: code, selection: nil, context: context) {
            written += piece
        }
        print(CodeAssistant.stripFences(written))
    default:
        throw CLIError(assistantUsage)
    }
}

/// The code a command works on: the file named last (or `-` for standard input), else none.
private func readCode(_ command: String, options: inout AssistantOptions) throws -> String {
    if options.file == nil, command == "write" ? options.words.count > 1 : !options.words.isEmpty {
        options.file = options.words.removeLast()
    }
    guard let file = options.file else { return "" }
    if file == "-" {
        return String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
    options.language = options.language ?? ScratchLanguage(name: URL(fileURLWithPath: file).pathExtension)
    return try String(contentsOfFile: file, encoding: .utf8)
}
