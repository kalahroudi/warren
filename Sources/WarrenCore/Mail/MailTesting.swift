// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What `warren mail pop3 enable` hands over. The password is set only when it was generated just now.
public struct MailPOP3Credentials: Codable, Equatable, Sendable {
    public let host: String
    public let port: Int
    public let username: String
    /// Shown once. Warren keeps it in the Keychain and never prints or returns it again.
    public let password: String?
}

/// Everything the Services page, the CLI and the agent tools say about mail testing.
public struct MailStatus: Codable, Equatable, Sendable {
    public struct Inbox: Codable, Equatable, Sendable {
        public let installed: Bool
        public let running: Bool
        public let smtpHost: String
        public let smtpPort: Int?
        public let url: String?
    }

    public struct Spam: Codable, Equatable, Sendable {
        public let enabled: Bool
        public let installed: Bool
        public let running: Bool
    }

    public struct Relay: Codable, Equatable, Sendable {
        public let host: String
        public let port: Int
        public let security: String
        public let username: String?
        public let passwordStored: Bool
        public let allowedRecipients: String?
    }

    public struct POP3: Codable, Equatable, Sendable {
        public let host: String
        public let port: Int
        public let username: String
    }

    public let inbox: Inbox
    public let siteInboxes: Bool
    public let spam: Spam
    public let relay: Relay?
    public let pop3: POP3?
    public let shares: [MailShareInfo]
}

/// Mail testing on top of Mailpit (spec 052): per-site inboxes, checks, release through a relay, POP3, spam scoring
/// and shared links. Mailpit does the work; this decides how it is started and what may leave the Mac.
public struct MailTesting: Sendable {
    public let paths: WarrenPaths
    public let secrets: MailSecrets
    let manager: ServiceManager
    private let transport: MailpitAPI.Transport?

    public init(paths: WarrenPaths, secrets: MailSecrets = .keychain, manager: ServiceManager? = nil,
                transport: MailpitAPI.Transport? = nil)
    {
        self.paths = paths
        self.secrets = secrets
        self.manager = manager ?? ServiceManager(paths: paths, mailSecrets: secrets)
        self.transport = transport
    }

    public var settings: MailSettings {
        MailSettings.load(paths)
    }

    // MARK: Mailpit

    public func mailpit() throws -> InstalledService {
        guard let service = manager.list().first(where: { $0.kind == .mailpit }) else { throw MailError.notInstalled }
        return service
    }

    public func api() throws -> MailpitAPI {
        let service = try mailpit()
        let base = URL(string: "http://\(ServiceRecipe.host):\(service.webPort ?? 8025)/")!
        return MailpitAPI(base: base, transport: transport)
    }

