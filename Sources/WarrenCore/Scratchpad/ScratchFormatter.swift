// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The formatter a snippet is formatted with.
public enum FormatterTool: Equatable, Sendable {
    /// Prettier: the site's own (`node_modules/.bin/prettier`) when `project` is true, else Warren's copy.
    case prettier(project: Bool)
    /// Laravel Pint: the site's own (`vendor/bin/pint`) when `project` is true, else Warren's copy.
    case pint(project: Bool)
    /// The site's own PHP-CS-Fixer (`vendor/bin/php-cs-fixer`).
    case phpCsFixer

    /// True for the site's own formatter, which is the site's code.
    public var isProjects: Bool {
        switch self {
        case let .prettier(project), let .pint(project): project
        case .phpCsFixer: true
        }
    }

    public var name: String {
        switch self {
        case let .prettier(project): project ? "the project's Prettier" : "Prettier"
        case let .pint(project): project ? "the project's Pint" : "Pint"
        case .phpCsFixer: "the project's PHP-CS-Fixer"
        }
    }
}

public enum FormatError: Error, Equatable, LocalizedError, Sendable {
    case needsRuntime(RuntimeKind)
    case installFailed(String, String)
    case failed(String, String)

    public var errorDescription: String? {
        switch self {
        case let .needsRuntime(kind): "Formatting needs \(kind.displayName). Install it from Runtimes."
        case let .installFailed(tool, message): "Could not install \(tool): \(message)"
        case let .failed(tool, message): "\(tool) could not format the code: \(message)"
        }
    }
}

/// Formats snippets with the project's own formatter when it has one, else with a copy Warren installs once with its
/// own runtimes: Prettier for TypeScript and JavaScript, Pint for PHP. The code is formatted in a temporary file and
/// read back, so a formatter that fails leaves the editor's text untouched. See spec 047.
public struct ScratchFormatter: Sendable {
    public let paths: WarrenPaths
    private let executor: any CommandExecuting
    /// The exact versions Warren installs, changed by a reviewed edit. Each version gets its own folder, so a new pin
    /// installs fresh and the old folder can be deleted.
    static let prettierVersion = "3.10.1"
    static let pintVersion = "1.32.3"
    static let prettierPackage = "prettier@\(prettierVersion)"
    static let pintPackage = "laravel/pint:\(pintVersion)"

    public init(paths: WarrenPaths, executor: any CommandExecuting = ProcessGroupExecutor()) {
        self.paths = paths
        self.executor = executor
    }

    private var toolsDirectory: URL {
        paths.scratchpadWorkDirectory.appendingPathComponent("tools", isDirectory: true)
    }

    /// The project's formatter when a site has one installed, else Warren's.
    static func choose(_ language: ScratchLanguage, inSite: Bool, fileExists: (String) -> Bool) -> FormatterTool {
        if language == .php {
            if inSite, fileExists("vendor/bin/pint") {
                return .pint(project: true)
            }
            if inSite, fileExists("vendor/bin/php-cs-fixer") {
                return .phpCsFixer
            }
            return .pint(project: false)
        }
        return .prettier(project: inSite && fileExists("node_modules/.bin/prettier"))
    }

    public func tool(for setup: ScratchSetup) -> FormatterTool {
        Self.choose(setup.language, inSite: setup.context != .standalone) {
            FileManager.default.fileExists(atPath: setup.folder.appendingPathComponent($0).path)
        }
    }

    /// Returns the formatted code. Throws, leaving nothing changed, when the formatter is missing or rejects the code.
    public func format(
        _ code: String, setup: ScratchSetup, onProgress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        let tool = tool(for: setup)
        var environment = setup.environment
        let file = try temporaryFile(for: setup, tool: tool)
        defer { Self.remove(file) }
        let command: [String]
        if setup.language == .php {
            command = try await phpCommand(tool, setup: setup, file: file, onProgress: onProgress)
        } else {
            let node = try nodeExecutable(setup)
            environment["PATH"] = [node.deletingLastPathComponent().path, environment["PATH"]].compactMap(\.self)
                .joined(separator: ":")
            command = try await prettierCommand(tool, setup: setup, node: node, file: file, onProgress: onProgress)
        }
        let wrapped = Self.wrap(code, language: setup.language)
        try Data(wrapped.utf8).write(to: file)
        let (status, lines) = try await run(command, folder: setup.folder, environment: environment)
        guard status == 0, let formatted = try? String(contentsOf: file, encoding: .utf8) else {
            throw FormatError.failed(tool.name, Self.message(lines, file: file))
        }
        return Self.unwrap(formatted, original: code, language: setup.language)
    }

    // MARK: Wrapping

    /// PHP formatters need an opening tag. A snippet without one gets it for formatting only.
    static func wrap(_ code: String, language: ScratchLanguage) -> String {
        guard language == .php, !hasOpeningTag(code) else { return code }
        return "<?php\n\n" + code
    }

    static func unwrap(_ formatted: String, original: String, language: ScratchLanguage) -> String {
        guard language == .php, !hasOpeningTag(original) else { return formatted }
        var text = Substring(formatted)
        if text.lowercased().hasPrefix("<?php") {
            text = text.dropFirst(5)
        }
        return String(text.drop(while: \.isNewline))
    }

