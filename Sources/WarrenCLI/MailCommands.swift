// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import WarrenCore

let mailUsage = """
usage: warren mail status [--json]
       warren mail list [--site <id>] [--query <text>] [--limit <n>] [--json]
       warren mail show <message> [--html | --text | --source | --raw | --headers] [--json]
       warren mail links <message> [--follow] [--json]
       warren mail html-check <message> [--json]
       warren mail spam <message> [--json]        the spam score
       warren mail spam on|off|status            spam scoring (installs SpamAssassin the first time)
       warren mail relay set --host <host> [--port 587] [--user <name>] [--security none|starttls|tls]
                             (--allow <regex> | --allow-any) [--subject-prefix <text>]
       warren mail relay status|clear
       warren mail release <message> --to <address>... [--yes]
       warren mail share (<message>... | --site <id>) [--expires 24h] [--yes]
       warren mail shares [--json]
       warren mail stop-share (<share> | --all)
       warren mail pop3 enable|disable|rotate|status [--json]

  <message> is an id from `warren mail list`; `latest` is the newest message.
  Every inbox is on 127.0.0.1. A site's mail has its site id as the tag: sites Warren wires get MAIL_USERNAME set to it.
  release sends one message to the addresses you name through the relay; nothing else ever sends mail.
  share publishes mail on the internet through a Cloudflare quick link, read only, until it expires or you stop it.
  Passwords (relay, POP3) are kept in the Keychain and never printed again. A relay password is read from standard input
  with --password-stdin, or typed at a prompt.
"""

private struct MailOptions {
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: [String]] = [:]

    init(_ arguments: [String]) {
        let valued: Set = [
            "--site", "--query", "--limit", "--to", "--expires", "--host", "--port", "--user", "--security", "--allow",
            "--subject-prefix", "--id",
        ]
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            if valued.contains(word), index + 1 < arguments.count {
                values[word, default: []].append(arguments[index + 1])
                index += 2
                continue
            }
            if word.hasPrefix("-") {
                flags.insert(word)
            } else {
                positional.append(word)
            }
            index += 1
        }
    }

    var json: Bool {
        flags.contains("--json")
    }

    func value(_ name: String) -> String? {
        values[name]?.last
    }
}

func runMail(_ arguments: [String], paths: WarrenPaths) async throws {
    let options = MailOptions(arguments)
    let mail = MailTesting(paths: paths)
    let words = options.positional
    switch (words.first, words.dropFirst().first) {
    case ("status", _): try mailStatus(mail, json: options.json)
    case ("list", _): try await mailList(mail, options)
    case let ("show", id?): try await mailShow(mail, id, options)
    case let ("links", id?): try await mailLinks(mail, id, options)
    case let ("html-check", id?): try await mailHTMLCheck(mail, id, options)
    case let ("spam", verb?) where ["on", "off", "status"].contains(verb): try await mailSpamSwitch(mail, verb, options)
    case let ("spam", id?): try await mailSpam(mail, id, options)
    case let ("relay", verb?): try await mailRelay(mail, verb, options)
    case let ("release", id?): try await mailRelease(mail, id, options)
    case ("share", _): try await mailShare(mail, options, paths: paths)
    case ("shares", _): try mailShares(options, paths: paths)
    case ("stop-share", _): try await mailStopShare(options, paths: paths)
    case let ("pop3", verb?): try await mailPOP3(mail, verb, options)
    case ("serve-share", _): try await mailServeShare(options, paths: paths)
    default: throw CLIError(mailUsage)
    }
}

// MARK: Reading

private func siteTag(_ options: MailOptions) -> String? {
    options.value("--site").map(MailTesting.tag(forSite:))
}