    /// The tag Mailpit gives a site's mail: the login name Warren puts in the site's `.env`. Mailpit keeps letters,
    /// digits, spaces, dots, hyphens and underscores.
    public static func tag(forSite siteID: String) -> String {
        String(siteID.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_. ".contains($0)) })
    }

    // MARK: Status

    public func status() -> MailStatus {
        let settings = settings
        let mail = manager.list().first { $0.kind == .mailpit }
        let spam = manager.list().first { $0.kind == .spam }
        let running = mail.map { manager.currentState(of: $0.id) == .running } ?? false
        let relay = settings.relay.map {
            MailStatus.Relay(
                host: $0.host, port: $0.port, security: $0.security.rawValue, username: $0.username,
                passwordStored: secrets.relayPassword.read() != nil, allowedRecipients: $0.allowedRecipients
            )
        }
        return MailStatus(
            inbox: .init(
                installed: mail != nil, running: running, smtpHost: ServiceRecipe.host, smtpPort: mail?.port,
                url: mail.map { "http://\(ServiceRecipe.host):\($0.webPort ?? 8025)" }
            ),
            siteInboxes: true,
            spam: .init(
                enabled: settings.spam, installed: spam != nil,
                running: spam.map { manager.currentState(of: $0.id) == .running } ?? false
            ),
            relay: relay,
            pop3: settings.pop3.map { .init(host: ServiceRecipe.host, port: $0.port, username: $0.username) },
            shares: MailShares(paths: paths).records().map(\.info)
        )
    }

    // MARK: Applying settings

    /// Mailpit reads its settings when it starts, so a change takes effect on the next start. Restarts it now when it
    /// is running. Returns whether it did.
    @discardableResult
    public func apply(onProgress: @Sendable (String) -> Void = { _ in }) async throws -> Bool {
        guard let mail = manager.list().first(where: { $0.kind == .mailpit }),
              await manager.state(of: mail.id) == .running else { return false }
        onProgress("Restarting Mailpit to apply the change")
        try await manager.stop(mail.id)
        try await manager.start(mail.id, onProgress: onProgress)
        return true
    }

    // MARK: Relay

    public func setRelay(_ relay: MailRelay, password: String?) throws {
        let host = relay.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || "/:@".contains($0) }) else {
            throw MailError.invalidRelay("'\(relay.host)' is not a host name or address")
        }
        guard (1 ... 65535).contains(relay.port) else { throw MailError.invalidRelay("the port must be 1 to 65535") }
        if let pattern = relay.allowedRecipients, !pattern.isEmpty,
           (try? NSRegularExpression(pattern: pattern)) == nil
        {
            throw MailError.invalidRelay("'\(pattern)' is not a regular expression")
        }
        var kept = relay
        kept.host = host
        kept.allowedRecipients = relay.allowedRecipients.flatMap { $0.isEmpty ? nil : $0 }
        kept.username = relay.username.flatMap { $0.isEmpty ? nil : $0 }
        if let password, !password.isEmpty {
            try secrets.relayPassword.save(password)
        } else if kept.username == nil {
            secrets.relayPassword.delete()
        }
        var settings = settings
        settings.relay = kept
        try settings.save(paths)
    }

    public func clearRelay() throws {
        var settings = settings
        settings.relay = nil
        try settings.save(paths)
        secrets.relayPassword.delete()
    }

    public static func isAddress(_ text: String) -> Bool {
        text.wholeMatch(of: #/[^@\s<>,;"]+@[^@\s<>,;"]+/#) != nil
    }

    /// Sends one message to the addresses named, through the relay. Nothing else sends mail: there is no "release
    /// all", and the allowed-recipients rule applies on top of what the user names.
    public func release(_ messageID: String, to recipients: [String]) async throws {
        let recipients = recipients.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !recipients.isEmpty else { throw MailError.recipientsNeeded }
        for address in recipients where !Self.isAddress(address) {
            throw MailError.invalidAddress(address)
        }
        guard let relay = settings.relay else { throw MailError.noRelay }
        if let pattern = relay.allowedRecipients, let expression = try? NSRegularExpression(pattern: pattern) {
            for address in recipients
                where expression.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) == nil
            {
                throw MailError.recipientNotAllowed(address)
            }
        }
        try await api().release(messageID, to: recipients)
    }

    // MARK: POP3

    /// Turns POP3 on with a generated login. Calling it again keeps the login and returns no password.
    public func enablePOP3() throws -> MailPOP3Credentials {
        var settings = settings
        let existing = settings.pop3
        let port = try existing?.port ?? Self.freePort(MailSettings.pop3PortChoices, avoiding: manager.takenPorts())
        let pop3 = existing ?? MailPOP3(port: port)
        var password: String?
        if secrets.pop3Password.read() == nil {
            let generated = ServiceManager.newSecret()
            try secrets.pop3Password.save(generated)
            password = generated
        }
        settings.pop3 = pop3
        try settings.save(paths)
        return MailPOP3Credentials(
            host: ServiceRecipe.host,
            port: pop3.port,
            username: pop3.username,
            password: password
        )
    }

    /// A new password, shown once. The old one stops working when Mailpit restarts.
    public func rotatePOP3() throws -> MailPOP3Credentials {
        guard settings.pop3 != nil else { throw MailError.noPOP3 }
        secrets.pop3Password.delete()
        return try enablePOP3()
    }

    public func disablePOP3() throws {
        var settings = settings
        settings.pop3 = nil
        try settings.save(paths)
        secrets.pop3Password.delete()
    }

    static func freePort(
        _ choices: [Int],
        avoiding taken: Set<Int>,
        isFree: (Int) -> Bool = SitePorts.systemIsFree
    ) throws
        -> Int
    {
        guard let port = choices.first(where: { !taken.contains($0) && isFree($0) }) else {
            throw ServiceError.noFreePort("POP3")
        }
        return port
    }

    // MARK: Spam scoring

    /// The Perl modules SpamAssassin needs that macOS ships with its own Perl.
    static let perlModules = ["HTML::Parser", "Net::DNS", "NetAddr::IP", "Digest::SHA", "Archive::Tar", "IO::Zlib"]

    /// Nil when the system Perl can run SpamAssassin, otherwise what is missing.
    public static func spamProblem() -> String? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/perl") else {
            return "SpamAssassin runs on the Perl that macOS provides, and this Mac has none at /usr/bin/perl."
        }
        let missing = perlModules.filter {
            (try? Shell.run("/usr/bin/perl", ["-M\($0)", "-e", "1"]))?.status != 0
        }
        return missing.isEmpty ? nil : "SpamAssassin needs these Perl modules, which this Mac lacks: "
            + missing.joined(separator: ", ")
    }

    /// One action: installs SpamAssassin if needed, records the choice, and restarts Mailpit if it is running.
    public func setSpam(_ enabled: Bool, onProgress: @Sendable (String) -> Void = { _ in }) async throws {
        var settings = settings
        if enabled {
            if let problem = Self.spamProblem() {
                throw MailError.spamFailed(problem)
            }
            _ = try mailpit()
            try await manager.install(.spam, onProgress: onProgress)
        }
        settings.spam = enabled
        try settings.save(paths)
        try await apply(onProgress: onProgress)
        if !enabled, manager.list().contains(where: { $0.kind == .spam }) {
            try await manager.stop("spam")
        }
    }
}
