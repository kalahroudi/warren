// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct CloudflareAPITests {
    @Test func everyCallSendsTheTokenAndTunnelsAreRemotelyManaged() async throws {
        let (api, token) = CloudflareStub.api { request in
            switch request.line {
            case "POST accounts/acc/cfd_tunnel": CloudflareStub.ok(#"{"id":"t1","name":"warren-mac"}"#)
            default: CloudflareStub.failure(404, code: 7003, "no route")
            }
        }
        let tunnel = try await api.createTunnel(accountID: "acc", name: "warren-mac")
        #expect(tunnel == CloudflareTunnel(id: "t1", name: "warren-mac"))
        let request = try #require(CloudflareStub.requests(token).first)
        #expect(request.body?["config_src"] as? String == "cloudflare")
        #expect(request.body?["name"] as? String == "warren-mac")
    }

    @Test func cloudflareErrorsComeBackWithTheirMessage() async throws {
        let (api, _) = CloudflareStub.api { _ in CloudflareStub.failure(403, code: 10000, "Authentication error") }
        await #expect(throws: CloudflareError.api(status: 403, code: 10000, message: "Authentication error")) {
            try await api.zones(accountID: "acc")
        }
        let (offline, _) = CloudflareStub.api { _ in (502, "<html>bad gateway</html>") }
        await #expect(throws: CloudflareError.api(status: 502, code: nil, message: "bad gateway")) {
            try await offline.accounts()
        }
    }

    @Test func aUserTokenIsVerifiedAndAnAccountTokenFallsBackToItsAccount() async throws {
        let (user, _) = CloudflareStub.api { request in
            request.line == "GET user/tokens/verify" ? CloudflareStub.ok(#"{"id":"x","status":"active"}"#)
                : CloudflareStub.failure(404, code: 1, "no")
        }
        try await user.verifyToken()

        let (account, token) = CloudflareStub.api { request in
            switch request.line {
            case "GET user/tokens/verify": CloudflareStub.failure(401, code: 1000, "Invalid API Token")
            case "GET accounts": CloudflareStub.ok(#"[{"id":"acc","name":"Ana"}]"#)
            case "GET accounts/acc/tokens/verify": CloudflareStub.ok(#"{"id":"x","status":"active"}"#)
            default: CloudflareStub.failure(404, code: 1, "no")
            }
        }
        try await account.verifyToken()
        #expect(CloudflareStub.requests(token).map(\.line).last == "GET accounts/acc/tokens/verify")

        // A dashboard account token with only the four permissions cannot list accounts; its zones name the account.
        let (scoped, scopedToken) = CloudflareStub.api { request in
            switch request.line {
            case "GET user/tokens/verify": CloudflareStub.failure(401, code: 1000, "Invalid API Token")
            case "GET accounts": CloudflareStub.ok("[]")
            case "GET zones":
                CloudflareStub.ok(#"[{"id":"z1","name":"example.com","account":{"id":"acc","name":"Ana"}}]"#)
            case "GET accounts/acc/tokens/verify": CloudflareStub.ok(#"{"id":"x","status":"active"}"#)
            default: CloudflareStub.failure(404, code: 1, "no")
            }
        }
        try await scoped.verifyToken()
        #expect(CloudflareStub.requests(scopedToken).map(\.line).last == "GET accounts/acc/tokens/verify")
        #expect(try await scoped.reachableAccounts() == [CloudflareAccountInfo(id: "acc", name: "Ana")])

        let (bad, _) = CloudflareStub.api { _ in CloudflareStub.failure(401, code: 1000, "Invalid API Token") }
        await #expect(throws: CloudflareError.invalidToken) { try await bad.verifyToken() }
    }

    @Test func zonesAreReadPageByPage() async throws {
        let (api, token) = CloudflareStub.api { request in
            let page = request.query.contains("page=2") ? 2 : 1
            let zone = page == 1 ? #"{"id":"z1","name":"one.com"}"# : #"{"id":"z2","name":"two.com"}"#
            return (
                200,
                #"{"success":true,"errors":[],"result":[\#(zone)],"result_info":{"page":\#(page),"total_pages":2}}"#
            )
        }
        let zones = try await api.zones(accountID: "acc")
        #expect(zones.map(\.name) == ["one.com", "two.com"])
        #expect(CloudflareStub.requests(token).allSatisfy { $0.query.contains("account.id=acc") })
    }

    @Test func theIngressListEndsWithACatchAll() async throws {
        let (api, token) = CloudflareStub.api { _ in CloudflareStub.ok("{}") }
        try await api.setIngress(accountID: "acc", tunnelID: "t1", rules: [
            IngressRule(hostname: "shop.example.com", service: "http://127.0.0.1:5100"),
        ])
        let request = try #require(CloudflareStub.requests(token).first)
        #expect(request.line == "PUT accounts/acc/cfd_tunnel/t1/configurations")
        let config = try #require(request.body?["config"] as? [String: Any])
        let ingress = try #require(config["ingress"] as? [[String: String]])
        #expect(ingress == [
            ["hostname": "shop.example.com", "service": "http://127.0.0.1:5100"],
            ["service": "http_status:404"],
        ])
    }

    @Test func accessAppsAllowTheListedPeople() async throws {
        let (api, token) = CloudflareStub.api { _ in CloudflareStub.ok(#"{"id":"app1"}"#) }
        let id = try await api.putAccessApp(
            accountID: "acc", appID: nil, hostname: "shop.example.com",
            access: ShareAccess(emails: ["ana@example.com"], emailDomains: ["team.dev"])
        )
        #expect(id == "app1")
        let request = try #require(CloudflareStub.requests(token).first)
        #expect(request.line == "POST accounts/acc/access/apps")
        #expect(request.body?["type"] as? String == "self_hosted")
        #expect(request.body?["domain"] as? String == "shop.example.com")
        let policy = try #require((request.body?["policies"] as? [[String: Any]])?.first)
        #expect(policy["decision"] as? String == "allow")
        let include = try #require(policy["include"] as? [[String: [String: String]]])
        #expect(include == [["email": ["email": "ana@example.com"]], ["email_domain": ["domain": "team.dev"]]])
    }

    @Test func accessFailuresSayHowToTurnOnZeroTrust() async throws {
        let (api, _) = CloudflareStub.api { _ in CloudflareStub.failure(400, code: 12130, "access.api.error.no_org") }
        do {
            _ = try await api.putAccessApp(
                accountID: "acc", appID: nil, hostname: "a.example.com", access: ShareAccess(emails: ["a@b.c"])
            )
            Issue.record("expected an error")
        } catch let error as CloudflareError {
            #expect(error == .accessUnavailable("access.api.error.no_org"))
            #expect(error.localizedDescription.contains(CloudflareAPI.zeroTrustDashboard))
        }
    }

    @Test func theCreateTokenLinkAsksForTheFourPermissions() throws {
        let url = CloudflareAPI.createTokenURL
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "to" }?.value == "/:account/api-tokens")
        let groups = try #require(items.first { $0.name == "permissionGroupKeys" }?.value)
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(groups.utf8)) as? [[String: String]])
        #expect(parsed.count == 4)
        #expect(parsed.contains(["key": "dns", "type": "edit"]))
        #expect(parsed.contains(["key": "zone", "type": "read"]))
        #expect(parsed.contains(["key": "access", "type": "edit"]))
    }
}

