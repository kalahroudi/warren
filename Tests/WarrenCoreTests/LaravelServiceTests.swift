// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

/// S3 storage, Meilisearch, Typesense and MongoDB (spec 048).
struct LaravelServiceTests {
    private let root: URL
    private let paths: WarrenPaths

    init() throws {
        root = try temporaryDirectory("laravel-services")
        paths = WarrenPaths(root: root.appendingPathComponent("home"))
    }

    private func manager() -> ServiceManager {
        ServiceManager(
            paths: paths, launch: FakeLaunch(), timeout: 1, isFree: { _ in true },
            downloader: { _ in throw ToolInstallError.downloadFailed("offline") }
        )
    }

    private func recipe(_ kind: ServiceKind, port: Int, web: Int? = nil, secret: String? = nil) -> ServiceRecipe {
        let release = ServiceCatalog.release(kind: kind, line: nil)!
        var service = InstalledService(
            id: release.instanceID, kind: kind, version: release.version, port: port, webPort: web
        )
        service.secret = secret
        return ServiceRecipe(service: service, paths: paths)
    }

    @Test func theLaravelEcosystemServersListenOnLoopbackAndKeepKeysOutOfTheirArguments() {
        let s3 = recipe(.s3, port: 9000, web: 9001, secret: "s3key").instance
        #expect(s3.arguments.contains("127.0.0.1:9000") && s3.arguments.contains("127.0.0.1:9001"))
        #expect(s3.arguments.suffix(2).first == "posix")
        #expect(s3.environment["ROOT_ACCESS_KEY_ID"] == "warren" && s3.environment["ROOT_SECRET_ACCESS_KEY"] == "s3key")
        let meilisearch = recipe(.meilisearch, port: 7701, secret: "meilikey").instance
        #expect(meilisearch.arguments.contains("127.0.0.1:7701"))
        #expect(meilisearch.environment["MEILI_MASTER_KEY"] == "meilikey")
        #expect(meilisearch.stopTimeout == 30)
        let typesense = recipe(.typesense, port: 8108, web: 8107, secret: "tskey").instance
        #expect(typesense.arguments.contains("--api-address") && typesense.arguments.contains("--peering-address"))
        #expect(typesense.arguments.filter { $0 == "127.0.0.1" }.count == 2)
        #expect(typesense.environment["TYPESENSE_API_KEY"] == "tskey")
        guard case let .command(check) = typesense.readiness else {
            Issue.record("Typesense should be ready only when /health answers")
            return
        }
        #expect(check.last == "http://127.0.0.1:8108/health")
        let mongodb = recipe(.mongodb, port: 27018).instance
        #expect(mongodb.arguments.starts(with: ["--dbpath"]))
        #expect(mongodb.arguments.contains("--bind_ip") && mongodb.arguments.contains("--nounixsocket"))
        #expect(mongodb.program.hasSuffix("bin/mongod"))
        for instance in [s3, meilisearch, typesense, mongodb] {
            #expect(!instance.arguments.contains { $0.contains("key") }, "\(instance.name) shows its key in ps")
            #expect(!instance.arguments.contains { $0.contains("0.0.0.0") })
        }
    }

    @Test func webConsolesAreOfferedWhereTheServerHasOne() {
        #expect(recipe(.s3, port: 9000, web: 9050).webConsole == "http://127.0.0.1:9050")
        #expect(recipe(.meilisearch, port: 7700).webConsole == "http://127.0.0.1:7700")
        #expect(recipe(.mailpit, port: 1025, web: 8025).webConsole == "http://127.0.0.1:8025")
        #expect(recipe(.typesense, port: 8108, web: 8107).webConsole == nil)
        #expect(recipe(.mongodb, port: 27017).webConsole == nil)
    }

    @Test func pointingASiteAtTheNewServices() {
        let s3 = recipe(.s3, port: 9002, web: 9001, secret: "k").environment(database: "my-shop")
        #expect(s3["AWS_ENDPOINT"] == "http://127.0.0.1:9002" && s3["AWS_USE_PATH_STYLE_ENDPOINT"] == "true")
        #expect(s3["AWS_BUCKET"] == "my-shop" && s3["AWS_ACCESS_KEY_ID"] == "warren")
        #expect(s3["AWS_SECRET_ACCESS_KEY"] == "k" && s3["AWS_DEFAULT_REGION"] == "us-east-1")
        let meili = recipe(.meilisearch, port: 7700, secret: "m").environment(database: nil)
        #expect(meili == ["SCOUT_DRIVER": "meilisearch", "MEILISEARCH_HOST": "http://127.0.0.1:7700",
                          "MEILISEARCH_KEY": "m"])
        let typesense = recipe(.typesense, port: 8109, web: 8107, secret: "t").environment(database: nil)
        #expect(typesense["TYPESENSE_PORT"] == "8109" && typesense["TYPESENSE_API_KEY"] == "t")
        #expect(typesense["SCOUT_DRIVER"] == "typesense")
        let mongodb = recipe(.mongodb, port: 27017).environment(database: "shop")
        #expect(mongodb == ["MONGODB_URI": "mongodb://127.0.0.1:27017", "MONGODB_DATABASE": "shop"])
    }

    @Test func bucketNamesAreValidS3Names() {
        #expect(ServiceRecipe.bucketName(forSite: "My_Shop") == "my-shop")
        #expect(ServiceRecipe.bucketName(forSite: "a") == "site-a")
        #expect(ServiceRecipe.bucketName(forSite: "--x--y--") == "x-y")
        #expect(ServiceRecipe.isValidBucketName("my-shop"))
        #expect(!ServiceRecipe.isValidBucketName("My_Shop"))
        #expect(!ServiceRecipe.isValidBucketName("-shop"))
        #expect(!ServiceRecipe.isValidBucketName("ab"))
        #expect(ServiceRecipe
            .bucketNames(inListing: "<Buckets><Bucket><Name>a-b</Name></Bucket><Bucket><Name>c1</Name>")
            == ["a-b", "c1"])
    }

    @Test func aGeneratedKeySurvivesRemovingTheServiceWithoutItsData() async throws {
        let services = manager()
        let installed = InstalledService(id: "typesense", kind: .typesense, version: "30.2", port: 8108)
        try services.store.save(installed)
        // The program is "installed" so no download is attempted.
        let program = paths.serviceProgram(.typesense, version: "30.2")
        try FileManager.default.createDirectory(at: program, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: program.appendingPathComponent("typesense-server").path, contents: Data(),
            attributes: [.posixPermissions: 0o755]
        )
        let first = try await services.install(.typesense)
        let secret = try #require(first.secret)
        #expect(secret.count == 32)
        try services.store.remove("typesense")
        let again = try await services.install(.typesense)
        #expect(again.secret == secret)
        let mode = try FileManager.default.attributesOfItem(
            atPath: paths.serviceHome("typesense").appendingPathComponent("secret").path
        )[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}