private func mailStatus(_ mail: MailTesting, json: Bool) throws {
    let status = mail.status()
    if json {
        printJSON(status)
        return
    }
    let inbox = status.inbox
    print("Mailpit    \(inbox.installed ? (inbox.running ? "running" : "stopped") : "not installed")"
        + (inbox.url.map { "  inbox \($0)" } ?? "") + (inbox.smtpPort.map { "  smtp \(inbox.smtpHost):\($0)" } ?? ""))
    print("Inboxes    one per site (tag = site id); mail without a login stays in All")
    print("Spam       \(status.spam.enabled ? (status.spam.running ? "on, running" : "on") : "off")")
    if let relay = status.relay {
        print("Relay      \(relay.host):\(relay.port) \(relay.security)"
            + (relay.username.map { " as \($0)" } ?? "")
            + (relay.allowedRecipients.map { ", only to \($0)" } ?? ", any recipient"))
    } else {
        print("Relay      none (release is off)")
    }
    print("POP3       " + (status.pop3.map { "\($0.host):\($0.port) as \($0.username)" } ?? "off"))
    print("Shared     " + (status.shares.isEmpty ? "nothing" : "\(status.shares.count) link(s); warren mail shares"))
}

private func mailList(_ mail: MailTesting, _ options: MailOptions) async throws {
    let limit = options.value("--limit").flatMap(Int.init) ?? 50
    let list = try await mail.api().list(tag: siteTag(options), query: options.value("--query"), limit: limit)
    if options.json {
        printJSON(list)
        return
    }
    if list.messages.isEmpty {
        print("no messages")
    }
    for message in list.messages {
        let tags = message.tags.isEmpty ? "" : "  [\(message.tags.joined(separator: ", "))]"
        print(
            "\(message.id)  \(message.created.prefix(19))  \(message.from?.address ?? "?")  \(message.subject)\(tags)"
        )
    }
    print("\(list.messages.count) of \(list.matching) shown")
}

private func mailShow(_ mail: MailTesting, _ id: String, _ options: MailOptions) async throws {
    let api = try mail.api()
    if options.flags.contains("--source") || options.flags.contains("--raw") {
        try await print(api.source(id), terminator: "")
    } else if options.flags.contains("--headers") {
        let headers = try await api.headers(id)
        if options.json {
            printJSON(headers)
        } else {
            for (name, values) in headers.sorted(by: { $0.key < $1.key }) {
                values.forEach { print("\(name): \($0)") }
            }
        }
    } else if options.flags.contains("--html") {
        try await print(api.message(id).html)
    } else if options.flags.contains("--text") {
        try await print(api.message(id).text)
    } else {
        let message = try await api.message(id)
        if options.json {
            printJSON(message)
            return
        }
        print("Subject: \(message.subject)\nFrom:    \(message.from?.text ?? "?")")
        print("To:      \(message.recipients.map(\.text).joined(separator: ", "))")
        print(
            "Date:    \(message.date)\nTags:    \(message.tags.joined(separator: ", "))\nView:    \(api.viewURL(message.id))"
        )
        print("\n" + (message.text.isEmpty ? "(no text part; use --html)" : message.text))
    }
}

private func mailLinks(_ mail: MailTesting, _ id: String, _ options: MailOptions) async throws {
    let result = try await mail.api().linkCheck(id, follow: options.flags.contains("--follow"))
    if options.json {
        printJSON(result)
        return
    }
    for link in result.links {
        print("\(link.statusCode)  \(link.status)  \(link.url)")
    }
    print(result.errors == 0
        ? "all \(result.links.count) links answered" : "\(result.errors) of \(result.links.count) links failed")
}

private func mailHTMLCheck(_ mail: MailTesting, _ id: String, _ options: MailOptions) async throws {
    let result = try await mail.api().htmlCheck(id)
    if options.json {
        printJSON(result)
        return
    }
    let total = result.total
    print("\(total.tests) client checks: \(Int(total.supported))% supported, \(Int(total.partial))% partial, "
        + "\(Int(total.unsupported))% unsupported")
    for warning in result.warnings {
        print("\n\(warning.title) (\(warning.category))")
        let weak = warning.results.filter { $0.support != "yes" }
        if !weak.isEmpty {
            print("  not fully supported by: "
                + weak.map { "\($0.name) \($0.platform) [\($0.support)]" }.joined(separator: ", "))
        }
    }
}

