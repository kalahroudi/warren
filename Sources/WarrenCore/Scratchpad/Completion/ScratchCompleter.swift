// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Asks language servers for suggestions in scratchpad snippets. One server runs per language server and workspace
/// (a site's folder, or Warren's standalone folder), started on the first request and stopped when the context
/// changes, when idle, or with `stop()`. The snippet is sent as an unsaved document; nothing is written into the
/// project and nothing in it runs. See spec 049.
public actor ScratchCompleter {
    public let paths: WarrenPaths
    private let installer: CompletionServerInstaller
    private var sessions: [String: CompletionSession] = [:]
    private var installing: [CompletionServer: Task<Void, Error>] = [:]

    public init(paths: WarrenPaths) {
        self.paths = paths
        installer = CompletionServerInstaller(paths: paths)
    }

    /// The suggestions at `offset` (UTF-16) in `code`. `onStatus` hears about a first-time install and indexing.
    /// `waitForIndex` waits (up to `indexTimeout`) for the server to finish indexing the workspace, for one-off
    /// requests such as the CLI's; the window asks again as the user types instead.
    public func complete(
        _ code: String, at offset: Int, language: ScratchLanguage, context: ScratchContext,
        waitForIndex: Bool = false, indexTimeout: TimeInterval = 120,
        onStatus: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ScratchCompletionList {
        let server = CompletionServer.for(language)
        let session = try await session(server, language: language, context: context, onStatus: onStatus)
        if waitForIndex {
            await session.waitUntilIndexed(timeout: indexTimeout)
        }
        let document = CompletionDocument(code: code, language: language)
        let position = document.position(of: offset)
        let data = try await session.complete(document.text, line: position.line, character: position.character)
        let parsed = document.parse(data)
        return ScratchCompletionList(
            items: parsed.items, isIncomplete: parsed.isIncomplete,
            wordRange: CompletionDocument.wordRange(in: code, at: offset, language: language)
        )
    }

    /// Stops every server.
    public func stop() async {
        for session in sessions.values {
            await session.stop()
        }
        sessions = [:]
    }

    /// Stops the servers for a context, so the next request starts them with fresh settings (new Laravel stubs).
    public func restart(_ context: ScratchContext) async {
        for (key, session) in sessions where key.hasSuffix("|" + context.key) {
            await session.stop()
            sessions[key] = nil
        }
    }

    /// Stops servers that have not been asked anything for `idle` seconds, and servers for other contexts.
    public func stopIdle(after idle: TimeInterval, keeping context: ScratchContext? = nil) async {
        for (key, session) in sessions {
            let otherContext = context.map { !key.hasSuffix("|" + $0.key) } ?? false
            let idleTime = await session.idleTime
            if otherContext || idleTime > idle {
                await session.stop()
                sessions[key] = nil
            }
        }
    }

    /// Where Laravel suggestions for a site are kept.
    public nonisolated func stubsFile(for context: ScratchContext) -> URL {
        paths.scratchpadWorkDirectory.appendingPathComponent("completion/stubs/\(context.key).php")
    }

    /// The folder with a Laravel site's alias classes: the app's own, once read, else Laravel's defaults.
    public nonisolated func aliasesFolder(for context: ScratchContext) -> URL {
        paths.scratchpadWorkDirectory.appendingPathComponent("completion/aliases/\(context.key)", isDirectory: true)
    }

    // MARK: Sessions

    private func session(
        _ server: CompletionServer, language: ScratchLanguage, context: ScratchContext,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> CompletionSession {
        let key = "\(server.rawValue)|\(context.key)"
        if let existing = sessions[key], await existing.isRunning {
            return existing
        }
        try await install(server, onStatus: onStatus)
        let root = try workspace(for: context)
        let session = try await start(server, root: root, language: language, context: context, onStatus: onStatus)
        sessions[key] = session
        return session
    }

    /// Installs a server once, even when several requests arrive while it installs.
    private func install(_ server: CompletionServer, onStatus: @escaping @Sendable (String) -> Void) async throws {
        guard !installer.isInstalled(server) else { return }
        if let running = installing[server] {
            return try await running.value
        }
        onStatus("Installing \(server.displayName)…")
        let installer = installer
        let task = Task { try await installer.install(server) }
        installing[server] = task
        defer { installing[server] = nil }
        try await task.value
        onStatus("")
    }

    private func workspace(for context: ScratchContext) throws -> URL {
        if let id = context.siteID {
            let site = try SiteRegistry(paths: paths).show(id: id)
            return URL(fileURLWithPath: site.path, isDirectory: true)
        }
        let folder = paths.scratchpadWorkDirectory.appendingPathComponent("completion/standalone", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func start(
        _ server: CompletionServer, root: URL, language: ScratchLanguage, context: ScratchContext,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> CompletionSession {
        var environment = SiteProcesses.baseEnvironment
        let command: [String]
        switch server {
        case .phpactor:
            let php = try installer.newest(.php).appendingPathComponent("bin/php")
            var workspace = PhpactorWorkspace(
                root: root,
                home: paths.scratchpadWorkDirectory.appendingPathComponent(
                    "completion/phpactor/\(context.key)", isDirectory: true
                ),
                stubs: FileManager.default.fileExists(atPath: stubsFile(for: context).path) ? stubsFile(for: context)
                    : nil
            )
            let aliases = aliasesFolder(for: context)
            let aliasFile = aliases.appendingPathComponent("aliases.php")
            if !FileManager.default.fileExists(atPath: aliasFile.path) {
                let defaults = LaravelAliases.defaults(in: root)
                if !defaults.isEmpty {
                    try FileManager.default.createDirectory(at: aliases, withIntermediateDirectories: true)
                    try Data(LaravelAliases.source(defaults).utf8).write(to: aliasFile, options: .atomic)
                }
            }
            if FileManager.default.fileExists(atPath: aliasFile.path) {
                workspace.aliases = aliases
            }
            try workspace.write(composer: ComposerAutoload.read(project: root))
            environment.merge(workspace.environment) { _, new in new }
            environment["PATH"] = [php.deletingLastPathComponent().path, environment["PATH"]].compactMap(\.self)
                .joined(separator: ":")
            command = [php.path, "-d", "memory_limit=1G", "-d", "display_errors=stderr", installer.phar.path,
                       "language-server"]
        case .typescript:
            guard let binary = installer.typescriptBinary else {
                throw CompletionSetupError.installFailed("TypeScript", "the native binary is missing")
            }
            command = [binary.path, "--lsp", "--stdio"]
        }
        let name = language == .php ? "snippet.php" : language == .typescript ? "snippet.mts" : "snippet.mjs"
        let document = root.appendingPathComponent(".warren-scratch/\(name)")
        let session = CompletionSession(
            root: root, document: document, languageID: language.lspID, indexes: server == .phpactor
        )
        try await session.start(command: command, environment: environment, onStatus: onStatus)
        return session
    }
}

/// One running language server and the snippet document open in it.
actor CompletionSession {
    let root: URL
    let document: URL
    let languageID: String
    private var connection: LanguageServerConnection?
    private var version = 0
    private var lastText: String?
    private var lastUsed = Date()
    /// phpactor indexes the workspace after starting and says so with `window/showMessage`.
    private var indexed: Bool
    private var indexWaiters: [CheckedContinuation<Void, Never>] = []

    init(root: URL, document: URL, languageID: String, indexes: Bool) {
        self.root = root
        self.document = document
        self.languageID = languageID
        indexed = !indexes
    }

    /// Returns once the server has finished indexing, or after `timeout`.
    func waitUntilIndexed(timeout: TimeInterval) async {
        guard !indexed else { return }
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await self?.finishIndexing()
        }
        await withCheckedContinuation { indexWaiters.append($0) }
        timer.cancel()
    }

    private func finishIndexing() {
        indexed = true
        let waiters = indexWaiters
        indexWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// phpactor's messages: "561 PHP files", "500/561 (89%) …", "Done indexing (2.01s, …)".
    private func shown(_ message: String, onStatus: @Sendable (String) -> Void) {
        guard !indexed else { return }
        if message.hasPrefix("Done indexing") {
            onStatus("")
            finishIndexing()
        } else if let percent = message.split(separator: " ").last, percent.hasSuffix("%") {
            onStatus("Indexing PHP files… \(percent)")
        } else if message.hasSuffix("PHP files") {
            onStatus("Indexing \(message)…")
        }
    }

    var isRunning: Bool {
        connection?.isRunning ?? false
    }

    var idleTime: TimeInterval {
        Date().timeIntervalSince(lastUsed)
    }

    func start(
        command: [String], environment: [String: String], onStatus: @escaping @Sendable (String) -> Void
    ) async throws {
        let connection = try LanguageServerConnection(command: command, directory: root, environment: environment)
        connection.onShowMessage = { [weak self] message in
            Task { await self?.shown(message, onStatus: onStatus) }
        }
        self.connection = connection
        let rootURI = root.absoluteString
        let params: [String: Any] = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": rootURI,
            "rootPath": root.path,
            "workspaceFolders": [["uri": rootURI, "name": root.lastPathComponent]],
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "synchronization": ["didSave": false],
                    "completion": [
                        "completionItem": [
                            "snippetSupport": true, "labelDetailsSupport": true,
                            "documentationFormat": ["plaintext"], "insertReplaceSupport": false,
                        ],
                        "contextSupport": true,
                    ],
                ],
                "workspace": ["configuration": true, "workspaceFolders": true],
            ],
        ]
        do {
            _ = try await connection.request("initialize", params: JSON.encode(params), timeout: 20)
        } catch {
            connection.stop()
            throw error
        }
        connection.notify("initialized", params: Data("{}".utf8))
    }

    /// Sends the text (opening the document the first time) and asks for suggestions at a position.
    func complete(_ text: String, line: Int, character: Int) async throws -> Data {
        guard let connection, connection.isRunning else { throw LanguageServerError.exited("") }
        lastUsed = Date()
        let uri = document.absoluteString
        if lastText == nil {
            version = 1
            connection.notify("textDocument/didOpen", params: JSON.encode([
                "textDocument": ["uri": uri, "languageId": languageID, "version": version, "text": text],
            ]))
        } else if lastText != text {
            version += 1
            connection.notify("textDocument/didChange", params: JSON.encode([
                "textDocument": ["uri": uri, "version": version],
                "contentChanges": [["text": text]],
            ]))
        }
        lastText = text
        return try await connection.request("textDocument/completion", params: JSON.encode([
            "textDocument": ["uri": uri],
            "position": ["line": line, "character": character],
            "context": ["triggerKind": 1],
        ]), timeout: 8)
    }

    func stop() {
        finishIndexing()
        guard let connection else { return }
        self.connection = nil
        let quiet = connection
        Task {
            // Ask politely, then end it.
            _ = try? await quiet.request("shutdown", params: Data("null".utf8), timeout: 1)
            quiet.notify("exit", params: Data("null".utf8))
            quiet.stop()
        }
    }
}

extension ScratchLanguage {
    /// The language id LSP uses for documents.
    var lspID: String {
        switch self {
        case .php: "php"
        case .typescript: "typescript"
        case .javascript: "javascript"
        }
    }
}
