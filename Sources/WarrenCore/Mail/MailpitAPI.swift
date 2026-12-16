// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum MailError: Error, Equatable, LocalizedError, Sendable {
    case notInstalled
    case notRunning
    case invalidID(String)
    case notFound(String)
    case request(String)
    case spamOff
    case spamFailed(String)
    case noRelay
    case relayPasswordMissing
    case recipientsNeeded
    case recipientNotAllowed(String)
    case invalidAddress(String)
    case invalidRelay(String)
    case noPOP3
    case nothingToShare
    case invalidExpiry(String)
    case noWarrenProgram
    case shareNotFound(String)
    case sharePort

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "Mailpit is not installed. `warren service install mailpit` adds it."
        case .notRunning: "Mailpit is not running. `warren service start mailpit` starts it."
        case let .invalidID(id): "'\(id)' is not a message id (letters, digits, - and _)"
        case let .notFound(what): "\(what) was not found in Mailpit"
        case let .request(message): "Mailpit said: \(message)"
        case .spamOff: "Spam scoring is off. `warren mail spam on` turns it on (it installs SpamAssassin once)."
        case let .spamFailed(message): "the spam check failed: \(message)"
        case .noRelay:
            "No relay is set, so nothing can be released. `warren mail relay set --host <smtp server>` sets one."
        case .relayPasswordMissing: "The relay's password is not in the Keychain. Set the relay again to store it."
        case .recipientsNeeded: "name at least one recipient with --to"
        case let .recipientNotAllowed(address): "\(address) does not match the relay's allowed recipients"
        case let .invalidAddress(address): "'\(address)' is not an email address"
        case let .invalidRelay(message): message
        case .noPOP3: "POP3 is off. `warren mail pop3 enable` turns it on."
        case .nothingToShare: "name a message id, or a site with --site"
        case let .invalidExpiry(text): "'\(text)' is not a time: use 30m, 12h or 7d"
        case .noWarrenProgram: "Warren could not find its own command-line program to serve a shared link."
        case let .shareNotFound(id): "no shared link '\(id)'"
        case .sharePort: "no free port to serve a shared link on"
        }
    }
}

public struct MailAddress: Codable, Equatable, Sendable {
    public var name: String
    public var address: String

    enum CodingKeys: String, CodingKey { case name = "Name", address = "Address" }

    public init(name: String = "", address: String) {
        self.name = name
        self.address = address
    }

    public var text: String {
        name.isEmpty ? address : "\(name) <\(address)>"
    }
}

/// One line of a mailbox listing.
public struct MailSummary: Codable, Equatable, Sendable {
    public var id: String
    public var subject: String
    public var from: MailAddress?
    public var to: [MailAddress]
    public var created: String
    public var tags: [String]
    public var size: Int
    public var attachments: Int
    public var read: Bool
    public var snippet: String

    enum CodingKeys: String, CodingKey {
        case id = "ID", subject = "Subject", from = "From", to = "To", created = "Created", tags = "Tags", size = "Size"
        case attachments = "Attachments", read = "Read", snippet = "Snippet"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        subject = try values.decodeIfPresent(String.self, forKey: .subject) ?? ""
        from = try values.decodeIfPresent(MailAddress.self, forKey: .from)
        to = try values.decodeIfPresent([MailAddress].self, forKey: .to) ?? []
        created = try values.decodeIfPresent(String.self, forKey: .created) ?? ""
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
        size = try values.decodeIfPresent(Int.self, forKey: .size) ?? 0
        attachments = try values.decodeIfPresent(Int.self, forKey: .attachments) ?? 0
        read = try values.decodeIfPresent(Bool.self, forKey: .read) ?? false
        snippet = try values.decodeIfPresent(String.self, forKey: .snippet) ?? ""
    }
}

public struct MailList: Codable, Equatable, Sendable {
    public var total: Int
    public var matching: Int
    public var tags: [String]
    public var messages: [MailSummary]