private func mailSpam(_ mail: MailTesting, _ id: String, _ options: MailOptions) async throws {
    let result = try await mail.api().spamCheck(id)
    if options.json {
        printJSON(result)
        return
    }
    print("score \(result.score) (\(result.isSpam ? "spam, at or over 5" : "not spam, under 5"))")
    for rule in result.rules.sorted(by: { abs($0.score) > abs($1.score) }) where rule.score != 0 {
        print("  \(rule.score)  \(rule.name)  \(rule.description)")
    }
}

private func mailSpamSwitch(_ mail: MailTesting, _ verb: String, _ options: MailOptions) async throws {
    switch verb {
    case "on":
        try await mail.setSpam(true) { print($0) }
        print("spam scoring is on; it runs only while Mailpit runs")
    case "off":
        try await mail.setSpam(false) { print($0) }
        print("spam scoring is off")
    default:
        let spam = mail.status().spam
        if options.json {
            printJSON(spam)
        } else {
            print(spam.enabled ? (spam.running ? "on, running" : "on, starts with Mailpit") : "off")
        }
    }
}

// MARK: Relay and release

private func readRelayPassword(_ options: MailOptions) throws -> String? {
    if options.flags.contains("--password-stdin") {
        return readLine(strippingNewline: true)
    }
    guard isatty(STDIN_FILENO) != 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: 1024)
    guard readpassphrase("Relay password (empty for none): ", &buffer, buffer.count, 0) != nil else { return nil }
    let password = String(cString: buffer)
    return password.isEmpty ? nil : password
}

private func mailRelay(_ mail: MailTesting, _ verb: String, _ options: MailOptions) async throws {
    switch verb {
    case "set":
        guard let host = options.value("--host") else { throw CLIError(mailUsage) }
        guard options.value("--allow") != nil || options.flags.contains("--allow-any") else {
            throw CLIError("say who a release may go to: --allow '<regex>' (such as '@example\\.com$'), or --allow-any")
        }
        let security = options.value("--security").flatMap(MailRelaySecurity.init(rawValue:)) ?? .startTLS
        let relay = MailRelay(
            host: host, port: options.value("--port").flatMap(Int.init) ?? (security == .tls ? 465 : 587),
            username: options.value("--user"), security: security, allowedRecipients: options.value("--allow"),
            subjectPrefix: options.value("--subject-prefix")
        )
        let password = relay.username == nil ? nil : try readRelayPassword(options)
        try mail.setRelay(relay, password: password)
        let restarted = try await mail.apply { print($0) }
        print("relay set to \(relay.host):\(relay.port)"
            + (restarted ? "" : "; it applies the next time Mailpit starts"))
        if relay.allowedRecipients == nil {
            print("warning: any address you name can be released to")
        }
    case "clear":
        try mail.clearRelay()
        try await mail.apply { print($0) }
        print("relay removed; release is off")
    case "status":
        let relay = mail.status().relay
        if options.json {
            printJSON(relay)
        } else if let relay {
            print("\(relay.host):\(relay.port) \(relay.security)" + (relay.username.map { " as \($0)" } ?? "")
                + (relay.allowedRecipients.map { ", only to \($0)" } ?? ", any recipient"))
        } else {
            print("none")
        }
    default: throw CLIError(mailUsage)
    }
}

private func mailRelease(_ mail: MailTesting, _ id: String, _ options: MailOptions) async throws {
    let recipients = options.values["--to"] ?? []
    guard !recipients.isEmpty else { throw MailError.recipientsNeeded }
    if !options.flags.contains("--yes") {
        let relay = mail.status().relay
        guard confirm("Send message \(id) to \(recipients.joined(separator: ", ")) through \(relay?.host ?? "the relay")? "
            + "It leaves this Mac.") else { throw CLIError("not sent") }
    }
    try await mail.release(id, to: recipients)
    print("released \(id) to \(recipients.joined(separator: ", "))")
}

// MARK: Sharing

