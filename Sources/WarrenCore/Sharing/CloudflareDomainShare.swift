// SPDX-License-Identifier: Apache-2.0

import Foundation

public extension WarrenPaths {
    /// The tunnel's own token, readable only by the user, present while a domain share is on.
    var tunnelTokenFile: URL {
        runDirectory.appendingPathComponent("tunnel.token")
    }
}

/// Shares a site on a name in one of the user's own Cloudflare zones. Warren keeps one remotely managed tunnel per
/// Mac in the user's account, run by one cloudflared job (`dev.warren.tunnel`). Each shared site adds an ingress rule
/// for its name, a proxied CNAME to the tunnel, and optionally a Cloudflare Access application in front of it.
public struct CloudflareDomainShare: ShareProvider {
    public let kind = ShareKind.cloudflareDomain
    public static let label = "dev.warren.tunnel"
    static let stem = "tunnel"

    public let cloudflared: Cloudflared
    public let tokens: any TokenStore
    private let makeAPI: @Sendable (String) -> CloudflareAPI
    private let timeout: TimeInterval

    public init(
        cloudflared: Cloudflared, tokens: any TokenStore = KeychainTokenStore(), timeout: TimeInterval = 45,
        makeAPI: @escaping @Sendable (String) -> CloudflareAPI = { CloudflareAPI(token: $0) }
    ) {
        self.cloudflared = cloudflared
        self.tokens = tokens
        self.timeout = timeout
        self.makeAPI = makeAPI
    }

    private var paths: WarrenPaths {
        cloudflared.paths
    }

    /// The API for the stored token, and the connected account with its tunnel.
    struct Connected {
        let api: CloudflareAPI
        let account: CloudflareAccount
        let tunnelID: String
    }

    func connected() throws -> Connected {
        guard let token = tokens.read(), let account = CloudflareAccount.load(paths) else {
            throw CloudflareError.notConnected
        }
        guard let tunnelID = account.tunnelID else { throw CloudflareError.noTunnel }
        return Connected(api: makeAPI(token), account: account, tunnelID: tunnelID)
    }

    // MARK: ShareProvider

    public func share(_ record: ShareRecord) async throws -> ShareRecord {
        let connection = try connected()
        let (api, account, tunnelID) = (connection.api, connection.account, connection.tunnelID)
        guard let hostname = record.hostname, let zoneID = record.zoneID else { throw ShareError.noHostname }
        var live = record
        let name = try await pointName(hostname, zoneID: zoneID, at: tunnelID, known: record.dnsRecordID, api)
        live.dnsRecordID = name.ownedID
        do {
            return try await finish(live, hostname: hostname, api: api, account: account, tunnelID: tunnelID)
        } catch {
            // A record created just now is removed again, so a failed share leaves nothing behind.
            if name.created, let created = name.ownedID {
                try? await api.deleteDNSRecord(zoneID: zoneID, recordID: created)
            }
            throw error
        }
    }

    private func finish(
        _ record: ShareRecord, hostname: String, api: CloudflareAPI, account: CloudflareAccount, tunnelID: String
    ) async throws -> ShareRecord {
        var live = record
        try await api.setIngress(
            accountID: account.accountID, tunnelID: tunnelID, rules: ingress(adding: live)
        )
        if !record.access.isOpen {
            live.accessAppID = try await api.putAccessApp(
                accountID: account.accountID, appID: record.accessAppID, hostname: hostname, access: record.access
            )
        } else if let appID = record.accessAppID {
            try await api.deleteAccessApp(accountID: account.accountID, appID: appID)
            live.accessAppID = nil
        }
        try await startConnector(api, account: account, tunnelID: tunnelID)
        return live
    }

