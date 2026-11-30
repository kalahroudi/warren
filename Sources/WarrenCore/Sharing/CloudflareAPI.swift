// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum CloudflareError: Error, Equatable, LocalizedError, Sendable {
    /// Cloudflare answered with `success: false`.
    case api(status: Int, code: Int?, message: String)
    case transport(String)
    case invalidToken
    case notConnected
    case noTunnel
    case hostnameTaken(hostname: String, existing: String)
    case accessUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .api(status, code, message):
            "Cloudflare said: \(message)" + (code.map { " (code \($0), HTTP \(status))" } ?? " (HTTP \(status))")
        case let .transport(message): "could not reach Cloudflare: \(message)"
        case .invalidToken: "Cloudflare did not accept the API token. Check that it was copied whole and is active."
        case .notConnected:
            "no Cloudflare account is connected. Connect one from a site's Share sheet, or with: warren share "
                + "cloudflare connect"
        case .noTunnel: "Warren's Cloudflare tunnel is missing. Disconnect Cloudflare and connect it again."
        case let .hostnameTaken(hostname, existing):
            "\(hostname) already has a DNS record (\(existing)) that Warren did not create. Pick another name, or "
                + "remove that record in Cloudflare first."
        case let .accessUnavailable(message):
            "Cloudflare Access could not protect the site: \(message). If Zero Trust is not set up for this account "
                + "yet, open \(CloudflareAPI.zeroTrustDashboard) once to choose a team name, then share again."
        }
    }
}

public struct CloudflareAccountInfo: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct CloudflareZone: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct CloudflareTunnel: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
}

public struct CloudflareDNSRecord: Codable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let name: String
    public let content: String
    public var comment: String?
}

/// One rule of a tunnel's ingress: requests for `hostname` go to `service`. The last rule has no hostname.
public struct IngressRule: Codable, Equatable, Sendable {
    public var hostname: String?
    public var service: String

    public init(hostname: String? = nil, service: String) {
        self.hostname = hostname
        self.service = service
    }
}

/// The small part of the Cloudflare v4 API Warren uses: accounts, zones, one remotely managed tunnel, DNS records and
/// Access applications. Every call sends the user's API token as a bearer token; the token is never logged.
public struct CloudflareAPI: Sendable {
    public static let base = URL(string: "https://api.cloudflare.com/client/v4")!
    public static let zeroTrustDashboard = "https://one.dash.cloudflare.com/"
    /// Written on DNS records and Access apps Warren creates, so people can tell where they came from.
    public static let marker = "Created by Warren for a shared local site"

    /// Opens the dashboard's token form with the four permissions filled in. Cloudflare Tunnel has no short key, so it
    /// is named by its permission group id, which the dashboard accepts only for account tokens; the sheet also lists
    /// the permissions in words in case the form drops one.
    public static var createTokenURL: URL {
        let groups = """
        [{"key":"c07321b023e944ff818fec44d8203567","type":"edit"},{"key":"access","type":"edit"},\
        {"key":"dns","type":"edit"},{"key":"zone","type":"read"}]
        """
        var components = URLComponents(string: "https://dash.cloudflare.com/")!
        components.queryItems = [
            URLQueryItem(name: "to", value: "/:account/api-tokens"),
            URLQueryItem(name: "permissionGroupKeys", value: groups),
            URLQueryItem(name: "name", value: "Warren sharing"),
        ]
        return components.url!
    }

    public static let requiredPermissions = [
        "Account › Cloudflare Tunnel › Edit",
        "Account › Access: Apps and Policies › Edit",
        "Zone › DNS › Edit",
        "Zone › Zone › Read",
    ]

    private let token: String
    private let session: URLSession
    private let base: URL

    public init(token: String, session: URLSession = .shared, base: URL = CloudflareAPI.base) {
        self.token = token
        self.session = session
        self.base = base
    }

    // MARK: Token, accounts and zones