    enum CodingKeys: String, CodingKey { case total, matching = "messages_count", tags, messages }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        total = try values.decodeIfPresent(Int.self, forKey: .total) ?? 0
        matching = try values.decodeIfPresent(Int.self, forKey: .matching) ?? total
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
        messages = try values.decodeIfPresent([MailSummary].self, forKey: .messages) ?? []
    }
}

public struct MailAttachment: Codable, Equatable, Sendable {
    public var partID: String
    public var fileName: String
    public var contentType: String
    public var size: Int

    enum CodingKeys: String, CodingKey {
        case partID = "PartID", fileName = "FileName", contentType = "ContentType", size = "Size"
    }
}

/// One message with its bodies.
public struct MailMessage: Codable, Equatable, Sendable {
    public var id: String
    public var subject: String
    public var from: MailAddress?
    public var to: [MailAddress]
    public var cc: [MailAddress]
    public var date: String
    public var tags: [String]
    public var username: String
    public var size: Int
    public var text: String
    public var html: String
    public var attachments: [MailAttachment]
    public var inline: [MailAttachment]

    enum CodingKeys: String, CodingKey {
        case id = "ID", subject = "Subject", from = "From", to = "To", cc = "Cc", date = "Date", tags = "Tags"
        case username = "Username", size = "Size", text = "Text", html = "HTML", attachments = "Attachments"
        case inline = "Inline"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        subject = try values.decodeIfPresent(String.self, forKey: .subject) ?? ""
        from = try values.decodeIfPresent(MailAddress.self, forKey: .from)
        to = try values.decodeIfPresent([MailAddress].self, forKey: .to) ?? []
        cc = try values.decodeIfPresent([MailAddress].self, forKey: .cc) ?? []
        date = try values.decodeIfPresent(String.self, forKey: .date) ?? ""
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
        username = try values.decodeIfPresent(String.self, forKey: .username) ?? ""
        size = try values.decodeIfPresent(Int.self, forKey: .size) ?? 0
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        html = try values.decodeIfPresent(String.self, forKey: .html) ?? ""
        attachments = try values.decodeIfPresent([MailAttachment].self, forKey: .attachments) ?? []
        inline = try values.decodeIfPresent([MailAttachment].self, forKey: .inline) ?? []
    }
}

public struct MailLinkCheck: Codable, Equatable, Sendable {
    public struct Link: Codable, Equatable, Sendable {
        public var url: String
        public var statusCode: Int
        public var status: String

        enum CodingKeys: String, CodingKey { case url = "URL", statusCode = "StatusCode", status = "Status" }
    }

    public var errors: Int
    public var links: [Link]

    enum CodingKeys: String, CodingKey { case errors = "Errors", links = "Links" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        errors = try values.decodeIfPresent(Int.self, forKey: .errors) ?? 0
        links = try values.decodeIfPresent([Link].self, forKey: .links) ?? []
    }
}

public struct MailHTMLCheck: Codable, Equatable, Sendable {
    public struct Result: Codable, Equatable, Sendable {
        public var family: String
        public var name: String
        public var platform: String
        public var support: String
        public var note: String

        enum CodingKeys: String, CodingKey {
            case family = "Family", name = "Name", platform = "Platform", support = "Support", note = "Note"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            family = try values.decodeIfPresent(String.self, forKey: .family) ?? ""
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            platform = try values.decodeIfPresent(String.self, forKey: .platform) ?? ""
            support = try values.decodeIfPresent(String.self, forKey: .support) ?? ""
            note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        }
    }

    public struct Warning: Codable, Equatable, Sendable {
        public var title: String
        public var description: String
        public var category: String
        public var score: Double
        public var url: String
        public var results: [Result]

        enum CodingKeys: String, CodingKey {
            case title = "Title", description = "Description", category = "Category", score = "Score", url = "URL"
            case results = "Results"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
            description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
            category = try values.decodeIfPresent(String.self, forKey: .category) ?? ""
            score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
            url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
            results = try values.decodeIfPresent([Result].self, forKey: .results) ?? []
        }
    }