    public func unshare(_ record: ShareRecord) async throws {
        let others = otherDomainShares(than: record.siteID)
        if let connection = try? connected() {
            let (api, account, tunnelID) = (connection.api, connection.account, connection.tunnelID)
            try await api.setIngress(accountID: account.accountID, tunnelID: tunnelID, rules: others.map(Self.rule))
            if let recordID = record.dnsRecordID, let zoneID = record.zoneID {
                try await ignoringMissing { try await api.deleteDNSRecord(zoneID: zoneID, recordID: recordID) }
            }
            if let appID = record.accessAppID {
                try await ignoringMissing { try await api.deleteAccessApp(accountID: account.accountID, appID: appID) }
            }
        }
        if others.isEmpty {
            try stopConnector()
        }
    }

    public func status(of record: ShareRecord) -> ShareStatus {
        guard let url = record.url else { return .failed("No name was chosen for this site.") }
        guard cloudflared.host.hasPlist(stem: Self.stem), let info = cloudflared.host.info(label: Self.label) else {
            return .failed("Warren's tunnel is not running. Share again to reconnect.")
        }
        let log = Cloudflared.tail(paths.tunnelLog)
        guard info.running else { return .failed(Cloudflared.lastError(log) ?? "Warren's tunnel stopped.") }
        return Cloudflared.isConnected(log) ? .live(url: url) : .connecting
    }

    // MARK: DNS and ingress

    /// Makes the name a proxied CNAME to the tunnel. Returns the record's id when Warren owns it (and so removes it on
    /// unsharing), and whether it was created just now. A record that already points at the tunnel is kept; any
    /// other record is never replaced.
    func pointName(
        _ hostname: String, zoneID: String, at tunnelID: String, known: String?, _ api: CloudflareAPI
    ) async throws -> (ownedID: String?, created: Bool) {
        let target = CloudflareAPI.tunnelTarget(tunnelID)
        let existing = try await api.dnsRecords(zoneID: zoneID, name: hostname)
        if let match = existing.first(where: { $0.type == "CNAME" && $0.content == target }) {
            let owned = match.id == known || match.comment == CloudflareAPI.marker
            return (owned ? match.id : nil, false)
        }
        if let other = existing.first {
            throw CloudflareError.hostnameTaken(hostname: hostname, existing: "\(other.type) \(other.content)")
        }
        return try await (api.createCNAME(zoneID: zoneID, name: hostname, target: target).id, true)
    }

    private func otherDomainShares(than siteID: String) -> [ShareRecord] {
        ShareStore(paths: paths).records().filter {
            $0.kind == .cloudflareDomain && $0.siteID != siteID && $0.hostname != nil
        }
    }

    func ingress(adding record: ShareRecord) -> [IngressRule] {
        (otherDomainShares(than: record.siteID) + [record]).sorted { $0.siteID < $1.siteID }.map(Self.rule)
    }

    static func rule(_ record: ShareRecord) -> IngressRule {
        IngressRule(hostname: record.hostname, service: "http://127.0.0.1:\(record.port)")
    }

    /// Something removed by hand in the dashboard is already gone, which is what unsharing wants.
    private func ignoringMissing(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch let CloudflareError.api(status, _, _) where status == 404 {}
    }

    // MARK: The connector

