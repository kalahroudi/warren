// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The ways a site can be shared. Each is implemented by one `ShareProvider`. See spec 023.
public enum ShareKind: String, Codable, CaseIterable, Sendable {
    /// A random public link with no account (spec 026).
    case cloudflareQuick = "cloudflare-quick"
    /// A name on the user's own domain, through their Cloudflare account (spec 026).
    case cloudflareDomain = "cloudflare-domain"

    public var title: String {
        switch self {
        case .cloudflareQuick: "Quick link"
        case .cloudflareDomain: "Your domain"
        }
    }
}

/// Who may open a shared site. Empty means anyone with the link.
public struct ShareAccess: Codable, Equatable, Sendable {
    /// Exact addresses, such as `ana@example.com`.
    public var emails: [String]
    /// Whole email domains, such as `example.com`.
    public var emailDomains: [String]

    public init(emails: [String] = [], emailDomains: [String] = []) {
        self.emails = emails
        self.emailDomains = emailDomains
    }

    public var isOpen: Bool {
        emails.isEmpty && emailDomains.isEmpty
    }

    /// Splits what the user typed: addresses go to `emails`, bare domains (or `@domain`) to `emailDomains`.
    public static func parse(_ text: String) -> ShareAccess {
        var access = ShareAccess()
        let words = text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" || $0 == ";" })
        for word in words.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !word.isEmpty {
            if word.hasPrefix("@") {
                access.emailDomains.append(String(word.dropFirst()))
            } else if word.contains("@") {
                access.emails.append(word)
            } else if word.contains(".") {
                access.emailDomains.append(word)
            }
        }
        return access
    }

    /// The same list as text, the way `parse` reads it.
    public var text: String {
        (emails + emailDomains.map { "@\($0)" }).joined(separator: ", ")
    }
}

/// What the user asked for when sharing a site.
public struct ShareRequest: Equatable, Sendable {
    public var kind: ShareKind
    /// For a domain share: the full public name, such as `shop.example.com`.
    public var hostname: String?
    /// For a domain share: the Cloudflare zone the name belongs to.
    public var zoneID: String?
    public var access: ShareAccess

    public init(kind: ShareKind, hostname: String? = nil, zoneID: String? = nil, access: ShareAccess = ShareAccess()) {
        self.kind = kind
        self.hostname = hostname
        self.zoneID = zoneID
        self.access = access
    }
}

/// One shared site, as kept in `config/shares.json`. The ids of what Warren created at the provider are kept so
/// that unsharing removes exactly those and nothing else.
public struct ShareRecord: Codable, Equatable, Sendable {
    public var siteID: String
    public var kind: ShareKind
    /// The loopback port the proxy listens on for this share.
    public var port: Int
    /// The public name, once known. A quick link learns it from the tunnel.
    public var hostname: String?
    public var zoneID: String?
    public var access: ShareAccess
    /// A DNS record Warren created for the name. Nil when the record already pointed at the tunnel.
    public var dnsRecordID: String?
    /// The Cloudflare Access application Warren created for the name.
    public var accessAppID: String?

    public init(
        siteID: String, kind: ShareKind, port: Int, hostname: String? = nil, zoneID: String? = nil,
        access: ShareAccess = ShareAccess(), dnsRecordID: String? = nil, accessAppID: String? = nil
    ) {
        self.siteID = siteID
        self.kind = kind
        self.port = port
        self.hostname = hostname
        self.zoneID = zoneID
        self.access = access
        self.dnsRecordID = dnsRecordID
        self.accessAppID = accessAppID
    }

    public var url: String? {
        hostname.map { "https://\($0)" }
    }
}

/// What the site page shows about a share.
public enum ShareStatus: Equatable, Sendable {
    case off
    case connecting
    case live(url: String)
    case failed(String)

    public var word: String {
        switch self {
        case .off: "off"
        case .connecting: "connecting"
        case .live: "live"
        case .failed: "failed"
        }
    }

    public var url: String? {
        if case let .live(url) = self {
            return url
        }
        return nil
    }
}

/// One way of making a local site reachable from elsewhere. Warren's proxy serves each shared site on its own
/// loopback port (`ShareRecord.port`); a provider carries that port to the outside world and takes it down again.
/// Providers keep no state of their own beyond what they return in the record.
public protocol ShareProvider: Sendable {
    var kind: ShareKind { get }
    /// Makes the share live and returns the record with what was created filled in.
    func share(_ record: ShareRecord) async throws -> ShareRecord
    /// Takes the share down and removes what `share` created. Safe to call twice.
    func unshare(_ record: ShareRecord) async throws
    /// Read from files and launchd only, so it is cheap enough to call on every refresh.
    func status(of record: ShareRecord) -> ShareStatus
}
