// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The `.env` values that point a site at a service (specs 016, 017 and 048).
public extension ServiceRecipe {
    // MARK: Settings for a site

    /// Values frameworks and starter files ship with, which stand in for "not chosen yet". A value outside these is
    /// the user's, and is never replaced.
    static let wellKnownDefaults: [String: Set<String>] = [
        "DB_HOST": ["127.0.0.1", "localhost", "mysql", "mariadb", "pgsql", "postgres", "db", "database"],
        "DB_PORT": ["3306", "5432"],
        "DB_DATABASE": ["laravel", "forge", "homestead", "app", "database"],
        "DB_USERNAME": ["root", "postgres", "forge", "homestead", "sail", "user"],
        "DB_PASSWORD": ["password", "secret", "root", "postgres", "homestead"],
        "REDIS_HOST": ["127.0.0.1", "localhost", "redis"],
        "REDIS_PORT": ["6379"],
        "MAIL_HOST": ["127.0.0.1", "localhost", "mailpit", "mailhog"],
        "MAIL_PORT": ["1025", "2525"],
        "MAIL_USERNAME": ["null", "mailpit", "mailhog"],
        "MAIL_PASSWORD": ["null"],
        "MAIL_MAILER": ["log", "array"],
        "AWS_ACCESS_KEY_ID": ["sail", "minioadmin", "minio"],
        "AWS_SECRET_ACCESS_KEY": ["password", "minioadmin", "secret"],
        "AWS_DEFAULT_REGION": ["us-east-1"],
        "AWS_BUCKET": ["laravel", "local"],
        "AWS_USE_PATH_STYLE_ENDPOINT": ["false"],
        "AWS_ENDPOINT": ["http://localhost:9000", "http://127.0.0.1:9000", "http://minio:9000"],
        "SCOUT_DRIVER": ["null", "collection", "database"],
        "MEILISEARCH_HOST": ["http://localhost:7700", "http://127.0.0.1:7700", "http://meilisearch:7700"],
        "MEILISEARCH_KEY": ["masterkey"],
        "TYPESENSE_HOST": ["localhost", "127.0.0.1", "typesense"],
        "TYPESENSE_PORT": ["8108"],
        "TYPESENSE_PROTOCOL": ["http"],
        "TYPESENSE_API_KEY": ["xyz", "masterkey"],
        "MONGODB_URI": ["mongodb://localhost:27017", "mongodb://127.0.0.1:27017", "mongodb://mongodb:27017"],
        "MONGODB_DATABASE": ["laravel", "laravel_app"],
    ]

    /// The `.env` setting that names the site's own database or bucket, which the user may have chosen.
    static func siteDataKey(_ kind: ServiceKind) -> String? {
        switch kind {
        case .postgres, .mysql: "DB_DATABASE"
        case .mongodb: "MONGODB_DATABASE"
        case .s3: "AWS_BUCKET"
        default: nil
        }
    }

    /// Settings added to `.env` when it does not list them: without them a client talks to the cloud service, or to
    /// nothing. Every other setting is written only where `.env` already lists it.
    var addedWhenMissing: Set<String> {
        Self.addedWhenMissing(service.kind)
    }

    static func addedWhenMissing(_ kind: ServiceKind) -> Set<String> {
        switch kind {
        case .s3: ["AWS_ENDPOINT", "AWS_USE_PATH_STYLE_ENDPOINT"]
        case .meilisearch: ["MEILISEARCH_HOST", "MEILISEARCH_KEY"]
        case .typesense: ["TYPESENSE_HOST", "TYPESENSE_PORT", "TYPESENSE_PROTOCOL", "TYPESENSE_API_KEY"]
        case .mongodb: ["MONGODB_URI", "MONGODB_DATABASE"]
        default: []
        }
    }

    /// The `.env` values that point a site at this service. Laravel's names, plus the URL forms other frameworks use.
    func environment(database: String?, site: String? = nil) -> [String: String] {
        let port = String(service.port)
        switch service.kind {
        case .postgres, .mysql:
            let user = service.kind == .postgres ? "postgres" : "root"
            let scheme = service.kind == .postgres ? "postgresql" : "mysql"
            var values = ["DB_HOST": Self.host, "DB_PORT": port, "DB_USERNAME": user, "DB_PASSWORD": ""]
            if let database {
                values["DB_DATABASE"] = database
                values["DATABASE_URL"] = "\(scheme)://\(user)@\(Self.host):\(port)/\(database)"
            }
            return values
        case .redis:
            return ["REDIS_HOST": Self.host, "REDIS_PORT": port, "REDIS_URL": "redis://\(Self.host):\(port)"]
        case .mailpit:
            var values = ["MAIL_MAILER": "smtp", "MAIL_HOST": Self.host, "MAIL_PORT": port, "MAIL_SCHEME": "smtp"]
            if let site {
                // Mailpit tags every message with the login name, so a site's mail lands in its own inbox. It accepts
                // any password; empty is fine and keeps no secret in .env (spec 052).
                values["MAIL_USERNAME"] = MailTesting.tag(forSite: site)
                values["MAIL_PASSWORD"] = ""
            }
            return values
        case .s3:
            var values = [
                "AWS_ENDPOINT": "http://\(Self.host):\(port)", "AWS_USE_PATH_STYLE_ENDPOINT": "true",
                "AWS_ACCESS_KEY_ID": Self.s3AccessKey, "AWS_SECRET_ACCESS_KEY": secret,
                "AWS_DEFAULT_REGION": Self.s3Region,
            ]
            values["AWS_BUCKET"] = database
            return values
        case .meilisearch:
            return [
                "SCOUT_DRIVER": "meilisearch", "MEILISEARCH_HOST": "http://\(Self.host):\(port)",
                "MEILISEARCH_KEY": secret,
            ]
        case .typesense:
            return [
                "SCOUT_DRIVER": "typesense", "TYPESENSE_HOST": Self.host, "TYPESENSE_PORT": port,
                "TYPESENSE_PROTOCOL": "http", "TYPESENSE_API_KEY": secret,
            ]
        case .spam:
            return [:]
        case .mongodb:
            var values = ["MONGODB_URI": "mongodb://\(Self.host):\(port)"]
            values["MONGODB_DATABASE"] = database
            return values
        }
    }
}
