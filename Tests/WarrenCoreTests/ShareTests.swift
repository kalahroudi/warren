// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct ShareStateTests {
    @Test func aQuickLinkIsReadFromCloudflaredsLog() {
        let log = """
        2026-11-30T11:31:23Z INF Requesting new quick Tunnel on trycloudflare.com...
        2026-11-30T11:31:29Z INF +--------------------------------------------------------------------------+
        2026-11-30T11:31:29Z INF |  Your quick Tunnel has been created! Visit it at (it may take some time):  |
        2026-11-30T11:31:29Z INF |  https://via-damaged-lamp-warned.trycloudflare.com                       |
        2026-11-30T11:31:33Z INF Registered tunnel connection connIndex=0 location=lhr14 protocol=quic
        """
        #expect(CloudflareQuickShare.quickURL(in: log) == "https://via-damaged-lamp-warned.trycloudflare.com")
        #expect(Cloudflared.isConnected(log))
        #expect(CloudflareQuickShare.quickURL(in: "INF Requesting new quick Tunnel on trycloudflare.com...") == nil)
        #expect(CloudflareQuickShare.quickURL(in: "failed to reach https://api.trycloudflare.com/tunnel") == nil)
    }

    @Test func theLastErrorInTheLogBecomesTheCause() {
        let log = """
        2026-11-30T11:31:23Z INF Starting tunnel
        2026-11-30T11:31:24Z ERR failed to request quick Tunnel: Post "https://api.trycloudflare.com/tunnel": EOF
        2026-11-30T11:31:25Z INF Retrying
        """
        #expect(Cloudflared
            .lastError(log) == #"failed to request quick Tunnel: Post "https://api.trycloudflare.com/tunnel": EOF"#)
        #expect(Cloudflared.lastError("INF all good") == nil)
        #expect(!Cloudflared.isConnected("INF all good"))
    }

    @Test func accessListsAreParsedFromWhatTheUserTyped() {
        let access = ShareAccess.parse("Ana@Example.com, bo@x.io; @team.dev other.org nonsense")
        #expect(access.emails == ["ana@example.com", "bo@x.io"])
        #expect(access.emailDomains == ["team.dev", "other.org"])
        #expect(access.text == "ana@example.com, bo@x.io, @team.dev, @other.org")
        #expect(ShareAccess.parse(access.text) == access)
        #expect(ShareAccess.parse("  ").isOpen)
    }

    @Test func sharePortsAreFreeKeptPerSiteAndClearOfSitePorts() throws {
        let paths = try WarrenPaths(root: temporaryDirectory("share-ports"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let taken = Box<Set<Int>>([5100])
        let store = ShareStore(paths: paths, isFree: { port in !taken.value.contains(port) })
        #expect(ShareStore.portRange.lowerBound > SitePorts.range.upperBound)
        let first = try store.port(for: "a")
        #expect(first == 5101)
        try store.put(ShareRecord(siteID: "a", kind: .cloudflareQuick, port: first))
        #expect(try store.port(for: "b") == 5102)
        #expect(try store.port(for: "a") == 5101)
        // Unsharing keeps the port for the site; a later share gets the same one while it is free.
        try store.remove("a")
        #expect(try store.port(for: "a") == 5101)
        taken.value.insert(5101)
        #expect(try store.port(for: "a") == 5103)
        store.forget("a")
        #expect(store.load().ports["a"] == nil)
    }

    @Test func recordsAndTheAccountRoundTripWithoutSecrets() throws {
        let paths = try WarrenPaths(root: temporaryDirectory("share-state"))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let store = ShareStore(paths: paths, isFree: { _ in true })
        let record = ShareRecord(
            siteID: "shop", kind: .cloudflareDomain, port: 5100, hostname: "shop.example.com", zoneID: "z1",
            access: ShareAccess(emails: ["ana@example.com"]), dnsRecordID: "d1", accessAppID: "a1"
        )
        try store.put(record)
        #expect(ShareStore(paths: paths).record(for: "shop") == record)
        #expect(store.sharePorts() == ["shop": 5100])
        let account = CloudflareAccount(accountID: "acc", accountName: "Ana", tunnelID: "t1", tunnelName: "warren-mac")
        try account.save(paths)
        #expect(CloudflareAccount.load(paths) == account)
        let files = try String(contentsOf: paths.sharesFile, encoding: .utf8)
            + String(contentsOf: paths.cloudflareFile, encoding: .utf8)
        #expect(!files.lowercased().contains("token"))
    }

    @Test func tunnelNamesAreMadeFromTheMacsName() {
        #expect(CloudflareConnection.tunnelName(host: "Anas-MacBook-Pro.local") == "warren-anas-macbook-pro")
        #expect(CloudflareConnection.tunnelName(host: "Zoë’s Mac") == "warren-zo--s-mac")
        #expect(CloudflareConnection.tunnelName(host: "---") == "warren-mac")
    }

    @Test func hostNamesAreChecked() throws {
        #expect(try SiteSharing.validated(" Shop.Example.com ") == "shop.example.com")
        #expect(throws: ShareError.noHostname) { try SiteSharing.validated("") }
        #expect(throws: ShareError.invalidHostname("shop")) { try SiteSharing.validated("shop") }
        #expect(throws: ShareError.invalidHostname("a_b.example.com")) { try SiteSharing.validated("a_b.example.com") }
        #expect(throws: ShareError.invalidHostname("-a.example.com")) { try SiteSharing.validated("-a.example.com") }
    }
}

struct ShareCaddyTests {
    private let paths = WarrenPaths(root: URL(fileURLWithPath: "/tmp/wh"))

    private func site(_ id: String, port: Int?) -> ResolvedSite {
        ResolvedSite(
            id: id, path: "/x/\(id)", name: id, domains: ["\(id).test"], runtimes: [:],
            command: nil, port: port, services: [:], problems: [], warnings: []
        )
    }

    private func servers(_ plan: ProxyPlan) throws -> [String: [String: Any]] {
        let config = try #require(JSONSerialization.jsonObject(with: Data(plan.configJSON.utf8)) as? [String: Any])
        let apps = try #require(config["apps"] as? [String: Any])
        let http = try #require(apps["http"] as? [String: Any])
        return try #require(http["servers"] as? [String: [String: Any]])
    }

    @Test func aSharedSiteGetsAPlainLoopbackServerThatTrustsCloudflared() throws {
        let plan = try CaddyConfig.plan(
            sites: [site("a", port: 3000), site("b", port: nil)], ports: ProxyPorts(), paths: paths,
            shares: ["a": 5100, "b": 5101, "gone": 5102]
        )
        let servers = try servers(plan)
        #expect(Set(servers.keys) == ["warren", "warren-http", "share-a", "share-b"])
        let shared = try #require(servers["share-a"])
        #expect(shared["listen"] as? [String] == ["127.0.0.1:5100"])
        #expect((shared["automatic_https"] as? [String: Any])?["disable"] as? Bool == true)
        let trusted = try #require(shared["trusted_proxies"] as? [String: Any])
        #expect(trusted["ranges"] as? [String] == ["127.0.0.1/32", "::1/128"])
        // A dev server sees its local name, so host checks such as Vite's pass.
        let proxy = try #require(((shared["routes"] as? [[String: Any]])?.first?["handle"] as? [[String: Any]])?.first)
        let headers = (proxy["headers"] as? [String: Any])?["request"] as? [String: Any]
        #expect((headers?["set"] as? [String: [String]])?["Host"] == ["a.test"])
        // A stopped site answers with the not-running page on its share port too.
        let stopped = try #require(servers["share-b"])
        let route = try #require((stopped["routes"] as? [[String: Any]])?.first)
        let handler = try #require((route["handle"] as? [[String: Any]])?.first)
        #expect(handler["status_code"] as? Int == 503)
    }

    @Test func noSharesMeansNoExtraServers() throws {
        let plan = try CaddyConfig.plan(sites: [site("a", port: 3000)], ports: ProxyPorts(), paths: paths)
        #expect(try Set(servers(plan).keys) == ["warren", "warren-http"])
        #expect(!plan.configJSON.contains("Host"))
    }

    @Test func sharedPHPIsToldTheRequestWasHTTPS() throws {
        let local = CaddyConfig.handlers(for: .php(socket: "/run/a.sock", root: "/srv/a/public"))
        let shared = CaddyConfig.handlers(for: .php(socket: "/run/a.sock", root: "/srv/a/public"), sharedAs: "a.test")
        let localJSON = try String(bytes: JSONSerialization.data(withJSONObject: local), encoding: .utf8) ?? ""
        let sharedJSON = try String(
            bytes: JSONSerialization.data(withJSONObject: shared, options: [.sortedKeys]), encoding: .utf8
        ) ?? ""
        #expect(!localJSON.contains("HTTPS"))
        #expect(sharedJSON.contains(#""env":{"HTTPS":"on","REQUEST_SCHEME":"https","SERVER_PORT":"443"}"#))
        // PHP keeps the public Host, so the application builds links to the public name.
        #expect(!sharedJSON.contains("\"Host\""))
    }
}