    public struct Total: Codable, Equatable, Sendable {
        public var tests: Int
        public var supported: Double
        public var partial: Double
        public var unsupported: Double

        enum CodingKeys: String, CodingKey {
            case tests = "Tests", supported = "Supported", partial = "Partial", unsupported = "Unsupported"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            tests = try values.decodeIfPresent(Int.self, forKey: .tests) ?? 0
            supported = try values.decodeIfPresent(Double.self, forKey: .supported) ?? 0
            partial = try values.decodeIfPresent(Double.self, forKey: .partial) ?? 0
            unsupported = try values.decodeIfPresent(Double.self, forKey: .unsupported) ?? 0
        }
    }

    public var warnings: [Warning]
    public var total: Total
    /// The mail clients each platform covers, so a UI can group the results.
    public var platforms: [String: [String]]

    enum CodingKeys: String, CodingKey { case warnings = "Warnings", total = "Total", platforms = "Platforms" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        warnings = try values.decodeIfPresent([Warning].self, forKey: .warnings) ?? []
        platforms = try values.decodeIfPresent([String: [String]].self, forKey: .platforms) ?? [:]
        total = try values.decodeIfPresent(Total.self, forKey: .total) ?? Total(tests: 0)
    }
}

extension MailHTMLCheck.Total {
    init(tests: Int) {
        self.tests = tests
        supported = 0
        partial = 0
        unsupported = 0
    }
}

