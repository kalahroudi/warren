// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// The real Mailpit 1.33.0, started with the flags Warren builds from its settings, against stand-in servers for the
/// relay and for SpamAssassin. Downloads Mailpit (pinned and checked). Off by default.
/// Run with `WARREN_INTEGRATION=1 swift test --filter MailIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_INTEGRATION"] == "1"))
struct MailIntegrationTests {
    /// Accepts any SMTP session and appends each message's envelope and data to a file.
    private static let relayScript = """
    import socketserver, sys
    class H(socketserver.StreamRequestHandler):
        def handle(self):
            w = lambda s: (self.wfile.write((s + "\\r\\n").encode()), self.wfile.flush())
            w("220 relay ready"); rcpt = []
            while True:
                line = self.rfile.readline().decode().rstrip()
                if not line: return
                u = line.upper()
                if u.startswith("EHLO") or u.startswith("HELO"): w("250 relay")
                elif u.startswith("MAIL"): w("250 ok")
                elif u.startswith("RCPT"): rcpt.append(line); w("250 ok")
                elif u.startswith("DATA"):
                    w("354 go"); data = []
                    while True:
                        l = self.rfile.readline().decode()
                        if l.rstrip("\\r\\n") == ".": break
                        data.append(l)
                    open(sys.argv[2], "a").write("ENVELOPE " + " ".join(rcpt) + "\\n" + "".join(data) + "=====\\n")
                    w("250 queued")
                elif u.startswith("QUIT"): w("221 bye"); return
                else: w("250 ok")
    socketserver.TCPServer.allow_reuse_address = True
    socketserver.TCPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
    """

    private static let spamdScript = """
    import socketserver, sys
    class H(socketserver.StreamRequestHandler):
        def handle(self):
            self.rfile.readline()
            hdrs = {}
            while True:
                l = self.rfile.readline()
                if l in (b"\\r\\n", b"\\n", b""): break
                k, _, v = l.decode().partition(":"); hdrs[k.strip().lower()] = v.strip()
            self.rfile.read(int(hdrs.get("content-length", "0")))
            report = ("\\nContent analysis details:   (7.5 points, 5.0 required)\\n\\n pts rule name              description\\n"
                      "---- ---------------------- --------------------------------------------------\\n"
                      " 2.5 FAKE_RULE_ONE          Fake rule one\\n 5.0 FAKE_RULE_TWO          Fake rule two\\n")
            head = "SPAMD/1.1 0 EX_OK\\r\\nContent-length: %d\\r\\nSpam: True ; 7.5 / 5.0\\r\\n\\r\\n"
            self.wfile.write((head % len(report.encode()) + report).encode())
    socketserver.TCPServer.allow_reuse_address = True
    socketserver.TCPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
    """

    private static let sendScript = """
    import smtplib, sys
    from email.message import EmailMessage
    port, user, subject, link = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
    m = EmailMessage(); m["From"] = "shop@x.test"; m["To"] = "ana@x.test"; m["Subject"] = subject
    m["X-Sugar-View"] = "emails.welcome"; m["X-Sugar-Mailable"] = "App\\\\Mail\\\\Welcome"
    html = '<p>hi <a href="%s">a link</a> and <a href="%s/nope">a dead one</a></p>' % (link, link)
    m.set_content("hello"); m.add_alternative(html, subtype="html")
    s = smtplib.SMTP("127.0.0.1", port)
    if user != "-": s.login(user, "")
    s.send_message(m); s.quit()
    """

