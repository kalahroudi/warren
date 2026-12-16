// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Shared mail links (spec 052).
struct MailShareTests {
    private let paths: WarrenPaths

    init() throws {
        paths = try WarrenPaths(root: temporaryDirectory("mailshare").appendingPathComponent("home"))
    }

    @Test func durationsAreBounded() throws {
        #expect(try MailShares.duration("30m") == 1800)
        #expect(try MailShares.duration("24h") == 86400)
        #expect(try MailShares.duration("30d") == 30 * 86400)
        for bad in ["", "31d", "0h", "h", "5", "-1d", "1w"] {
            #expect(throws: MailError.invalidExpiry(bad)) { try MailShares.duration(bad) }
        }
    }

    private func share(_ scope: MailShareScope, expires: TimeInterval = 3600) throws -> MailShareRecord {
        let record = MailShareRecord(
            id: "s1", token: "tok-ABC_123", scope: scope, created: Date(),
            expires: Date().addingTimeInterval(expires), port: 5150, hostname: "x.trycloudflare.com"
        )
        try MailShares(paths: paths).put(record)
        return record
    }

    private func router(_ fake: MailpitStub, now: @escaping @Sendable () -> Date = { Date() }) -> MailShareRouter {
        MailShareRouter(
            shares: MailShares(paths: paths), id: "s1",
            api: { MailpitAPI(base: URL(string: "http://127.0.0.1:8025/")!, transport: fake.transport) }, now: now
        )
    }

    @Test func aSharedLinkOnlyReadsTheMessagesItWasMadeFor() async throws {
        let record = try share(.messages(["abc123"]))
        #expect(record.url == "https://x.trycloudflare.com/tok-ABC_123/")
        let fake = MailpitStub()
        fake.answers["/api/v1/message/abc123/headers"] = (200, "{\"Subject\":[\"Welcome\"]}")
        fake.answers["/api/v1/message/abc123/raw"] = (200, "RAW")
        fake.answers["/api/v1/message/abc123/part/p1"] = (200, "PNG")
        fake.answers["/api/v1/message/abc123"] = (200, MailpitStub.message)
        fake.answers["/api/v1/message/other"] = (
            200,
            MailpitStub.message.replacingOccurrences(of: "abc123", with: "other")
        )
        fake.answers["/view/abc123.html"] = (
            200, "<html><head></head><img src=\"/api/v1/message/abc123/part/p1\"></html>"
        )
        let router = router(fake)

        let index = await router.reply(method: "GET", target: "/tok-ABC_123/")
        let list = (String(bytes: index.body, encoding: .utf8) ?? "")
        #expect(index.status == 200 && list.contains("/tok-ABC_123/m/abc123"))
        // The subject is mail from outside: it is escaped.
        #expect(list.contains("Welcome &lt;b&gt;") && !list.contains("Welcome <b>"))
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123").status == 200)
        let html = await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123/html")
        let body = (String(bytes: html.body, encoding: .utf8) ?? "")
        #expect(body.contains("/tok-ABC_123/m/abc123/part/p1") && body.contains("<base target=\"_blank\">"))
        #expect(!body.contains("/api/v1/"))
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123/headers").status == 200)
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123/source").status == 200)
        let part = await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123/part/p1")
        #expect(part.status == 200 && part.contentType == "image/png")

        // Another message, a wrong token and odd paths all look like nothing is there.
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/other").status == 404)
        #expect(await router.reply(method: "GET", target: "/wrong/").status == 404)
        #expect(await router.reply(method: "GET", target: "/").status == 404)
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/api/v1/messages").status == 404)
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/../x").status == 404)

        // It is read-only: nothing but GET gets through, and Mailpit only ever sees GETs.
        for method in ["POST", "PUT", "DELETE", "PATCH"] {
            #expect(await router.reply(method: method, target: "/tok-ABC_123/m/abc123/release").status == 405)
        }
        #expect(fake.requests.allSatisfy { $0.hasPrefix("GET ") })
        #expect(!fake.requests.contains { $0.contains("release") || $0.contains("/api/v1/messages?") })
    }

    @Test func aSharedInboxFollowsItsTagAndALinkEndsWhenStoppedOrExpired() async throws {
        let record = try share(.tag("shop"))
        let fake = MailpitStub()
        fake.answers["/api/v1/search"] = (200, """
        {"total":1,"messages_count":1,"tags":["shop"],"messages":[{"ID":"abc123","Subject":"Hi","Tags":["shop"]}]}
        """)
        fake.answers["/api/v1/message/abc123"] = (200, MailpitStub.message)
        fake.answers["/api/v1/message/mine"] = (
            200,
            MailpitStub.message.replacingOccurrences(of: "\"shop\"]", with: "\"private\"]")
                .replacingOccurrences(of: "abc123", with: "mine")
        )
        let router = router(fake)
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/").status == 200)
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123").status == 200)
        // Another site's message is not in this inbox.
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/mine").status == 404)

        let late = self.router(fake, now: { record.expires.addingTimeInterval(1) })
        #expect(await late.reply(method: "GET", target: "/tok-ABC_123/").status == 410)

        // Stopping the share ends access at once, before any job has exited.
        try MailShares(paths: paths).remove(id: "s1")
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/").status == 404)
    }

    @Test func theShareServerAnswersOnLoopbackOnly() async throws {
        _ = try share(.messages(["abc123"]))
        let fake = MailpitStub()
        fake.answers["/api/v1/message/abc123"] = (200, MailpitStub.message)
        let port = try freeLoopbackPort()
        let server = MailShareServer(router: router(fake), port: port)
        try server.start()
        defer { server.stop() }
        try await waitUntil(seconds: 5) { PortCheck.isListening(port) }
        let (data, response) = try await URLSession(configuration: .ephemeral)
            .data(from: #require(URL(string: "http://127.0.0.1:\(port)/tok-ABC_123/m/abc123")))
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(http.value(forHTTPHeaderField: "X-Robots-Tag")?.contains("noindex") == true)
        #expect(http.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true)
        #expect((String(bytes: data, encoding: .utf8) ?? "").contains("Welcome &lt;b&gt;"))
        var post = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/tok-ABC_123/m/abc123")))
        post.httpMethod = "DELETE"
        let (_, denied) = try await URLSession(configuration: .ephemeral).data(for: post)
        #expect((denied as? HTTPURLResponse)?.statusCode == 405)
    }
}
