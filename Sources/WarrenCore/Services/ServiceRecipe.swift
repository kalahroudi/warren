// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How each kind of service is started, prepared, checked and connected to. The servers' own tools do the work
/// (`initdb`, `mysqld --initialize-insecure`, `pg_isready`, `mysqladmin ping`); Warren only passes them arguments.
public struct ServiceRecipe: Sendable {
    public let service: InstalledService
    public let paths: WarrenPaths
    /// How a running service is told apart from a stopped one. Mailpit's flags depend on whether spam scoring runs.
    let launch: any LaunchControlling

    public init(service: InstalledService, paths: WarrenPaths, launch: any LaunchControlling = LaunchCtl()) {
        self.service = service
        self.paths = paths
        self.launch = launch
    }

    private var program: URL {
        paths.serviceProgram(service.kind, version: service.version)
    }

    var data: URL {
        paths.serviceData(service.id)
    }

    private func tool(_ name: String) -> String {
        program.appendingPathComponent("bin/\(name)").path
    }

    private var mainBinary: String {
        program.appendingPathComponent(ServiceManager.mainBinary(service.kind)).path
    }

    /// The access key of S3 storage's only user. The secret key is generated per instance.
    public static let s3AccessKey = "warren"
    public static let s3Region = "us-east-1"

    var secret: String {
        service.secret ?? ""
    }

    public static let host = "127.0.0.1"

    /// The MySQL socket. It must exist, and a Unix socket path is limited to 104 bytes, so a long Warren folder moves
    /// it to the system's temporary folder.
    var mysqlSocket: String {
        let preferred = paths.runDirectory.appendingPathComponent("\(service.id).sock").path
        return preferred.utf8.count < 100 ? preferred : "/tmp/warren-\(getuid())-\(service.id).sock"
    }

    var mysqlConfig: URL {
        paths.serviceHome(service.id).appendingPathComponent("my.cnf")
    }

    /// The program and settings `NativeDriver` runs. Every server listens on loopback only.
    public var instance: ServiceInstance {
        let port = String(service.port)
        let arguments: [String]
        let executable: String
        let readiness: ServiceReadiness
        switch service.kind {
        case .postgres:
            executable = tool("postgres")
            arguments = [
                "-D", data.path, "-c", "listen_addresses=\(Self.host)", "-c", "port=\(port)",
                "-c", "unix_socket_directories=",
            ]
            readiness = .command([tool("pg_isready"), "-q", "-h", Self.host, "-p", port])
        case .mysql:
            executable = tool("mysqld")
            arguments = ["--defaults-file=\(mysqlConfig.path)"]
            readiness = .command([tool("mysqladmin"), "--no-defaults", "-h", Self.host, "-P", port, "-uroot", "ping"])
        case .redis:
            executable = tool("valkey-server")
            arguments = [
                "--bind", Self.host, "--port", port, "--dir", data.path, "--daemonize", "no",
                "--protected-mode", "yes",
            ]
            readiness = .port(service.port)
        case .mailpit:
            executable = mainBinary
            arguments = mailpitArguments
            readiness = .port(service.webPort ?? service.port)
        case .s3:
            executable = mainBinary
            let web = "\(Self.host):\(service.webPort ?? 9001)"
            arguments = [
                "--port", "\(Self.host):\(port)", "--webui", web, "--webui-gateways", "http://\(Self.host):\(port)",
                "--region", Self.s3Region, "--quiet", "posix", data.path,
            ]
            readiness = .port(service.port)
        case .meilisearch:
            executable = mainBinary
            arguments = [
                "--db-path", data.appendingPathComponent("data.ms").path, "--http-addr", "\(Self.host):\(port)",
                "--env", "development", "--no-analytics",
                "--dump-dir", data.appendingPathComponent("dumps").path,
                "--snapshot-dir", data.appendingPathComponent("snapshots").path,
                "--max-indexing-memory", "1GiB",
            ]
            readiness = .port(service.port)
        case .typesense:
            executable = mainBinary
            arguments = [
                "--data-dir", data.path, "--api-address", Self.host, "--api-port", port,
                "--peering-address", Self.host, "--peering-port", String(service.webPort ?? 8107), "--enable-cors",
            ]
            // The port opens seconds before the server accepts requests; `/health` answers 200 only then.
            readiness = .command(["/usr/bin/curl", "-sf", "-o", "/dev/null", "http://\(Self.host):\(port)/health"])
        case .mongodb:
            executable = mainBinary
            arguments = [
                "--dbpath", data.path, "--bind_ip", Self.host, "--port", port, "--nounixsocket",
                "--wiredTigerCacheSizeGB", "0.25", "--setParameter", "diagnosticDataCollectionEnabled=false",
            ]
            readiness = .port(service.port)
        case .spam:
            executable = "/usr/bin/perl"
            arguments = spamdArguments
            readiness = .port(service.port)
        }
        return ServiceInstance(
            id: service.id, name: service.label, program: executable, arguments: arguments,
            environment: ["LANG": "en_US.UTF-8", "TZ": TimeZone.current.identifier].merging(secretEnvironment) { $1 },
            dataDirectory: paths.serviceHome(service.id), readiness: readiness, connection: connection,
            stopTimeout: service.kind.stopTimeout
        )
    }