public struct MailSpamCheck: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var score: Double

        enum CodingKeys: String, CodingKey { case name = "Name", description = "Description", score = "Score" }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
            score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
        }
    }

    public var isSpam: Bool
    public var score: Double
    public var rules: [Rule]
    public var error: String

    enum CodingKeys: String, CodingKey { case isSpam = "IsSpam", score = "Score", rules = "Rules", error = "Error" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isSpam = try values.decodeIfPresent(Bool.self, forKey: .isSpam) ?? false
        score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
        rules = try values.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        error = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Mailpit's JSON API, on loopback. Mailpit does the work (links, HTML support, spam, release); this only asks.
public struct MailpitAPI: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    public let base: URL
    private let transport: Transport

    public init(base: URL, transport: Transport? = nil) {
        self.base = base
        self.transport = transport ?? Self.session
    }

    private static let session: Transport = { request in
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Ids are letters, digits, `-` and `_`. Anything else never reaches a URL.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return parts.url!
    }

    private func id(_ value: String) throws -> String {
        guard Self.isValidID(value) else { throw MailError.invalidID(value) }
        return value
    }

    func send(
        _ path: String, query: [String: String] = [:], method: String = "GET", body: Data? = nil,
        timeout: TimeInterval = 30
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: url(path, query), timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            return try await transport(request)
        } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            throw MailError.notRunning
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ path: String, query: [String: String] = [:], what: String,
                                      timeout: TimeInterval = 30) async throws -> T
    {
        let (data, status) = try await send(path, query: query, timeout: timeout)
        guard status == 200 else {
            throw status == 404 ? MailError.notFound(what) : MailError.request(Self.text(data, status))
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MailError.request("an answer Warren could not read (\(error.localizedDescription))")
        }
    }

    static func text(_ data: Data, _ status: Int) -> String {
        let body = String(bytes: data.prefix(300), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.flatMap { $0.isEmpty ? nil : $0 } ?? "HTTP \(status)"
    }

    // MARK: Reading

    /// A tag filter is exact: `tag:"my-site"`.
    public static func searchQuery(tag: String?, query: String?) -> String? {
        var words: [String] = []
        if let tag, !tag.isEmpty {
            words.append("tag:\"\(tag.replacingOccurrences(of: "\"", with: ""))\"")
        }
        if let query, !query.isEmpty {
            words.append(query)
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    public func list(tag: String? = nil, query: String? = nil, limit: Int = 50, start: Int = 0) async throws -> MailList {
        let paging = ["limit": String(min(max(limit, 1), 500)), "start": String(max(start, 0))]
        if let search = Self.searchQuery(tag: tag, query: query) {
            return try await decode(MailList.self, "api/v1/search", query: paging.merging(["query": search]) { $1 },
                                    what: "the inbox")
        }
        return try await decode(MailList.self, "api/v1/messages", query: paging, what: "the inbox")
    }

    public func message(_ messageID: String) async throws -> MailMessage {
        try await decode(MailMessage.self, "api/v1/message/\(id(messageID))", what: "message \(messageID)")
    }

    public func headers(_ messageID: String) async throws -> [String: [String]] {
        try await decode([String: [String]].self, "api/v1/message/\(id(messageID))/headers",
                         what: "message \(messageID)")
    }

    /// The message exactly as it arrived.
    public func source(_ messageID: String) async throws -> String {
        let (data, status) = try await send("api/v1/message/\(id(messageID))/raw")
        guard status == 200 else {
            throw status == 404 ? MailError.notFound("message \(messageID)") : MailError.request(Self.text(data, status))
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The HTML body as a browser should show it: inline images point at the message's own parts.
    public func viewHTML(_ messageID: String) async throws -> String {
        let (data, status) = try await send("view/\(id(messageID)).html")
        guard status == 200 else {
            throw status == 404 ? MailError.notFound("message \(messageID)") : MailError.request(Self.text(data, status))
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func part(_ messageID: String, _ partID: String) async throws -> Data {
        let (data, status) = try await send("api/v1/message/\(id(messageID))/part/\(id(partID))")
        guard status == 200 else { throw MailError.notFound("part \(partID)") }
        return data
    }

    public func partContentType(_ messageID: String, _ partID: String) async -> String? {
        guard let message = try? await message(messageID) else { return nil }
        return (message.attachments + message.inline).first { $0.partID == partID }?.contentType
    }

    // MARK: Checks

    /// Opens each link in the message and reports its status. `follow` also follows redirects.
    public func linkCheck(_ messageID: String, follow: Bool = false) async throws -> MailLinkCheck {
        try await decode(MailLinkCheck.self, "api/v1/message/\(id(messageID))/link-check",
                         query: ["follow": follow ? "true" : "false"], what: "message \(messageID)", timeout: 120)
    }

    public func htmlCheck(_ messageID: String) async throws -> MailHTMLCheck {
        try await decode(MailHTMLCheck.self, "api/v1/message/\(id(messageID))/html-check",
                         what: "message \(messageID)")
    }

    public func spamCheck(_ messageID: String) async throws -> MailSpamCheck {
        let (data, status) = try await send("api/v1/message/\(id(messageID))/sa-check", timeout: 60)
        if status == 404 {
            // Mailpit answers 404 for this route when no spam server is configured, and for an unknown message.
            if (try? await message(messageID)) == nil {
                throw MailError.notFound("message \(messageID)")
            }
            throw MailError.spamOff
        }
        guard status == 200, let check = try? JSONDecoder().decode(MailSpamCheck.self, from: data) else {
            throw MailError.request(Self.text(data, status))
        }
        if !check.error.isEmpty {
            throw MailError.spamFailed(check.error)
        }
        return check
    }

    // MARK: Releasing

    /// Sends the message through the relay Mailpit was started with. Mailpit applies the allowed-recipients rule.
    public func release(_ messageID: String, to recipients: [String]) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["To": recipients])
        let (data, status) = try await send(
            "api/v1/message/\(id(messageID))/release", method: "POST", body: body, timeout: 60
        )
        guard status == 200 else {
            throw status == 404 ? MailError.notFound("message \(messageID)") : MailError.request(Self.text(data, status))
        }
    }

    /// The inbox's address for a browser.
    public func viewURL(_ messageID: String) -> URL {
        base.appendingPathComponent("view/\(messageID).html")
    }
}
