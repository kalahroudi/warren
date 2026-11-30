// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The services Warren can install and run. The facts about each live in `ServiceCatalog`; the catalog as data
/// (spec 018) replaces this table without changing the code that uses it.
public enum ServiceKind: String, Codable, CaseIterable, Sendable {
    case postgres
    case mysql
    case redis
    case mailpit

    public var displayName: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .redis: "Redis"
        case .mailpit: "Mailpit"
        }
    }

    public var role: String {
        switch self {
        case .postgres, .mysql: "Database"
        case .redis: "Cache and queues"
        case .mailpit: "Mail catcher"
        }
    }

    /// Databases keep one instance per major version, side by side. The others have one instance.
    public var sideBySide: Bool {
        self == .postgres || self == .mysql
    }

    /// The usual port, used when it is free, and where to look for another one when it is not.
    public var portChoices: [Int] {
        switch self {
        case .postgres: [5432] + Array(5433 ... 5499)
        case .mysql: [3306] + Array(3307 ... 3399)
        case .redis: [6379] + Array(6380 ... 6399)
        case .mailpit: [1025] + Array(1026 ... 1099)
        }
    }

    /// A second port, for a web interface.
    public var webPortChoices: [Int]? {
        self == .mailpit ? [8025] + Array(8026 ... 8099) : nil
    }

    /// Seconds launchd waits after asking the server to stop. Databases get time to flush.
    public var stopTimeout: Int {
        sideBySide ? 30 : 5
    }
}

/// One installable version of a service: a pinned archive per architecture.
public struct ServiceRelease: Equatable, Sendable {
    public let kind: ServiceKind
    /// The full version, such as `18.7.0`.
    public let version: String
    /// The line instances are kept by, such as `18` or `8.4`.
    public let line: String
    public let assets: [CPUArchitecture: ToolAsset]
    /// The download size in megabytes, shown before installing.
    public let downloadMB: Int
    /// The oldest macOS the build runs on, when newer than Warren's own minimum.
    public var minimumMacOS: Int?
    /// Where the files come from, shown before installing.
    public let source: String

    /// The instance this version runs as: `postgres-18`, `mysql-8.4`, or just `redis`.
    public var instanceID: String {
        kind.sideBySide ? "\(kind.rawValue)-\(line)" : kind.rawValue
    }

    public var label: String {
        kind.sideBySide ? "\(kind.displayName) \(line)" : kind.displayName
    }

    public func asset(for architecture: CPUArchitecture) throws -> ToolAsset {
        guard let asset = assets[architecture]
        else { throw ToolInstallError.unsupportedArchitecture(architecture.rawValue) }
        return asset
    }
}

/// The pinned versions. Moving to a newer one is a reviewed change to this table, shipped in a normal update.
public enum ServiceCatalog {
    public static let releases: [ServiceRelease] = postgres + [mysql, redis, mailpit]

    /// The versions of a kind, newest first.
    public static func releases(of kind: ServiceKind) -> [ServiceRelease] {
        releases.filter { $0.kind == kind }.sorted {
            (SemanticVersion($0.version) ?? SemanticVersion(0)) > (SemanticVersion($1.version) ?? SemanticVersion(0))
        }
    }

    public static func release(kind: ServiceKind, line: String?) -> ServiceRelease? {
        let offered = releases(of: kind)
        guard let line, !line.isEmpty else { return offered.first }
        return offered.first { $0.line == line || $0.version == line || $0.version.hasPrefix(line + ".") }
    }

    public static func release(instanceID: String) -> ServiceRelease? {
        releases.first { $0.instanceID == instanceID }
    }

    // MARK: PostgreSQL

    /// Relocatable builds with the client tools (`psql`, `pg_isready`, `pg_dump`), from theseus-rs/postgresql-binaries.
    private static let postgres: [ServiceRelease] = [
        postgresRelease(
            "18.7.0",
            arm: "86456c0ed99d2466524eaa074db6580cf7d748b91042e252c83eaca9a9d216e7",
            intel: "9cd649259d6bf4af60a235e772c83853df215b63f4c1967c2eed7f9376aefb89"
        ),
        postgresRelease(
            "17.12.0",
            arm: "2f752033b208f9a6a12ef64a9ee23bf19149cff160841980db1e221bf7d24809",
            intel: "34ba0eca0f15776b4ab9a07b2decc6fb0b1910a57870ad7d7dacb7399b43c9bd"
        ),
        postgresRelease(
            "16.16.0",
            arm: "b7f002d554cd8a916d189e24b8f885d088b7909bb6d2de092f82c10274cb8251",
            intel: "6bcc3f98c76fdb4b52bf4e59781308ea996058941566579a0961b3a25626b6bb"
        ),
    ]