private func mailShare(_ mail: MailTesting, _ options: MailOptions, paths: WarrenPaths) async throws {
    let ids = Array(options.positional.dropFirst())
    let scope: MailShareScope
    if let site = options.value("--site") {
        scope = .tag(MailTesting.tag(forSite: site))
    } else if !ids.isEmpty {
        for id in ids {
            _ = try await mail.api().message(id)
        }
        scope = .messages(ids)
    } else {
        throw MailError.nothingToShare
    }
    let lifetime = try MailShares.duration(options.value("--expires") ?? "24h")
    if !options.flags.contains("--yes") {
        guard confirm("Anyone with the link will be able to read \(scope.summary), and only that, until it expires or "
            + "you stop it. Share it on the internet?") else { throw CLIError("not shared") }
    }
    print("sharing \(scope.summary) through a Cloudflare quick tunnel…")
    let record = try await MailShareService(paths: paths).share(scope, lifetime: lifetime)
    if options.json {
        printJSON(record.info)
    } else {
        print("live at \(record.url ?? "?")\nid \(record.id), expires \(record.expires.formatted())")
    }
}

private func mailShares(_ options: MailOptions, paths: WarrenPaths) throws {
    let infos = MailShares(paths: paths).records().map(\.info)
    if options.json {
        printJSON(infos)
        return
    }
    if infos.isEmpty {
        print("nothing is shared")
    }
    for info in infos {
        print("\(info.id)  \(info.scope)  expires \(info.expires.formatted())  \(info.url ?? "connecting")")
    }
}

private func mailStopShare(_ options: MailOptions, paths: WarrenPaths) async throws {
    let service = MailShareService(paths: paths)
    if options.flags.contains("--all") {
        await service.stopAll()
        print("stopped every shared link")
    } else if let id = options.positional.dropFirst().first {
        try await service.stop(id)
        print("stopped \(id)")
    } else {
        throw CLIError(mailUsage)
    }
}

/// The read-only server a shared link goes through. Started by Warren as a background job; not meant to be typed.
private func mailServeShare(_ options: MailOptions, paths: WarrenPaths) async throws {
    guard let id = options.value("--id") else { throw CLIError(mailUsage) }
    let shares = MailShares(paths: paths)
    guard let record = shares.record(id: id) else { throw MailError.shareNotFound(id) }
    let mail = MailTesting(paths: paths)
    let router = MailShareRouter(shares: shares, id: id, api: { try mail.api() })
    let server = MailShareServer(router: router, port: record.port)
    try server.start()
    // The link ends by itself: the tunnel and this server are taken down when it expires.
    let wait = max(0, record.expires.timeIntervalSinceNow)
    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    try? await MailShareService(paths: paths).stop(id)
    server.stop()
}

// MARK: POP3

private struct POP3Line: Encodable {
    let host: String
    let port: Int
    let username: String
    let passwordShown: Bool
}

private func mailPOP3(_ mail: MailTesting, _ verb: String, _ options: MailOptions) async throws {
    switch verb {
    case "enable", "rotate":
        let credentials = verb == "enable" ? try mail.enablePOP3() : try mail.rotatePOP3()
        let restarted = try await mail.apply { print($0) }
        if options.json {
            // JSON output never holds a password; a new one goes to standard error, once.
            if let password = credentials.password {
                FileHandle.standardError.write(Data("password \(password) (shown once; kept in the Keychain)\n".utf8))
            }
            printJSON(POP3Line(host: credentials.host, port: credentials.port, username: credentials.username,
                               passwordShown: credentials.password != nil))
        } else {
            print("POP3 on \(credentials.host):\(credentials.port), user \(credentials.username)")
            if let password = credentials.password {
                print("password \(password)\nThis is the only time it is shown. It is kept in the Keychain.")
            } else {
                print("The password was shown when it was made; `warren mail pop3 rotate` makes a new one.")
            }
            if !restarted {
                print("It applies the next time Mailpit starts.")
            }
        }
    case "disable":
        try mail.disablePOP3()
        try await mail.apply { print($0) }
        print("POP3 is off")
    case "status":
        let pop3 = mail.status().pop3
        if options.json {
            printJSON(pop3)
        } else {
            print(pop3.map { "on at \($0.host):\($0.port), user \($0.username)" } ?? "off")
        }
    default: throw CLIError(mailUsage)
    }
}
