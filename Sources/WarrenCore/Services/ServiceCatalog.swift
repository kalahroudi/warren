// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The services Warren can install and run. The facts about each live in `ServiceCatalog`; the catalog as data
/// (spec 018) replaces this table without changing the code that uses it.
public enum ServiceKind: String, Codable, CaseIterable, Sendable {
    case postgres
    case mysql
    case redis
    case mailpit
    case s3
    case meilisearch
    case typesense
    case mongodb
    /// Spam scoring for Mailpit (spec 052). Optional; runs only while Mailpit runs and the feature is on.
    case spam

    public var displayName: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .redis: "Redis"
        case .mailpit: "Mailpit"
        case .s3: "S3 storage"
        case .meilisearch: "Meilisearch"
        case .typesense: "Typesense"
        case .mongodb: "MongoDB"
        case .spam: "SpamAssassin"
        }
    }

    public var role: String {
        switch self {
        case .postgres, .mysql, .mongodb: "Database"
        case .redis: "Cache and queues"
        case .mailpit: "Mail catcher"
        case .s3: "Object storage"
        case .meilisearch, .typesense: "Search"
        case .spam: "Spam scoring"
        }
    }

    /// Databases keep one instance per major version, side by side. The others have one instance.
    public var sideBySide: Bool {
        self == .postgres || self == .mysql
    }

    /// Sites get their own database or bucket in it, recorded on the instance.
    public var keepsSiteData: Bool {
        sideBySide || self == .mongodb || self == .s3
    }

    /// The usual port, used when it is free, and where to look for another one when it is not.
    public var portChoices: [Int] {
        switch self {
        case .postgres: [5432] + Array(5433 ... 5499)
        case .mysql: [3306] + Array(3307 ... 3399)
        case .redis: [6379] + Array(6380 ... 6399)
        case .mailpit: [1025] + Array(1026 ... 1099)
        case .s3: [9000] + Array(9002 ... 9049)
        case .meilisearch: [7700] + Array(7701 ... 7799)
        case .typesense: [8108] + Array(8109 ... 8199)
        case .mongodb: [27017] + Array(27018 ... 27099)
        case .spam: [7830] + Array(7831 ... 7849)
        }
    }

    /// A second port: the web interface for Mailpit and S3 storage, the peering port Typesense opens.
    public var webPortChoices: [Int]? {
        switch self {
        case .mailpit: [8025] + Array(8026 ... 8099)
        case .s3: [9001] + Array(9050 ... 9099)
        case .typesense: [8107] + Array(8200 ... 8299)
        default: nil
        }
    }

    /// Whether the second port, or the main one for Meilisearch, serves a web page to open in the browser.
    public var hasWebConsole: Bool {
        self == .mailpit || self == .s3 || self == .meilisearch
    }

    /// The service needs a generated key: S3 storage's secret key and the search servers' API keys.
    public var needsSecret: Bool {
        self == .s3 || self == .meilisearch || self == .typesense
    }

    /// Seconds launchd waits after asking the server to stop. Databases and search indexes get time to flush.
    public var stopTimeout: Int {
        switch self {
        case .postgres, .mysql, .mongodb, .meilisearch, .typesense: 30
        case .redis, .mailpit, .s3, .spam: 5
        }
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
    public static let releases: [ServiceRelease] = postgres + [
        mysql,
        redis,
        mailpit,
        s3,
        meilisearch,
        typesense,
        mongodb,
        spam
    ]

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
    static let valkeyArm64 = "89e8107b171fd612c28ff8fa5a0d997c3729185d6261388c77b0522b6aae292b"
    static let valkeyIntel = "9d9de81d5736768530f4912d20217152ceee6ccecb405436a537eaadcdde94a7"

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

    // MARK: Spam scoring

    /// Apache SpamAssassin's source release (Apache-2.0, pure Perl with its rules bundled), run by the Perl macOS
    /// ships and checked against the SHA-256 the Apache Software Foundation publishes next to the archive. Nothing
    /// is compiled, so one archive serves both architectures. Spec 052 records why it was chosen over Rspamd.
    private static let spam: ServiceRelease = {
        let asset = ToolAsset(
            url: URL(
                string: "https://archive.apache.org/dist/spamassassin/source/Mail-SpamAssassin-4.0.2.tar.gz"
            )!,
            checksum: .sha256("c521be978cef3d49b1e139477ca60a0bd498345fc98274796e44161fae49a17f"),
            pathInArchive: "Mail-SpamAssassin-4.0.2"
        )
        return ServiceRelease(
            kind: .spam, version: "4.0.2", line: "4", assets: [.arm64: asset, .intel: asset],
            downloadMB: 7, source: "archive.apache.org (Apache SpamAssassin 4.0.2, runs on macOS's own Perl)"
        )
    }()

    // MARK: S3 storage

    /// Versity Gateway serving buckets as folders on disk (its `posix` back end), with its web console.
    private static let s3: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            let file = "versitygw_v1.11.0_Darwin_\(arch)"
            return ToolAsset(
                url: URL(string: "https://github.com/versity/versitygw/releases/download/v1.11.0/\(file).tar.gz")!,
                checksum: .sha256(sum), pathInArchive: file
            )
        }
        return ServiceRelease(
            kind: .s3, version: "1.11.0", line: "1",
            assets: [
                .arm64: asset("arm64", "678555913e0eb574f38d1daef36fcc584392e9ae2bb966ee6d3d6bbab1e14c31"),
                .intel: asset("x86_64", "1a2b405a3c2e4d771510d528c2b1ea364d382b2afe1e3b08f0295a16613a6674"),
            ],
            downloadMB: 34, source: "github.com/versity/versitygw (Versity S3 Gateway)"
        )
    }()

    // MARK: Search

    /// Meilisearch's community edition (MIT), published as a bare executable rather than an archive.
    private static let meilisearch: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            ToolAsset(
                url: URL(
                    string: "https://github.com/meilisearch/meilisearch/releases/download/v1.59.0/meilisearch-macos-\(arch)"
                )!,
                checksum: .sha256(sum)
            )
        }
        return ServiceRelease(
            kind: .meilisearch, version: "1.59.0", line: "1",
            assets: [
                .arm64: asset("apple-silicon", "2a6c4dda0fcb3645bda7c5f02e90e3ce8c36f695bb01c8124bed8c2d7da12085"),
                .intel: asset("amd64", "555e137586973d0fb92cc5c6ce4d11a5ab738361f47a7f100c00721e0fd33c53"),
            ],
            downloadMB: 335, source: "github.com/meilisearch/meilisearch"
        )
    }()

    /// Typesense's own macOS build. It publishes no checksums, so Warren pins the SHA-256 it measured.
    private static let typesense: ServiceRelease = {
        func asset(_ arch: String, _ sum: String) -> ToolAsset {
            ToolAsset(
                url: URL(
                    string: "https://dl.typesense.org/releases/30.2/typesense-server-30.2-darwin-\(arch).tar.gz"
                )!,
                checksum: .sha256(sum)
            )
        }
        return ServiceRelease(
            kind: .typesense, version: "30.2", line: "30",
            assets: [
                .arm64: asset("arm64", "7d8d6d0c33930ad20ea23dd184250547b16615944be891b2078e8a075152fa7e"),
                .intel: asset("amd64", "6aa4d2d85838e03fdde9dcef4bf1584a46fc1840a215e5cbed288b63365eae75"),
            ],
            downloadMB: 40, source: "dl.typesense.org"
        )
    }()

    // MARK: MongoDB

    /// MongoDB Community Server's macOS archive (SSPL). The SHA-256 values are the ones MongoDB publishes.
    private static let mongodb: ServiceRelease = {
        func asset(_ arch: String, folder: String, _ sum: String) -> ToolAsset {
            ToolAsset(
                url: URL(string: "https://fastdl.mongodb.org/osx/mongodb-macos-\(arch)-9.0.8.tgz")!,
                checksum: .sha256(sum), pathInArchive: "mongodb-macos-\(folder)--9.0.8"
            )
        }
        return ServiceRelease(
            kind: .mongodb, version: "9.0.8", line: "9.0",
            assets: [
                .arm64: asset(
                    "arm64", folder: "aarch64", "8e057ec463a52cfdea4b1b8f5d5108a622d9116dfff76332854b3627db772833"
                ),
                .intel: asset(
                    "x86_64", folder: "x86_64", "8e8d7d147ff5cca0ece5acd2097b2ac21cbe096df75a737f756cf4bf99a71d4c"
                ),
            ],
            downloadMB: 180, source: "mongodb.com (Community Server)"
        )
    }()
}
