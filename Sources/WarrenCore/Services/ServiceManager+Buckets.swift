// SPDX-License-Identifier: Apache-2.0

import Foundation

/// S3 storage's buckets (spec 048), created and listed with the system's `curl`.
extension ServiceManager {
    /// Creates an S3 bucket with a signed request from the system's `curl`. Safe to repeat: a bucket this key owns
    /// already counts as created.
    public func createBucket(_ id: String, name: String) throws {
        try createBucket(service(id), name: name)
    }

    func createBucket(_ service: InstalledService, name: String) throws {
        guard ServiceRecipe.isValidBucketName(name) else { throw ServiceError.invalidBucketName(name) }
        let recipe = recipe(service)
        let config = try recipe.curlCredentials()
        defer { try? FileManager.default.removeItem(at: config) }
        let result = try Shell.run("/usr/bin/curl", recipe.createBucketArguments(name, config: config))
        let code = result.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(3)
        guard code == "200" || code == "409" else {
            throw ServiceError.databaseFailed("creating bucket \(name) answered \(result.output.suffix(200))")
        }
        if code == "409", try !bucketExists(service, name: name) {
            throw ServiceError.databaseFailed("the bucket name \(name) is taken")
        }
    }

    func buckets(_ service: InstalledService) throws -> [String] {
        let recipe = recipe(service)
        let config = try recipe.curlCredentials()
        defer { try? FileManager.default.removeItem(at: config) }
        let result = try Shell.run("/usr/bin/curl", recipe.listBucketsArguments(config: config))
        guard result.status == 0 else { throw ServiceError.databaseFailed(result.output) }
        return ServiceRecipe.bucketNames(inListing: result.output)
    }

    private func bucketExists(_ service: InstalledService, name: String) throws -> Bool {
        let recipe = recipe(service)
        let config = try recipe.curlCredentials()
        defer { try? FileManager.default.removeItem(at: config) }
        let result = try Shell.run("/usr/bin/curl", recipe.headBucketArguments(name, config: config))
        return result.output.hasSuffix("200")
    }
}
