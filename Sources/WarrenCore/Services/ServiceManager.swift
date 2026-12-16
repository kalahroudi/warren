// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum ServiceError: Error, Equatable, LocalizedError, Sendable {
    case unknownService(String)
    case notOffered(String)
    case needsNewerMacOS(service: String, version: Int)
    case noFreePort(String)
    case preparationFailed(String, lastLines: [String])
    case databaseFailed(String)
    case invalidDatabaseName(String)
    case noDatabases(String)
    case invalidBucketName(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownService(id): "no service called '\(id)' is installed"
        case let .notOffered(name): "Warren does not offer \(name)"
        case let .needsNewerMacOS(service, version): "\(service) needs macOS \(version) or later"
        case let .noFreePort(name): "no free port was found for \(name)"
        case let .preparationFailed(name, lines):
            "could not create \(name)'s data folder" + (lines.last.map { ": \($0)" } ?? "")
        case let .databaseFailed(message): "the database command failed: \(message)"
        case let .invalidDatabaseName(name):
            "'\(name)' is not a database name Warren creates (letters, digits and underscores, starting with a letter)"
        case let .noDatabases(name): "\(name) has no databases"
        case let .invalidBucketName(name):
            "'\(name)' is not a bucket name (3 to 63 lower-case letters, digits and hyphens)"
        }
    }
}

/// What the Services page and `warren service list` show about an instance.
public struct ServiceSummary: Equatable, Sendable {
    public let service: InstalledService
    public let state: ServiceState
    public let connection: ServiceConnection
    public let memoryMB: Int?
}

/// Installs, starts, stops and removes services, and creates databases for sites. Each service runs as a launchd job
/// through `NativeDriver`, started on request and never at login. See specs 016 and 017.
public struct ServiceManager: Sendable {
    public let paths: WarrenPaths
    public let store: ServiceStore
    let driver: NativeDriver
    let isFree: @Sendable (Int) -> Bool
    let mailSecrets: MailSecrets
    private let downloader: @Sendable (URL) async throws -> URL

    public init(
        paths: WarrenPaths,
        launch: any LaunchControlling = LaunchCtl(),
        timeout: TimeInterval = 60,
        isFree: @escaping @Sendable (Int) -> Bool = SitePorts.systemIsFree,
        downloader: (@Sendable (URL) async throws -> URL)? = nil,
        mailSecrets: MailSecrets = .keychain
    ) {
        self.paths = paths
        self.mailSecrets = mailSecrets
        store = ServiceStore(paths: paths)
        driver = NativeDriver(paths: paths, launch: launch, timeout: timeout)
        self.isFree = isFree
        self.downloader = downloader ?? { try await ToolInstaller(paths: paths).download($0) }
    }

    public func list() -> [InstalledService] {
        store.list()
    }

    public func service(_ id: String) throws -> InstalledService {
        guard let service = store.get(id) else { throw ServiceError.unknownService(id) }
        return service
    }

    public func recipe(_ service: InstalledService) -> ServiceRecipe {
        ServiceRecipe(service: service, paths: paths, launch: driver.host.launch)
    }

    public func state(of id: String) async -> ServiceState {
        guard let service = store.get(id) else { return .stopped }
        return await driver.status(of: recipe(service).instance)
    }

    /// The state without waiting.
    public func currentState(of id: String) -> ServiceState {
        guard let service = store.get(id) else { return .stopped }
        return driver.currentStatus(of: recipe(service).instance)
    }

    /// Every port the installed instances keep, for choosing one that does not clash.
    func takenPorts() -> Set<Int> {
        Set(list().flatMap { [$0.port] + ($0.webPort.map { [$0] } ?? []) })
    }

    public func summaries() async -> [ServiceSummary] {
        var result: [ServiceSummary] = []
        for service in list() {
            let instance = recipe(service).instance
            let state = await driver.status(of: instance)
            let memory = state == .running ? driver.memoryMB(of: instance) : nil
            result.append(ServiceSummary(service: service, state: state, connection: recipe(service).connection,
                                         memoryMB: memory))
        }
        return result
    }

