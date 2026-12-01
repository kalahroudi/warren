// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Where an error happened and what it said.
public struct ScratchError: Codable, Equatable, Sendable {
    public let type: String
    public let message: String
    /// The snippet's line, when the error happened in the snippet or in code it called.
    public let line: Int?
    /// The project file and line, when the error was thrown there.
    public let location: String?

    public init(type: String, message: String, line: Int?, location: String? = nil) {
        self.type = type
        self.message = message
        self.line = line
        self.location = location
    }

    /// "Error on line 3: boom".
    public var summary: String {
        var text = type
        if let line {
            text += " on line \(line)"
        }
        text += ": \(message)"
        if let location {
            text += " (\(location))"
        }
        return text
    }
}

/// What one run produced.
public struct ScratchResult: Codable, Equatable, Sendable {
    /// What the snippet printed, standard output and errors together, in order.
    public var output: [String]
    /// The value of the last statement, dumped readably. Nil when there is none (or it is null or undefined).
    public var value: String?
    public var error: ScratchError?
    /// How long the snippet itself ran, without starting the runtime or booting the app.
    public var durationMs: Double
    /// Peak memory of the run, when the runtime reports it.
    public var memoryBytes: Int64?
    public var exitCode: Int32
    public var timedOut: Bool
    public var stopped: Bool
    /// "PHP 8.5.11".
    public var runtime: String
    /// Each top-level line's value, in the order the lines ran (spec 051).
    public var lines: [ScratchLineValue] = []
    /// The last value as a tree, for the table and tree views.
    public var structured: ScratchValueNode?
    /// The database queries the snippet made (Laravel).
    public var queries: [ScratchQuery] = []
    /// What the snippet logged (Laravel).
    public var logs: [ScratchLog] = []
    /// The last value rendered as HTML, when it is a mail, a view, a response or an HTML string.
    public var html: String?

    public var succeeded: Bool {
        error == nil && !timedOut && !stopped && exitCode == 0
    }
}

/// Runs snippets: each run is a new process in its own process group, so Stop and the time limit end it and anything
/// it started. Nothing stays running between runs. See spec 047.
public struct ScratchRunner: Sendable {
    public let paths: WarrenPaths
    private let executor: any CommandExecuting
    /// Output beyond this many lines is dropped, so a runaway loop cannot fill memory.
    static let outputLimit = 5000

    public init(paths: WarrenPaths, executor: any CommandExecuting = ProcessGroupExecutor()) {
        self.paths = paths
        self.executor = executor
    }

