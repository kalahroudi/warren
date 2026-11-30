// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// A real quick tunnel: downloads Caddy and cloudflared, runs a stand-in site behind Caddy's share server, shares it
/// through real launchd and fetches it over the internet. Off by default; needs a network connection.
/// Run with `WARREN_INTEGRATION=1 swift test --filter ShareIntegrationTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WARREN_INTEGRATION"] == "1"))
struct ShareIntegrationTests {
    @Test func aQuickLinkReachesALocalSiteThroughCaddyAndCloudflare() async throws {
        // A short root, so Caddy's admin socket path fits the macOS limit.
        let root = URL(fileURLWithPath: "/tmp/wsh-\(UUID().uuidString.prefix(6).lowercased())", isDirectory: true)
        let paths = WarrenPaths(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let marker = "shared-from-warren-\(UUID().uuidString.prefix(8))"
        let folder = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<p>\(marker)</p>\n".utf8).write(to: folder.appendingPathComponent("index.html"))
        let sitePort = try freePort()
        try Data("[run]\nport = \(sitePort)\n".utf8).write(to: folder.appendingPathComponent(".warren.toml"))
        let site = try SiteRegistry(paths: paths).add(path: folder.path, name: "standin")

        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(sitePort), "--bind", "127.0.0.1", "--directory", folder.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }

        let installer = ToolInstaller(paths: paths)
        try await installer.install(.caddy)
        try await installer.install(.cloudflared)
        let ports = try ProxyPorts(http: freePort(), https: freePort())
        let proxy = ProxyService(paths: paths)
        let launch = try proxy.prepareRun(ports: ports)
        let caddy = Process()
        caddy.executableURL = launch.binary
        caddy.arguments = launch.arguments
        caddy.environment = launch.environment
        caddy.standardOutput = FileHandle.nullDevice
        caddy.standardError = FileHandle.nullDevice
        try caddy.run()
        defer { caddy.terminate() }
        try await waitFor(seconds: 20) { proxy.isRunning() && PortCheck.isListening(sitePort) }

        let sharing = SiteSharing(paths: paths, proxyRunning: { proxy.isRunning() }, reloadProxy: {
            (try? proxy.reload(ports: ports)) == nil ? ["proxy: reload failed"] : []
        })
        let record = try await sharing.share(site, ShareRequest(kind: .cloudflareQuick))
        defer { Task { try? await sharing.stop(site.id) } }
        let url = try #require(record.url)
        #expect(url.hasSuffix(".trycloudflare.com"))
        #expect(sharing.status(of: site.id) == .live(url: url))

        // The share port answers for any host name, as cloudflared sends the public one.
        var local = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(record.port)/")))
        local.setValue("someone.trycloudflare.com", forHTTPHeaderField: "Host")
        let (localBody, _) = try await URLSession.shared.data(for: local)
        #expect(String(bytes: localBody, encoding: .utf8)?.contains(marker) == true)

        // The public link reaches the same page over the internet. A new name can take a few seconds to resolve.
        let body = try await fetch(url, within: 90)
        #expect(body.contains(marker))

        try await sharing.stop(site.id)
        #expect(sharing.status(of: site.id) == .off)
        #expect(!JobHost(paths: paths).hasPlist(stem: "share-\(site.id)"))
        #expect(LaunchCtl().info(label: "dev.warren.share.\(site.id)") == nil)
    }

    private func freePort() throws -> Int {
        let (descriptor, port) = try listeningSocket()
        close(descriptor)
        return port
    }

    private func waitFor(seconds: Double, _ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !ready() {
            guard Date() < deadline else { throw ShareError.timedOut(Int(seconds)) }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Fetched with curl, which asks DNS again on each try instead of remembering a name that did not exist yet.
    private func fetch(_ url: String, within seconds: Double) async throws -> String {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let result = try Shell.run("/usr/bin/curl", ["-sS", "--fail", "-m", "15", url])
            if result.status == 0 {
                return result.output
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw ShareError.timedOut(Int(seconds))
    }
}