    /// Every installed instance as the app shows it, without waiting. Memory is read only for running ones.
    public func currentServices() -> [Service] {
        list().map { installed in
            let recipe = recipe(installed)
            let instance = recipe.instance
            let state = driver.currentStatus(of: instance)
            var service = Service(
                id: installed.id, name: installed.label, kind: installed.kind.role, port: installed.port,
                running: state == .running, memoryMB: state == .running ? driver.memoryMB(of: instance) ?? 0 : 0
            )
            service.state = switch state {
            case .running: .running
            case .starting: .starting
            case .stopped: .stopped
            case .crashed: .crashed
            }
            service.version = installed.version
            service.url = installed.kind == .mailpit ? "smtp://\(ServiceRecipe.host):\(installed.port)" : recipe
                .connection.url
            service.webURL = recipe.webConsole
            service.databases = installed.databases
            service.secret = installed.secret
            return service
        }
    }

    public func logs(of id: String) throws -> URL {
        try driver.logs(of: recipe(service(id)).instance)
    }

    // MARK: Installing

    public func isProgramInstalled(_ kind: ServiceKind, version: String) -> Bool {
        let program = paths.serviceProgram(kind, version: version)
        return FileManager.default.isExecutableFile(atPath: program.appendingPathComponent(Self.mainBinary(kind)).path)
    }

    /// The server program, relative to the unpacked folder.
    static func mainBinary(_ kind: ServiceKind) -> String {
        switch kind {
        case .postgres: "bin/postgres"
        case .mysql: "bin/mysqld"
        case .redis: "bin/valkey-server"
        case .mailpit: "mailpit"
        case .s3: "versitygw"
        case .meilisearch: "meilisearch"
        case .typesense: "typesense-server"
        case .mongodb: "bin/mongod"
        case .spam: "spamd/spamd.raw"
        }
    }

    /// A random key of 32 hexadecimal characters.
    static func newSecret() -> String {
        (0 ..< 16).map { _ in String(format: "%02x", UInt8.random(in: 0 ... 255)) }.joined()
    }

    /// Downloads the version if its program is missing and records the instance with free ports. Installing an
    /// instance that exists only fetches a missing program; its ports and data are kept.
    @discardableResult
    public func install(
        _ kind: ServiceKind, line: String? = nil, onProgress: @Sendable (String) -> Void = { _ in }
    ) async throws -> InstalledService {
        guard let release = ServiceCatalog.release(kind: kind, line: line) else {
            throw ServiceError.notOffered([kind.displayName, line].compactMap(\.self).joined(separator: " "))
        }
        if let needed = release.minimumMacOS,
           ProcessInfo.processInfo.operatingSystemVersion.majorVersion < needed
        {
            throw ServiceError.needsNewerMacOS(service: release.label, version: needed)
        }
        if !isProgramInstalled(kind, version: release.version) {
            try await download(release, onProgress: onProgress)
        }
        var service = store.get(release.instanceID) ?? InstalledService(
            id: release.instanceID, kind: kind, version: release.version, port: 0
        )
        service.version = release.version
        if kind.needsSecret, service.secret == nil {
            service.secret = try keptSecret(for: service.id)
        }
        if service.port == 0 {
            service.port = try choosePort(kind.portChoices, for: service)
        }
        if let web = kind.webPortChoices, service.webPort == nil {
            var reserved = service
            reserved.webPort = nil
            try store.save(reserved)
            service.webPort = try choosePort(web, for: reserved)
        }
        try store.save(service)
        onProgress("\(release.label) is installed")
        return service
    }

