// SPDX-License-Identifier: Apache-2.0

import Foundation
import Network

public struct MailHTTPReply: Sendable {
    public var status: Int
    public var contentType: String
    public var body: Data
    var extra: [String: String] = [:]

    static func html(_ text: String, status: Int = 200, extra: [String: String] = [:]) -> MailHTTPReply {
        MailHTTPReply(status: status, contentType: "text/html; charset=utf-8", body: Data(text.utf8), extra: extra)
    }

    static func plain(_ text: String, status: Int = 200) -> MailHTTPReply {
        MailHTTPReply(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8))
    }

    static func notFound() -> MailHTTPReply {
        .plain("Not found.\n", status: 404)
    }

    var reason: String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 410: "Gone"
        case 502: "Bad Gateway"
        default: "Error"
        }
    }

    /// The reply as bytes. Every reply carries headers that keep a shared page from running anything of its own or
    /// being indexed.
    func serialized(includeBody: Bool) -> Data {
        var headers = [
            "Content-Type": contentType, "Content-Length": String(body.count), "Connection": "close",
            "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
            "X-Robots-Tag": "noindex, nofollow",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self'; "
                + "img-src http: https: data:",
        ]
        headers.merge(extra) { $1 }
        var text = "HTTP/1.1 \(status) \(reason)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            text += "\(name): \(value)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8) + (includeBody ? body : Data())
    }
}

/// The only things a shared link can do: list, and show, the messages its scope allows. Reads only. It speaks to
/// Mailpit's read endpoints and has no route for deleting, marking, sending or releasing, so there is nothing for a
/// request to reach. See spec 052.
public struct MailShareRouter: Sendable {
    public let shares: MailShares
    public let id: String
    private let api: @Sendable () throws -> MailpitAPI
    private let now: @Sendable () -> Date

