// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

let serviceUsage = """
usage: warren service <command>

  list [--json]                      installed services, their state and ports
  available [--json]                 versions that can be installed
  install <kind>[@line]              install and record a service (postgres, mysql, redis, mailpit, s3,
                                     meilisearch, typesense, mongodb)
  start|stop <id>                    start or stop one (ids: postgres-18, mysql-8.4, redis, mailpit, s3, ...)
  remove <id> [--delete-data]        stop and remove it; data is kept unless --delete-data
  logs <id> [-n N]                   the service's log
  connection <id> [--json]           host, port, user, URL and key
  db list <id>                       databases in a PostgreSQL or MySQL service, or buckets in S3 storage
  db create|drop <id> <name>         create a database or bucket (safe to repeat), or drop a database
"""

private struct ServiceOutput: Encodable {
    let id: String
    let kind: String
    let version: String
    let state: String
    let port: Int
    let webPort: Int?
    let url: String?
    let databases: [String: String]
}

private struct ReleaseOutput: Encodable {
    let kind: String
    let line: String
    let version: String
    let id: String
    let downloadMB: Int
    let source: String
}

private struct ConnectionOutput: Encodable {
    let host: String
    let port: Int
    let user: String?
    let url: String?
    let secret: String?
    let console: String?
}

func runService(_ arguments: [String], paths: WarrenPaths) async throws {
    let json = arguments.contains("--json")
    let rest = arguments.filter { !$0.hasPrefix("--") }
    let manager = ServiceManager(paths: paths)
    let progress: @Sendable (String) -> Void = { print("  \($0)") }
    switch (rest.first, rest.dropFirst().first) {
    case ("list", _), ("available", _):
        try printServices(rest[0], json: json, manager: manager)
    case let ("install", spec?):
        let parts = spec.split(separator: "@", maxSplits: 1).map(String.init)
        guard let kind = ServiceKind(rawValue: parts[0]) else { throw CLIError("unknown service '\(parts[0])'") }
        let service = try await manager.install(kind, line: parts.count > 1 ? parts[1] : nil, onProgress: progress)
        print("installed \(service.id) on port \(service.port). Start it with: warren service start \(service.id)")
    case let ("start", id?):
        try await manager.start(id, onProgress: progress)
        try print("\(id) is running on port \(manager.service(id).port)")
    case let ("stop", id?):
        try await manager.stop(id)
        print("stopped \(id)")
    case let ("remove", id?):
        let deleteData = arguments.contains("--delete-data")
        try await manager.remove(id, deleteData: deleteData)
        print(deleteData ? "removed \(id) and its data" :
            "removed \(id); its data is kept in \(paths.serviceHome(id).path)")
    case let ("logs", id?):
        let count = arguments.firstIndex(of: "-n")
            .flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 40
        let text = (try? String(contentsOf: manager.logs(of: id), encoding: .utf8)) ?? ""
        print(text.split(separator: "\n").suffix(count).joined(separator: "\n"))
    case let ("connection", id?):
        let recipe = try manager.recipe(manager.service(id))
        let connection = recipe.connection
        if json {
            printJSON(ConnectionOutput(host: connection.host, port: connection.port, user: connection.user,
                                       url: connection.url, secret: connection.secret, console: recipe.webConsole))
        } else {
            print(connection.url ?? "\(connection.host):\(connection.port)")
            if let user = connection.user, let secret = connection.secret {
                print("access key: \(user)\nsecret key: \(secret)")
            } else if let secret = connection.secret {
                print("key: \(secret)")
            }
            if let console = recipe.webConsole {
                print("console: \(console)")
            }
        }
    case ("db", _):
        try runDatabase(rest, manager: manager)
    default:
        throw CLIError(serviceUsage)
    }
}

private func printServices(_ command: String, json: Bool, manager: ServiceManager) throws {
    switch command {
    case "list":
        let services = manager.currentServices()
        if json {
            printJSON(services.map { service in
                ServiceOutput(
                    id: service.id, kind: manager.store.get(service.id)?.kind.rawValue ?? "",
                    version: service.version, state: service.runState.rawValue, port: service.port,
                    webPort: manager.store.get(service.id)?.webPort, url: service.webURL ?? service.url,
                    databases: service.databases
                )
            })
        } else if services.isEmpty {
            print("no services installed (see: warren service available)")
        } else {
            for service in services {
                print("\(service.id)  \(service.version)  \(service.runState.label)  127.0.0.1:\(service.port)"
                    + (service.webURL.map { "  \($0)" } ?? ""))
            }
        }
    case "available":
        let releases = ServiceCatalog.releases.map {
            ReleaseOutput(kind: $0.kind.rawValue, line: $0.line, version: $0.version, id: $0.instanceID,
                          downloadMB: $0.downloadMB, source: $0.source)
        }
        if json {
            printJSON(releases)
        } else {
            for release in releases {
                print(
                    "\(release.kind)@\(release.line)  \(release.version)  about \(release.downloadMB) MB  \(release.source)"
                )
            }
        }
    default:
        throw CLIError(serviceUsage)
    }
}

private func runDatabase(_ rest: [String], manager: ServiceManager) throws {
    switch (rest.first, rest.dropFirst().first) {
    case ("db", "list"):
        guard rest.count == 3 else { throw CLIError(serviceUsage) }
        try print(manager.databases(rest[2]).joined(separator: "\n"))
    case ("db", "create"):
        guard rest.count == 4 else { throw CLIError(serviceUsage) }
        try manager.createDatabase(rest[2], name: rest[3])
        let noun = manager.store.get(rest[2])?.kind == .s3 ? "bucket" : "database"
        print("\(noun) \(rest[3]) is ready on \(rest[2])")
    case ("db", "drop"):
        guard rest.count == 4 else { throw CLIError(serviceUsage) }
        try manager.dropDatabase(rest[2], name: rest[3])
        print("dropped \(rest[3]) on \(rest[2])")
    default:
        throw CLIError(serviceUsage)
    }
}
