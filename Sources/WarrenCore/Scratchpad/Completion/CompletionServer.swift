// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The language servers the scratchpad asks for suggestions. See spec 049.
public enum CompletionServer: String, Sendable, CaseIterable {
    /// phpactor, for PHP.
    case phpactor
    /// TypeScript's own language server, for TypeScript and JavaScript.
    case typescript

    public static func `for`(_ language: ScratchLanguage) -> CompletionServer {
        language == .php ? .phpactor : .typescript
    }

    /// The exact versions Warren installs, changed by a reviewed edit. Each gets its own folder.
    static let phpactorVersion = "2026.11.22.0"
    static let phpactorSHA256 = "1ae84e18348754a94ad28b14d3ec341aded0d2c082be61e155bc33fc42690659"
    static let typescriptVersion = "7.0.2"

    static var phpactorURL: URL {
        // swiftlint:disable:next force_unwrapping
        URL(string: "https://github.com/phpactor/phpactor/releases/download/\(phpactorVersion)/phpactor.phar")!
    }

    public var displayName: String {
        switch self {
        case .phpactor: "PHP completion"
        case .typescript: "TypeScript completion"
        }
    }

    var folderName: String {
        switch self {
        case .phpactor: "phpactor-\(Self.phpactorVersion)"
        case .typescript: "typescript-\(Self.typescriptVersion)"
        }
    }
}

public enum CompletionSetupError: Error, Equatable, LocalizedError, Sendable {
    case needsRuntime(RuntimeKind)
    case installFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case let .needsRuntime(kind): "Suggestions need \(kind.displayName). Install it from Runtimes."
        case let .installFailed(tool, message): "Could not install \(tool): \(message)"
        }
    }
}

/// Installs the language servers once, into Warren's cache, and says how to start them.
public struct CompletionServerInstaller: Sendable {
    public let paths: WarrenPaths
    private let executor: any CommandExecuting

    public init(paths: WarrenPaths, executor: any CommandExecuting = ProcessGroupExecutor()) {
        self.paths = paths
        self.executor = executor
    }

    func folder(_ server: CompletionServer) -> URL {
        paths.scratchpadWorkDirectory.appendingPathComponent("tools/\(server.folderName)", isDirectory: true)
    }

    var phar: URL {
        folder(.phpactor).appendingPathComponent("phpactor.phar")
    }