    /// Checks the token. A token made from the account page is checked against its account, since the user
    /// endpoint does not know it.
    public func verifyToken() async throws {
        do {
            let result: TokenStatus = try await send("GET", "user/tokens/verify")
            guard result.status == "active" else { throw CloudflareError.invalidToken }
            return
        } catch let CloudflareError.api(status, _, _) where status == 401 || status == 403 || status == 400 {
            // An account-owned token (the dashboard's Account API tokens) is checked under its account.
            guard let account = try? await reachableAccounts().first else { throw CloudflareError.invalidToken }
            let result: TokenStatus
            do {
                result = try await send("GET", "accounts/\(account.id)/tokens/verify")
            } catch {
                throw CloudflareError.invalidToken
            }
            guard result.status == "active" else { throw CloudflareError.invalidToken }
        }
    }

    public func accounts() async throws -> [CloudflareAccountInfo] {
        try await pages("accounts", query: [])
    }

    /// The accounts the token can work in. A token without account-read permission (Warren asks for none) cannot list
    /// accounts, but every zone it can read names its account, so those are used instead.
    public func reachableAccounts() async throws -> [CloudflareAccountInfo] {
        if let listed = try? await accounts(), !listed.isEmpty {
            return listed
        }
        let zones: [ZoneOwner] = try await pages("zones", query: [])
        var seen = Set<String>()
        return zones.map(\.account).filter { seen.insert($0.id).inserted }
    }

    private struct ZoneOwner: Decodable {
        let account: CloudflareAccountInfo
    }

    public func zones(accountID: String) async throws -> [CloudflareZone] {
        try await pages("zones", query: [URLQueryItem(name: "account.id", value: accountID)])
    }

    // MARK: Tunnel

    public func tunnels(accountID: String, name: String) async throws -> [CloudflareTunnel] {
        try await send("GET", "accounts/\(accountID)/cfd_tunnel", query: [
            URLQueryItem(name: "name", value: name), URLQueryItem(name: "is_deleted", value: "false"),
        ])
    }

    /// A tunnel whose routes are kept at Cloudflare (`config_src: cloudflare`), so cloudflared needs only its token.
    public func createTunnel(accountID: String, name: String) async throws -> CloudflareTunnel {
        try await send("POST", "accounts/\(accountID)/cfd_tunnel", body: ["name": name, "config_src": "cloudflare"])
    }

    public func tunnelToken(accountID: String, tunnelID: String) async throws -> String {
        try await send("GET", "accounts/\(accountID)/cfd_tunnel/\(tunnelID)/token")
    }

    public func deleteTunnel(accountID: String, tunnelID: String) async throws {
        let _: Ignored = try await send("DELETE", "accounts/\(accountID)/cfd_tunnel/\(tunnelID)")
    }

    /// Replaces the tunnel's whole ingress list. A final catch-all answers 404 for any other name.
    public func setIngress(accountID: String, tunnelID: String, rules: [IngressRule]) async throws {
        let list = rules.map { rule -> [String: Any] in
            var entry: [String: Any] = ["service": rule.service]
            entry["hostname"] = rule.hostname
            return entry
        } + [["service": "http_status:404"]]
        let _: Ignored = try await send(
            "PUT", "accounts/\(accountID)/cfd_tunnel/\(tunnelID)/configurations",
            body: ["config": ["ingress": list]]
        )
    }

    public static func tunnelTarget(_ tunnelID: String) -> String {
        "\(tunnelID).cfargotunnel.com"
    }

    // MARK: DNS

    public func dnsRecords(zoneID: String, name: String) async throws -> [CloudflareDNSRecord] {
        try await send("GET", "zones/\(zoneID)/dns_records", query: [URLQueryItem(name: "name", value: name)])
    }

    public func createCNAME(zoneID: String, name: String, target: String) async throws -> CloudflareDNSRecord {
        try await send("POST", "zones/\(zoneID)/dns_records", body: [
            "type": "CNAME", "name": name, "content": target, "proxied": true, "ttl": 1, "comment": Self.marker,
        ])
    }

    public func deleteDNSRecord(zoneID: String, recordID: String) async throws {
        let _: Ignored = try await send("DELETE", "zones/\(zoneID)/dns_records/\(recordID)")
    }

