// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a site's plan step needs from a service (specs 016, 017 and 048).
public extension ServiceManager {
    /// The installed instance of the line, the newest installed one when no line is asked for, or a new install.
    func instance(
        _ kind: ServiceKind, line: String?, onProgress: @Sendable (String) -> Void
    ) async throws -> InstalledService {
        let installed = list().filter { $0.kind == kind }
        let newest = installed.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
        let match = line.flatMap { line in
            installed.first { $0.line == line || $0.version.hasPrefix(line) }
        }
        if let found = line == nil ? newest : match {
            return found
        }
        return try await install(kind, line: line, onProgress: onProgress)
    }

    /// Gets a site what its plan's service step needs: installs and starts the instance, creates the site's database
    /// for a database server, and returns the `.env` values that point the site at it.
    func prepare(
        _ kind: ServiceKind, line: String?, siteID: String, database: String?,
        onProgress: @Sendable (String) -> Void = { _ in }
    ) async throws -> [String: String] {
        var service = try await instance(kind, line: line.flatMap { $0.isEmpty ? nil : $0 }, onProgress: onProgress)
        try await start(service.id, onProgress: onProgress)
        service = try self.service(service.id)
        var name: String?
        if kind.keepsSiteData {
            let chosen = database ?? service.databases[siteID] ?? ServiceRecipe.siteDataName(kind, siteID: siteID)
            switch kind {
            case .s3:
                try createBucket(service, name: chosen)
                onProgress("Bucket \(chosen) is ready on \(service.label)")
            case .mongodb:
                // MongoDB creates a database on its first write; the name is only recorded.
                guard ServiceRecipe.isValidDatabaseName(chosen) else { throw ServiceError.invalidDatabaseName(chosen) }
                onProgress("Database \(chosen) will be created on \(service.label) by the site's first write")
            default:
                try createDatabase(service.id, name: chosen)
                onProgress("Database \(chosen) is ready on \(service.label)")
            }
            service.databases[siteID] = chosen
            try store.save(service)
            name = chosen
        }
        return recipe(service).environment(database: name, site: siteID)
    }
}
