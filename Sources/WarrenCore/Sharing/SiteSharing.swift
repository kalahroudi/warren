// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum ShareError: Error, Equatable, LocalizedError, Sendable {
    case proxyNotRunning
    case noHostname
    case invalidHostname(String)
    case tunnelExited(String)
    case timedOut(Int)
    case notShared(String)
    case proxy(String)

    public var errorDescription: String? {
        switch self {
        case .proxyNotRunning:
            "Warren's local proxy is not running, and a shared site goes through it. Finish setup or resume Warren first."
        case .noHostname: "choose a name for the site on one of your domains"
        case let .invalidHostname(name): "\(name) is not a valid host name"
        case let .tunnelExited(cause): "the tunnel stopped: \(cause)"
        case let .timedOut(seconds): "the tunnel did not connect within \(seconds) seconds. Check the internet connection."
        case let .notShared(id): "\(id) is not shared"
        case let .proxy(message): "the proxy could not be updated: \(message)"
        }
    }
}

/// Shares and unshares sites for the app and the CLI. Keeps `config/shares.json`, gives each shared site its own
/// loopback port on the proxy, and hands the rest to the provider for the chosen kind. See specs 023 and 026.
public struct SiteSharing: Sendable {
    public let paths: WarrenPaths
    public let store: ShareStore
    private let providers: [ShareKind: any ShareProvider]
    private let proxyRunning: @Sendable () -> Bool
    private let reloadProxy: @Sendable () -> [String]

    public init(
        paths: WarrenPaths,
        providers: [any ShareProvider]? = nil,
        store: ShareStore? = nil,
        proxyRunning: (@Sendable () -> Bool)? = nil,
        reloadProxy: (@Sendable () -> [String])? = nil
    ) {
        self.paths = paths
        self.store = store ?? ShareStore(paths: paths)
        let cloudflared = Cloudflared(paths: paths)
        let list = providers ?? [CloudflareQuickShare(cloudflared: cloudflared),
                                 CloudflareDomainShare(cloudflared: cloudflared)]
        self.providers = Dictionary(uniqueKeysWithValues: list.map { ($0.kind, $0) })
        self.proxyRunning = proxyRunning ?? { NetworkServices(paths: paths).status().proxy.running }
        self.reloadProxy = reloadProxy ?? { NetworkServices(paths: paths).applyRegistryChange() }
    }

    public func record(for siteID: String) -> ShareRecord? {
        store.record(for: siteID)
    }

    public func status(of siteID: String) -> ShareStatus {
        guard let record = store.record(for: siteID), let provider = providers[record.kind] else { return .off }
        return provider.status(of: record)
    }

    /// Shares the site, replacing any earlier share of it, and returns once the link works.
    @discardableResult
    public func share(_ site: ResolvedSite, _ request: ShareRequest) async throws -> ShareRecord {
        guard proxyRunning() else { throw ShareError.proxyNotRunning }
        guard let provider = providers[request.kind] else { throw ShareError.notShared(site.id) }
        let hostname = try request.kind == .cloudflareDomain ? Self.validated(request.hostname) : nil
        if let previous = store.record(for: site.id),
           previous.kind != request.kind || previous.hostname != hostname
        {
            try await stop(site.id)
        }
        let previous = store.record(for: site.id)
        var record = try ShareRecord(
            siteID: site.id, kind: request.kind, port: store.port(for: site.id), hostname: hostname,
            zoneID: request.zoneID, access: request.kind == .cloudflareDomain ? request.access : ShareAccess(),
            dnsRecordID: previous?.dnsRecordID, accessAppID: previous?.accessAppID
        )
        try store.put(record)
        try applyProxy()
        do {
            record = try await provider.share(record)
            try store.put(record)
            return record
        } catch {
            try? await provider.unshare(record)
            try? store.remove(site.id)
            _ = reloadProxy()
            throw error
        }
    }

    /// Takes the share down and removes what Warren created for it.
    public func stop(_ siteID: String) async throws {
        guard let record = store.record(for: siteID) else { return }
        if let provider = providers[record.kind] {
            try await provider.unshare(record)
        }
        try store.remove(siteID)
        _ = reloadProxy()
    }

    /// Stops every share of one kind, as disconnecting an account does.
    public func stopAll(_ kind: ShareKind) async throws {
        for record in store.records() where record.kind == kind {
            try await stop(record.siteID)
        }
    }

    private func applyProxy() throws {
        if let problem = reloadProxy().first(where: { $0.hasPrefix("proxy") }) {
            throw ShareError.proxy(problem)
        }
    }

    /// A lowercase DNS name of letters, digits and hyphens, with at least two labels.
    static func validated(_ hostname: String?) throws -> String {
        guard let name = hostname?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty else {
            throw ShareError.noHostname
        }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        let valid = labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        guard valid else { throw ShareError.invalidHostname(name) }
        return name
    }

    /// The name suggested for a site on a zone: the site's id under the zone.
    public static func suggestedHostname(siteID: String, zone: String) -> String {
        "\(siteID).\(zone)"
    }
}
