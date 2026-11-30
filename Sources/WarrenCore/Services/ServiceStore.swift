// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A service instance Warren installed: which version, and the ports it keeps.
public struct InstalledService: Codable, Equatable, Sendable {
    public let id: String
    public let kind: ServiceKind
    public var version: String
    public var port: Int
    /// The web interface's port, for services that have one.
    public var webPort: Int?
    /// Databases (or S3 buckets) created for sites: site id to name.
    public var databases: [String: String] = [:]
    /// The generated key for services that need one: S3 storage's secret key, the search servers' API key. Only
    /// reachable from this Mac, like the databases' passwordless users.
    public var secret: String?

    public init(id: String, kind: ServiceKind, version: String, port: Int, webPort: Int? = nil) {
        self.id = id
        self.kind = kind
        self.version = version
        self.port = port
        self.webPort = webPort
    }

    public var line: String {
        ServiceCatalog.release(instanceID: id)?.line ?? version
    }

    public var label: String {
        kind.sideBySide ? "\(kind.displayName) \(line)" : kind.displayName
    }
}

/// Where services keep their programs, data and settings.
public extension WarrenPaths {
    var servicesFile: URL {
        configDirectory.appendingPathComponent("services.json")
    }

    /// The program for one version. Disposable: it is downloaded again when missing.
    func serviceProgram(_ kind: ServiceKind, version: String) -> URL {
        binDirectory.appendingPathComponent("services/\(kind.rawValue)/\(version)", isDirectory: true)
    }

    /// Everything an instance keeps: its data folder and generated settings.
    func serviceHome(_ id: String) -> URL {
        dataDirectory.appendingPathComponent("services/\(id)", isDirectory: true)
    }

    func serviceData(_ id: String) -> URL {
        serviceHome(id).appendingPathComponent("data", isDirectory: true)
    }
}

/// `config/services.json`: the installed instances.
public struct ServiceStore: Sendable {
    private struct Contents: Codable {
        var version = 1
        var services: [InstalledService] = []
    }

    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    public func list() -> [InstalledService] {
        load().services.sorted { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }
    }

    public func get(_ id: String) -> InstalledService? {
        load().services.first { $0.id == id }
    }

    public func save(_ service: InstalledService) throws {
        var contents = load()
        contents.services.removeAll { $0.id == service.id }
        contents.services.append(service)
        try write(contents)
    }

    public func remove(_ id: String) throws {
        var contents = load()
        contents.services.removeAll { $0.id == id }
        try write(contents)
    }

    /// The first free port from the choices that no other instance keeps.
    public func freePort(_ choices: [Int], except id: String, isFree: (Int) -> Bool) -> Int? {
        let kept = Set(load().services.filter { $0.id != id }.flatMap { [$0.port] + ($0.webPort.map { [$0] } ?? []) })
        return choices.first { !kept.contains($0) && isFree($0) }
    }

    private func load() -> Contents {
        guard let data = try? Data(contentsOf: paths.servicesFile),
              let contents = try? JSONDecoder().decode(Contents.self, from: data) else { return Contents() }
        return contents
    }

    private func write(_ contents: Contents) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(contents).write(to: paths.servicesFile, options: .atomic)
    }
}
