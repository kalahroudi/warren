// SPDX-License-Identifier: Apache-2.0

import Foundation

public extension WarrenPaths {
    /// Which mail-testing features are on. Never holds a password: those are in the Keychain.
    var mailFile: URL {
        configDirectory.appendingPathComponent("mail.json")
    }

    /// The links to messages and inboxes that are shared, and who may open them.
    var mailSharesFile: URL {
        configDirectory.appendingPathComponent("mail-shares.json")
    }

    /// Files Mailpit reads once while it starts (the relay's login, the POP3 login). Written just before the start
    /// and removed as soon as Mailpit answers, so a password is on disk for seconds, in a folder only the user can
    /// open, and never between runs.
    var mailRuntimeDirectory: URL {
        runDirectory.appendingPathComponent("mail", isDirectory: true)
    }

    var mailShareLog: URL {
        logsDirectory.appendingPathComponent("mail-share.log")
    }
}

/// How the relay server is reached.
public enum MailRelaySecurity: String, Codable, CaseIterable, Sendable {
    /// Plain SMTP, for a relay on this Mac or a trusted network.
    case none
    /// Upgrade the connection with STARTTLS (usually port 587).
    case startTLS = "starttls"
    /// TLS from the first byte (usually port 465).
    case tls
}

/// Where "release" sends a caught message: a real SMTP server the user chose. See spec 052.
public struct MailRelay: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int
    public var username: String?
    public var security: MailRelaySecurity
    /// A Go regular expression that every recipient of a release must match, such as `@example\.com$`. Empty means
    /// any address, which Warren warns about.
    public var allowedRecipients: String?
    /// Prepended to the subject of every released message so the receiver can tell it came from a test system.
    public var subjectPrefix: String?

    public init(
        host: String, port: Int = 587, username: String? = nil, security: MailRelaySecurity = .startTLS,
        allowedRecipients: String? = nil, subjectPrefix: String? = nil
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.security = security
        self.allowedRecipients = allowedRecipients
        self.subjectPrefix = subjectPrefix
    }
}

/// Mailpit's POP3 server, so any mail client can read the inbox.
public struct MailPOP3: Codable, Equatable, Sendable {
    public var port: Int
    public var username: String

    public init(port: Int, username: String = "warren") {
        self.port = port
        self.username = username
    }
}

/// `config/mail.json`.
public struct MailSettings: Codable, Equatable, Sendable {
    public var version = 1
    public var relay: MailRelay?
    public var pop3: MailPOP3?
    /// Mailpit asks the `spam` service to score messages. Off until the user turns it on.
    public var spam = false

    public init(relay: MailRelay? = nil, pop3: MailPOP3? = nil, spam: Bool = false) {
        self.relay = relay
        self.pop3 = pop3
        self.spam = spam
    }

    public static func load(_ paths: WarrenPaths) -> MailSettings {
        guard let data = try? Data(contentsOf: paths.mailFile),
              let settings = try? JSONDecoder().decode(MailSettings.self, from: data) else { return MailSettings() }
        return settings
    }

    public func save(_ paths: WarrenPaths) throws {
        try FileManager.default.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: paths.mailFile, options: .atomic)
    }

    /// The first free loopback port for POP3, from Mailpit's usual 1110.
    public static let pop3PortChoices = [1110] + Array(1111 ... 1129)
}

/// The Keychain items mail testing keeps. Never a file, a log or any output.
public struct MailSecrets: Sendable {
    public let relayPassword: any TokenStore
    public let pop3Password: any TokenStore

    public init(relayPassword: any TokenStore, pop3Password: any TokenStore) {
        self.relayPassword = relayPassword
        self.pop3Password = pop3Password
    }

    public static let keychain = MailSecrets(
        relayPassword: KeychainTokenStore(
            service: "dev.warren.mail", account: "relay-password", label: "Warren: mail relay password"
        ),
        pop3Password: KeychainTokenStore(
            service: "dev.warren.mail", account: "pop3-password", label: "Warren: mail POP3 password"
        )
    )

    public static func memory() -> MailSecrets {
        MailSecrets(relayPassword: MemoryTokenStore(), pop3Password: MemoryTokenStore())
    }
}
