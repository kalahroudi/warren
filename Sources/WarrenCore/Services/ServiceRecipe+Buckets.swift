// SPDX-License-Identifier: Apache-2.0

import Foundation

/// S3 storage's buckets (spec 048): names, and the signed `curl` requests that create and list them.
extension ServiceRecipe {
    /// What a site's database or bucket is called by default.
    public static func siteDataName(_ kind: ServiceKind, siteID: String) -> String {
        kind == .s3 ? bucketName(forSite: siteID) : databaseName(forSite: siteID)
    }

    public static func isValidSiteDataName(_ kind: ServiceKind, _ name: String) -> Bool {
        kind == .s3 ? isValidBucketName(name) : isValidDatabaseName(name)
    }

    /// An S3 bucket name: lower-case letters, digits and hyphens, 3 to 63 long, starting and ending with a letter or
    /// digit.
    public static func bucketName(forSite siteID: String) -> String {
        var name = String(siteID.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while name.contains("--") {
            name = name.replacingOccurrences(of: "--", with: "-")
        }
        name = String(name.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(63))
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return name.count < 3 ? "site-\(name.isEmpty ? "files" : name)" : name
    }

    public static func isValidBucketName(_ name: String) -> Bool {
        guard (3 ... 63).contains(name.count), let first = name.first, let last = name.last,
              first.isASCII, last.isASCII, first.isLetter || first.isNumber, last.isLetter || last.isNumber
        else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    // MARK: Buckets

    /// A `curl` configuration holding the S3 key, readable only by the user, so the secret is not in `ps`. The caller
    /// removes it.
    func curlCredentials() throws -> URL {
        let file = paths.serviceHome(service.id).appendingPathComponent(".curl-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try Data("user = \"\(Self.s3AccessKey):\(secret)\"\n".utf8).write(to: file)
        return file
    }

    /// A request signed with AWS Signature Version 4 that prints only the HTTP status.
    private func signedRequest(_ method: [String], path: String, config: URL) -> [String] {
        ["-sS", "-K", config.path, "--aws-sigv4", "aws:amz:\(Self.s3Region):s3"] + method
            + ["-o", "/dev/null", "-w", "%{http_code}", "http://\(Self.host):\(service.port)/\(path)"]
    }

    func createBucketArguments(_ name: String, config: URL) -> [String] {
        signedRequest(["-X", "PUT"], path: name, config: config)
    }

    func headBucketArguments(_ name: String, config: URL) -> [String] {
        signedRequest(["-I"], path: name, config: config)
    }

    func listBucketsArguments(config: URL) -> [String] {
        [
            "-sS", "-f", "-K", config.path, "--aws-sigv4", "aws:amz:\(Self.s3Region):s3",
            "http://\(Self.host):\(service.port)/",
        ]
    }

    /// The `<Name>` of each bucket in a ListBuckets answer.
    static func bucketNames(inListing xml: String) -> [String] {
        xml.components(separatedBy: "<Name>").dropFirst().compactMap { $0.components(separatedBy: "</Name>").first }
    }
}
