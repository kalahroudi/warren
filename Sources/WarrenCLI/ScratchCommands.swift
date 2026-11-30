// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

let scratchUsage = """
usage: warren scratch run [--site <id>] [--lang php|ts|js] [--timeout <seconds>] [--yes] [--json] [<file> | -]
       warren scratch format [--site <id>] [--lang php|ts|js] [--yes] [<file> | -]

  Runs a PHP, TypeScript or JavaScript snippet with Warren's runtimes and prints what it printed and the value of
  its last statement. Without a file (or with -) the snippet is read from standard input.
  --site <id>   run inside a site: its folder, its runtime versions, its packages (and its Laravel app, booted)
  format prints the code formatted with the site's Prettier, Pint or PHP-CS-Fixer, else Warren's Prettier or Pint.
  --lang        the language, when the file's extension does not say it (else recognised from the code, or php)
  --timeout     stop the run after this many seconds (default 30)
  --yes         approve loading the site's code without asking
  --json        print {output, value, error, durationMs, memoryBytes, runtime, exitCode, timedOut}
"""

private struct ScratchOptions {
    var site: String?
    var language: ScratchLanguage?
    var timeout: TimeInterval = 30
    var file: String?
    var json = false
    var yes = false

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
            case "--timeout":
                guard let text = rest.popFirst(), let seconds = TimeInterval(text), seconds > 0 else {
                    throw CLIError("--timeout takes a number of seconds")
                }
                timeout = seconds
            case "--json": json = true
            case "--yes": yes = true
            case "-": file = nil
            default:
                guard !argument.hasPrefix("--"),
                      file == nil else { throw CLIError("unknown option \(argument)\n\n\(scratchUsage)") }
                file = argument
            }
        }
    }
}

func runScratch(_ arguments: [String], paths: WarrenPaths) async throws {
    guard ["run", "format"].contains(arguments.first) else { throw CLIError(scratchUsage) }
    var options = try ScratchOptions(arguments.dropFirst())
    let code: String
    if let file = options.file {
        code = try String(contentsOfFile: file, encoding: .utf8)
        options.language = options.language ?? ScratchLanguage(name: URL(fileURLWithPath: file).pathExtension)
    } else {
        code = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
    let (printJSONOnly, assumeYes) = (options.json, options.yes)
    let context: ScratchContext = options.site.map(ScratchContext.site) ?? .standalone
    let language = options.language ?? ScratchLanguage.guess(code) ?? .php
    let setup = try ScratchResolver(paths: paths).resolve(language, context: context)
    let format = arguments.first == "format"
    if !format || ScratchFormatter(paths: paths).tool(for: setup).isProjects {
        let consented = await ScratchConsent(paths: paths).confirm(setup) { askForApproval($0, assumeYes: assumeYes) }
        guard consented else { throw CLIError("not run: running the site's code was not approved (--yes approves it)") }
    }
    if format {
        try await formatScratch(code, setup: setup, paths: paths)
        return
    }

    let result = try await ScratchRunner(paths: paths).run(code, setup: setup, timeout: options.timeout) { line in
        if !printJSONOnly {
            print(line)
            fflush(stdout)
        }
    }
    if options.json {
        printJSON(result)
    } else {
        printSummary(result, setup: setup)
    }
    if !result.succeeded {
        exit(1)
    }
}

private func formatScratch(_ code: String, setup: ScratchSetup, paths: WarrenPaths) async throws {
    let formatter = ScratchFormatter(paths: paths)
    FileHandle.standardError.write(Data("formatting with \(formatter.tool(for: setup).name)\n".utf8))
    let formatted = try await formatter.format(code, setup: setup) { line in
        FileHandle.standardError.write(Data("\(line)\n".utf8))
    }
    print(formatted, terminator: formatted.hasSuffix("\n") ? "" : "\n")
}

private func printSummary(_ result: ScratchResult, setup: ScratchSetup) {
    if let value = result.value {
        print("=> \(value)")
    }
    fflush(stdout)
    if let error = result.error {
        FileHandle.standardError.write(Data("\(error.summary)\n".utf8))
    }
    if result.timedOut {
        FileHandle.standardError.write(Data("stopped: the run took longer than the time limit\n".utf8))
    }
    var facts = [String(format: "%.1f ms", result.durationMs)]
    if let bytes = result.memoryBytes {
        facts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory))
    }
    facts.append(([setup.label] + setup.notes).joined(separator: " · "))
    FileHandle.standardError.write(Data("(\(facts.joined(separator: " · ")))\n".utf8))
}