    private func python(_ script: String, _ arguments: [String], in folder: URL, name: String) throws -> Process {
        let file = folder.appendingPathComponent(name)
        try Data(script.utf8).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", file.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    @Test func aSiteIsFiledScoredCheckedReleasedAndReadOverPOP3() async throws {
        let root = URL(fileURLWithPath: "/tmp/wmi-\(UUID().uuidString.prefix(6).lowercased())", isDirectory: true)
        let paths = WarrenPaths(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let secrets = MailSecrets.memory()

        // Mailpit, from the pinned release.
        let manager = ServiceManager(paths: paths, launch: FakeLaunch(), mailSecrets: secrets)
        var service = try await manager.install(.mailpit)
        service.port = try freeLoopbackPort()
        service.webPort = try freeLoopbackPort()
        try manager.store.save(service)

        // Stand-ins for the relay and for SpamAssassin.
        let relayPort = try freeLoopbackPort()
        let spamPort = try freeLoopbackPort()
        let relayed = root.appendingPathComponent("relayed.txt")
        let relay = try python(Self.relayScript, [String(relayPort), relayed.path], in: root, name: "relay.py")
        let spamd = try python(Self.spamdScript, [String(spamPort)], in: root, name: "spamd.py")
        defer {
            relay.terminate()
            spamd.terminate()
        }

        let mail = MailTesting(paths: paths, secrets: secrets, manager: manager)
        try mail.setRelay(
            MailRelay(host: "127.0.0.1", port: relayPort, security: .none, allowedRecipients: "@example\\.com$"),
            password: nil
        )
        let pop3 = try mail.enablePOP3()
        let password = try #require(pop3.password)
        var settings = mail.settings
        settings.spam = true
        try settings.save(paths)

        // Start Mailpit with the arguments Warren builds, the login files written the way a start writes them.
        try await manager.prepareMailpit(service) { _ in }
        let recipe = manager.recipe(service)
        let arguments = recipe.mailpitArguments(spamPort: spamPort)
        try FileManager.default.createDirectory(at: recipe.data, withIntermediateDirectories: true)
        let mailpit = Process()
        mailpit.executableURL = URL(fileURLWithPath: recipe.instance.program)
        mailpit.arguments = arguments
        mailpit.standardOutput = FileHandle.nullDevice
        mailpit.standardError = FileHandle.nullDevice
        try mailpit.run()
        defer { mailpit.terminate() }
        let web = try #require(service.webPort)
        try await waitUntil(seconds: 20) { PortCheck.isListening(web) && PortCheck.isListening(pop3.port) }
        // Mailpit has read its login files by now; Warren removes them.
        MailRuntimeFiles.remove(paths)
        #expect(!FileManager.default.fileExists(atPath: paths.mailRuntimeDirectory.path))

        // Mail from two sites, and one with no login at all.
        let link = "http://127.0.0.1:\(web)"
        for (user, subject) in [("shop", "Welcome"), ("blog", "Digest"), ("-", "Untagged")] {
            let send = try python(
                Self.sendScript,
                [String(service.port), user, subject, link],
                in: root,
                name: "send.py"
            )
            send.waitUntilExit()
            #expect(send.terminationStatus == 0, "\(subject) was not accepted")
        }
        let api = try mail.api()
        #expect(try await api.list().total == 3)
        let shop = try await api.list(tag: MailTesting.tag(forSite: "shop"))
        #expect(shop.messages.map(\.subject) == ["Welcome"] && shop.messages.first?.tags == ["shop"])
        #expect(try await api.list(tag: "blog").messages.map(\.subject) == ["Digest"])
        let id = try #require(shop.messages.first?.id)

        // Views and the inspector headers.
        let message = try await api.message(id)
        #expect(message.text.contains("hello") && message.html.contains("a link") && message.username == "shop")
        let headers = try await api.headers(id)
        #expect(headers["X-Sugar-View"] == ["emails.welcome"] && headers["X-Sugar-Mailable"] != nil)
        #expect(try await api.source(id).contains("Subject: Welcome"))

        // Link check: the live link answers, the dead one does not. Local addresses are allowed.
        let links = try await api.linkCheck(id)
        #expect(links.links.count == 2 && links.errors == 1)
        #expect(links.links.contains { $0.url == link && $0.statusCode == 200 })
        #expect(links.links.contains { $0.url.hasSuffix("/nope") && $0.statusCode == 404 })

        // HTML check and spam score.
        let html = try await api.htmlCheck(id)
        #expect(html.total.tests > 0 && !html.platforms.isEmpty)
        let spam = try await api.spamCheck(id)
        #expect(spam.isSpam && spam.score == 7.5 && spam.rules.map(\.name) == ["FAKE_RULE_ONE", "FAKE_RULE_TWO"])

        // Release: to an allowed address it reaches the relay, and Mailpit itself refuses the others.
        try await mail.release(id, to: ["ana@example.com"])
        try await waitUntil(seconds: 10) {
            (try? String(contentsOf: relayed, encoding: .utf8))?.contains("=====") == true
        }
        let sent = try String(contentsOf: relayed, encoding: .utf8)
        #expect(sent.contains("ana@example.com") && sent.contains("Subject: Welcome"))
        await #expect(throws: MailError.self) { try await api.release(id, to: ["ana@elsewhere.org"]) }
        let afterRefusal = try String(contentsOf: relayed, encoding: .utf8)
        #expect(afterRefusal.components(separatedBy: "ENVELOPE").count == 2, "only the allowed release was relayed")

        // POP3: the generated login reads the inbox; a wrong one does not.
        let read = try Shell.run("/usr/bin/python3", ["-I", "-c", """
        import poplib
        p = poplib.POP3("127.0.0.1", \(pop3.port)); p.user("warren"); p.pass_("\(password)"); print(p.stat()[0]); p.quit()
        """])
        #expect(read.status == 0 && read.output.trimmingCharacters(in: .whitespacesAndNewlines) == "3")
        let wrong = try Shell.run("/usr/bin/python3", ["-I", "-c", """
        import poplib
        p = poplib.POP3("127.0.0.1", \(pop3.port)); p.user("warren"); p.pass_("nope")
        """])
        #expect(wrong.status != 0)

        try await checkShares(paths: paths, mail: mail, api: api, id: id)
    }

    /// Sharing: a real read-only server in front of the real Mailpit, then Warren's own job.
    private func checkShares(paths: WarrenPaths, mail: MailTesting, api: MailpitAPI, id: String) async throws {
        let shares = MailShares(paths: paths)
        let record = try MailShareRecord(
            id: "it1", token: "integration-token", scope: .tag("shop"), created: Date(),
            expires: Date().addingTimeInterval(600), port: freeLoopbackPort(), hostname: "example.trycloudflare.com"
        )
        try shares.put(record)
        let server = MailShareServer(router: MailShareRouter(shares: shares, id: "it1", api: { try mail.api() }),
                                     port: record.port)
        try server.start()
        defer { server.stop() }
        try await waitUntil(seconds: 5) { PortCheck.isListening(record.port) }
        let session = URLSession(configuration: .ephemeral)
        let base = "http://127.0.0.1:\(record.port)/integration-token"
        let (index, _) = try await session.data(from: #require(URL(string: base + "/")))
        #expect((String(bytes: index, encoding: .utf8) ?? "").contains("Welcome"))
        #expect(!(String(bytes: index, encoding: .utf8) ?? "").contains("Digest"))
        let blog = try #require(try await api.list(tag: "blog").messages.first)
        let (_, hidden) = try await session.data(from: #require(URL(string: "\(base)/m/\(blog.id)")))
        #expect((hidden as? HTTPURLResponse)?.statusCode == 404)
        let (_, other) = try await session.data(from: #require(URL(string: "http://127.0.0.1:\(record.port)/guess/")))
        #expect((other as? HTTPURLResponse)?.statusCode == 404)

        // Warren's own `warren mail serve-share` job under launchd, with the tunnel replaced by a stand-in: the link
        // is served on its loopback port, refuses writes, and ends when stopped. (The quick tunnel itself is the one
        // sites use; it is not run here.)
        let program = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/warren")
        try #require(
            FileManager.default.isExecutableFile(atPath: program.path),
            "build the CLI first: swift build --product warren"
        )
        let sharing = MailShareService(paths: paths, tunnel: StandInTunnel(), program: { program }, timeout: 20)
        let shared = try await sharing.share(.messages([id]), lifetime: 300)
        let jobPort = shared.port
        let jobURL = "http://127.0.0.1:\(jobPort)/\(shared.token)/"
        let fetched = try await fetch(jobURL, within: 20)
        #expect(fetched.contains("Welcome") && !fetched.contains("Digest"))
        let page = try await fetch(jobURL + "m/\(id)", within: 10)
        #expect(page.contains("Welcome") && page.contains("shop@x.test"))
        let blocked = try Shell.run(
            "/usr/bin/curl",
            ["-s", "-o", "/dev/null", "-w", "%{http_code}", "-X", "DELETE", "-m", "10",
             jobURL + "m/\(id)"]
        )
        #expect(blocked.output == "405")
        try await sharing.stop(shared.id)
        #expect(sharing.all.map(\.id) == ["it1"])
        #expect(LaunchCtl().info(label: MailShareService.serverLabel(shared.id)) == nil)
        try await waitUntil(seconds: 10) { !PortCheck.isListening(jobPort) }
    }

    /// Fetched with curl, which asks DNS again on each try instead of remembering a name that did not exist yet.
    private func fetch(_ url: String, within seconds: Double) async throws -> String {
        let deadline = Date().addingTimeInterval(seconds)
        var last = ""
        while Date() < deadline {
            let result = try Shell.run("/usr/bin/curl", ["-sS", "-m", "15", "-w", "\n%{http_code}", url])
            let lines = result.output.components(separatedBy: "\n")
            if result.status == 0, lines.last == "200" {
                return lines.dropLast().joined(separator: "\n")
            }
            last = result.output
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        Issue.record("\(url) never answered 200; last answer: \(last)")
        throw ShareError.timedOut(Int(seconds))
    }
}

/// Stands in for the Cloudflare quick tunnel.
private struct StandInTunnel: ShareProvider {
    let kind = ShareKind.cloudflareQuick

    func share(_ record: ShareRecord) async throws -> ShareRecord {
        var live = record
        live.hostname = "stand-in.trycloudflare.com"
        return live
    }

    func unshare(_: ShareRecord) async throws {}

    func status(of _: ShareRecord) -> ShareStatus {
        .off
    }
}
