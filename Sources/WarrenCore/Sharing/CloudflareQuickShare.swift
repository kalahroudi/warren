// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What both Cloudflare providers need: the managed cloudflared binary and a config file of Warren's own, so a
/// `~/.cloudflared/config.yml` the user keeps for other tunnels never changes what Warren runs.
public struct Cloudflared: Sendable {
    public let paths: WarrenPaths
    public let host: JobHost

    public init(paths: WarrenPaths, launch: any LaunchControlling = LaunchCtl()) {
        self.paths = paths
        host = JobHost(paths: paths, launch: launch)
    }

    public var isInstalled: Bool {
        ToolInstaller(paths: paths).isInstalled(.cloudflared)
    }

    /// Installs the pinned cloudflared the first time a site is shared.
    public func binary() async throws -> URL {
        let installer = ToolInstaller(paths: paths)
        if installer.isInstalled(.cloudflared) {
            return installer.binaryURL(for: .cloudflared)
        }
        return try await installer.install(.cloudflared)
    }

    var configFile: URL {
        paths.runDirectory.appendingPathComponent("cloudflared.yml")
    }

    /// Arguments that come before the subcommand's own: Warren's config, no self-update (Warren pins the version),
    /// and metrics on a free port so several tunnels can run at once.
    func commonArguments() throws -> [String] {
        try FileManager.default.createDirectory(
            at: paths.runDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try Data("# Written by Warren.\nno-autoupdate: true\n".utf8).write(to: configFile, options: .atomic)
        return ["tunnel", "--config", configFile.path, "--no-autoupdate", "--metrics", "127.0.0.1:0"]
    }

    /// The end of a log, for status and errors.
    static func tail(_ url: URL, bytes: UInt64 = 32768) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        return String(bytes: (try? handle.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
    }

    /// cloudflared logs this once a connection to Cloudflare's edge is up.
    static func isConnected(_ log: String) -> Bool {
        log.contains("Registered tunnel connection")
    }

    /// A plain sentence for the last error cloudflared logged, if any.
    static func lastError(_ log: String) -> String? {
        let line = log.split(separator: "\n").last { $0.contains(" ERR ") || $0.contains(" FTL ") }
        guard let line else { return nil }
        let text = line.components(separatedBy: " ERR ").last ?? String(line)
        return text.components(separatedBy: " FTL ").last?.trimmingCharacters(in: .whitespaces)
    }
}

/// A random `https://….trycloudflare.com` link with no account: one cloudflared job per shared site, pointed at the
/// site's share port. The link changes each time sharing starts.
public struct CloudflareQuickShare: ShareProvider {
    public let kind = ShareKind.cloudflareQuick
    public let cloudflared: Cloudflared
    private let timeout: TimeInterval

    public init(cloudflared: Cloudflared, timeout: TimeInterval = 45) {
        self.cloudflared = cloudflared
        self.timeout = timeout
    }

    static func label(_ siteID: String) -> String {
        "dev.warren.share.\(siteID)"
    }

    static func stem(_ siteID: String) -> String {
        "share-\(siteID)"
    }

    /// The link cloudflared prints in a box once the quick tunnel exists.
    public static func quickURL(in log: String) -> String? {
        let pattern = #/https://[a-z0-9-]+\.trycloudflare\.com/#
        return log.matches(of: pattern).map { String($0.output) }.last { !$0.hasPrefix("https://api.") }
    }

    public func share(_ record: ShareRecord) async throws -> ShareRecord {
        let binary = try await cloudflared.binary()
        let paths = cloudflared.paths
        let job = try ManagedJob(
            label: Self.label(record.siteID), stem: Self.stem(record.siteID), program: binary.path,
            arguments: cloudflared.commonArguments() + ["--url", "http://127.0.0.1:\(record.port)"],
            environment: ["HOME": NSHomeDirectory()], directory: paths.runDirectory.path,
            logFile: paths.shareLog(record.siteID)
        )
        try cloudflared.host.start(job)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let log = Cloudflared.tail(paths.shareLog(record.siteID))
            if let url = Self.quickURL(in: log), Cloudflared.isConnected(log) {
                var live = record
                live.hostname = URL(string: url)?.host
                return live
            }
            if let info = cloudflared.host.info(label: job.label), !info.running {
                throw ShareError.tunnelExited(Cloudflared.lastError(log) ?? "cloudflared stopped")
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        try? cloudflared.host.stop(label: job.label, stem: job.stem)
        throw ShareError.timedOut(Int(timeout))
    }

    public func unshare(_ record: ShareRecord) async throws {
        try cloudflared.host.stop(label: Self.label(record.siteID), stem: Self.stem(record.siteID))
    }

    public func status(of record: ShareRecord) -> ShareStatus {
        let label = Self.label(record.siteID)
        guard cloudflared.host.hasPlist(stem: Self.stem(record.siteID)), let info = cloudflared.host.info(label: label)
        else { return .failed("The tunnel is not running. Share again to get a new link.") }
        let log = Cloudflared.tail(cloudflared.paths.shareLog(record.siteID))
        guard info.running else {
            return .failed(Cloudflared.lastError(log) ?? "The tunnel stopped. Share again to get a new link.")
        }
        if let url = Self.quickURL(in: log), Cloudflared.isConnected(log) {
            return .live(url: url)
        }
        return .connecting
    }
}
