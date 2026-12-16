// SPDX-License-Identifier: Apache-2.0

import Foundation
import MCP
import WarrenCore

/// Mail testing tools (spec 052). Reads are open; releasing, sharing and POP3 follow the group's policy and always ask.
/// Nothing here returns a password.
extension Toolbox {
    private var mail: MailTesting {
        MailTesting(paths: paths)
    }

    private func clip(_ text: String, _ limit: Int = 20000) -> String {
        text.count > limit ? String(text.prefix(limit)) + "\n… (\(text.count - limit) more characters)" : text
    }

    /// The read tools, routed from `Toolbox.run`.
    func runMailRead(_ call: Call) async throws -> String {
        switch call.tool.name {
        case "mail_status": mailStatus()
        case "mail_list": try await mailList(call)
        case "mail_show": try await mailShow(call)
        case "mail_links": try await mailLinks(call)
        case "mail_html_check": try await mailHTMLCheck(call)
        default: try await mailSpam(call)
        }
    }

    func mailStatus() -> String {
        json(mail.status())
    }

    func mailList(_ call: Call) async throws -> String {
        let limit = min(max(call.integer("limit") ?? 20, 1), 100)
        let tag = call.optionalString("site").map(MailTesting.tag(forSite:))
        let list = try await mail.api().list(tag: tag, query: call.optionalString("query"), limit: limit)
        return list.messages.isEmpty ? "No messages." : json(list)
    }

    private struct Shown: Encodable {
        let id: String
        let subject: String
        let from: String
        let recipients: [String]
        let copied: [String]
        let date: String
        let tags: [String]
        let size: Int
        let attachments: [String]
        /// `X-Sugar-View` and `X-Sugar-Mailable`, which Sugar's Laravel helper adds so the view that made a
        /// message can be found.
        let inspector: [String: String]
        let text: String
    }

    func mailShow(_ call: Call) async throws -> String {
        let api = try mail.api()
        let id = try call.string("message")
        switch call.optionalString("view") ?? "summary" {
        case "text": return try await clip(api.message(id).text)
        case "html": return try await clip(api.message(id).html)
        case "source": return try await clip(api.source(id))
        case "headers": return try await json(api.headers(id))
        default:
            let message = try await api.message(id)
            let headers = try await api.headers(id)
            var inspector: [String: String] = [:]
            for (name, values) in headers where name.lowercased().hasPrefix("x-sugar-") {
                inspector[name] = values.first
            }
            return json(Shown(
                id: message.id, subject: message.subject, from: message.from?.text ?? "",
                recipients: message.recipients.map(\.text),
                copied: message.copied.map(\.text), date: message.date, tags: message.tags, size: message.size,
                attachments: message.attachments.map(\.fileName), inspector: inspector, text: clip(message.text, 6000)
            ))
        }
    }

    func mailLinks(_ call: Call) async throws -> String {
        let follow = call.arguments["follow"]?.boolValue ?? false
        return try await json(mail.api().linkCheck(call.string("message"), follow: follow))
    }

    func mailHTMLCheck(_ call: Call) async throws -> String {
        // The platform table is the same for every message; leave it out of what an agent reads.
        var check = try await mail.api().htmlCheck(call.string("message"))
        check.platforms = [:]
        return json(check)
    }

    func mailSpam(_ call: Call) async throws -> String {
        try await json(mail.api().spamCheck(call.string("message")))
    }

    // MARK: Writes

    func mailRelease(_ call: Call) async throws -> String {
        let id = try call.string("message")
        let recipients = call.arguments["to"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !recipients.isEmpty else { throw ToolFailure(MailError.recipientsNeeded.localizedDescription) }
        guard let relay = mail.settings.relay else { throw ToolFailure(MailError.noRelay.localizedDescription) }
        try await gate(
            call, title: "Send a caught message to \(recipients.joined(separator: ", "))",
            detail: "Releases message \(id) through \(relay.host). It leaves this Mac and goes to a real mailbox.",
            mustAsk: true
        )
        try await mail.release(id, to: recipients)
        return "Released \(id) to \(recipients.joined(separator: ", "))."
    }

    func mailShare(_ call: Call) async throws -> String {
        let ids = call.arguments["messages"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let scope: MailShareScope
        if let site = call.optionalString("site") {
            scope = .tag(MailTesting.tag(forSite: site))
        } else if !ids.isEmpty {
            scope = .messages(ids)
        } else {
            throw ToolFailure(MailError.nothingToShare.localizedDescription)
        }
        let lifetime = try MailShares.duration(call.optionalString("expires") ?? "24h")
        try await gate(
            call, title: "Share \(scope.summary) on the internet",
            detail: "Anyone with the link can read \(scope.summary), and only that, until it expires or "
                + "mail_stop_share ends it. Read only, through a Cloudflare quick link.",
            mustAsk: true
        )
        let record = try await MailShareService(paths: paths).share(scope, lifetime: lifetime)
        return record.url
            .map { "Shared \(scope.summary) at \($0) (id \(record.id), expires \(record.expires.formatted()))." }
            ?? "Sharing started; mail_status shows the link."
    }

    func mailStopShare(_ call: Call) async throws -> String {
        let id = try call.string("share")
        let service = MailShareService(paths: paths)
        guard service.all.contains(where: { $0.id == id }) else { return "No shared link \(id)." }
        try await gate(call, title: "Stop shared mail link \(id)", detail: "The link stops working.")
        try await service.stop(id)
        return "Stopped \(id)."
    }

    func mailPOP3(_ call: Call) async throws -> String {
        let action = try call.string("action")
        guard ["enable", "disable"].contains(action) else { throw ToolFailure("action is enable or disable.") }
        try await gate(
            call, title: "\(action == "enable" ? "Turn on" : "Turn off") POP3 for caught mail",
            detail: action == "enable"
                ? "Lets a mail client on this Mac read the inbox on 127.0.0.1 with a generated login."
                : "Closes the POP3 port and forgets its password.",
            mustAsk: true
        )
        let testing = mail
        if action == "disable" {
            try testing.disablePOP3()
            try await testing.apply()
            return "POP3 is off."
        }
        let credentials = try testing.enablePOP3()
        try await testing.apply()
        return "POP3 is on at \(credentials.host):\(credentials.port) as \(credentials.username). Warren never returns "
            + "the password to an agent; the user sees a new one once with `warren mail pop3 rotate` or on the Services page."
    }
}