    // MARK: Access

    /// Creates, or with `appID` replaces, a self-hosted Access application on the name, allowing the given
    /// addresses and email domains. Visitors sign in with a one-time PIN sent to their address unless the account
    /// has other login methods.
    public func putAccessApp(
        accountID: String, appID: String?, hostname: String, access: ShareAccess
    ) async throws -> String {
        let include: [[String: Any]] = access.emails.map { ["email": ["email": $0]] }
            + access.emailDomains.map { ["email_domain": ["domain": $0]] }
        let body: [String: Any] = [
            "name": "Warren: \(hostname)", "domain": hostname, "type": "self_hosted", "session_duration": "24h",
            "policies": [["name": "Warren: allowed people", "decision": "allow", "include": include, "precedence": 1]],
        ]
        do {
            let app: Identified = if let appID {
                try await send("PUT", "accounts/\(accountID)/access/apps/\(appID)", body: body)
            } else {
                try await send("POST", "accounts/\(accountID)/access/apps", body: body)
            }
            return app.id
        } catch let CloudflareError.api(_, _, message) {
            throw CloudflareError.accessUnavailable(message)
        }
    }

    public func deleteAccessApp(accountID: String, appID: String) async throws {
        let _: Ignored = try await send("DELETE", "accounts/\(accountID)/access/apps/\(appID)")
    }

    // MARK: Transport

    private struct TokenStatus: Decodable {
        let status: String
    }

    private struct Identified: Decodable {
        let id: String
    }

    private struct Ignored: Decodable {}

    private struct Envelope<Result: Decodable>: Decodable {
        struct Message: Decodable {
            let code: Int?
            let message: String
        }

        struct Info: Decodable {
            let page: Int?
            let totalPages: Int?

            enum CodingKeys: String, CodingKey {
                case page
                case totalPages = "total_pages"
            }
        }

        let success: Bool
        let errors: [Message]?
        let result: Result?
        let resultInfo: Info?

        enum CodingKeys: String, CodingKey {
            case success, errors, result
            case resultInfo = "result_info"
        }
    }

    private func pages<Item: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> [Item] {
        var items: [Item] = []
        var page = 1
        while true {
            let envelope: Envelope<[Item]> = try await envelope(
                "GET", path,
                query: query + [URLQueryItem(name: "per_page", value: "50"),
                                URLQueryItem(name: "page", value: String(page))],
                body: nil
            )
            items += envelope.result ?? []
            guard let total = envelope.resultInfo?.totalPages, page < total else { return items }
            page += 1
        }
    }

    private func send<Result: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil
    ) async throws -> Result {
        let envelope: Envelope<Result> = try await envelope(method, path, query: query, body: body)
        if let result = envelope.result {
            return result
        }
        if let empty = Ignored() as? Result {
            return empty
        }
        throw CloudflareError.api(status: 200, code: nil, message: "the answer had no result")
    }

    private func envelope<Result: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem], body: [String: Any]?
    ) async throws -> Envelope<Result> {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CloudflareError.transport(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let envelope = try? JSONDecoder().decode(Envelope<Result>.self, from: data)
        if ProcessInfo.processInfo.environment["WARREN_DEBUG_CLOUDFLARE"] == "1" {
            // Method, path, status and Cloudflare's error; never the token or the body.
            let error = envelope?.errors?.first.map { " error \($0.code.map(String.init) ?? "-"): \($0.message)" } ?? ""
            let decoded = envelope == nil ? " (answer not understood)" : ""
            FileHandle.standardError.write(Data("cloudflare: \(method) \(path) -> \(status)\(error)\(decoded)\n".utf8))
        }
        guard let envelope, envelope.success, (200 ..< 300).contains(status) else {
            let first = envelope?.errors?.first
            throw CloudflareError.api(
                status: status, code: first?.code,
                message: first?.message ?? HTTPURLResponse.localizedString(forStatusCode: status)
            )
        }
        return envelope
    }
}