    /// Starts `cloudflared tunnel run` with the tunnel's token in a private file, unless it is already running.
    func startConnector(_ api: CloudflareAPI, account: CloudflareAccount, tunnelID: String) async throws {
        if let info = cloudflared.host.info(label: Self.label), info.running {
            return
        }
        let binary = try await cloudflared.binary()
        let token = try await api.tunnelToken(accountID: account.accountID, tunnelID: tunnelID)
        let arguments = try cloudflared.commonArguments()
        let file = paths.tunnelTokenFile
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data(token.utf8).write(to: file)
        let job = ManagedJob(
            label: Self.label, stem: Self.stem, program: binary.path,
            arguments: arguments + ["run", "--token-file", file.path],
            environment: ["HOME": NSHomeDirectory()], directory: paths.runDirectory.path, logFile: paths.tunnelLog
        )
        try cloudflared.host.start(job)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let log = Cloudflared.tail(paths.tunnelLog)
            if Cloudflared.isConnected(log) {
                return
            }
            if let info = cloudflared.host.info(label: Self.label), !info.running {
                throw ShareError.tunnelExited(Cloudflared.lastError(log) ?? "cloudflared stopped")
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        throw ShareError.timedOut(Int(timeout))
    }

    func stopConnector() throws {
        try cloudflared.host.stop(label: Self.label, stem: Self.stem)
        try? FileManager.default.removeItem(at: paths.tunnelTokenFile)
    }
}

/// Connecting and disconnecting the user's Cloudflare account: check a pasted token, pick an account, and keep one
/// tunnel for this Mac in it.
public struct CloudflareConnection: Sendable {
    public let paths: WarrenPaths
    public let tokens: any TokenStore
    private let makeAPI: @Sendable (String) -> CloudflareAPI

    public init(
        paths: WarrenPaths, tokens: any TokenStore = KeychainTokenStore(),
        makeAPI: @escaping @Sendable (String) -> CloudflareAPI = { CloudflareAPI(token: $0) }
    ) {
        self.paths = paths
        self.tokens = tokens
        self.makeAPI = makeAPI
    }

    public var account: CloudflareAccount? {
        tokens.read() == nil ? nil : CloudflareAccount.load(paths)
    }

    /// Checks the token and lists the accounts it can use. Stores nothing.
    public func accounts(token: String) async throws -> [CloudflareAccountInfo] {
        let api = makeAPI(token.trimmingCharacters(in: .whitespacesAndNewlines))
        try await api.verifyToken()
        let accounts = try await api.reachableAccounts()
        guard !accounts.isEmpty else {
            throw CloudflareError.api(status: 200, code: nil, message: "the token cannot see any account")
        }
        return accounts
    }

    /// Finds or creates Warren's tunnel for this Mac in the account, then keeps the token in the Keychain and the
    /// account in `config/cloudflare.json`. Connecting twice reuses the same tunnel.
    @discardableResult
    public func connect(token: String, account: CloudflareAccountInfo) async throws -> CloudflareAccount {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let api = makeAPI(token)
        let name = Self.tunnelName()
        let existing = try await api.tunnels(accountID: account.id, name: name).first
        let tunnel = if let existing {
            existing
        } else {
            try await api.createTunnel(accountID: account.id, name: name)
        }
        try tokens.save(token)
        let connected = CloudflareAccount(
            accountID: account.id, accountName: account.name, tunnelID: tunnel.id, tunnelName: tunnel.name
        )
        try connected.save(paths)
        return connected
    }

    /// The zones (domains) in the connected account.
    public func zones() async throws -> [CloudflareZone] {
        guard let token = tokens.read(), let account = CloudflareAccount.load(paths) else {
            throw CloudflareError.notConnected
        }
        return try await makeAPI(token).zones(accountID: account.accountID)
    }

    /// Forgets the account. Call after every domain share was stopped. The tunnel itself is deleted from the account
    /// when Cloudflare allows it (it refuses while connections linger), otherwise it stays, unused and harmless.
    public func disconnect() async {
        if let token = tokens.read(), let account = CloudflareAccount.load(paths), let tunnelID = account.tunnelID {
            try? await makeAPI(token).deleteTunnel(accountID: account.accountID, tunnelID: tunnelID)
        }
        tokens.delete()
        CloudflareAccount.remove(paths)
    }

    /// `warren-<this Mac's name>`, in the characters a tunnel name allows.
    public static func tunnelName(host: String = ProcessInfo.processInfo.hostName) -> String {
        let short = host.split(separator: ".").first.map(String.init) ?? host
        let cleaned = short.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "warren-" + (trimmed.isEmpty ? "mac" : String(trimmed.prefix(40)))
    }
}