    /// TypeScript's native binary, which `node_modules/.bin/tsc` would otherwise start through Node.
    var typescriptBinary: URL? {
        let base = folder(.typescript).appendingPathComponent("node_modules/@typescript", isDirectory: true)
        return ["arm64", "x64"].map { base.appendingPathComponent("typescript-darwin-\($0)/lib/tsc") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func isInstalled(_ server: CompletionServer) -> Bool {
        switch server {
        case .phpactor: FileManager.default.fileExists(atPath: phar.path)
        case .typescript: typescriptBinary != nil
        }
    }

    /// Installs the server when it is missing: phpactor's phar, checked against its pinned SHA-256, or TypeScript
    /// with Warren's npm.
    public func install(_ server: CompletionServer) async throws {
        guard !isInstalled(server) else { return }
        let target = folder(server)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        switch server {
        case .phpactor:
            let download: URL
            do {
                download = try await ToolInstaller(paths: paths).download(CompletionServer.phpactorURL)
            } catch {
                throw CompletionSetupError.installFailed("phpactor", error.localizedDescription)
            }
            defer { try? FileManager.default.removeItem(at: download) }
            let actual = try ToolInstaller.sha256Hex(of: download)
            guard actual == CompletionServer.phpactorSHA256 else {
                throw CompletionSetupError.installFailed("phpactor", "checksum mismatch (got \(actual.prefix(16))…)")
            }
            try? FileManager.default.removeItem(at: phar)
            try FileManager.default.moveItem(at: download, to: phar)
        case .typescript:
            let node = try newest(.node).appendingPathComponent("bin/node")
            let npm = node.deletingLastPathComponent().appendingPathComponent("npm")
            var environment = SiteProcesses.baseEnvironment
            environment["PATH"] = [node.deletingLastPathComponent().path, environment["PATH"]].compactMap(\.self)
                .joined(separator: ":")
            environment["npm_config_cache"] = paths.packagesCacheDirectory.appendingPathComponent("npm").path
            let lines = Lines()
            let status = try await executor.run(
                [npm.path, "install", "--prefix", target.path, "typescript@\(CompletionServer.typescriptVersion)",
                 "--no-audit", "--no-fund", "--loglevel=error"],
                directory: target, environment: environment, onLine: lines.add
            )
            guard status == 0, typescriptBinary != nil else {
                throw CompletionSetupError.installFailed(
                    "TypeScript", lines.all.suffix(4).joined(separator: "\n").ifEmpty("npm exited with an error")
                )
            }
        }
    }

    /// The newest installed runtime of a kind.
    func newest(_ kind: RuntimeKind) throws -> URL {
        let installed = (try? RuntimeManager(paths: paths).inventory()) ?? []
        guard let runtime = ScratchResolver.newest(installed.filter { $0.kind == kind }) else {
            throw CompletionSetupError.needsRuntime(kind)
        }
        return runtime.path
    }
}

// MARK: phpactor's configuration

/// What phpactor is told, written by Warren into a folder of its own so nothing in the project configures it and
/// nothing is written into the project.
struct PhpactorWorkspace: Equatable {
    /// The project folder phpactor analyses.
    let root: URL
    /// `cache/scratchpad/completion/phpactor/<key>/`: `config/phpactor/phpactor.json`, `cache/`, `autoload.php`.
    let home: URL
    /// The Laravel stubs file, when there is one.
    let stubs: URL?
    /// A folder of alias classes (`class DB extends \Illuminate\Support\Facades\DB {}`), indexed as stubs.
    var aliases: URL?

    var configHome: URL {
        home.appendingPathComponent("config", isDirectory: true)
    }

    var cacheHome: URL {
        home.appendingPathComponent("cache", isDirectory: true)
    }

    var loader: URL {
        home.appendingPathComponent("autoload.php")
    }

    var environment: [String: String] {
        ["XDG_CONFIG_HOME": configHome.path, "XDG_CACHE_HOME": cacheHome.path]
    }

    /// phpactor's settings. Additive stubs are read relative to the project root, so the path is made relative.
    func config() -> [String: Any] {
        var config: [String: Any] = [
            "language_server_configuration.auto_config": false,
            "language_server.diagnostics_on_open": false,
            "language_server.diagnostics_on_update": false,
            "language_server.diagnostics_on_save": false,
            "language_server_phpstan.enabled": false,
            "language_server_psalm.enabled": false,
            "php_code_sniffer.enabled": false,
            // No file watcher polling the project while the window is open; the index refreshes when the server
            // restarts.
            "indexer.enabled_watchers": [String](),
            "composer.enable": true,
            "composer.autoloader_path": loader.path,
            "indexer.exclude_patterns": ["/vendor/**/Tests/**/*", "/vendor/**/tests/**/*", "/node_modules/**/*",
                                         "/.warren-scratch/**/*", "/storage/**/*"],
        ]
        if let stubs {
            config["worse_reflection.additive_stubs"] = [Self.relativePath(from: root, to: stubs)]
        }
        if let aliases {
            config["indexer.stub_paths"] = [aliases.path]
        }
        return config
    }

    func write(composer: ComposerAutoload) throws {
        let folder = configHome.appendingPathComponent("phpactor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheHome, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: config(), options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("phpactor.json"), options: .atomic)
        try Data(composer.loaderSource().utf8).write(to: loader, options: .atomic)
    }

    static func relativePath(from base: URL, to target: URL) -> String {
        let from = base.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let destination = target.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let common = zip(from, destination).prefix { $0 == $1 }.count
        let ups = Array(repeating: "..", count: from.count - common)
        return (ups + destination.dropFirst(common)).joined(separator: "/")
    }
}

/// Laravel's global aliases (`DB`, `Cache`, `Str`, …) for suggestions in snippets that use them without `use`. Real
/// classes for them exist only at run time (`class_alias`), so they are written as small stub classes.
enum LaravelAliases {
    /// Laravel's default aliases, from `Facade::defaultAliases()`.
    static let defaults: [(alias: String, target: String)] = {
        let facades = ["App", "Artisan", "Auth", "Blade", "Broadcast", "Bus", "Cache", "Concurrency", "Config",
                       "Context", "Cookie", "Crypt", "Date", "DB", "Event", "File", "Gate", "Hash", "Http", "Lang",
                       "Log", "Mail", "Notification", "Password", "Process", "Queue", "RateLimiter", "Redirect",
                       "Request", "Response", "Route", "Schedule", "Schema", "Session", "Storage", "URL", "Validator",
                       "View", "Vite"]
        return facades.map { ($0, "Illuminate\\Support\\Facades\\\($0)") } + [
            ("Arr", "Illuminate\\Support\\Arr"), ("Str", "Illuminate\\Support\\Str"),
            ("Number", "Illuminate\\Support\\Number"), ("Js", "Illuminate\\Support\\Js"),
            ("Uri", "Illuminate\\Support\\Uri"), ("Eloquent", "Illuminate\\Database\\Eloquent\\Model"),
        ]
    }()

    /// The defaults whose class the project's Laravel has, or none when it has no Laravel.
    static func defaults(in project: URL) -> [(alias: String, target: String)] {
        let source = project.appendingPathComponent("vendor/laravel/framework/src", isDirectory: true)
        return defaults.filter {
            FileManager.default.fileExists(
                atPath: source.appendingPathComponent($0.target.replacingOccurrences(of: "\\", with: "/") + ".php").path
            )
        }
    }

    static func source(_ aliases: [(alias: String, target: String)]) -> String {
        (["<?php", "// Written by Warren: Laravel's global aliases, for scratchpad suggestions. Safe to delete."]
            + aliases.map { "class \($0.alias) extends \\\($0.target) {}" }).joined(separator: "\n") + "\n"
    }
}

/// The class locations a Composer project declares, read from `composer.json` and `vendor/composer/installed.json`
/// as data, so phpactor can find classes without running the project's `vendor/autoload.php` (which runs package
/// code through Composer's `files` entries).
struct ComposerAutoload: Equatable {
    var psr4: [(prefix: String, paths: [String])] = []
    var psr0: [(prefix: String, paths: [String])] = []

    static func == (lhs: ComposerAutoload, rhs: ComposerAutoload) -> Bool {
        lhs.psr4.map(\.prefix) == rhs.psr4.map(\.prefix) && lhs.psr4.map(\.paths) == rhs.psr4.map(\.paths)
            && lhs.psr0.map(\.prefix) == rhs.psr0.map(\.prefix) && lhs.psr0.map(\.paths) == rhs.psr0.map(\.paths)
    }

    /// Reads the project's declarations. A folder without `composer.json` gives an empty loader.
    static func read(project root: URL) -> ComposerAutoload {
        var result = ComposerAutoload()
        if let data = try? Data(contentsOf: root.appendingPathComponent("composer.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            for key in ["autoload", "autoload-dev"] {
                result.add(json[key] as? [String: Any], base: root)
            }
        }
        let composerFolder = root.appendingPathComponent("vendor/composer", isDirectory: true)
        guard let data = try? Data(contentsOf: composerFolder.appendingPathComponent("installed.json")),
              let json = try? JSONSerialization.jsonObject(with: data) else { return result }
        // Composer 2 writes {"packages": [...]}, Composer 1 a bare list.
        let packages = ((json as? [String: Any])?["packages"] as? [[String: Any]]) ?? (json as? [[String: Any]]) ?? []
        for package in packages {
            let installPath = (package["install-path"] as? String).map {
                composerFolder.appendingPathComponent($0, isDirectory: true)
            } ?? (package["name"] as? String).map {
                root.appendingPathComponent("vendor/\($0)", isDirectory: true)
            }
            guard let installPath else { continue }
            result.add(package["autoload"] as? [String: Any], base: installPath)
        }
        return result
    }

    private mutating func add(_ autoload: [String: Any]?, base: URL) {
        guard let autoload else { return }
        func entries(_ key: String) -> [(String, [String])] {
            guard let map = autoload[key] as? [String: Any] else { return [] }
            return map.keys.sorted().map { prefix in
                let raw: [String] = (map[prefix] as? [String]) ?? [(map[prefix] as? String) ?? ""]
                return (prefix, raw.map { base.appendingPathComponent($0).standardizedFileURL.path })
            }
        }
        psr4 += entries("psr-4").map { (prefix: $0.0, paths: $0.1) }
        psr0 += entries("psr-0").map { (prefix: $0.0, paths: $0.1) }
    }

    /// A PHP file that builds and returns a Composer class loader holding only these paths.
    func loaderSource() -> String {
        var lines = [
            "<?php",
            "// Written by Warren for scratchpad suggestions: the project's class locations, read from its",
            "// composer.json and vendor/composer/installed.json. Nothing from the project is loaded.",
            "$loader = new \\Composer\\Autoload\\ClassLoader();",
        ]
        for entry in psr4 {
            lines
                .append(
                    "$loader->setPsr4(\(Self.quote(entry.prefix)), [\(entry.paths.map(Self.quote).joined(separator: ", "))]);"
                )
        }
        for entry in psr0 {
            lines
                .append(
                    "$loader->set(\(Self.quote(entry.prefix)), [\(entry.paths.map(Self.quote).joined(separator: ", "))]);"
                )
        }
        lines.append("return $loader;")
        return lines.joined(separator: "\n") + "\n"
    }

    /// A single-quoted PHP string: only `\` and `'` are special in it.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] {
        lock.withLock { lines }
    }

    var add: @Sendable (String) -> Void {
        { [self] line in lock.withLock { lines.append(line) } }
    }
}

extension String {
    func ifEmpty(_ replacement: String) -> String {
        isEmpty ? replacement : self
    }
}