    public var connection: ServiceConnection {
        let port = service.port
        switch service.kind {
        case .postgres:
            return ServiceConnection(
                port: port,
                user: "postgres",
                url: "postgresql://postgres@\(Self.host):\(port)/postgres"
            )
        case .mysql:
            return ServiceConnection(port: port, user: "root", url: "mysql://root@\(Self.host):\(port)")
        case .redis:
            return ServiceConnection(port: port, url: "redis://\(Self.host):\(port)")
        case .mailpit:
            return ServiceConnection(port: port, url: "http://\(Self.host):\(service.webPort ?? 8025)")
        case .s3:
            return ServiceConnection(
                port: port, user: Self.s3AccessKey, url: "http://\(Self.host):\(port)", secret: service.secret
            )
        case .meilisearch, .typesense:
            return ServiceConnection(port: port, url: "http://\(Self.host):\(port)", secret: service.secret)
        case .mongodb:
            return ServiceConnection(port: port, url: "mongodb://\(Self.host):\(port)")
        case .spam:
            return ServiceConnection(port: port, url: "spamd://\(Self.host):\(port)")
        }
    }

    /// The page to open in the browser, for services that have one.
    public var webConsole: String? {
        guard service.kind.hasWebConsole else { return nil }
        return "http://\(Self.host):\(service.kind == .meilisearch ? service.port : service.webPort ?? service.port)"
    }

    /// Keys go to the server through its environment, never its arguments, so `ps` does not show them.
    private var secretEnvironment: [String: String] {
        switch service.kind {
        case .s3: ["ROOT_ACCESS_KEY_ID": Self.s3AccessKey, "ROOT_SECRET_ACCESS_KEY": secret]
        case .meilisearch: ["MEILI_MASTER_KEY": secret]
        case .typesense: ["TYPESENSE_API_KEY": secret]
        default: [:]
        }
    }

