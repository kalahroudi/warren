// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A service a project appears to want, and the evidence for it.
public struct ServiceNeed: Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    /// What in the project suggested it, for example `DB_CONNECTION=pgsql`.
    public let evidence: String
}

/// Reads an env file for signs that a project wants a database, cache, mail catcher, object store or search server.
enum ServiceHints {
    private struct Rule: Sendable {
        let id: String
        let name: String
        let evidence: @Sendable (EnvFile, _ drivers: [String: String]) -> String?
    }

    /// `drivers` maps connection names the project defines itself to their drivers (see `connectionDrivers`).
    private static func connection(_ env: EnvFile, _ drivers: [String: String], _ values: Set<String>) -> String? {
        for key in ["DB_CONNECTION", "DATABASE_CONNECTION"] {
            guard let value = env[key] else { continue }
            if values.contains(value.lowercased()) {
                return "\(key)=\(value)"
            }
            // A name of the project's own, such as `central` in a multi-tenant app, set to a known driver.
            if let driver = drivers[value], values.contains(driver.lowercased()) {
                return "\(key)=\(value), a \(driver) connection in config/database.php"
            }
        }
        return nil
    }

    private static func url(_ env: EnvFile, schemes: [String]) -> String? {
        for key in env.keys where key.hasSuffix("DATABASE_URL") || key == "DB_URL" || key == "DATABASE_DSN" {
            let value = env[key] ?? ""
            if schemes.contains(where: { value.lowercased().hasPrefix($0 + "://") }) {
                return "\(key) is a \(value.prefix { $0 != ":" }) URL"
            }
        }
        return nil
    }

    private static let redisSettings = [
        "CACHE_DRIVER", "CACHE_STORE", "QUEUE_CONNECTION", "SESSION_DRIVER", "BROADCAST_DRIVER",
    ]
    private static let localHosts: Set = ["mailpit", "mailhog", "localhost", "127.0.0.1"]

    /// The value's host is this Mac, or a container host name a Docker setup uses for the same service.
    private static func isLocal(_ value: String, also names: [String]) -> Bool {
        var rest = Substring(value)
        if let scheme = rest.range(of: "://") {
            rest = rest[scheme.upperBound...]
        }
        let authority = rest.prefix { $0 != "/" && $0 != "?" }
        let host = (authority.split(separator: "@").last ?? "").prefix { $0 != ":" }
        return (["localhost", "127.0.0.1"] + names).contains(String(host))
    }

    private static func local(_ env: EnvFile, _ key: String, also names: [String]) -> String? {
        guard let value = env[key]?.lowercased(), isLocal(value, also: names) else { return nil }
        return "\(key)=\(value)"
    }

    private static func scout(_ env: EnvFile, _ driver: String) -> String? {
        env["SCOUT_DRIVER"]?.lowercased() == driver ? "SCOUT_DRIVER=\(driver)" : nil
    }

    private static let rules: [Rule] = [
        Rule(id: "postgres", name: "PostgreSQL") {
            connection($0, $1, ["pgsql", "postgres", "postgresql"]) ?? url($0, schemes: ["postgres", "postgresql"])
        },
        Rule(id: "mysql", name: "MySQL") {
            connection($0, $1, ["mysql", "mariadb"]) ?? url($0, schemes: ["mysql"])
        },
        Rule(id: "redis", name: "Redis") { env, _ in
            // Many examples list REDIS_HOST without using Redis, so only a driver set to Redis, or a URL, counts.
            if let url = env["REDIS_URL"], url.lowercased().hasPrefix("redis") {
                return "REDIS_URL is set"
            }
            return redisSettings.first { env[$0]?.lowercased() == "redis" }.map { "\($0)=redis" }
        },
        Rule(id: "mailpit", name: "Mailpit") { env, _ in
            guard env["MAIL_MAILER"]?.lowercased() == "smtp" || env["MAIL_MAILER"] == nil,
                  let host = env["MAIL_HOST"]?.lowercased(), localHosts.contains(host) else { return nil }
            return "MAIL_HOST=\(host)"
        },
        Rule(id: "s3", name: "S3 storage") { env, _ in
            if let key = env.keys.sorted().first(where: { $0.hasPrefix("MINIO_") }) {
                return "\(key) is set"
            }
            for key in ["AWS_ENDPOINT", "AWS_URL"] {
                if let value = env[key]?.lowercased(), isLocal(value, also: ["minio"]) {
                    return "\(key)=\(value)"
                }
            }
            // The s3 disk with no key of the user's own: an example file, or a project not yet pointed anywhere.
            let key = env["AWS_ACCESS_KEY_ID"] ?? ""
            if env["FILESYSTEM_DISK"]?.lowercased() == "s3",
               key.isEmpty || EnvFile.isPlaceholder(key)
               || ServiceRecipe.wellKnownDefaults["AWS_ACCESS_KEY_ID"]?.contains(key.lowercased()) == true
            {
                return "FILESYSTEM_DISK=s3"
            }
            return nil
        },
        Rule(id: "meilisearch", name: "Meilisearch") { env, _ in
            scout(env, "meilisearch") ?? local(env, "MEILISEARCH_HOST", also: ["meilisearch"])
        },
        Rule(id: "typesense", name: "Typesense") { env, _ in
            scout(env, "typesense") ?? local(env, "TYPESENSE_HOST", also: ["typesense"])
        },
        Rule(id: "mongodb", name: "MongoDB") { env, drivers in
            if let found = connection(env, drivers, ["mongodb"]) {
                return found
            }
            for key in ["MONGODB_URI", "MONGODB_URL", "MONGO_URL", "DB_URI", "DB_DSN"] {
                if let value = env[key]?.lowercased(), value.hasPrefix("mongodb://"),
                   isLocal(value, also: ["mongodb"])
                {
                    return "\(key) is a local MongoDB URL"
                }
            }
            return url(env, schemes: ["mongodb"])
        },
    ]

    /// `connections` maps the project's own connection names to their drivers, from `connectionDrivers(in:)`.
    static func needs(in env: EnvFile, file: String, connections: [String: String] = [:]) -> [ServiceNeed] {
        rules.compactMap { rule in
            rule.evidence(env, connections).map {
                ServiceNeed(id: rule.id, name: rule.name, evidence: "\(file): \($0)")
            }
        }
    }

    /// The drivers of the connections in a Laravel project's `config/database.php`, by name: `'central' => [
    /// 'driver' => 'mysql', ...]` gives `central: mysql`. Read as text, never run. Empty when there is no such file.
    static func connectionDrivers(in directory: URL) -> [String: String] {
        let file = directory.appendingPathComponent("config/database.php")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        return connectionDrivers(php: text)
    }

    static func connectionDrivers(php text: String) -> [String: String] {
        // A name, an opening bracket, then anything up to its `driver` entry with at most one nested pair of
        // brackets in between, so a driver inside another connection's block is never taken for this one.
        let pattern = #"['"]([A-Za-z0-9_.-]+)['"]\s*=>\s*\[(?:[^\[\]]|\[[^\[\]]*\])*?['"]driver['"]\s*=>\s*['"]([A-Za-z0-9_]+)['"]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let range = NSRange(text.startIndex..., in: text)
        var result: [String: String] = [:]
        for match in regex.matches(in: text, range: range) {
            guard let name = Range(match.range(at: 1), in: text), let driver = Range(match.range(at: 2), in: text)
            else { continue }
            result[String(text[name])] = result[String(text[name])] ?? String(text[driver])
        }
        return result
    }
}
