// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Creating, dropping and listing the databases of a database server (specs 016 and 048).
public extension ServiceManager {
    func createDatabase(_ id: String, name: String) throws {
        let service = try service(id)
        if service.kind == .s3 {
            return try createBucket(service, name: name)
        }
        guard ServiceRecipe.isValidDatabaseName(name) else { throw ServiceError.invalidDatabaseName(name) }
        guard let command = recipe(service).createDatabaseCommand(name)
        else { throw ServiceError.noDatabases(service.label) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 || result.output.contains("already exists") else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func dropDatabase(_ id: String, name: String) throws {
        let service = try service(id)
        guard let command = recipe(service).dropDatabaseCommand(name)
        else { throw ServiceError.invalidDatabaseName(name) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var updated = service
        updated.databases = updated.databases.filter { $0.value != name }
        try store.save(updated)
    }

    func databases(_ id: String) throws -> [String] {
        let service = try service(id)
        if service.kind == .s3 {
            return try buckets(service)
        }
        guard let command = recipe(service).listDatabasesCommand()
        else { throw ServiceError.noDatabases(service.label) }
        let result = try Shell.run(command[0], Array(command.dropFirst()))
        guard result.status == 0 else {
            throw ServiceError.databaseFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