    /// Commands that create the data folder on the first start. Empty once it exists.
    public func preparation() throws -> [[String]] {
        let manager = FileManager.default
        try manager.createDirectory(at: paths.serviceHome(service.id), withIntermediateDirectories: true)
        switch service.kind {
        case .postgres:
            guard !manager.fileExists(atPath: data.appendingPathComponent("PG_VERSION").path) else { return [] }
            return [[tool("initdb"), "-D", data.path, "-U", "postgres", "--auth=trust", "-E", "UTF8", "--no-locale"]]
        case .mysql:
            try Data(mysqlSettings.utf8).write(to: mysqlConfig, options: .atomic)
            guard !manager.fileExists(atPath: data.appendingPathComponent("mysql").path) else { return [] }
            try? manager.removeItem(at: data)
            return [[tool("mysqld"), "--defaults-file=\(mysqlConfig.path)", "--initialize-insecure"]]
        case .spam:
            try manager.createDirectory(at: spamSiteConfig, withIntermediateDirectories: true)
            try Data(spamSettings.utf8).write(
                to: spamSiteConfig.appendingPathComponent("local.cf"), options: .atomic
            )
            return []
        case .redis, .mailpit, .s3, .meilisearch, .typesense, .mongodb:
            try manager.createDirectory(at: data, withIntermediateDirectories: true)
            return []
        }
    }

    /// A small development configuration: loopback only, no X Protocol, no binary log, a modest buffer pool and no
    /// performance schema, which keeps a running server to about a quarter of a gigabyte.
    var mysqlSettings: String {
        """
        # Written by Warren for \(service.id). Changes are replaced on the next start.
        [mysqld]
        basedir = \(program.path)
        datadir = \(data.path)
        port = \(service.port)
        bind-address = \(Self.host)
        socket = \(mysqlSocket)
        mysqlx = OFF
        disable-log-bin
        innodb_buffer_pool_size = 128M
        performance_schema = OFF
        log-error-verbosity = 2

        """
    }

    // MARK: Databases

    /// A database name both servers accept: lower-case letters, digits and underscores.
    public static func databaseName(forSite siteID: String) -> String {
        var name = String(siteID.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" })
        if name.first?.isNumber ?? true {
            name = "site_" + name
        }
        return String(name.prefix(63))
    }

    public static func isValidDatabaseName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_", name.count <= 63 else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    /// The command that creates a database if it is missing.
    public func createDatabaseCommand(_ name: String) -> [String]? {
        guard Self.isValidDatabaseName(name) else { return nil }
        let port = String(service.port)
        switch service.kind {
        case .postgres:
            // `createdb` fails with "already exists" for a second run, which `ServiceManager` treats as done.
            return [tool("createdb"), "-h", Self.host, "-p", port, "-U", "postgres", name]
        case .mysql:
            return [tool("mysql"), "--no-defaults", "-h", Self.host, "-P", port, "-uroot", "-e",
                    "CREATE DATABASE IF NOT EXISTS `\(name)`"]
        case .redis, .mailpit, .s3, .meilisearch, .typesense, .mongodb, .spam:
            return nil
        }
    }

    public func dropDatabaseCommand(_ name: String) -> [String]? {
        guard Self.isValidDatabaseName(name) else { return nil }
        let port = String(service.port)
        switch service.kind {
        case .postgres:
            return [tool("psql"), "-h", Self.host, "-p", port, "-U", "postgres", "-d", "postgres", "-q", "-c",
                    "DROP DATABASE IF EXISTS \(name)"]
        case .mysql:
            return [tool("mysql"), "--no-defaults", "-h", Self.host, "-P", port, "-uroot", "-e",
                    "DROP DATABASE IF EXISTS `\(name)`"]
        case .redis, .mailpit, .s3, .meilisearch, .typesense, .mongodb, .spam:
            return nil
        }
    }

    public func listDatabasesCommand() -> [String]? {
        let port = String(service.port)
        switch service.kind {
        case .postgres:
            return [tool("psql"), "-h", Self.host, "-p", port, "-U", "postgres", "-d", "postgres", "-tAc",
                    "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1"]
        case .mysql:
            return [tool("mysql"), "--no-defaults", "-h", Self.host, "-P", port, "-uroot", "-N", "-e",
                    "SELECT schema_name FROM information_schema.schemata WHERE schema_name NOT IN "
                        + "('mysql','information_schema','performance_schema','sys') ORDER BY 1"]
        case .redis, .mailpit, .s3, .meilisearch, .typesense, .mongodb, .spam:
            return nil
        }
    }
}