    public init(
        shares: MailShares, id: String, api: @escaping @Sendable () throws -> MailpitAPI,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.shares = shares
        self.id = id
        self.api = api
        self.now = now
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func same(_ left: String, _ right: String) -> Bool {
        let (lhs, rhs) = (Array(left.utf8), Array(right.utf8))
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public func reply(method: String, target: String) async -> MailHTTPReply {
        guard method == "GET" || method == "HEAD" else {
            var reply = MailHTTPReply.plain("Read only.\n", status: 405)
            reply.extra["Allow"] = "GET, HEAD"
            return reply
        }
        // A revoked or unknown share looks like any other missing page.
        guard let record = shares.record(id: id) else { return .notFound() }
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? ""
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let token = parts.first, Self.same(token, record.token) else { return .notFound() }
        if record.isExpired(now()) {
            return .plain("This link has expired.\n", status: 410)
        }
        do {
            let api = try api()
            return try await route(Array(parts.dropFirst()), record: record, api: api)
        } catch let error as MailError {
            if case .notFound = error {
                return .notFound()
            }
            return .plain("The mail could not be read right now.\n", status: 502)
        } catch {
            return .plain("The mail could not be read right now.\n", status: 502)
        }
    }

    private func route(_ parts: [String], record: MailShareRecord, api: MailpitAPI) async throws -> MailHTTPReply {
        if parts.isEmpty {
            return try await index(record, api)
        }
        guard parts[0] == "m", parts.count >= 2, MailpitAPI.isValidID(parts[1]) else { return .notFound() }
        let messageID = parts[1]
        let message = try await api.message(messageID)
        guard allows(record.scope, message) else { return .notFound() }
        let base = "/\(record.token)/m/\(messageID)"
        switch parts.dropFirst(2).joined(separator: "/") {
        case "": return page(message, base: base)
        case "html": return try await htmlBody(message, base: base, api: api)
        case "text": return .plain(message.text)
        case "headers":
            let headers = try await api.headers(messageID)
            return .plain(headers.sorted { $0.key < $1.key }.flatMap { name, values in
                values.map { "\(name): \($0)" }
            }.joined(separator: "\n") + "\n")
        case "source": return try await .plain(api.source(messageID))
        default:
            let rest = Array(parts.dropFirst(2))
            guard rest.count == 2, rest[0] == "part", MailpitAPI.isValidID(rest[1]) else { return .notFound() }
            let data = try await api.part(messageID, rest[1])
            let type = (message.attachments + message.inline).first { $0.partID == rest[1] }?.contentType
                ?? "application/octet-stream"
            return MailHTTPReply(
                status: 200, contentType: type, body: data,
                extra: [
                    "Content-Security-Policy": "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:"
                ]
            )
        }
    }

    private func allows(_ scope: MailShareScope, _ message: MailMessage) -> Bool {
        switch scope {
        case let .messages(ids): ids.contains(message.id)
        case let .tag(tag): message.tags.contains(tag)
        }
    }

    // MARK: Pages

    private static let style = """
    body{font:15px/1.5 -apple-system,system-ui,sans-serif;margin:0;background:#f6f6f7;color:#1c1c1e}\
    main{max-width:860px;margin:0 auto;padding:24px}\
    h1{font-size:20px;margin:0 0 4px}\
    .meta{color:#6e6e73;font-size:13px}\
    table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;overflow:hidden}\
    td,th{padding:10px 14px;text-align:left;border-bottom:1px solid #ececef;font-size:14px}\
    a{color:#0a64d6;text-decoration:none}\
    iframe{width:100%;height:70vh;border:1px solid #dcdce0;border-radius:8px;background:#fff;margin-top:14px}\
    nav a{margin-right:14px;font-size:13px}\
    footer{margin-top:24px;color:#8e8e93;font-size:12px}
    """

    private func shell(_ title: String, _ content: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <meta name="robots" content="noindex,nofollow"><title>\(Self.escape(title))</title>\
        <style>\(Self.style)</style></head><body><main>\(content)\
        <footer>Shared read-only from a development mail inbox.</footer></main></body></html>
        """
    }

    private func index(_ record: MailShareRecord, _ api: MailpitAPI) async throws -> MailHTTPReply {
        var summaries: [MailSummary] = []
        switch record.scope {
        case let .tag(tag):
            summaries = try await api.list(tag: tag, limit: 200).messages
        case let .messages(ids):
            for messageID in ids {
                if let message = try? await api.message(messageID) {
                    summaries.append(MailSummary(message))
                }
            }
        }
        let rows = summaries.map { item in
            let from = item.from.map { Self.escape($0.text) } ?? ""
            let when = Self.escape(item.created)
            let subject = Self.escape(item.subject.isEmpty ? "(no subject)" : item.subject)
            return "<tr><td><a href=\"/\(record.token)/m/\(item.id)\">\(subject)</a></td><td>\(from)</td><td>\(when)</td></tr>"
        }.joined()
        let empty = summaries.isEmpty ? "<p class=\"meta\">Nothing here yet.</p>" : ""
        return .html(shell(
            "Shared mail",
            "<h1>Shared mail</h1><p class=\"meta\">\(Self.escape(record.scope.summary)) · "
                + "link works until \(Self.escape(record.expires.formatted(date: .abbreviated, time: .shortened)))</p>"
                + "<table><tr><th>Subject</th><th>From</th><th>Received</th></tr>\(rows)</table>\(empty)"
        ))
    }

    private func page(_ message: MailMessage, base: String) -> MailHTTPReply {
        let fields: [(String, String)] = [
            ("From", message.from?.text ?? ""), ("To", message.recipients.map(\.text).joined(separator: ", ")),
            ("Cc", message.copied.map(\.text).joined(separator: ", ")), ("Date", message.date),
        ].filter { !$0.1.isEmpty }
        let meta = fields.map { "\(Self.escape($0.0)): \(Self.escape($0.1))" }.joined(separator: "<br>")
        let hasHTML = !message.html.isEmpty
        let body = hasHTML ? "<iframe sandbox=\"allow-popups allow-popups-to-escape-sandbox\" src=\"\(base)/html\"></iframe>"
            : "<pre style=\"white-space:pre-wrap;background:#fff;padding:14px;border-radius:8px\">\(Self.escape(message.text))</pre>"
        return .html(shell(
            message.subject,
            "<p><a href=\"\(base.split(separator: "/").dropLast(2).map { "/" + $0 }.joined())/\">← All</a></p>"
                + "<h1>\(Self.escape(message.subject.isEmpty ? "(no subject)" : message.subject))</h1>"
                + "<p class=\"meta\">\(meta)</p>"
                + "<nav><a href=\"\(base)/text\">Text</a><a href=\"\(base)/headers\">Headers</a>"
                + "<a href=\"\(base)/source\">Source</a></nav>\(body)"
        ))
    }

    private func htmlBody(_ message: MailMessage, base: String, api: MailpitAPI) async throws -> MailHTTPReply {
        var html = try await api.viewHTML(message.id)
        html = html.replacingOccurrences(of: "/api/v1/message/\(message.id)/part/", with: "\(base)/part/")
        let tag = "<base target=\"_blank\">"
        if let head = html.range(of: "<head>", options: .caseInsensitive) {
            html.insert(contentsOf: tag, at: head.upperBound)
        } else {
            html = tag + html
        }
        return .html(html, extra: [
            "Content-Security-Policy": "sandbox allow-popups allow-popups-to-escape-sandbox; default-src 'none'; "
                + "style-src 'unsafe-inline' http: https:; img-src http: https: data:; font-src https: data:",
        ])
    }
}

extension MailSummary {
    init(_ message: MailMessage) {
        self.init(
            id: message.id, subject: message.subject, from: message.from, recipients: message.recipients,
            created: message.date,
            tags: message.tags, size: message.size, attachments: message.attachments.count, read: true, snippet: ""
        )
    }

    init(
        id: String,
        subject: String,
        from: MailAddress?,
        recipients: [MailAddress],
        created: String,
        tags: [String],
        size: Int,
        attachments: Int,
        read: Bool,
        snippet: String
    ) {
        self.id = id
        self.subject = subject
        self.from = from
        self.recipients = recipients
        self.created = created
        self.tags = tags
        self.size = size
        self.attachments = attachments
        self.read = read
        self.snippet = snippet
    }
}

/// Listens on one loopback port and answers each request with the router. One request per connection.
public final class MailShareServer: @unchecked Sendable {
    private let router: MailShareRouter
    private let port: UInt16
    private let queue = DispatchQueue(label: "dev.warren.mailshare")
    private var listener: NWListener?

    public init(router: MailShareRouter, port: Int) {
        self.router = router
        self.port = UInt16(port)
    }

    public func start() throws {
        let parameters = NWParameters.tcp
        guard let number = NWEndpoint.Port(rawValue: port) else { throw MailError.sharePort }
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: number)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [self] connection in handle(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
    }

    /// The connection and its timer travel to the task that answers; both are used from one place at a time.
    private struct Handle: @unchecked Sendable {
        let connection: NWConnection
        let timeout: DispatchWorkItem
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 10, execute: timeout)
        read(connection, buffer: Data(), timeout: timeout)
    }

    private func read(_ connection: NWConnection, buffer: Data, timeout: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [self] data, _, finished, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            let end = Data("\r\n\r\n".utf8)
            if buffer.range(of: end) != nil || buffer.count > 16384 {
                respond(connection, to: buffer, timeout: timeout)
            } else if error != nil || finished {
                timeout.cancel()
                connection.cancel()
            } else {
                read(connection, buffer: buffer, timeout: timeout)
            }
        }
    }

    private func respond(_ connection: NWConnection, to buffer: Data, timeout: DispatchWorkItem) {
        let line = String(bytes: buffer.prefix(while: { $0 != 13 && $0 != 10 }), encoding: .utf8) ?? ""
        let words = line.split(separator: " ").map(String.init)
        let router = router
        let handle = Handle(connection: connection, timeout: timeout)
        Task {
            let reply: MailHTTPReply = if words.count >= 2, words[1].hasPrefix("/"), words[1].utf8.count <= 2048 {
                await router.reply(method: words[0], target: words[1])
            } else {
                MailHTTPReply.plain("Bad request.\n", status: 400)
            }
            handle.connection.send(
                content: reply.serialized(includeBody: words.first != "HEAD"),
                completion: .contentProcessed { _ in
                    handle.timeout.cancel()
                    handle.connection.cancel()
                }
            )
        }
    }
}
