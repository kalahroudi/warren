// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How each kind of service is started, prepared, checked and connected to. The servers' own tools do the work
/// (`initdb`, `mysqld --initialize-insecure`, `pg_isready`, `mysqladmin ping`); Warren only passes them arguments.
public struct ServiceRecipe: Sendable {
    public let service: InstalledService
    public let paths: WarrenPaths

    public init(service: InstalledService, paths: WarrenPaths) {
        self.service = service
        self.paths = paths
    }

    private var program: URL {
        paths.serviceProgram(service.kind, version: service.version)
    }

    private var data: URL {
        paths.serviceData(service.id)
    }

    private func tool(_ name: String) -> String {
        program.appendingPathComponent("bin/\(name)").path
    }

    private var mailpitBinary: String {
        program.appendingPathComponent("mailpit").path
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
            executable = mailpitBinary
            arguments = [
                "--smtp", "\(Self.host):\(port)", "--listen", "\(Self.host):\(service.webPort ?? 8025)",
                "--database", data.appendingPathComponent("mailpit.db").path,
            ]
            readiness = .port(service.webPort ?? service.port)
        }
        return ServiceInstance(
            id: service.id, name: service.label, program: executable, arguments: arguments,
            environment: ["LANG": "en_US.UTF-8", "TZ": TimeZone.current.identifier],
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
        case .redis, .mailpit:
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
        case .redis, .mailpit:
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
        case .redis, .mailpit:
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
        case .redis, .mailpit:
            return nil
        }
    }

    // MARK: Settings for a site

    /// Values frameworks and starter files ship with, which stand in for "not chosen yet". A value outside these is
    /// the user's, and is never replaced.
    public static let wellKnownDefaults: [String: Set<String>] = [
        "DB_HOST": ["127.0.0.1", "localhost", "mysql", "mariadb", "pgsql", "postgres", "db", "database"],
        "DB_PORT": ["3306", "5432"],
        "DB_DATABASE": ["laravel", "forge", "homestead", "app", "database"],
        "DB_USERNAME": ["root", "postgres", "forge", "homestead", "sail", "user"],
        "DB_PASSWORD": ["password", "secret", "root", "postgres", "homestead"],
        "REDIS_HOST": ["127.0.0.1", "localhost", "redis"],
        "REDIS_PORT": ["6379"],
        "MAIL_HOST": ["127.0.0.1", "localhost", "mailpit", "mailhog"],
        "MAIL_PORT": ["1025", "2525"],
        "MAIL_MAILER": ["log", "array"],
    ]

    /// The `.env` values that point a site at this service. Laravel's names, plus the URL forms other frameworks use.
    public func environment(database: String?) -> [String: String] {
        let port = String(service.port)
        switch service.kind {
        case .postgres, .mysql:
            let user = service.kind == .postgres ? "postgres" : "root"
            let scheme = service.kind == .postgres ? "postgresql" : "mysql"
            var values = ["DB_HOST": Self.host, "DB_PORT": port, "DB_USERNAME": user, "DB_PASSWORD": ""]
            if let database {
                values["DB_DATABASE"] = database
                values["DATABASE_URL"] = "\(scheme)://\(user)@\(Self.host):\(port)/\(database)"
            }
            return values
        case .redis:
            return ["REDIS_HOST": Self.host, "REDIS_PORT": port, "REDIS_URL": "redis://\(Self.host):\(port)"]
        case .mailpit:
            return ["MAIL_MAILER": "smtp", "MAIL_HOST": Self.host, "MAIL_PORT": port, "MAIL_SCHEME": "smtp"]
        }
    }
}