    /// Runs `code` with `setup`. Cancelling the task stops the run. `onLine` gets output as it arrives.
    public func run(
        _ code: String, setup: ScratchSetup, timeout: TimeInterval = 30,
        onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ScratchResult {
        let prepared = SnippetSource.prepare(code, language: setup.language, lineValues: true)
        let first = try await attempt(prepared.code, prepared: prepared, setup: setup, timeout: timeout, onLine: onLine)
        // The rewrite of the last statement did not parse: run the code as written (nothing ran yet).
        if setup.language != .php, prepared.code != prepared.original, first.isSyntaxErrorWithoutResult {
            return try await attempt(
                prepared.original, prepared: nil, setup: setup, timeout: timeout, onLine: onLine
            ).result
        }
        return first.result
    }

    private struct Attempt {
        let result: ScratchResult
        let isSyntaxErrorWithoutResult: Bool
    }

    private func attempt(
        _ code: String, prepared: PreparedSnippet?, setup: ScratchSetup, timeout: TimeInterval,
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> Attempt {
        let files = try RunFiles(paths: paths, setup: setup)
        defer { files.remove() }
        try files.write(code: code, prepared: prepared, setup: setup)
        let collector = OutputCollector(limit: Self.outputLimit, clean: files.cleaner, onLine: onLine)
        let started = Date()
        let outcome = await execute(files.command(setup), setup: setup, environment: files.environment(setup),
                                    timeout: timeout, collector: collector)
        let elapsed = Date().timeIntervalSince(started) * 1000
        let report = files.readReport()
        let lines = collector.lines
        var result = ScratchResult(
            output: lines, value: report?.hasValue == true ? report?.value : nil, error: report?.error,
            durationMs: report?.durationMs ?? elapsed, memoryBytes: report?.memoryBytes,
            exitCode: outcome.status ?? -1, timedOut: outcome.timedOut, stopped: outcome.stopped,
            runtime: setup.label
        )
        result.lines = report?.lines ?? []
        result.structured = report?.structured
        result.queries = report?.queries ?? []
        result.logs = report?.logs ?? []
        result.html = report?.html
        if case let .failedToStart(message) = outcome.problem {
            result.error = ScratchError(type: "Error", message: message, line: nil)
        }
        if report == nil, result.error == nil, !outcome.timedOut, !outcome.stopped, result.exitCode != 0 {
            result.error = Self.errorFromOutput(lines, snippetName: files.snippetDisplayName)
            result.output = Self.withoutInternalFrames(lines)
        }
        let syntax = report == nil && (result.error?.type.contains("SyntaxError") ?? false)
        return Attempt(result: result, isSyntaxErrorWithoutResult: syntax)
    }

    private struct Outcome {
        enum Problem {
            case failedToStart(String)
        }

        var status: Int32?
        var timedOut = false
        var stopped = false
        var problem: Problem?
    }

    private func execute(
        _ command: [String], setup: ScratchSetup, environment: [String: String], timeout: TimeInterval,
        collector: OutputCollector
    ) async -> Outcome {
        let executor = executor
        let nanoseconds = UInt64(max(timeout, 0.1) * 1_000_000_000)
        return await withTaskGroup(of: Outcome?.self) { group in
            group.addTask {
                do {
                    let status = try await executor.run(
                        command, directory: setup.folder, environment: environment, onLine: collector.add
                    )
                    return Outcome(status: status)
                } catch {
                    return Outcome(problem: .failedToStart(error.localizedDescription))
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: nanoseconds)
                return nil
            }
            var outcome = Outcome()
            if let first = await group.next() {
                if let finished = first {
                    outcome = finished
                } else {
                    // The time limit passed, or the run was stopped: end the process group and wait for it.
                    if Task.isCancelled {
                        outcome.stopped = true
                    } else {
                        outcome.timedOut = true
                    }
                    group.cancelAll()
                    if let ended = await group.next(), let ended {
                        outcome.status = ended.status
                    }
                }
            }
            // A stopped run can also end with the command's own status first.
            if Task.isCancelled {
                outcome.stopped = true
                outcome.timedOut = false
            }
            group.cancelAll()
            return outcome
        }
    }

    // MARK: Errors from output

    /// When the runtime fails before Warren's code runs (a syntax error in a module), the error is only in the output.
    static func errorFromOutput(_ lines: [String], snippetName: String) -> ScratchError {
        let pattern = /^([A-Za-z]*Error)(?: \[[A-Z_]+\])?: (.*)$/
        var type = "Error"
        var message = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "the run failed"
        if let match = lines.lazy.compactMap({ try? pattern.firstMatch(in: $0) }).first {
            type = String(match.1)
            message = String(match.2)
        }
        var line: Int?
        for text in lines {
            if let range = text.range(of: snippetName + ":") {
                line = Int(text[range.upperBound...].prefix(while: \.isNumber))
                if line != nil {
                    break
                }
            }
        }
        return ScratchError(type: type, message: message, line: line)
    }

    /// Drops the runtime's own stack frames (`at node:internal…`) and version banner from failure output.
    static func withoutInternalFrames(_ lines: [String]) -> [String] {
        lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("at ") && !trimmed.hasPrefix("node:internal") && !trimmed.hasPrefix("Node.js v")
                && trimmed != "^" && !trimmed.hasPrefix("triggerUncaughtException(")
                && !trimmed.hasPrefix("code: 'ERR_") && trimmed != "}"
        }
    }
}

/// The files one run needs, in Warren's scratch folder (and, for scripts in a site, a hidden folder in the site so
/// the snippet's imports resolve from the site's `node_modules`). All removed when the run ends.
private struct RunFiles {
    let work: URL
    let snippet: URL
    let fallback: URL
    let result: URL
    let support: URL
    /// What the output calls the snippet file: `snippet.ts`.
    let snippetDisplayName: String
    private let siteFolder: URL?

    init(paths: WarrenPaths, setup: ScratchSetup) throws {
        let id = UUID().uuidString.prefix(8).lowercased()
        work = paths.scratchpadWorkDirectory
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        result = work.appendingPathComponent("result-\(id).json")
        fallback = work.appendingPathComponent("fallback-\(id).php")
        support = work.appendingPathComponent(setup.language == .php ? "runner.php" : "prelude.mjs")
        let ext = setup.runner == .bun && setup.language == .typescript ? "ts" : setup.language.moduleExtension
        snippetDisplayName = "snippet.\(setup.language.fileExtension)"
        if setup.language != .php, setup.context != .standalone {
            // Node does not strip types from files under node_modules, so the folder sits in the site's root.
            let folder = setup.folder.appendingPathComponent(".warren-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("*\n".utf8).write(to: folder.appendingPathComponent(".gitignore"))
            siteFolder = folder
            snippet = folder.appendingPathComponent("snippet-\(id).\(ext)")
        } else {
            siteFolder = nil
            snippet = work.appendingPathComponent("snippet-\(id).\(ext)")
        }
    }

    func write(code: String, prepared: PreparedSnippet?, setup: ScratchSetup) throws {
        let script = setup.language == .php ? ScratchScripts.phpRunner : ScratchScripts.scriptPrelude
        if (try? String(contentsOf: support, encoding: .utf8)) != script {
            try Data(script.utf8).write(to: support, options: .atomic)
        }
        if setup.language == .php {
            try Data(code.utf8).write(to: snippet)
            if let prepared, prepared.code != prepared.original {
                try Data(prepared.original.utf8).write(to: fallback)
            }
        } else {
            // On the first line, so the snippet's line numbers stay as written.
            let quoted = support.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
                of: "\"",
                with: "\\\""
            )
            try Data("import \"\(quoted)\"; \(code)\n".utf8).write(to: snippet)
        }
    }

