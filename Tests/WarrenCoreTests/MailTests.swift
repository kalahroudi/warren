// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// Mail testing on Mailpit (spec 052).
struct MailTests {
    private let root: URL
    private let paths: WarrenPaths

    init() throws {
        root = try temporaryDirectory("mail")
        paths = WarrenPaths(root: root.appendingPathComponent("home"))
    }

    private func mailpit(port: Int = 1025, web: Int = 8025) -> ServiceRecipe {
        let release = ServiceCatalog.release(kind: .mailpit, line: nil)!
        let service = InstalledService(
            id: "mailpit", kind: .mailpit, version: release.version, port: port, webPort: web
        )
        return ServiceRecipe(service: service, paths: paths, launch: FakeLaunch())
    }

    private func install(_ kind: ServiceKind, port: Int, web: Int? = nil) throws {
        let release = ServiceCatalog.release(kind: kind, line: nil)!
        try ServiceStore(paths: paths).save(
            InstalledService(id: release.instanceID, kind: kind, version: release.version, port: port, webPort: web)
        )
    }

    /// Answers each request from a table and records what was asked.
    private final class FakeMailpit: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var requests: [String] = []
        var answers: [String: (Int, String)] = [:]

        var transport: MailpitAPI.Transport {
            { [self] request in
                let method = request.httpMethod ?? "GET"
                let path = request.url!.path + (request.url!.query.map { "?\($0)" } ?? "")
                lock.withLock { requests.append("\(method) \(path)") }
                let key = answers.keys.filter { path.hasPrefix($0) }.max { $0.count < $1.count }
                let (status, body) = key.flatMap { answers[$0] } ?? (404, "File not found")
                return (Data(body.utf8), status)
            }
        }
    }

    private static let message = """
    {"ID":"abc123","Subject":"Welcome <b>","From":{"Name":"Shop","Address":"shop@x.test"},
    "To":[{"Name":"","Address":"ana@x.test"}],"Date":"2026-12-16T09:00:00Z","Tags":["shop"],"Username":"shop",
    "Size":10,"Text":"hello","HTML":"<p>hello</p>","Attachments":[],"Inline":[{"PartID":"p1","FileName":"logo.png",
    "ContentType":"image/png","Size":4}]}
    """

    // MARK: Mailpit's flags

    @Test func mailpitFilesMailBySiteAndStaysOnLoopback() {
        let arguments = mailpit(port: 1026, web: 8026).instance.arguments
        #expect(arguments.contains("--tags-username"))
        #expect(arguments.contains("--smtp-auth-accept-any") && arguments.contains("--smtp-auth-allow-insecure"))
        #expect(arguments.contains("--allow-internal-http-requests"))
        #expect(arguments.contains("127.0.0.1:1026") && arguments.contains("127.0.0.1:8026"))
        // Nothing optional is on until the user turns it on.
        #expect(!arguments.contains("--smtp-relay-config") && !arguments.contains("--pop3"))
        #expect(!arguments.contains("--enable-spamassassin"))
        #expect(!arguments.contains { $0.hasPrefix("0.0.0.0") || $0.hasPrefix("[::]") })
    }

    @Test func relayPop3AndSpamAreAddedOnlyWhenTheyAreOn() throws {
        var settings = MailSettings()
        settings.relay = MailRelay(host: "smtp.example.com", allowedRecipients: "@example\\.com$")
        settings.pop3 = MailPOP3(port: 1111)
        settings.spam = true
        try settings.save(paths)
        let recipe = mailpit()
        let arguments = recipe.mailpitArguments(spamPort: 7830)
        let relay = try #require(arguments.firstIndex(of: "--smtp-relay-config"))
        #expect(arguments[relay + 1] == paths.mailRuntimeDirectory.appendingPathComponent("relay.yml").path)
        #expect(arguments.contains("127.0.0.1:1111"))
        #expect(arguments.contains("--pop3-auth-file"))
        #expect(arguments.contains("--enable-spamassassin") && arguments.contains("127.0.0.1:7830"))
        // Spam on in the settings but the scorer not running: Mailpit is not pointed at a port nobody answers on.
        #expect(!recipe.mailpitArguments(spamPort: nil).contains("--enable-spamassassin"))
    }

    @Test func spamScoringIsAnOptionalPinnedServiceThatListensOnLoopback() throws {
        let release = try #require(ServiceCatalog.release(kind: .spam, line: nil))
        #expect(release.instanceID == "spam" && release.version == "4.0.2")
        let service = InstalledService(id: "spam", kind: .spam, version: release.version, port: 7830)
        let recipe = ServiceRecipe(service: service, paths: paths, launch: FakeLaunch())
        let instance = recipe.instance
        #expect(instance.program == "/usr/bin/perl")
        #expect(instance.arguments.contains("--listen=127.0.0.1") && instance.arguments.contains("--port=7830"))
        #expect(instance.arguments.contains("--allowed-ips=127.0.0.1") && instance.arguments.contains("--local"))
        #expect(instance.readiness == .port(7830))
        _ = try recipe.preparation()
        let config = try String(contentsOf: recipe.spamSiteConfig.appendingPathComponent("local.cf"), encoding: .utf8)
        #expect(config.contains("dns_available no") && config.contains("report_safe 0"))
    }

    // MARK: .env

    @Test func aSiteIsFiledUnderItsOwnLoginAndTheUsersOwnMailSettingsAreKept() throws {
        let values = mailpit().environment(database: nil, site: "lucky-badger")
        #expect(values["MAIL_USERNAME"] == "lucky-badger" && values["MAIL_PASSWORD"] == "")
        #expect(mailpit().environment(database: nil)["MAIL_USERNAME"] == nil)

        let env = root.appendingPathComponent(".env")
        try Data("MAIL_MAILER=log\nMAIL_HOST=127.0.0.1\nMAIL_PORT=2525\nMAIL_USERNAME=null\nMAIL_PASSWORD=null\n".utf8)
            .write(to: env)
        let written = try EnvEditor.point(values.merging(["MAIL_PORT": "1026"]) { $1 }, file: env, example: nil,
                                          defaults: ServiceRecipe.wellKnownDefaults)
        #expect(Set(written).isSuperset(of: ["MAIL_USERNAME", "MAIL_PASSWORD", "MAIL_PORT", "MAIL_MAILER"]))
        let file = EnvFile(contentsOf: env)
        #expect(file["MAIL_USERNAME"] == "lucky-badger" && file["MAIL_PASSWORD"] == "")

        // A real provider is never touched.
        try Data("MAIL_MAILER=smtp\nMAIL_HOST=smtp.sendgrid.net\nMAIL_PORT=587\nMAIL_USERNAME=apikey\nMAIL_PASSWORD=SG.x\n".utf8)
            .write(to: env)
        try EnvEditor.point(values, file: env, example: nil, defaults: ServiceRecipe.wellKnownDefaults)
        let real = EnvFile(contentsOf: env)
        #expect(real["MAIL_HOST"] == "smtp.sendgrid.net" && real["MAIL_USERNAME"] == "apikey")
        #expect(real["MAIL_PASSWORD"] == "SG.x")
    }

    @Test func sitesWiredBeforeInboxesGetTheStepAgain() throws {
        let recipe = mailpit(port: 1025)
        let wanted = "MAIL_HOST=127.0.0.1\nMAIL_PORT=1025\nMAIL_USERNAME=shop\nMAIL_PASSWORD=\n"
        #expect(SetupPlanner.envPoints(EnvFile(wanted), at: recipe, site: "shop"))
        let old = "MAIL_HOST=127.0.0.1\nMAIL_PORT=1025\nMAIL_USERNAME=null\nMAIL_PASSWORD=null\n"
        #expect(!SetupPlanner.envPoints(EnvFile(old), at: recipe, site: "shop"))
        // A login the user chose counts as set.
        let own = "MAIL_HOST=127.0.0.1\nMAIL_PORT=1025\nMAIL_USERNAME=me\nMAIL_PASSWORD=\n"
        #expect(SetupPlanner.envPoints(EnvFile(own), at: recipe, site: "shop"))
    }

    @Test func siteIDsBecomeTagsMailpitKeeps() {
        #expect(MailTesting.tag(forSite: "lucky-badger") == "lucky-badger")
        #expect(MailTesting.tag(forSite: "a/b:c") == "abc")
    }

    // MARK: Secrets

    @Test func passwordsLiveInTheKeychainAndOnlyBrieflyInAFileOnlyTheUserCanRead() throws {
        let secrets = MailSecrets.memory()
        let mail = MailTesting(paths: paths, secrets: secrets)
        try mail.setRelay(
            MailRelay(host: "smtp.example.com", username: "me", allowedRecipients: "@example\\.com$"),
            password: "hunter2-relay"
        )
        let credentials = try mail.enablePOP3()
        let pop3Password = try #require(credentials.password)
        let again = try mail.enablePOP3()
        #expect(again.password == nil && again.port == credentials.port)

        // Neither password is in config, status or its JSON.
        let config = try String(contentsOf: paths.mailFile, encoding: .utf8)
        let status = try String(data: JSONEncoder().encode(mail.status()), encoding: .utf8) ?? ""
        for text in [config, status] {
            #expect(!text.contains("hunter2-relay") && !text.contains(pop3Password))
        }
        #expect(secrets.relayPassword.read() == "hunter2-relay" && secrets.pop3Password.read() == pop3Password)
        #expect(mail.status().relay?.passwordStored == true)

        // The files Mailpit reads exist only for its start.
        let manager = ServiceManager(paths: paths, launch: FakeLaunch(), mailSecrets: secrets)
        try install(.mailpit, port: 1025, web: 8025)
        let service = try manager.service("mailpit")
        try awaitSync { try await manager.prepareMailpit(service) { _ in } }
        let relayFile = MailRuntimeFiles.relay(paths)
        let pop3File = MailRuntimeFiles.pop3(paths)
        let relayText = try String(contentsOf: relayFile, encoding: .utf8)
        #expect(relayText.contains("host: 'smtp.example.com'") && relayText.contains("password: 'hunter2-relay'"))
        #expect(relayText.contains("allowed-recipients: '@example\\.com$'"))
        #expect(try String(contentsOf: pop3File, encoding: .utf8) == "warren:\(pop3Password)\n")
        for file in [relayFile, pop3File] {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
        MailRuntimeFiles.remove(paths)
        #expect(!FileManager.default.fileExists(atPath: relayFile.path))

        try mail.disablePOP3()
        try mail.clearRelay()
        #expect(secrets.pop3Password.read() == nil && secrets.relayPassword.read() == nil)
        #expect(mail.settings.relay == nil && mail.settings.pop3 == nil)
    }

    @Test func aRelayWithALoginAndNoStoredPasswordDoesNotStart() throws {
        let secrets = MailSecrets.memory()
        try MailSettings(relay: MailRelay(host: "smtp.example.com", username: "me")).save(paths)
        try install(.mailpit, port: 1025, web: 8025)
        let manager = ServiceManager(paths: paths, launch: FakeLaunch(), mailSecrets: secrets)
        let service = try manager.service("mailpit")
        #expect(throws: MailError.relayPasswordMissing) {
            try awaitSync { try await manager.prepareMailpit(service) { _ in } }
        }
    }

    @Test func relayYAMLQuotesWhatItWrites() {
        let yaml = MailRuntimeFiles.relayYAML(
            MailRelay(host: "h", username: "o'neil", security: .tls, subjectPrefix: "[TEST]"), password: "it's: #1"
        )
        #expect(yaml.contains("username: 'o''neil'") && yaml.contains("password: 'it''s: #1'"))
        #expect(yaml.contains("tls: true") && yaml.contains("starttls: false") && yaml.contains("subject-prefix: '[TEST]'"))
    }

    // MARK: Release

    @Test func releaseNeedsARelayAnAddressAndAllowedRecipients() async throws {
        try install(.mailpit, port: 1025, web: 8025)
        let fake = FakeMailpit()
        fake.answers["/api/v1/message/abc123/release"] = (200, "ok")
        let mail = MailTesting(paths: paths, secrets: .memory(), transport: fake.transport)

        await #expect(throws: MailError.noRelay) { try await mail.release("abc123", to: ["a@example.com"]) }
        try mail.setRelay(MailRelay(host: "smtp.example.com", allowedRecipients: "@example\\.com$"), password: nil)
        await #expect(throws: MailError.recipientsNeeded) { try await mail.release("abc123", to: []) }
        await #expect(throws: MailError.invalidAddress("not-an-address")) {
            try await mail.release("abc123", to: ["not-an-address"])
        }
        await #expect(throws: MailError.recipientNotAllowed("a@elsewhere.org")) {
            try await mail.release("abc123", to: ["a@example.com", "a@elsewhere.org"])
        }
        // Nothing reached Mailpit for any of the refusals.
        #expect(fake.requests.isEmpty)

        try await mail.release("abc123", to: ["a@example.com"])
        #expect(fake.requests == ["POST /api/v1/message/abc123/release"])
    }

    @Test func relayInputIsChecked() {
        let mail = MailTesting(paths: paths, secrets: .memory())
        #expect(throws: MailError.self) { try mail.setRelay(MailRelay(host: "bad host"), password: nil) }
        #expect(throws: MailError.self) { try mail.setRelay(MailRelay(host: "h", port: 0), password: nil) }
        #expect(throws: MailError.self) { try mail.setRelay(MailRelay(host: "h", allowedRecipients: "(["), password: nil) }
    }

    // MARK: Mailpit's API

    @Test func theApiAsksMailpitAndReadsItsAnswers() async throws {
        let fake = FakeMailpit()
        fake.answers["/api/v1/search"] = (200, """
        {"total":3,"messages_count":1,"tags":["shop"],"messages":[{"ID":"abc123","Subject":"Hi","Tags":["shop"],
        "From":{"Name":"","Address":"a@x.test"},"To":[],"Created":"2026-12-16T09:00:00Z","Size":5,"Attachments":0}]}
        """)
        fake.answers["/api/v1/message/abc123/link-check"] = (200, """
        {"Errors":1,"Links":[{"URL":"http://a.test/","StatusCode":404,"Status":"Not Found"}]}
        """)
        fake.answers["/api/v1/message/abc123/sa-check"] = (200, """
        {"IsSpam":true,"Error":"","Score":7.5,"Rules":[{"Name":"R","Description":"d","Score":2.5}]}
        """)
        fake.answers["/api/v1/message/bad/sa-check"] = (404, "File not found")
        fake.answers["/api/v1/message/abc123"] = (200, Self.message)
        let api = MailpitAPI(base: URL(string: "http://127.0.0.1:8025/")!, transport: fake.transport)

        let list = try await api.list(tag: "shop", query: "subject:hi")
        #expect(list.messages.map(\.id) == ["abc123"] && list.matching == 1 && list.total == 3)
        let search = try #require(fake.requests.first)
        #expect(search.contains("/api/v1/search") && search.contains("tag:%22shop%22") || search.contains("tag:\"shop\""))

        let links = try await api.linkCheck("abc123")
        #expect(links.errors == 1 && links.links.first?.statusCode == 404)
        let spam = try await api.spamCheck("abc123")
        #expect(spam.isSpam && spam.score == 7.5 && spam.rules.first?.name == "R")
        await #expect(throws: MailError.invalidID("../x")) { try await api.message("../x") }
        let message = try await api.message("abc123")
        #expect(message.inline.first?.partID == "p1")
    }

    @Test func unknownIDsAreNotFoundAndSpamOffIsSaidPlainly() async throws {
        let fake = FakeMailpit()
        fake.answers["/api/v1/message/abc123/sa-check"] = (404, "File not found")
        fake.answers["/api/v1/message/abc123"] = (200, Self.message)
        let api = MailpitAPI(base: URL(string: "http://127.0.0.1:8025/")!, transport: fake.transport)
        await #expect(throws: MailError.spamOff) { try await api.spamCheck("abc123") }
        await #expect(throws: MailError.notFound("message nope")) { try await api.spamCheck("nope") }
    }

    // MARK: Sharing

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

    private func router(_ fake: FakeMailpit, now: @escaping @Sendable () -> Date = { Date() }) -> MailShareRouter {
        MailShareRouter(
            shares: MailShares(paths: paths), id: "s1",
            api: { MailpitAPI(base: URL(string: "http://127.0.0.1:8025/")!, transport: fake.transport) }, now: now
        )
    }

    @Test func aSharedLinkOnlyReadsTheMessagesItWasMadeFor() async throws {
        let record = try share(.messages(["abc123"]))
        #expect(record.url == "https://x.trycloudflare.com/tok-ABC_123/")
        let fake = FakeMailpit()
        fake.answers["/api/v1/message/abc123/headers"] = (200, "{\"Subject\":[\"Welcome\"]}")
        fake.answers["/api/v1/message/abc123/raw"] = (200, "RAW")
        fake.answers["/api/v1/message/abc123/part/p1"] = (200, "PNG")
        fake.answers["/api/v1/message/abc123"] = (200, Self.message)
        fake.answers["/api/v1/message/other"] = (200, Self.message.replacingOccurrences(of: "abc123", with: "other"))
        fake.answers["/view/abc123.html"] = (
            200, "<html><head></head><img src=\"/api/v1/message/abc123/part/p1\"></html>"
        )
        let router = router(fake)

        let index = await router.reply(method: "GET", target: "/tok-ABC_123/")
        let list = String(decoding: index.body, as: UTF8.self)
        #expect(index.status == 200 && list.contains("/tok-ABC_123/m/abc123"))
        // The subject is mail from outside: it is escaped.
        #expect(list.contains("Welcome &lt;b&gt;") && !list.contains("Welcome <b>"))
        #expect(await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123").status == 200)
        let html = await router.reply(method: "GET", target: "/tok-ABC_123/m/abc123/html")
        let body = String(decoding: html.body, as: UTF8.self)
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
        let fake = FakeMailpit()
        fake.answers["/api/v1/search"] = (200, """
        {"total":1,"messages_count":1,"tags":["shop"],"messages":[{"ID":"abc123","Subject":"Hi","Tags":["shop"]}]}
        """)
        fake.answers["/api/v1/message/abc123"] = (200, Self.message)
        fake.answers["/api/v1/message/mine"] = (200, Self.message.replacingOccurrences(of: "\"shop\"]", with: "\"private\"]")
            .replacingOccurrences(of: "abc123", with: "mine"))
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
        let fake = FakeMailpit()
        fake.answers["/api/v1/message/abc123"] = (200, Self.message)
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
        #expect(String(decoding: data, as: UTF8.self).contains("Welcome &lt;b&gt;"))
        var post = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/tok-ABC_123/m/abc123")))
        post.httpMethod = "DELETE"
        let (_, denied) = try await URLSession(configuration: .ephemeral).data(for: post)
        #expect((denied as? HTTPURLResponse)?.statusCode == 405)
    }

    // MARK: Agents

    @Test func agentsReadFreelyAndAlwaysAskBeforeMailLeavesTheMac() {
        for name in ["mail_status", "mail_list", "mail_show", "mail_links", "mail_html_check", "mail_spam"] {
            #expect(AgentTool.named(name)?.group == .inspect)
        }
        #expect(AgentTool.named("mail_release")?.group == .mail)
        #expect(AgentTool.named("mail_pop3")?.group == .mail)
        #expect(AgentTool.named("mail_share")?.group == .share)
        #expect(AgentToolGroup.mail.choices == [.ask, .off])
        #expect(AgentToolGroup.mail.defaultPolicy == .ask)
    }
}

/// Runs async work from a synchronous test body.
private func awaitSync(_ work: @escaping @Sendable () async throws -> Void) throws {
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    Task {
        do {
            try await work()
        } catch {
            box.error = error
        }
        done.signal()
    }
    done.wait()
    if let error = box.error {
        throw error
    }
}

private final class ResultBox: @unchecked Sendable {
    var error: Error?
}
