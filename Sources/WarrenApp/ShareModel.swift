// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The site whose Share sheet is open.
struct ShareTarget: Identifiable {
    let id: String
    let domain: String
}

/// Sharing for the site page: each site's share status, sharing and unsharing, and connecting a Cloudflare account.
/// The work runs off the main thread through `SiteSharing`, the same code the CLI uses. See specs 023 and 026.
@MainActor
final class ShareModel: ObservableObject {
    @Published private(set) var statuses: [String: ShareStatus] = [:]
    @Published private(set) var records: [String: ShareRecord] = [:]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var account: CloudflareAccount?
    @Published private(set) var zones: [CloudflareZone] = []
    @Published var sheet: ShareTarget?

    let enabled: Bool
    private let paths: WarrenPaths
    private let onChange: () -> Void

    init(paths: WarrenPaths, enabled: Bool, onChange: @escaping () -> Void) {
        self.paths = paths
        self.enabled = enabled
        self.onChange = onChange
        if enabled {
            account = CloudflareConnection(paths: paths).account
        }
    }

    /// Re-reads one site's share. Reading the status looks at launchd and a log, so it runs off the main thread.
    func load(_ id: String) async {
        guard enabled else { return }
        let paths = paths
        let (record, status) = await Task.detached {
            let sharing = SiteSharing(paths: paths)
            return (sharing.record(for: id), sharing.status(of: id))
        }.value
        if records[id] != record {
            records[id] = record
        }
        if statuses[id] != status {
            statuses[id] = status
        }
    }

    func status(_ id: String) -> ShareStatus {
        busy.contains(id) ? .connecting : statuses[id] ?? .off
    }

    func share(_ id: String, _ request: ShareRequest) {
        run(id) { sharing, site in try await sharing.share(site, request) }
    }

    func stop(_ id: String) {
        run(id) { sharing, site in try await sharing.stop(site.id) }
    }

    private func run(_ id: String, _ work: @escaping @Sendable (SiteSharing, ResolvedSite) async throws -> Void) {
        guard enabled, !busy.contains(id) else { return }
        busy.insert(id)
        failures[id] = nil
        let paths = paths
        Task {
            let failure: String? = await Task.detached {
                do {
                    let site = try SiteRegistry(paths: paths).show(id: id)
                    try await work(SiteSharing(paths: paths), site)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            busy.remove(id)
            failures[id] = failure
            await load(id)
            onChange()
        }
    }

    // MARK: Cloudflare account

    /// Checks a pasted token and lists the accounts it can use.
    func accounts(token: String) async throws -> [CloudflareAccountInfo] {
        let paths = paths
        return try await Task.detached { try await CloudflareConnection(paths: paths).accounts(token: token) }.value
    }

    func connect(token: String, account choice: CloudflareAccountInfo) async throws {
        let paths = paths
        account = try await Task.detached {
            try await CloudflareConnection(paths: paths).connect(token: token, account: choice)
        }.value
        await loadZones()
    }

    func loadZones() async {
        guard account != nil else { return }
        let paths = paths
        if let found = try? await Task.detached(operation: { try await CloudflareConnection(paths: paths).zones() })
            .value
        {
            zones = found
        }
    }

    /// Stops every domain share, then forgets the account and its token.
    func disconnect() async throws {
        let paths = paths
        try await Task.detached {
            try await SiteSharing(paths: paths).stopAll(.cloudflareDomain)
            await CloudflareConnection(paths: paths).disconnect()
        }.value
        account = nil
        zones = []
        statuses = [:]
        records = [:]
        onChange()
    }
}
