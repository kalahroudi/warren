// SPDX-License-Identifier: Apache-2.0

import Foundation

public extension WarrenPaths {
    /// Which sites are shared and how. Never holds a secret.
    var sharesFile: URL {
        configDirectory.appendingPathComponent("shares.json")
    }

    /// The connected Cloudflare account and Warren's tunnel in it. The API token is in the Keychain, not here.
    var cloudflareFile: URL {
        configDirectory.appendingPathComponent("cloudflare.json")
    }

    func shareLog(_ siteID: String) -> URL {
        logsDirectory.appendingPathComponent("share-\(siteID).log")
    }

    var tunnelLog: URL {
        logsDirectory.appendingPathComponent("tunnel.log")
    }
}

public enum ShareStoreError: Error, Equatable, LocalizedError, Sendable {
    case noneFree

    public var errorDescription: String? {
        switch self {
        case .noneFree:
            "no free port between \(ShareStore.portRange.lowerBound) and \(ShareStore.portRange.upperBound) to share on"
        }
    }
}

/// Reads and writes `config/shares.json`: the shared sites, and the loopback port kept for each site that was ever
/// shared, so a site keeps its share port the way it keeps its own port (015).
public struct ShareStore: Sendable {
    /// Clear of the sites' own ports (4100 to 4999).
    public static let portRange = 5100 ... 5199

    public struct Contents: Codable, Equatable, Sendable {
        public var version = 1
        public var ports: [String: Int] = [:]
        public var shares: [String: ShareRecord] = [:]

        public init() {}
    }

    public let paths: WarrenPaths
    private let isFree: @Sendable (Int) -> Bool

    public init(paths: WarrenPaths, isFree: @escaping @Sendable (Int) -> Bool = SitePorts.systemIsFree) {
        self.paths = paths
        self.isFree = isFree
    }

    public func load() -> Contents {
        guard let data = try? Data(contentsOf: paths.sharesFile),
              let contents = try? JSONDecoder().decode(Contents.self, from: data) else { return Contents() }
        return contents
    }

    public func save(_ contents: Contents) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(contents).write(to: paths.sharesFile, options: .atomic)
    }

    public func record(for siteID: String) -> ShareRecord? {
        load().shares[siteID]
    }

    public func records() -> [ShareRecord] {
        load().shares.values.sorted { $0.siteID < $1.siteID }
    }

    /// Site id to share port, for the proxy.
    public func sharePorts() -> [String: Int] {
        load().shares.mapValues(\.port)
    }

    public func put(_ record: ShareRecord) throws {
        var contents = load()
        contents.shares[record.siteID] = record
        contents.ports[record.siteID] = record.port
        try save(contents)
    }

    public func remove(_ siteID: String) throws {
        var contents = load()
        guard contents.shares.removeValue(forKey: siteID) != nil else { return }
        try save(contents)
    }

    /// Forgets everything about a site, when it is removed from Warren.
    public func forget(_ siteID: String) {
        var contents = load()
        contents.shares[siteID] = nil
        contents.ports[siteID] = nil
        try? save(contents)
    }

    /// The share port for a site: the one in use, else the one kept for it if still free, else the first free one.
    public func port(for siteID: String) throws -> Int {
        var contents = load()
        if let current = contents.shares[siteID]?.port {
            return current
        }
        if let kept = contents.ports[siteID], isFree(kept) {
            return kept
        }
        let others = Set(contents.ports.filter { $0.key != siteID }.values)
        guard let port = Self.portRange.first(where: { !others.contains($0) && isFree($0) }) else {
            throw ShareStoreError.noneFree
        }
        contents.ports[siteID] = port
        try save(contents)
        return port
    }
}

/// The Cloudflare account Warren uses for domain shares, and the one tunnel it keeps there for this Mac.
public struct CloudflareAccount: Codable, Equatable, Sendable {
    public var accountID: String
    public var accountName: String
    public var tunnelID: String?
    public var tunnelName: String?

    public init(accountID: String, accountName: String, tunnelID: String? = nil, tunnelName: String? = nil) {
        self.accountID = accountID
        self.accountName = accountName
        self.tunnelID = tunnelID
        self.tunnelName = tunnelName
    }

    public static func load(_ paths: WarrenPaths) -> CloudflareAccount? {
        guard let data = try? Data(contentsOf: paths.cloudflareFile) else { return nil }
        return try? JSONDecoder().decode(CloudflareAccount.self, from: data)
    }

    public func save(_ paths: WarrenPaths) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: paths.cloudflareFile, options: .atomic)
    }

    public static func remove(_ paths: WarrenPaths) {
        try? FileManager.default.removeItem(at: paths.cloudflareFile)
    }
}
