// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The value a top-level line had when it ran, short enough to show at the end of the line. See spec 051.
public struct ScratchLineValue: Codable, Equatable, Sendable {
    public let line: Int
    public let value: String

    public init(line: Int, value: String) {
        self.line = line
        self.value = value
    }
}

/// The last value as a tree, for the table and tree views: a list or map has entries; anything else has text.
public struct ScratchValueNode: Codable, Equatable, Sendable {
    /// `list`, `map`, `object`, `string`, `number`, `bool`, `null`, or `more` (entries left out).
    public let kind: String
    /// A class name, for objects and collections.
    public let label: String?
    /// The value itself, for leaves.
    public let text: String?
    /// How many entries there are, which can be more than `entries` holds.
    public let count: Int?
    public let entries: [ScratchValueEntry]?

    public init(kind: String, label: String? = nil, text: String? = nil, count: Int? = nil,
                entries: [ScratchValueEntry]? = nil)
    {
        self.kind = kind
        self.label = label
        self.text = text
        self.count = count
        self.entries = entries
    }

    public var isLeaf: Bool {
        entries == nil
    }

    /// A list (or map) of records with the same keys: the rows and columns of a table, or nil when it is not one.
    public var table: (columns: [String], rows: [[String]])? {
        guard let entries, entries.count >= 1 else { return nil }
        var columns: [String] = []
        for entry in entries.prefix(500) {
            guard let fields = entry.value.entries, !fields.isEmpty else { return nil }
            for field in fields where !columns.contains(field.key) {
                columns.append(field.key)
            }
        }
        guard !columns.isEmpty, columns.count <= 40 else { return nil }
        let rows = entries.prefix(500).map { entry in
            columns.map { column in
                entry.value.entries?.first { $0.key == column }?.value.summary ?? ""
            }
        }
        return (columns, rows)
    }

    /// One line for a cell or a collapsed row.
    public var summary: String {
        if let text {
            return text
        }
        let name = label ?? (kind == "list" ? "array" : kind)
        return "\(name) (\(count ?? entries?.count ?? 0))"
    }
}

public struct ScratchValueEntry: Codable, Equatable, Sendable {
    public let key: String
    public let value: ScratchValueNode

    public init(key: String, value: ScratchValueNode) {
        self.key = key
        self.value = value
    }
}

/// A database query the snippet made (Laravel).
public struct ScratchQuery: Codable, Equatable, Sendable {
    public let sql: String
    public let bindings: [String]
    public let timeMs: Double
    public let connection: String?

    public init(sql: String, bindings: [String], timeMs: Double, connection: String?) {
        self.sql = sql
        self.bindings = bindings
        self.timeMs = timeMs
        self.connection = connection
    }
}

/// A message the snippet logged (Laravel).
public struct ScratchLog: Codable, Equatable, Sendable {
    public let level: String
    public let message: String
    /// The log context as JSON, when there was one.
    public let context: String?

    public init(level: String, message: String, context: String?) {
        self.level = level
        self.message = message
        self.context = context
    }
}
