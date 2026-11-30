// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A process that runs next to a site's server: a front-end dev server, a queue worker, the scheduler, a WebSocket
/// server, or anything the project names in `.warren.toml`. See spec 046.
public struct Companion: Equatable, Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case vite, queue, horizon, schedule, reverb, custom
    }

    /// The name, unique within the site: `vite`, `queue`, `schedule`, `reverb`, or the project's own.
    public let id: String
    public let kind: Kind
    /// The shell line, exactly as approved. `{port}` is replaced by the port Warren keeps for it.
    public let command: String
    public let title: String
    public let detail: String
    /// On unless the user switched it off. Detected processes whose need is unclear start off.
    public let enabledByDefault: Bool

    public var needsPort: Bool {
        command.contains("{port}")
    }
}

/// Finds a site's companion processes from its files: Laravel's usual ones, then `[processes]` in `.warren.toml`,
/// which adds its own and can switch a detected one off with an empty command.
public enum Companions {
    public static func detect(site: ResolvedSite, detection: FrameworkDetection? = nil) -> [Companion] {
        let directory = URL(fileURLWithPath: site.path, isDirectory: true)
        let detection = detection ?? FrameworkDetector.detect(site: site)
        let files = ProjectFiles(directory: directory)
        var found = detection.id == "laravel" ? laravel(files: files, directory: directory) : []
        let configured = (try? ProjectConfig.load(from: directory))?.processes ?? [:]
        for (name, command) in configured.sorted(by: { $0.key < $1.key }) {
            found.removeAll { $0.id == name }
            let line = command.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line != "off" else { continue }
            found.append(Companion(
                id: name, kind: .custom, command: line, title: name,
                detail: "From .warren.toml.", enabledByDefault: true
            ))
        }
        return found
    }

    // MARK: Laravel

    static func laravel(files: ProjectFiles, directory: URL) -> [Companion] {
        var found: [Companion] = []
        if files.hasNode("vite"), let dev = files.scripts["dev"] {
            // Listening on loopback by address keeps Vite independent of local DNS; the page still reaches it by
            // the site's name, which Laravel's plugin takes from APP_URL.
            let bind = dev.hasPrefix("vite") ? " --host 127.0.0.1" : ""
            found.append(Companion(
                id: "vite", kind: .vite, command: runScript("dev", in: directory, extra: bind),
                title: "Vite", detail: "Rebuilds CSS and JavaScript as you edit, over HTTPS on the site's name.",
                enabledByDefault: true
            ))
        }
        let env = environment(directory)
        let queue = env["QUEUE_CONNECTION"]?.lowercased() ?? "sync"
        if files.composerPackages.contains("laravel/horizon") {
            found.append(Companion(
                id: "queue", kind: .horizon, command: "php artisan horizon",
                title: "Horizon", detail: "Runs queued jobs on Redis, with its dashboard at /horizon.",
                enabledByDefault: queue == "redis"
            ))
        } else {
            found.append(Companion(
                id: "queue", kind: .queue, command: "php artisan queue:listen --tries=1",
                title: "Queue worker",
                detail: "Runs queued jobs, and picks up code changes for each job. QUEUE_CONNECTION is \(queue).",
                enabledByDefault: !["sync", "null"].contains(queue)
            ))
        }
        found.append(Companion(
            id: "schedule", kind: .schedule, command: "php artisan schedule:work",
            title: "Scheduler", detail: "Runs scheduled tasks every minute, as cron does in production.",
            enabledByDefault: hasSchedule(directory)
        ))
        if files.composerPackages.contains("laravel/reverb") {
            found.append(Companion(
                id: "reverb", kind: .reverb, command: "php artisan reverb:start --host=127.0.0.1 --port={port}",
                title: "Reverb", detail: "WebSockets for broadcasting, reached through the site's own address.",
                enabledByDefault: true
            ))
        }
        return found
    }

    /// The project's `.env` over its example, as the app would see it.
    static func environment(_ directory: URL) -> EnvFile {
        let example = EnvFile.exampleNames.lazy
            .map { directory.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
            .map { EnvFile(contentsOf: $0) } ?? EnvFile("")
        let current = directory.appendingPathComponent(".env")
        guard FileManager.default.fileExists(atPath: current.path) else { return example }
        return example.overlaid(by: EnvFile(contentsOf: current))
    }

    /// Whether the app defines scheduled tasks, in the places Laravel 10 to 12 put them.
    static func hasSchedule(_ directory: URL) -> Bool {
        let checks = [
            ("routes/console.php", "Schedule::"),
            ("bootstrap/app.php", "withSchedule("),
            ("app/Console/Kernel.php", "$schedule->"),
        ]
        return checks.contains { file, marker in
            ((try? String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)) ?? "").contains(marker)
        }
    }

    /// `npm run dev`, or the same with the package manager the lockfile names.
    static func runScript(_ script: String, in directory: URL, extra: String = "") -> String {
        func has(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path)
        }
        if has("bun.lock") || has("bun.lockb") {
            return "bun run \(script)\(extra)"
        }
        if has("pnpm-lock.yaml") {
            return "pnpm run \(script)\(extra)"
        }
        if has("yarn.lock") {
            return "yarn \(script)\(extra)"
        }
        return "npm run \(script)" + (extra.isEmpty ? "" : " --\(extra)")
    }
}

/// Which companions the user switched on or off, per site: `state/companions.json`.
public struct CompanionSettings: Sendable {
    private struct Contents: Codable {
        var version = 1
        var sites: [String: [String: Bool]] = [:]
    }

    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    private var file: URL {
        paths.root.appendingPathComponent("state/companions.json")
    }

    public func isEnabled(_ companion: Companion, site: String) -> Bool {
        load().sites[site]?[companion.id] ?? companion.enabledByDefault
    }

    public func set(_ enabled: Bool, companion: String, site: String) throws {
        var contents = load()
        contents.sites[site, default: [:]][companion] = enabled
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(contents).write(to: file, options: .atomic)
    }

    public func forget(site: String) {
        var contents = load()
        contents.sites[site] = nil
        try? JSONEncoder().encode(contents).write(to: file, options: .atomic)
    }

    private func load() -> Contents {
        guard let data = try? Data(contentsOf: file),
              let contents = try? JSONDecoder().decode(Contents.self, from: data) else { return Contents() }
        return contents
    }
}