    /// The instance's key, kept in its data folder so removing the service without its data and adding it again
    /// keeps the key a site's `.env` already has.
    private func keptSecret(for id: String) throws -> String {
        let file = paths.serviceHome(id).appendingPathComponent("secret")
        if let kept = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !kept.isEmpty
        {
            return kept
        }
        let secret = Self.newSecret()
        try FileManager.default.createDirectory(at: paths.serviceHome(id), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data(secret.utf8).write(to: file)
        return secret
    }

    private func choosePort(_ choices: [Int], for service: InstalledService) throws -> Int {
        let taken = [service.port, service.webPort ?? 0]
        guard let port = store.freePort(choices.filter { !taken.contains($0) }, except: service.id, isFree: isFree)
        else { throw ServiceError.noFreePort(service.label) }
        return port
    }

    private func download(_ release: ServiceRelease, onProgress: @Sendable (String) -> Void) async throws {
        let asset = try release.asset(for: .current)
        onProgress(
            "Downloading \(release.label) (\(release.version), about \(release.downloadMB) MB) from \(release.source)"
        )
        let archive = try await downloader(asset.url)
        defer { try? FileManager.default.removeItem(at: archive) }
        onProgress("Checking the download")
        let (expected, actual) = try ToolInstaller.compare(archive, against: asset.checksum)
        guard expected == actual else { throw ToolInstallError.checksumMismatch(expected: expected, actual: actual) }
        onProgress("Unpacking")
        try unpack(archive, release: release, folder: asset.pathInArchive)
    }

    /// Unpacks into a temporary folder next to the destination and renames it last, so a failed or cancelled install
    /// leaves nothing that looks installed.
    private func unpack(_ archive: URL, release: ServiceRelease, folder: String?) throws {
        let manager = FileManager.default
        let destination = paths.serviceProgram(release.kind, version: release.version)
        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let scratch = parent.appendingPathComponent(".partial-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }
        let binary = Self.mainBinary(release.kind)
        if try Self.isArchive(release.asset(for: .current).url) {
            let result = try Shell.run("/usr/bin/tar", ["-xzf", archive.path, "-C", scratch.path])
            guard result.status == 0 else { throw ToolInstallError.extractionFailed(result.output) }
        } else {
            // A bare executable, as Meilisearch publishes it.
            let target = scratch.appendingPathComponent(binary)
            try manager.copyItem(at: archive, to: target)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        }
        let top = folder.map { scratch.appendingPathComponent($0, isDirectory: true) } ?? scratch
        guard manager.fileExists(atPath: top.appendingPathComponent(binary).path) else {
            throw ToolInstallError.binaryMissing(binary)
        }
        for unused in Self.unused(release.kind) {
            try? manager.removeItem(at: top.appendingPathComponent(unused))
        }
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: top, to: destination)
        if release.kind == .spam {
            // The script runs through `perl`, but the installed-check looks for an executable file.
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.appendingPathComponent(binary).path)
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        url.lastPathComponent.hasSuffix(".tar.gz") || url.pathExtension == "tgz"
    }

    /// Parts of an archive a development server never uses: debug builds, headers, static libraries, manuals, and
    /// MongoDB's sharding router.
    static func unused(_ kind: ServiceKind) -> [String] {
        switch kind {
        case .mysql:
            ["bin/mysqld-debug", "lib/plugin/debug", "lib/mecab", "lib/libmysqlclient.a", "include", "docs", "man"]
        case .postgres: ["include"]
        case .mongodb: ["bin/mongos", "bin/install_compass", "macos_mongodb.plist"]
        case .typesense: ["typesense-server.md5.txt"]
        case .spam: ["t", "ldap", "sql", "build", "spamd-apache2", "rules-extras", "spamc"]
        case .redis, .mailpit, .s3, .meilisearch: []
        }
    }

    // MARK: Removing

    /// Stops the instance and forgets it. The program goes when no other instance uses it; the data stays unless
    /// `deleteData`.
    public func remove(_ id: String, deleteData: Bool) async throws {
        let service = try service(id)
        try await driver.stop(recipe(service).instance)
        try store.remove(id)
        if !store.list().contains(where: { $0.kind == service.kind && $0.version == service.version }) {
            try? FileManager.default.removeItem(at: paths.serviceProgram(service.kind, version: service.version))
        }
        if deleteData {
            try FileManager.default.removeItem(at: paths.serviceHome(id))
        }
    }

    /// The size of an instance's data, for the confirmation before deleting it.
    public func dataSize(_ id: String) -> Int64 {
        DirectorySize.bytes(of: paths.serviceHome(id))
    }

    // MARK: Running

    /// Starts the instance and returns once it is ready. Fetches a missing program, moves off a port another program
    /// took, and creates the data folder on the first start.
    public func start(_ id: String, onProgress: @Sendable (String) -> Void = { _ in }) async throws {
        var service = try service(id)
        let instance = recipe(service).instance
        switch await driver.status(of: instance) {
        case .running, .starting: return
        default: break
        }
        if !isProgramInstalled(service.kind, version: service.version) {
            service = try await install(service.kind, line: service.line, onProgress: onProgress)
        }
        if !isFree(service.port) {
            let previous = service.port
            service.port = try choosePort(service.kind.portChoices, for: service)
            onProgress("Port \(previous) is in use; \(service.label) moves to \(service.port)")
        }
        if let web = service.webPort, !isFree(web), let choices = service.kind.webPortChoices {
            service.webPort = try choosePort(choices, for: service)
        }
        try store.save(service)
        if service.kind == .mailpit {
            try await prepareMailpit(service, onProgress: onProgress)
        }
        let recipe = recipe(service)
        for command in try recipe.preparation() {
            onProgress("Creating the data folder")
            let result = try Shell.run(command[0], Array(command.dropFirst()), environment: recipe.instance.environment)
            guard result.status == 0 else {
                throw ServiceError.preparationFailed(
                    service.label, lastLines: result.output.split(separator: "\n").suffix(8).map(String.init)
                )
            }
        }
        onProgress("Starting \(service.label) on port \(service.port)")
        defer { if service.kind == .mailpit { MailRuntimeFiles.remove(paths) } }
        try await driver.start(recipe.instance)
    }

    public func stop(_ id: String) async throws {
        let service = try service(id)
        try await driver.stop(recipe(service).instance)
        if service.kind == .mailpit {
            MailRuntimeFiles.remove(paths)
            // Spam scoring runs only while Mailpit does.
            if let spam = store.list().first(where: { $0.kind == .spam }) {
                try await driver.stop(recipe(spam).instance)
            }
        }
    }

    public func stopAll() async {
        for service in list() {
            try? await driver.stop(recipe(service).instance)
        }
    }

    // MARK: Databases

    public func createDatabase(_ id: String, name: String) throws {
        let service = try service(id)
        if service.kind == .s3 {
            return try createBucket(service, name: name)
        }
        guard ServiceRecipe.isValidDatabaseName(name) else { throw ServiceError.invalidDatabaseName(name) }
        guard let command = recipe(service).createDatabaseCommand(name)
        else { throw ServiceError.noDatabases(service.label) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 || result.output.contains("already exists") else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func dropDatabase(_ id: String, name: String) throws {
        let service = try service(id)
        guard let command = recipe(service).dropDatabaseCommand(name)
        else { throw ServiceError.invalidDatabaseName(name) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var updated = service
        updated.databases = updated.databases.filter { $0.value != name }
        try store.save(updated)
    }

    public func databases(_ id: String) throws -> [String] {
        let service = try service(id)
        if service.kind == .s3 {
            return try buckets(service)
        }
        guard let command = recipe(service).listDatabasesCommand()
        else { throw ServiceError.noDatabases(service.label) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

extension NativeDriver {
    /// The resident memory of the service's main process, in megabytes.
    func memoryMB(of service: ServiceInstance) -> Int? {
        guard let pid = host.info(label: "dev.warren.service.\(service.id)")?.pid,
              let result = try? Shell.run("/bin/ps", ["-o", "rss=", "-p", String(pid)]), result.status == 0,
              let kilobytes = Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return kilobytes / 1024
    }
}
