// SPDX-License-Identifier: Apache-2.0

import Foundation

public struct MailLinkCheck: Codable, Equatable, Sendable {
    public struct Link: Codable, Equatable, Sendable {
        public var url: String
        public var statusCode: Int
        public var status: String

        enum CodingKeys: String, CodingKey { case url = "URL", statusCode = "StatusCode", status = "Status" }
    }

    public var errors: Int
    public var links: [Link]

    enum CodingKeys: String, CodingKey { case errors = "Errors", links = "Links" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        errors = try values.decodeIfPresent(Int.self, forKey: .errors) ?? 0
        links = try values.decodeIfPresent([Link].self, forKey: .links) ?? []
    }
}

public struct MailHTMLCheck: Codable, Equatable, Sendable {
    public struct Result: Codable, Equatable, Sendable {
        public var family: String
        public var name: String
        public var platform: String
        public var support: String
        public var note: String

        enum CodingKeys: String, CodingKey {
            case family = "Family", name = "Name", platform = "Platform", support = "Support", note = "Note"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            family = try values.decodeIfPresent(String.self, forKey: .family) ?? ""
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            platform = try values.decodeIfPresent(String.self, forKey: .platform) ?? ""
            support = try values.decodeIfPresent(String.self, forKey: .support) ?? ""
            note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        }
    }

    public struct Warning: Codable, Equatable, Sendable {
        public var title: String
        public var description: String
        public var category: String
        public var score: Double
        public var url: String
        public var results: [Result]

        enum CodingKeys: String, CodingKey {
            case title = "Title", description = "Description", category = "Category", score = "Score", url = "URL"
            case results = "Results"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
            description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
            category = try values.decodeIfPresent(String.self, forKey: .category) ?? ""
            score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
            url = try values.decodeIfPresent(String.self, forKey: .url) ?? ""
            results = try values.decodeIfPresent([Result].self, forKey: .results) ?? []
        }
    }

    public struct Total: Codable, Equatable, Sendable {
        public var tests: Int
        public var supported: Double
        public var partial: Double
        public var unsupported: Double

        enum CodingKeys: String, CodingKey {
            case tests = "Tests", supported = "Supported", partial = "Partial", unsupported = "Unsupported"
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            tests = try values.decodeIfPresent(Int.self, forKey: .tests) ?? 0
            supported = try values.decodeIfPresent(Double.self, forKey: .supported) ?? 0
            partial = try values.decodeIfPresent(Double.self, forKey: .partial) ?? 0
            unsupported = try values.decodeIfPresent(Double.self, forKey: .unsupported) ?? 0
        }
    }

    public var warnings: [Warning]
    public var total: Total
    /// The mail clients each platform covers, so a UI can group the results.
    public var platforms: [String: [String]]

    enum CodingKeys: String, CodingKey { case warnings = "Warnings", total = "Total", platforms = "Platforms" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        warnings = try values.decodeIfPresent([Warning].self, forKey: .warnings) ?? []
        platforms = try values.decodeIfPresent([String: [String]].self, forKey: .platforms) ?? [:]
        total = try values.decodeIfPresent(Total.self, forKey: .total) ?? Total(tests: 0)
    }
}

extension MailHTMLCheck.Total {
    init(tests: Int) {
        self.tests = tests
        supported = 0
        partial = 0
        unsupported = 0
    }
}

public struct MailSpamCheck: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var score: Double

        enum CodingKeys: String, CodingKey { case name = "Name", description = "Description", score = "Score" }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
            score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
        }
    }

    public var isSpam: Bool
    public var score: Double
    public var rules: [Rule]
    public var error: String

    enum CodingKeys: String, CodingKey { case isSpam = "IsSpam", score = "Score", rules = "Rules", error = "Error" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isSpam = try values.decodeIfPresent(Bool.self, forKey: .isSpam) ?? false
        score = try values.decodeIfPresent(Double.self, forKey: .score) ?? 0
        rules = try values.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        error = try values.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}
