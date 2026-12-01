// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct ServiceTests {
    private let root: URL
    private let paths: WarrenPaths

    init() throws {
        root = try temporaryDirectory("services")
        paths = WarrenPaths(root: root.appendingPathComponent("home"))
    }

    private func manager(free: Set<Int>? = nil, archive: URL? = nil) -> ServiceManager {
        ServiceManager(
            paths: paths, launch: FakeLaunch(), timeout: 1,
            isFree: { port in free.map { $0.contains(port) } ?? true },
            downloader: { _ in
                guard let archive else { throw ToolInstallError.downloadFailed("offline") }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.copyItem(at: archive, to: copy)
                return copy
            }
        )
    }

    // MARK: Catalog

    @Test func everyReleaseIsPinnedForBothArchitectures() {
        for release in ServiceCatalog.releases {
            for architecture in [CPUArchitecture.arm64, .intel] {
                let asset = release.assets[architecture]
                #expect(asset != nil, "\(release.label) has no \(architecture.rawValue) download")
                #expect(asset?.url.scheme == "https")
                guard case let .sha256(sum)? = asset?.checksum else {
                    Issue.record("\(release.label) is not pinned by SHA-256")
                    continue
                }
                #expect(sum.count == 64 && sum.allSatisfy(\.isHexDigit), "\(release.label) has no real checksum")
            }
        }
    }

    @Test func instancesAreNamedByKindAndLine() {
        #expect(ServiceCatalog.release(kind: .postgres, line: nil)?.instanceID == "postgres-18")
        #expect(ServiceCatalog.release(kind: .postgres, line: "16")?.instanceID == "postgres-16")
        #expect(ServiceCatalog.release(kind: .postgres, line: "17.12")?.version == "17.12.0")
        #expect(ServiceCatalog.release(kind: .mysql, line: nil)?.instanceID == "mysql-8.4")
        #expect(ServiceCatalog.release(kind: .redis, line: nil)?.instanceID == "redis")
        #expect(ServiceCatalog.release(kind: .mailpit, line: nil)?.label == "Mailpit")
        #expect(ServiceCatalog.release(kind: .postgres, line: "9") == nil)
    }

    // MARK: Installing

    @Test func aWrongChecksumIsRefusedAndNothingIsInstalled() async throws {
        let archive = root.appendingPathComponent("fake.tar.gz")
        try Data("not the real archive".utf8).write(to: archive)
        let services = manager(archive: archive)
        await #expect(throws: ToolInstallError.self) { try await services.install(.mailpit) }
        #expect(services.list().isEmpty)
        #expect(!services.isProgramInstalled(.mailpit, version: "1.33.0"))
        let parent = paths.serviceProgram(.mailpit, version: "1.33.0").deletingLastPathComponent()
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func aBusyDefaultPortMovesTheInstanceToTheNextFreeOne() throws {
        let store = ServiceStore(paths: paths)
        let free: Set = [5434, 5435]
        #expect(store.freePort(ServiceKind.postgres.portChoices, except: "postgres-18") { free.contains($0) } == 5434)
        try store.save(InstalledService(id: "postgres-17", kind: .postgres, version: "17.12.0", port: 5434))
        #expect(store.freePort(ServiceKind.postgres.portChoices, except: "postgres-18") { free.contains($0) } == 5435)
        #expect(store.freePort(ServiceKind.postgres.portChoices, except: "postgres-17") { free.contains($0) } == 5434)
    }

    @Test func theStoreKeepsInstancesAndTheirDatabases() throws {
        let store = ServiceStore(paths: paths)
        var service = InstalledService(id: "mysql-8.4", kind: .mysql, version: "8.4.10", port: 3306)
        service.databases["shop"] = "shop"
        try store.save(service)
        #expect(ServiceStore(paths: paths).get("mysql-8.4") == service)
        try store.remove("mysql-8.4")
        #expect(store.list().isEmpty)
    }

    // MARK: Recipes

    private func recipe(_ kind: ServiceKind, port: Int, web: Int? = nil, secret: String? = nil) -> ServiceRecipe {
        let release = ServiceCatalog.release(kind: kind, line: nil)!
        var service = InstalledService(
            id: release.instanceID,
            kind: kind,
            version: release.version,
            port: port,
            webPort: web
        )
        service.secret = secret
        return ServiceRecipe(service: service, paths: paths)
    }

    @Test func everyServerListensOnLoopbackOnly() {
        let postgres = recipe(.postgres, port: 5433).instance
        #expect(postgres.arguments.contains("listen_addresses=127.0.0.1"))
        #expect(postgres.arguments.contains("port=5433"))
        #expect(postgres.readiness == .command([
            paths.serviceProgram(.postgres, version: "18.7.0").appendingPathComponent("bin/pg_isready").path,
            "-q", "-h", "127.0.0.1", "-p", "5433",
        ]))
        #expect(postgres.stopTimeout == 30)
        let mysql = recipe(.mysql, port: 3307)
        #expect(mysql.mysqlSettings.contains("bind-address = 127.0.0.1"))
        #expect(mysql.mysqlSettings.contains("port = 3307"))
        #expect(mysql.mysqlSettings.contains("mysqlx = OFF"))
        let redis = recipe(.redis, port: 6380).instance
        #expect(redis.arguments.starts(with: ["--bind", "127.0.0.1", "--port", "6380"]))
        #expect(redis.readiness == .port(6380))
        let mailpit = recipe(.mailpit, port: 1025, web: 8026).instance
        #expect(mailpit.arguments.contains("127.0.0.1:1025") && mailpit.arguments.contains("127.0.0.1:8026"))
        #expect(mailpit.readiness == .port(8026))
        #expect(mailpit.stopTimeout == 5)
    }

    @Test func aDataFolderIsCreatedOnlyOnTheFirstStart() throws {
        let postgres = recipe(.postgres, port: 5432)
        let first = try postgres.preparation()
        #expect(first.first?.contains("--auth=trust") == true)
        let data = paths.serviceData("postgres-18")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("18".utf8).write(to: data.appendingPathComponent("PG_VERSION"))
        #expect(try postgres.preparation().isEmpty)
        let mysql = recipe(.mysql, port: 3306)
        #expect(try mysql.preparation().first?.last == "--initialize-insecure")
        #expect(FileManager.default.fileExists(atPath: mysql.mysqlConfig.path))
    }

    @Test func databaseNamesAreSafe() {
        #expect(ServiceRecipe.databaseName(forSite: "my-shop") == "my_shop")
        #expect(ServiceRecipe.databaseName(forSite: "2fa") == "site_2fa")
        #expect(ServiceRecipe.isValidDatabaseName("shop_1"))
        #expect(!ServiceRecipe.isValidDatabaseName("shop; DROP"))
        #expect(!ServiceRecipe.isValidDatabaseName("1shop"))
        #expect(recipe(.postgres, port: 5432).createDatabaseCommand("a`b") == nil)
        #expect(recipe(.redis, port: 6379).createDatabaseCommand("shop") == nil)
    }

    @Test func connectionDetailsUseTheRealPort() {
        #expect(recipe(.postgres, port: 5433).connection.url == "postgresql://postgres@127.0.0.1:5433/postgres")
        let env = recipe(.mysql, port: 3307).environment(database: "shop")
        #expect(env["DB_PORT"] == "3307" && env["DB_USERNAME"] == "root" && env["DB_DATABASE"] == "shop")
        #expect(env["DATABASE_URL"] == "mysql://root@127.0.0.1:3307/shop")
        #expect(recipe(.mailpit, port: 1026, web: 8025).environment(database: nil)["MAIL_PORT"] == "1026")
    }

    // MARK: .env

    @Test func pointingEnvKeepsValuesTheUserChose() throws {
        let env = root.appendingPathComponent(".env")
        let example = root.appendingPathComponent(".env.example")
        try "DB_HOST=127.0.0.1\nDB_PORT=5432\nDB_DATABASE=laravel\nDB_USERNAME=me\nDB_PASSWORD=secret\nOTHER=1\n"
            .write(to: example, atomically: true, encoding: .utf8)
        try "DB_HOST=127.0.0.1\nDB_PORT=5432\nDB_DATABASE=laravel\nDB_USERNAME=alice\nDB_PASSWORD=secret\nOTHER=1\n"
            .write(to: env, atomically: true, encoding: .utf8)
        let written = try EnvEditor.point(
            [
                "DB_PORT": "5433",
                "DB_DATABASE": "shop",
                "DB_USERNAME": "postgres",
                "DB_PASSWORD": "",
                "DATABASE_URL": "x"
            ],
            file: env, example: example, defaults: ServiceRecipe.wellKnownDefaults
        )
        #expect(written.sorted() == ["DB_DATABASE", "DB_PASSWORD", "DB_PORT"])
        let text = try String(contentsOf: env, encoding: .utf8)
        #expect(text.contains("DB_PORT=5433") && text.contains("DB_DATABASE=shop") && text.contains("DB_PASSWORD=\n"))
        // alice is the user's own value; DATABASE_URL is not in the file, so it is not added.
        #expect(text.contains("DB_USERNAME=alice") && !text.contains("DATABASE_URL"))
        #expect(try EnvEditor.point(["DB_PORT": "5433"], file: env, example: example).isEmpty)
    }

    @Test func redisIsWantedOnlyWhenADriverUsesIt() {
        let laravelDefault = EnvFile("REDIS_HOST=127.0.0.1\nCACHE_STORE=database\nQUEUE_CONNECTION=database\n")
        #expect(ServiceHints.needs(in: laravelDefault, file: ".env").isEmpty)
        let queue = EnvFile("REDIS_HOST=127.0.0.1\nQUEUE_CONNECTION=redis\n")
        #expect(ServiceHints.needs(in: queue, file: ".env").map(\.id) == ["redis"])
    }

    // MARK: The plan

    private func laravel(_ env: String) throws -> ResolvedSite {
        let directory = root.appendingPathComponent("shop-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"{"require":{"php":"^8.2","laravel/framework":"^12.0"}}"#
            .write(to: directory.appendingPathComponent("composer.json"), atomically: true, encoding: .utf8)
        try "".write(to: directory.appendingPathComponent("artisan"), atomically: true, encoding: .utf8)
        try env.write(to: directory.appendingPathComponent(".env.example"), atomically: true, encoding: .utf8)
        return try SiteRegistry(paths: paths).preview(path: directory.path)
    }

    @Test func aDatabaseServiceIsAStepMigrationsWaitFor() throws {
        let site =
            try laravel(
                "DB_CONNECTION=pgsql\nDB_PORT=5432\nQUEUE_CONNECTION=redis\nMAIL_MAILER=smtp\nMAIL_HOST=127.0.0.1\n"
            )
        let plan = SetupPlanner(paths: paths).plan(for: site, registered: false, inventory: [])
        let postgres = plan.steps.first { $0.id == "service-postgres" }
        #expect(postgres?.state == .todo)
        #expect(postgres?.payload["service"] == "postgres")
        #expect(postgres?.detail.contains("Downloads PostgreSQL 18") == true)
        #expect(plan.steps.first { $0.id == "service-redis" }?.state == .todo)
        #expect(plan.steps.first { $0.id == "service-mailpit" }?.state == .todo)
        let migrate = plan.steps.first { $0.id == "migrate" }
        #expect(migrate?.state == .todo)
        #expect(migrate?.waitsFor.contains("service-postgres") == true)
        #expect(migrate?.waitsFor.contains("service-redis") == false)
        #expect(PlanRunner.selectedSteps(plan).contains { $0.id == "service-postgres" })
    }

    @Test func aConnectionNamedByTheProjectIsReadFromItsConfig() {
        let config = """
        <?php
        return [
            'default' => env('DB_CONNECTION', 'central'),
            'connections' => [
                'sqlite' => [
                    'driver' => 'sqlite',
                    'database' => env('DB_DATABASE', database_path('database.sqlite')),
                ],
                'central' => [
                    'url' => env('DATABASE_URL'),
                    'options' => extension_loaded('pdo_mysql') ? array_filter([
                        PDO::MYSQL_ATTR_SSL_CA => env('MYSQL_ATTR_SSL_CA'),
                    ]) : [],
                    'driver' => 'mysql',
                ],
                "reports" => ["driver" => "pgsql"],
            ],
        ];
        """
        let drivers = ServiceHints.connectionDrivers(php: config)
        #expect(drivers == ["sqlite": "sqlite", "central": "mysql", "reports": "pgsql"])
        let needs = ServiceHints.needs(in: EnvFile("DB_CONNECTION=central\n"), file: ".env", connections: drivers)
        #expect(needs.map(\.id) == ["mysql"])
        #expect(needs.first?.evidence == ".env: DB_CONNECTION=central, a mysql connection in config/database.php")
        // A name the project does not define is still not a service.
        #expect(ServiceHints.needs(in: EnvFile("DB_CONNECTION=other\n"), file: ".env", connections: drivers).isEmpty)
    }

    @Test func aTenancyAppWithItsOwnConnectionNameGetsItsDatabase() throws {
        let site = try laravel("DB_CONNECTION=central\nDB_PORT=3306\nDB_DATABASE=laravel\n")
        let config = URL(fileURLWithPath: site.path).appendingPathComponent("config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try "<?php return ['connections' => ['central' => ['driver' => 'mysql']]];"
            .write(to: config.appendingPathComponent("database.php"), atomically: true, encoding: .utf8)
        let plan = SetupPlanner(paths: paths).plan(for: site, registered: false, inventory: [])
        let mysql = plan.steps.first { $0.id == "service-mysql" }
        #expect(mysql?.state == .todo)
        #expect(plan.steps.first { $0.id == "migrate" }?.waitsFor.contains("service-mysql") == true)
    }

    @Test func aSiteCanAskForAVersionInWarrenToml() throws {
        var site = try laravel("DB_CONNECTION=mysql\n")
        try "[services]\nmysql = \"8.4\"\n".write(
            to: URL(fileURLWithPath: site.path).appendingPathComponent(".warren.toml"), atomically: true,
            encoding: .utf8
        )
        site = try SiteRegistry(paths: paths).preview(path: site.path)
        let plan = SetupPlanner(paths: paths).plan(for: site, registered: false, inventory: [])
        #expect(plan.steps.first { $0.id == "service-mysql" }?.payload["line"] == "8.4")
    }

    @Test func minioSettingsGetTheS3StorageStep() throws {
        let site = try laravel("MINIO_ENDPOINT=http://127.0.0.1:9000\n")
        let plan = SetupPlanner(paths: paths).plan(for: site, registered: false, inventory: [])
        let step = plan.steps.first { $0.id == "service-s3" }
        #expect(step?.state == .todo)
        #expect(step?.payload["service"] == "s3")
        #expect(step?.detail.contains("Downloads S3 storage") == true)
    }

    @Test func missingEndpointSettingsAreAddedAndChosenValuesKept() throws {
        let env = root.appendingPathComponent(".env")
        try "FILESYSTEM_DISK=s3\nAWS_ACCESS_KEY_ID=\nAWS_SECRET_ACCESS_KEY=\nAWS_DEFAULT_REGION=us-east-1\nAWS_BUCKET=\n"
            .write(to: env, atomically: true, encoding: .utf8)
        let values = recipe(.s3, port: 9000, web: 9001, secret: "k").environment(database: "shop")
        let written = try EnvEditor.point(
            values, file: env, example: nil, defaults: ServiceRecipe.wellKnownDefaults,
            adding: ServiceRecipe.addedWhenMissing(.s3)
        )
        #expect(Set(written) == Set(values.keys).subtracting(["AWS_DEFAULT_REGION"]))
        let text = try String(contentsOf: env, encoding: .utf8)
        #expect(text.hasSuffix("AWS_ENDPOINT=http://127.0.0.1:9000\nAWS_USE_PATH_STYLE_ENDPOINT=true\n"))
        #expect(text.contains("AWS_BUCKET=shop\n") && text.contains("AWS_SECRET_ACCESS_KEY=k\n"))
        #expect(SetupPlanner.envPoints(EnvFile(text), at: recipe(.s3, port: 9000, secret: "k"), site: "shop"))
        // A second run changes nothing, and a bucket the user named is kept.
        #expect(try EnvEditor.point(values, file: env, example: nil, adding: ServiceRecipe.addedWhenMissing(.s3))
            .isEmpty)
        try text.replacingOccurrences(of: "AWS_BUCKET=shop", with: "AWS_BUCKET=media")
            .write(to: env, atomically: true, encoding: .utf8)
        #expect(try EnvEditor.point(values, file: env, example: nil, defaults: ServiceRecipe.wellKnownDefaults)
            == [])
    }
}