/// The account mode against the stub: connect, share on a name, unshare. launchd is faked and the connector is
/// reported as already running, so no cloudflared starts.
struct CloudflareDomainTests {
    /// A fake account with one zone and whatever DNS records the test sets up.
    final class Account: @unchecked Sendable {
        let lock = NSLock()
        var dns: [CloudflareDNSRecord] = []
        var tunnels: [CloudflareTunnel] = []
        var nextID = 0

        func handle(_ request: CloudflareStub.Request) -> (Int, String) {
            lock.withLock {
                nextID += 1
                switch request.line {
                case "GET accounts": return CloudflareStub.ok(#"[{"id":"acc","name":"Ana"}]"#)
                case "GET user/tokens/verify": return CloudflareStub.ok(#"{"status":"active"}"#)
                case "GET accounts/acc/cfd_tunnel":
                    let list = tunnels.map { #"{"id":"\#($0.id)","name":"\#($0.name)"}"# }.joined(separator: ",")
                    return CloudflareStub.ok("[\(list)]")
                case "POST accounts/acc/cfd_tunnel":
                    let name = request.body?["name"] as? String ?? ""
                    tunnels.append(CloudflareTunnel(id: "t1", name: name))
                    return CloudflareStub.ok(#"{"id":"t1","name":"\#(name)"}"#)
                case "GET zones/z1/dns_records":
                    return CloudflareStub.ok(Self.json(dns))
                case "POST zones/z1/dns_records":
                    let record = CloudflareDNSRecord(
                        id: "d\(nextID)", type: "CNAME", name: request.body?["name"] as? String ?? "",
                        content: request.body?["content"] as? String ?? "", comment: CloudflareAPI.marker
                    )
                    dns.append(record)
                    return CloudflareStub.ok(Self.json(record))
                case "POST accounts/acc/access/apps": return CloudflareStub.ok(#"{"id":"app\#(nextID)"}"#)
                default:
                    if request.method == "DELETE", request.path.hasPrefix("zones/z1/dns_records/") {
                        let id = String(request.path.split(separator: "/").last ?? "")
                        dns.removeAll { $0.id == id }
                    }
                    return CloudflareStub.ok(#"{"id":"ok"}"#)
                }
            }
        }

        static func json(_ value: some Encodable) -> String {
            (try? JSONEncoder().encode(value)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "null"
        }
    }

    struct Fixture {
        let paths: WarrenPaths
        let provider: CloudflareDomainShare
        let connection: CloudflareConnection
        let account: Account
        let token: String
    }

    private func setUp() throws -> Fixture {
        let paths = try WarrenPaths(root: temporaryDirectory("cf-domain"))
        let account = Account()
        let (api, token) = CloudflareStub.api { account.handle($0) }
        let tokens = MemoryTokenStore()
        let launch = FakeLaunch()
        launch.setLoaded(CloudflareDomainShare.label)
        let provider = CloudflareDomainShare(
            cloudflared: Cloudflared(paths: paths, launch: launch), tokens: tokens, makeAPI: { _ in api }
        )
        let connection = CloudflareConnection(paths: paths, tokens: tokens, makeAPI: { _ in api })
        return Fixture(paths: paths, provider: provider, connection: connection, account: account, token: token)
    }

    @Test func connectingKeepsTheTokenOutOfFilesAndReusesTheTunnel() async throws {
        let fixture = try setUp()
        let (paths, connection, account, token) = (fixture.paths, fixture.connection, fixture.account, fixture.token)
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let accounts = try await connection.accounts(token: " secret-token \n")
        #expect(accounts == [CloudflareAccountInfo(id: "acc", name: "Ana")])
        let first = try await connection.connect(token: " secret-token \n", account: accounts[0])
        #expect(first.tunnelID == "t1")
        #expect(connection.tokens.read() == "secret-token")
        #expect(try !String(contentsOf: paths.cloudflareFile, encoding: .utf8).contains("secret-token"))
        _ = try await connection.connect(token: "secret-token", account: accounts[0])
        #expect(account.tunnels.count == 1)
        #expect(CloudflareStub.requests(token).filter { $0.line == "POST accounts/acc/cfd_tunnel" }.count == 1)
        await connection.disconnect()
        #expect(connection.account == nil)
        #expect(connection.tokens.read() == nil)
    }

    @Test func sharingOnANameCreatesARecordAnAccessAppAndAnIngressRule() async throws {
        let fixture = try setUp()
        let (paths, provider, connection) = (fixture.paths, fixture.provider, fixture.connection)
        let (account, token) = (fixture.account, fixture.token)
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try await connection.connect(token: "t", account: CloudflareAccountInfo(id: "acc", name: "Ana"))
        let record = ShareRecord(
            siteID: "shop", kind: .cloudflareDomain, port: 5100, hostname: "shop.example.com", zoneID: "z1",
            access: ShareAccess(emails: ["ana@example.com"])
        )
        let live = try await provider.share(record)
        #expect(live.dnsRecordID != nil)
        #expect(live.accessAppID != nil)
        #expect(account.dns.map(\.content) == ["t1.cfargotunnel.com"])
        let lines = CloudflareStub.requests(token).map(\.line)
        #expect(lines.contains("PUT accounts/acc/cfd_tunnel/t1/configurations"))

        // Sharing again changes nothing at Cloudflare that already exists.
        try ShareStore(paths: paths).put(live)
        let again = try await provider.share(live)
        #expect(again.dnsRecordID == live.dnsRecordID)
        #expect(account.dns.count == 1)

        try await provider.unshare(again)
        #expect(account.dns.isEmpty)
        let removed = CloudflareStub.requests(token).map(\.line)
        #expect(removed.contains("PUT accounts/acc/access/apps/\(live.accessAppID ?? "")"))
        #expect(removed.contains("DELETE accounts/acc/access/apps/\(again.accessAppID ?? "")"))
        let lastIngress = try #require(CloudflareStub.requests(token).last { $0.path.hasSuffix("configurations") })
        let ingress = (lastIngress.body?["config"] as? [String: Any])?["ingress"] as? [[String: String]]
        #expect(ingress == [["service": "http_status:404"]])
    }

    @Test func aRecordWarrenDidNotCreateIsNeverReplaced() async throws {
        let fixture = try setUp()
        let (paths, provider, connection) = (fixture.paths, fixture.provider, fixture.connection)
        let (account, token) = (fixture.account, fixture.token)
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try await connection.connect(token: "t", account: CloudflareAccountInfo(id: "acc", name: "Ana"))
        account.dns = [CloudflareDNSRecord(id: "mine", type: "A", name: "shop.example.com", content: "192.0.2.1")]
        let record = ShareRecord(
            siteID: "shop", kind: .cloudflareDomain, port: 5100, hostname: "shop.example.com", zoneID: "z1"
        )
        await #expect(throws: CloudflareError.hostnameTaken(hostname: "shop.example.com", existing: "A 192.0.2.1")) {
            try await provider.share(record)
        }
        #expect(!CloudflareStub.requests(token).contains { $0.method != "GET" && $0.path.contains("dns_records") })

        // A CNAME someone made by hand that already points at the tunnel is used, but not deleted on unsharing.
        account.dns = [CloudflareDNSRecord(id: "hand", type: "CNAME", name: "shop.example.com",
                                           content: "t1.cfargotunnel.com")]
        let live = try await provider.share(record)
        #expect(live.dnsRecordID == nil)
        try await provider.unshare(live)
        #expect(account.dns.map(\.id) == ["hand"])
    }

    @Test func sharingNeedsAConnectedAccount() async throws {
        let fixture = try setUp()
        let (paths, provider) = (fixture.paths, fixture.provider)
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let record = ShareRecord(siteID: "s", kind: .cloudflareDomain, port: 5100, hostname: "s.x.com", zoneID: "z1")
        await #expect(throws: CloudflareError.notConnected) { try await provider.share(record) }
    }
}

/// `SiteSharing` with a stand-in provider: state, the proxy reload, and clean-up after a failure.
struct SiteSharingTests {
    final class FakeProvider: ShareProvider, @unchecked Sendable {
        let kind: ShareKind
        var fail = false
        var shared: [String] = []
        var unshared: [String] = []

        init(kind: ShareKind) {
            self.kind = kind
        }

        func share(_ record: ShareRecord) async throws -> ShareRecord {
            if fail {
                throw ShareError.timedOut(1)
            }
            shared.append(record.siteID)
            var live = record
            live.hostname = live.hostname ?? "random.trycloudflare.com"
            return live
        }

        func unshare(_ record: ShareRecord) async throws {
            unshared.append(record.siteID)
        }

        func status(of record: ShareRecord) -> ShareStatus {
            .live(url: record.url ?? "")
        }
    }

    private func site(_ id: String) -> ResolvedSite {
        ResolvedSite(id: id, path: "/x/\(id)", name: id, domains: ["\(id).test"], runtimes: [:], command: nil,
                     port: 3000, services: [:], problems: [], warnings: [])
    }

    @Test func sharingKeepsARecordAndReloadsTheProxy() async throws {
        let paths = try WarrenPaths(root: temporaryDirectory("sharing"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let quick = FakeProvider(kind: .cloudflareQuick)
        let domain = FakeProvider(kind: .cloudflareDomain)
        let reloads = Box(0)
        let sharing = SiteSharing(
            paths: paths, providers: [quick, domain], store: ShareStore(paths: paths, isFree: { _ in true }),
            proxyRunning: { true }, reloadProxy: { reloads.value += 1
                return []
            }
        )
        #expect(sharing.status(of: "a") == .off)
        let record = try await sharing.share(site("a"), ShareRequest(kind: .cloudflareQuick))
        #expect(record.port == 5100)
        #expect(sharing.status(of: "a") == .live(url: "https://random.trycloudflare.com"))
        #expect(reloads.value == 1)

        // Switching to a domain takes the quick link down first.
        try await sharing.share(
            site("a"),
            ShareRequest(kind: .cloudflareDomain, hostname: "a.example.com", zoneID: "z")
        )
        #expect(quick.unshared == ["a"])
        #expect(sharing.record(for: "a")?.hostname == "a.example.com")
        #expect(sharing.record(for: "a")?.port == 5100)

        try await sharing.stop("a")
        #expect(domain.unshared == ["a"])
        #expect(sharing.status(of: "a") == .off)
    }

    @Test func aFailedShareLeavesNoRecord() async throws {
        let paths = try WarrenPaths(root: temporaryDirectory("sharing-fail"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let quick = FakeProvider(kind: .cloudflareQuick)
        quick.fail = true
        let sharing = SiteSharing(
            paths: paths, providers: [quick], store: ShareStore(paths: paths, isFree: { _ in true }),
            proxyRunning: { true }, reloadProxy: { [] }
        )
        await #expect(throws: ShareError.timedOut(1)) {
            try await sharing.share(site("a"), ShareRequest(kind: .cloudflareQuick))
        }
        #expect(sharing.record(for: "a") == nil)
    }

    @Test func sharingNeedsTheProxy() async throws {
        let paths = try WarrenPaths(root: temporaryDirectory("sharing-proxy"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let sharing = SiteSharing(
            paths: paths, providers: [FakeProvider(kind: .cloudflareQuick)], proxyRunning: { false },
            reloadProxy: { [] }
        )
        await #expect(throws: ShareError.proxyNotRunning) {
            try await sharing.share(site("a"), ShareRequest(kind: .cloudflareQuick))
        }
    }
}
