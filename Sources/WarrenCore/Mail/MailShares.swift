// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a shared link shows: chosen messages, or everything one site's inbox holds (now and later).
public enum MailShareScope: Codable, Equatable, Sendable {
    case messages([String])
    case tag(String)

    public var summary: String {
        switch self {
        case let .messages(ids): ids.count == 1 ? "1 message" : "\(ids.count) messages"
        case let .tag(tag): "inbox \(tag)"
        }
    }
}

/// One shared link, as kept in `config/mail-shares.json`.
public struct MailShareRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// The secret in the link's path. Whoever has the link can read what the scope allows, until it expires or is
    /// stopped, and nothing else.
    public var token: String
    public var scope: MailShareScope
    public var created: Date
    public var expires: Date
    /// The loopback port the read-only server listens on, which the tunnel carries out.
    public var port: Int
    public var hostname: String?

    public var url: String? {
        hostname.map { "https://\($0)/\(token)/" }
    }

    public func isExpired(_ now: Date = Date()) -> Bool {
        now >= expires
    }

    public var info: MailShareInfo {
        MailShareInfo(id: id, scope: scope.summary, expires: expires, url: url)
    }
}

/// A shared link as status shows it: no port, and the link only once the tunnel is up.
public struct MailShareInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let scope: String
    public let expires: Date
    public let url: String?
}

/// Reads and writes `config/mail-shares.json`. The read-only server asks it on every request, so stopping a share
/// ends access at once, even before its job has exited.
public struct MailShares: Sendable {
    struct Contents: Codable {
        var version = 1
        var shares: [MailShareRecord] = []
    }

    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func load() -> Contents {
        guard let data = try? Data(contentsOf: paths.mailSharesFile),
              let contents = try? Self.decoder.decode(Contents.self, from: data) else { return Contents() }
        return contents
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    func save(_ contents: Contents) throws {
        try FileManager.default.createDirectory(
            at: paths.configDirectory, withIntermediateDirectories: true
        )
        let file = paths.mailSharesFile
        try Self.encoder.encode(contents).write(to: file, options: .atomic)
        // The links are capabilities: readable by the user only.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public func records() -> [MailShareRecord] {
        load().shares.sorted { $0.created < $1.created }
    }

    public func record(id: String) -> MailShareRecord? {
        load().shares.first { $0.id == id }
    }

    public func put(_ record: MailShareRecord) throws {
        var contents = load()
        contents.shares.removeAll { $0.id == record.id }
        contents.shares.append(record)
        try save(contents)
    }

    public func remove(id: String) throws {
        var contents = load()
        contents.shares.removeAll { $0.id == id }
        try save(contents)
    }

    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0 ... 255)
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func newID() -> String {
        (0 ..< 4).map { _ in String(format: "%02x", UInt8.random(in: 0 ... 255)) }.joined()
    }

    /// `30m`, `12h`, `7d`, at most 30 days.
    public static func duration(_ text: String) throws -> TimeInterval {
        let units: [Character: TimeInterval] = ["m": 60, "h": 3600, "d": 86400]
        guard let unit = text.last, let scale = units[unit], let count = Double(text.dropLast()), count > 0,
              count * scale <= 30 * 86400
        else { throw MailError.invalidExpiry(text) }
        return count * scale
    }
}

/// Starts and stops shared links. Each link is two launchd jobs: a read-only server (`warren mail serve-share`) on a
/// loopback port, and a Cloudflare quick tunnel to that port. The server never reaches Mailpit's write, delete or
/// release endpoints. See `MailShareServer`.
public struct MailShareService: Sendable {
    public let paths: WarrenPaths
    let shares: MailShares
    private let tunnel: any ShareProvider
    private let host: JobHost
    private let program: @Sendable () -> URL?
    private let timeout: TimeInterval

    public init(
        paths: WarrenPaths, tunnel: (any ShareProvider)? = nil, host: JobHost? = nil,
        program: (@Sendable () -> URL?)? = nil, timeout: TimeInterval = 20
    ) {
        self.paths = paths
        shares = MailShares(paths: paths)
        self.tunnel = tunnel ?? CloudflareQuickShare(cloudflared: Cloudflared(paths: paths))
        self.host = host ?? JobHost(paths: paths, launch: LaunchCtl())
        self.program = program ?? { Self.locateWarren() }
        self.timeout = timeout
    }

    static func serverLabel(_ id: String) -> String {
        "dev.warren.mailshare.\(id)"
    }

    static func tunnelRecord(_ id: String, port: Int) -> ShareRecord {
        ShareRecord(siteID: "mail-\(id)", kind: .cloudflareQuick, port: port)
    }

    /// The `warren` program that serves a link: the running one, or the copy inside the app.
    static func locateWarren() -> URL? {
        let running = Bundle.main.executableURL?.resolvingSymlinksInPath()
        var candidates: [URL?] = [running]
        if running?.lastPathComponent != "warren" {
            candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/warren"))
            candidates.append(running?.deletingLastPathComponent().appendingPathComponent("warren"))
        }
        return candidates.compactMap(\.self).first {
            $0.lastPathComponent == "warren" && FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    public var all: [MailShareRecord] {
        shares.records()
    }

    /// Ends links that ran out, so no tunnel outlives its link.
    public func pruneExpired() async {
        for record in shares.records() where record.isExpired() {
            try? await stop(record.id)
        }
    }

    /// Makes a link. The caller has already asked the user: this publishes mail on the internet.
    public func share(_ scope: MailShareScope, lifetime: TimeInterval = 86400) async throws -> MailShareRecord {
        guard let program = program() else { throw MailError.noWarrenProgram }
        let id = MailShares.newID()
        let store = ShareStore(paths: paths)
        let port: Int
        do {
            port = try store.port(for: "mail-\(id)")
        } catch {
            throw MailError.sharePort
        }
        var record = MailShareRecord(
            id: id, token: MailShares.newToken(), scope: scope, created: Date(),
            expires: Date().addingTimeInterval(lifetime), port: port
        )
        try shares.put(record)
        do {
            try startServer(record, program: program)
            try await waitForServer(port)
            let live = try await tunnel.share(Self.tunnelRecord(id, port: port))
            record.hostname = live.hostname
            try shares.put(record)
            return record
        } catch {
            try? await stop(id)
            throw error
        }
    }

    private func startServer(_ record: MailShareRecord, program: URL) throws {
        var environment: [String: String] = [:]
        if let home = ProcessInfo.processInfo.environment["WARREN_HOME"] {
            environment["WARREN_HOME"] = home
        }
        let job = ManagedJob(
            label: Self.serverLabel(record.id), stem: "mailshare-\(record.id)", program: program.path,
            arguments: ["mail", "serve-share", "--id", record.id], environment: environment,
            directory: paths.runDirectory.path, logFile: paths.mailShareLog
        )
        try host.start(job)
    }

    private func waitForServer(_ port: Int) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if PortCheck.isListening(port) {
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw ShareError.timedOut(Int(timeout))
    }

    /// Takes the link down: the tunnel first, then the server, then the record.
    public func stop(_ id: String) async throws {
        guard let record = shares.record(id: id) else { throw MailError.shareNotFound(id) }
        try? await tunnel.unshare(Self.tunnelRecord(id, port: record.port))
        try? host.stop(label: Self.serverLabel(id), stem: "mailshare-\(id)")
        try shares.remove(id: id)
        ShareStore(paths: paths).forget("mail-\(id)")
    }

    public func stopAll() async {
        for record in shares.records() {
            try? await stop(record.id)
        }
    }
}