    private static func postgresRelease(_ version: String, arm: String, intel: String) -> ServiceRelease {
        func asset(_ triple: String, _ sum: String) -> ToolAsset {
            let file = "postgresql-\(version)-\(triple)"
            return ToolAsset(
                url: URL(
                    string: "https://github.com/theseus-rs/postgresql-binaries/releases/download/\(version)/\(file).tar.gz"
                )!,
                checksum: .sha256(sum), pathInArchive: file
            )
        }
        return ServiceRelease(
            kind: .postgres, version: version, line: String(version.prefix { $0 != "." }),
            assets: [.arm64: asset("aarch64-apple-darwin", arm), .intel: asset("x86_64-apple-darwin", intel)],
            downloadMB: 90, source: "github.com/theseus-rs/postgresql-binaries"
        )
    }

    // MARK: MySQL

    /// Oracle's MySQL Community Server archive, 8.4 LTS.
    private static let mysql: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            let file = "mysql-8.4.10-macos15-\(arch)"
            return ToolAsset(
                url: URL(string: "https://cdn.mysql.com/Downloads/MySQL-8.4/\(file).tar.gz")!,
                checksum: .sha256(sum), pathInArchive: file
            )
        }
        return ServiceRelease(
            kind: .mysql, version: "8.4.10", line: "8.4",
            assets: [
                .arm64: asset("arm64", "282618afd5cb662b94ac837f210b0ccb87ef156dd4c03eb88e094702a5c9ea1f"),
                .intel: asset("x86_64", "2e726a1d5b4313b2eadc93c2b97ec26111f310340e3faee371e1d92120e87171"),
            ],
            downloadMB: 170, minimumMacOS: 15, source: "dev.mysql.com"
        )
    }()

    // MARK: Redis

    /// Valkey, the BSD-licensed Redis, built for macOS by Warren's `services-build` workflow and published as a
    /// release of this repository. It speaks the Redis protocol, so Redis clients and settings work unchanged.
    private static let redis: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            ToolAsset(
                url: URL(
                    string: "https://github.com/kalahroudi/warren/releases/download/valkey-9.0.8/warren-valkey-9.0.8-macos-\(arch).tar.gz"
                )!,
                checksum: .sha256(sum)
            )
        }
        return ServiceRelease(
            kind: .redis, version: "9.0.8", line: "9.0",
            assets: [
                .arm64: asset("arm64", valkeyArm64),
                .intel: asset("x86_64", valkeyIntel),
            ],
            downloadMB: 2, source: "github.com/kalahroudi/warren (Valkey 9.0.8, built from source)"
        )
    }()

    /// From the `services-build` workflow's published release.
    static let valkeyArm64 = "71f8e2613d8aee4906a5fa0779bbdd060c5c689f267d9604ff69976f6bec23db"
    static let valkeyIntel = "dca6cb4a4be362ea7d290831e56ef0773ab8faee52e3829a9d6c5740a02ec764"

    // MARK: Mailpit

    private static let mailpit: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            ToolAsset(
                url: URL(
                    string: "https://github.com/axllent/mailpit/releases/download/v1.33.0/mailpit-darwin-\(arch).tar.gz"
                )!,
                checksum: .sha256(sum)
            )
        }
        return ServiceRelease(
            kind: .mailpit, version: "1.33.0", line: "1",
            assets: [
                .arm64: asset("arm64", "0c4abbf289c6d8ee3c11adc2f93d9a1b45084e25104e19a0d9b06e847e98e0fb"),
                .intel: asset("amd64", "6f07a68ba48fc569ca4a2bff7871377f71dc4b5c24849fa25da17740989936e4"),
            ],
            downloadMB: 11, source: "github.com/axllent/mailpit"
        )
    }()
}
