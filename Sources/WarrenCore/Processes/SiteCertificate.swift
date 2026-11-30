// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A certificate for a site's names, signed by Warren's local certificate authority, for dev servers that serve HTTPS
/// themselves (Vite, so the page and its scripts share the trusted `https://<site>.test` origin). The proxy's own
/// certificates last hours and renew inside Caddy; this one lasts 30 days and is replaced a week before it ends.
/// `openssl` does the work.
public enum SiteCertificate {
    public static let lifetimeDays = 30

    public struct Files: Equatable, Sendable {
        public let key: URL
        public let certificate: URL
    }

    /// Nil when the local certificate authority does not exist yet (the proxy has never run).
    public static func ensure(for site: ResolvedSite, paths: WarrenPaths, now: Date = Date()) throws -> Files? {
        let authority = paths.caddyRootCertificate
        let authorityKey = authority.deletingLastPathComponent().appendingPathComponent("root.key")
        let manager = FileManager.default
        guard manager.fileExists(atPath: authority.path), manager.fileExists(atPath: authorityKey.path),
              !site.domains.isEmpty else { return nil }
        let files = Files(
            key: paths.runDirectory.appendingPathComponent("tls-\(site.id).key"),
            certificate: paths.runDirectory.appendingPathComponent("tls-\(site.id).crt")
        )
        let names = paths.runDirectory.appendingPathComponent("tls-\(site.id).names")
        let wanted = site.domains.joined(separator: ",")
        if let created = try? manager.attributesOfItem(atPath: files.certificate.path)[.modificationDate] as? Date,
           now.timeIntervalSince(created) < Double(lifetimeDays - 7) * 86400,
           (try? String(contentsOf: names, encoding: .utf8)) == wanted
        {
            return files
        }
        try manager.createDirectory(
            at: paths.runDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let request = paths.runDirectory.appendingPathComponent("tls-\(site.id).csr")
        let extensions = paths.runDirectory.appendingPathComponent("tls-\(site.id).ext")
        defer {
            try? manager.removeItem(at: request)
            try? manager.removeItem(at: extensions)
        }
        let subjectNames = (site.domains.map { "DNS:\($0)" } + ["IP:127.0.0.1"]).joined(separator: ",")
        try Data("""
        subjectAltName=\(subjectNames)
        basicConstraints=critical,CA:FALSE
        keyUsage=critical,digitalSignature,keyEncipherment
        extendedKeyUsage=serverAuth

        """.utf8).write(to: extensions)
        try run([
            "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-pkeyopt",
            "ec_param_enc:named_curve",
            "-nodes",
            "-keyout", files.key.path, "-subj", "/CN=\(site.domains[0])", "-out", request.path,
        ])
        try run([
            "x509", "-req", "-in", request.path, "-CA", authority.path, "-CAkey", authorityKey.path,
            "-set_serial", String(UInt32.random(in: 1 ... UInt32.max)), "-days", String(lifetimeDays), "-sha256",
            "-extfile", extensions.path, "-out", files.certificate.path,
        ])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.key.path)
        try Data(wanted.utf8).write(to: names)
        return files
    }

    private static func run(_ arguments: [String]) throws {
        let result = try Shell.run("/usr/bin/openssl", arguments)
        guard result.status == 0 else { throw CertificateError.failed(result.output) }
    }
}

public enum CertificateError: Error, Equatable, LocalizedError, Sendable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .failed(output): "could not make a certificate for the dev server: \(output.prefix(200))"
        }
    }
}