    private static func hasOpeningTag(_ code: String) -> Bool {
        code.drop(while: \.isWhitespace).lowercased().hasPrefix("<?php")
    }

    /// The formatter's complaint, without the temporary file's path.
    static func message(_ lines: [String], file: URL) -> String {
        let useful = lines
            .map {
                $0.replacingOccurrences(of: file.path, with: "snippet")
                    .replacingOccurrences(of: file.lastPathComponent, with: "snippet")
                    .trimmingCharacters(in: .whitespaces)
            }
            // Decoration: rules, a lone "!".
            .filter { !$0.isEmpty && $0 != "!" && !$0.hasPrefix("─") }
        return useful.suffix(6).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            .ifEmpty("it exited with an error")
    }

    // MARK: Commands

    private func temporaryFile(for setup: ScratchSetup, tool: FormatterTool) throws -> URL {
        let id = UUID().uuidString.prefix(8).lowercased()
        let name = "format-\(id).\(setup.language.fileExtension)"
        // The project's Prettier finds its config by walking up from the file, so the file goes in the site.
        if tool == .prettier(project: true) {
            let folder = setup.folder.appendingPathComponent(".warren-scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("*\n".utf8).write(to: folder.appendingPathComponent(".gitignore"))
            return folder.appendingPathComponent(name)
        }
        try FileManager.default.createDirectory(at: paths.scratchpadWorkDirectory, withIntermediateDirectories: true)
        return paths.scratchpadWorkDirectory.appendingPathComponent(name)
    }

    /// Removes the file, and the site's `.warren-scratch` folder when nothing else is in it.
    private static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent == ".warren-scratch" else { return }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if left.allSatisfy({ $0 == ".gitignore" }) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func phpCommand(
        _ tool: FormatterTool, setup: ScratchSetup, file: URL, onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> [String] {
        let php = setup.executable.path
        switch tool {
        case .pint(project: true):
            return [php, setup.folder.appendingPathComponent("vendor/bin/pint").path, file.path]
        case .phpCsFixer:
            return [php, setup.folder.appendingPathComponent("vendor/bin/php-cs-fixer").path, "fix", file.path,
                    "--using-cache=no"]
        default:
            let folder = toolsDirectory.appendingPathComponent("pint-\(Self.pintVersion)", isDirectory: true)
            let pint = folder.appendingPathComponent("vendor/bin/pint")
            if !FileManager.default.fileExists(atPath: pint.path) {
                guard let composer = PHPTool(paths: paths).composerBin?.appendingPathComponent("composer") else {
                    throw FormatError.installFailed("Pint", "Composer is not installed. Install PHP from Runtimes.")
                }
                onProgress("Installing Pint…")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let (status, lines) = try await run(
                    [composer.path, "require", Self.pintPackage, "--working-dir", folder.path, "--no-interaction",
                     "--no-progress"],
                    folder: folder, environment: setup.environment
                )
                guard status == 0 else { throw FormatError.installFailed("Pint", Self.message(lines, file: file)) }
            }
            return [php, pint.path, file.path]
        }
    }

    private func prettierCommand(
        _ tool: FormatterTool, setup: ScratchSetup, node: URL, file: URL,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> [String] {
        var environment = setup.environment
        environment["PATH"] = [node.deletingLastPathComponent().path, environment["PATH"]].compactMap(\.self)
            .joined(separator: ":")
        if tool == .prettier(project: true) {
            return [setup.folder.appendingPathComponent("node_modules/.bin/prettier").path, "--write", file.path]
        }
        let folder = toolsDirectory.appendingPathComponent("prettier-\(Self.prettierVersion)", isDirectory: true)
        let script = folder.appendingPathComponent("node_modules/prettier/bin/prettier.cjs")
        if !FileManager.default.fileExists(atPath: script.path) {
            onProgress("Installing Prettier…")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let npm = node.deletingLastPathComponent().appendingPathComponent("npm").path
            let (status, lines) = try await run(
                [npm, "install", "--prefix", folder.path, Self.prettierPackage, "--no-audit", "--no-fund",
                 "--loglevel=error"],
                folder: folder, environment: environment
            )
            guard status == 0 else { throw FormatError.installFailed("Prettier", Self.message(lines, file: file)) }
        }
        return [node.path, script.path, "--write", file.path]
    }

    /// Node for Prettier: the run's own Node, else the newest Warren has.
    private func nodeExecutable(_ setup: ScratchSetup) throws -> URL {
        if setup.runtime == .node {
            return setup.executable
        }
        let installed = (try? RuntimeManager(paths: paths).inventory()) ?? []
        guard let node = ScratchResolver.newest(installed.filter { $0.kind == .node }) else {
            throw FormatError.needsRuntime(.node)
        }
        return node.path.appendingPathComponent("bin/node")
    }

    private func run(_ command: [String], folder: URL, environment: [String: String]) async throws
        -> (Int32, [String])
    {
        let lines = LineList()
        let status = try await executor.run(command, directory: folder, environment: environment, onLine: lines.add)
        return (status, lines.all)
    }
}

private final class LineList: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] {
        lock.withLock { lines }
    }

    var add: @Sendable (String) -> Void {
        { [self] line in lock.withLock { lines.append(line) } }
    }
}

private extension String {
    func ifEmpty(_ replacement: String) -> String {
        isEmpty ? replacement : self
    }
}