    func command(_ setup: ScratchSetup) -> [String] {
        let program = setup.executable.path
        switch (setup.language, setup.runner) {
        case (.php, _):
            return [program, "-d", "display_errors=1", "-d", "log_errors=0", "-d", "html_errors=0", support.path]
        case (_, .tsx):
            return [program, setup.folder.appendingPathComponent("node_modules/.bin/tsx").path, snippet.path]
        case (_, .bun):
            return [program, "run", snippet.path]
        default:
            return [program, "--disable-warning=ExperimentalWarning", snippet.path]
        }
    }

    func environment(_ setup: ScratchSetup) -> [String: String] {
        var environment = setup.environment
        environment["WARREN_SCRATCH_RESULT"] = result.path
        if setup.language == .php {
            environment["WARREN_SCRATCH_CODE"] = snippet.path
            environment["WARREN_SCRATCH_BOOT"] = setup.boot.rawValue
            environment["WARREN_SCRATCH_CAPTURES"] = "1"
            if FileManager.default.fileExists(atPath: fallback.path) {
                environment["WARREN_SCRATCH_FALLBACK"] = fallback.path
            }
        } else {
            environment["WARREN_SCRATCH_FILE"] = snippet.lastPathComponent
        }
        return environment
    }

    struct Report: Decodable {
        let hasValue: Bool
        let value: String?
        let error: ScratchError?
        let durationMs: Double
        let memoryBytes: Int64?
        let lines: [ScratchLineValue]?
        let structured: ScratchValueNode?
        let queries: [ScratchQuery]?
        let logs: [ScratchLog]?
        let html: String?
    }

    func readReport() -> Report? {
        guard let data = try? Data(contentsOf: result) else { return nil }
        return try? JSONDecoder().decode(Report.self, from: data)
    }

    /// Rewrites Warren's file names in output into "snippet", and PHP's eval wording into a plain location. Drops the
    /// runtime's own internal stack frames (nil).
    var cleaner: @Sendable (String) -> String? {
        let snippetPath = snippet.path
        let preludeImport = "import \"\(support.path)\"; "
        let snippetURL = snippet.absoluteString
        let name = snippetDisplayName
        let file = snippet.lastPathComponent
        return { line in
            if line.contains("node:internal/") || line.hasPrefix("Node.js v") || line
                .contains("triggerUncaughtException(")
            {
                return nil
            }
            var text = line.replacingOccurrences(of: preludeImport, with: "")
                .replacingOccurrences(of: snippetURL, with: name)
                .replacingOccurrences(of: snippetPath, with: name)
                .replacingOccurrences(of: file, with: name)
            text = text.replacing(/\S*runner\.php\(\d+\) : eval\(\)'d code/, with: "snippet")
            return text
        }
    }

    func remove() {
        for file in [snippet, fallback, result] {
            try? FileManager.default.removeItem(at: file)
        }
        if let siteFolder {
            let left = (try? FileManager.default.contentsOfDirectory(atPath: siteFolder.path)) ?? []
            if left.allSatisfy({ $0 == ".gitignore" }) {
                try? FileManager.default.removeItem(at: siteFolder)
            }
        }
    }
}

/// Collects output lines from the reading thread, up to a limit, and passes each on.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []
    private var dropped = 0
    private let limit: Int
    private let clean: @Sendable (String) -> String?
    private let onLine: @Sendable (String) -> Void

    init(limit: Int, clean: @escaping @Sendable (String) -> String?, onLine: @escaping @Sendable (String) -> Void) {
        self.limit = limit
        self.clean = clean
        self.onLine = onLine
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return dropped > 0 ? collected + ["… \(dropped) more lines not shown"] : collected
    }

    var add: @Sendable (String) -> Void {
        { [self] line in
            guard let text = clean(line) else { return }
            lock.lock()
            let keep = collected.count < limit
            if keep {
                collected.append(text)
            } else {
                dropped += 1
            }
            lock.unlock()
            if keep {
                onLine(text)
            }
        }
    }
}
