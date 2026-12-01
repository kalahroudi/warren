// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What a suggestion is, from the Language Server Protocol's item kinds, grouped for the badge the editor shows.
public enum ScratchCompletionKind: String, Codable, Sendable {
    case method, function, constructor, property, variable, `class`, interface, module, keyword, constant, `enum`
    case snippet, other

    init(lsp: Int?) {
        self = switch lsp {
        case 2: .method
        case 3: .function
        case 4: .constructor
        case 5, 10: .property
        case 6: .variable
        case 7, 22: .class
        case 8, 25: .interface
        case 9, 17, 19: .module
        case 14: .keyword
        case 12, 20, 21: .constant
        case 13: .enum
        case 15: .snippet
        default: .other
        }
    }

    /// One or two letters for the badge.
    public var badge: String {
        switch self {
        case .method: "m"
        case .function: "ƒ"
        case .constructor: "new"
        case .property: "p"
        case .variable: "$"
        case .class: "C"
        case .interface: "I"
        case .module: "M"
        case .keyword: "k"
        case .constant: "c"
        case .enum: "E"
        case .snippet: "{}"
        case .other: "·"
        }
    }
}

/// One suggestion, with what to insert and where, in the snippet's UTF-16 offsets.
public struct ScratchCompletionItem: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let label: String
    public let kind: ScratchCompletionKind
    /// A type or signature, shown after the name.
    public let detail: String?
    public let documentation: String?
    /// Plain text to insert: snippet placeholders are removed.
    public let insertText: String
    /// Where the cursor goes inside `insertText` afterwards (the first placeholder), or nil for its end.
    public let cursorOffset: Int?
    /// The range of the snippet the text replaces, or nil for the identifier before the cursor.
    public let range: NSRange?
    public let sortText: String
    public let filterText: String
    /// How much of the text after `cursorOffset` to select: the first placeholder's text, so typing replaces it.
    public var selectionLength = 0
}

/// The suggestions at one position.
public struct ScratchCompletionList: Equatable, Sendable {
    public var items: [ScratchCompletionItem]
    /// The server has more than it sent: ask again as the user types rather than narrowing this list.
    public var isIncomplete: Bool
    /// The identifier before the cursor, which an item without its own range replaces.
    public var wordRange: NSRange

    public init(items: [ScratchCompletionItem], isIncomplete: Bool, wordRange: NSRange) {
        self.items = items
        self.isIncomplete = isIncomplete
        self.wordRange = wordRange
    }
}

/// The snippet as the language server sees it: a PHP snippet without `<?php` gets one on a line of its own, and
/// positions are shifted back. Lines and columns are UTF-16, as in LSP and in the editor.
struct CompletionDocument: Equatable {
    let code: String
    let language: ScratchLanguage
    /// The text sent to the server.
    let text: String
    /// Lines added before the snippet.
    let lineShift: Int

    init(code: String, language: ScratchLanguage) {
        self.code = code
        self.language = language
        if language == .php, !code.drop(while: \.isWhitespace).lowercased().hasPrefix("<?php") {
            text = "<?php\n" + code
            lineShift = 1
        } else {
            text = code
            lineShift = 0
        }
    }

    /// The server's position for a UTF-16 offset in the snippet.
    func position(of offset: Int) -> (line: Int, character: Int) {
        let units = Array(code.utf16.prefix(max(0, offset)))
        var line = 0
        var lineStart = 0
        for (index, unit) in units.enumerated() where unit == 10 {
            line += 1
            lineStart = index + 1
        }
        return (line + lineShift, units.count - lineStart)
    }

    /// The snippet offset for a server position, or nil when it falls outside the snippet.
    func offset(line: Int, character: Int) -> Int? {
        let target = line - lineShift
        guard target >= 0 else { return nil }
        let units = Array(code.utf16)
        var current = 0
        var index = 0
        while current < target {
            guard let newline = units[index...].firstIndex(of: 10) else { return nil }
            index = newline + 1
            current += 1
        }
        let lineEnd = units[index...].firstIndex(of: 10) ?? units.count
        return min(index + character, lineEnd)
    }

    /// The identifier that ends at `offset`: letters, digits and `_`, with a leading `$` in PHP.
    static func wordRange(in code: String, at offset: Int, language _: ScratchLanguage) -> NSRange {
        let units = Array(code.utf16)
        let end = min(max(0, offset), units.count)
        var start = end
        func isWord(_ unit: UInt16) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return true }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || unit >= 0x80
        }
        while start > 0, isWord(units[start - 1]) {
            start -= 1
        }
        if start > 0, units[start - 1] == 36 { // "$": PHP variables, and JavaScript names
            start -= 1
        }
        return NSRange(location: start, length: end - start)
    }

    // MARK: Parsing

    /// The items in a `textDocument/completion` result, which is a list or `{isIncomplete, items}`.
    func parse(_ data: Data) -> (items: [ScratchCompletionItem], isIncomplete: Bool) {
        let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        let raw: [[String: Any]]
        var incomplete = false
        if let list = json as? [String: Any] {
            raw = list["items"] as? [[String: Any]] ?? []
            incomplete = list["isIncomplete"] as? Bool ?? false
        } else {
            raw = json as? [[String: Any]] ?? []
        }
        let items = raw.enumerated().compactMap { index, item in self.item(item, id: index) }
        return (items, incomplete)
    }

    private func item(_ item: [String: Any], id: Int) -> ScratchCompletionItem? {
        guard let label = item["label"] as? String, !label.isEmpty else { return nil }
        var text = item["insertText"] as? String ?? label
        var range: NSRange?
        if let edit = item["textEdit"] as? [String: Any] {
            text = edit["newText"] as? String ?? text
            // A plain edit has `range`; an insert-or-replace edit has `insert` and `replace`.
            if let span = (edit["range"] ?? edit["replace"]) as? [String: Any] {
                range = nsRange(span)
            }
        }
        let isSnippet = (item["insertTextFormat"] as? Int) == 2
        let expanded = isSnippet ? Self.expandWithSelection(snippet: text)
            : ExpandedSnippet(text: text, cursor: nil, selection: 0)
        let (plain, cursor) = (expanded.text, expanded.cursor)
        let labelDetails = item["labelDetails"] as? [String: Any]
        let detail = [
            item["detail"] as? String,
            labelDetails?["detail"] as? String,
            labelDetails?["description"] as? String
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
        let documentation: String? = (item["documentation"] as? String)
            ?? ((item["documentation"] as? [String: Any])?["value"] as? String)
        return ScratchCompletionItem(
            id: id, label: label, kind: ScratchCompletionKind(lsp: item["kind"] as? Int), detail: detail,
            documentation: documentation?.trimmingCharacters(in: .whitespacesAndNewlines),
            insertText: plain, cursorOffset: cursor, range: range,
            sortText: item["sortText"] as? String ?? label, filterText: item["filterText"] as? String ?? label,
            selectionLength: expanded.selection
        )
    }

    private func nsRange(_ span: [String: Any]) -> NSRange? {
        guard let start = span["start"] as? [String: Any], let end = span["end"] as? [String: Any],
              let from = offset(line: start["line"] as? Int ?? 0, character: start["character"] as? Int ?? 0),
              let upper = offset(line: end["line"] as? Int ?? 0, character: end["character"] as? Int ?? 0),
              upper >= from else { return nil }
        return NSRange(location: from, length: upper - from)
    }

    /// Snippet syntax reduced to plain text: `${1:name}` keeps `name`, `$1` and `${1}` go, `\$` is `$`. The cursor
    /// goes to the first tab stop (or `$0`), in UTF-16 units from the start.
    static func expand(snippet: String) -> (text: String, cursor: Int?) {
        let expanded = expandWithSelection(snippet: snippet)
        return (expanded.text, expanded.cursor)
    }

    /// As `expand`, with the length of the first placeholder's text, to select it.
    static func expandWithSelection(snippet: String) -> ExpandedSnippet {
        var output = ""
        var cursor: Int?
        var stops: [Int: Int] = [:]
        var lengths: [Int: Int] = [:]
        var characters = Array(snippet)[...]
        func number() -> Int? {
            let digits = characters.prefix { $0.isNumber }
            guard !digits.isEmpty else { return nil }
            characters = characters.dropFirst(digits.count)
            return Int(String(digits))
        }
        while let character = characters.popFirst() {
            if character == "\\", let next = characters.first, "$}\\".contains(next) {
                output.append(next)
                characters = characters.dropFirst()
                continue
            }
            guard character == "$" else {
                output.append(character)
                continue
            }
            if let stop = number() {
                stops[stop] = stops[stop] ?? output.utf16.count
                continue
            }
            if characters.first == "{" {
                characters = characters.dropFirst()
                let stop = number()
                if let stop {
                    stops[stop] = stops[stop] ?? output.utf16.count
                }
                if characters.first == ":" {
                    characters = characters.dropFirst()
                    let start = output.utf16.count
                    defer {
                        if let stop, lengths[stop] == nil {
                            lengths[stop] = output.utf16.count - start
                        }
                    }
                    var depth = 0
                    while let inner = characters.popFirst() {
                        if inner == "\\", let next = characters.first {
                            output.append(next)
                            characters = characters.dropFirst()
                            continue
                        }
                        if inner == "{" {
                            depth += 1
                        }
                        if inner == "}" {
                            if depth == 0 {
                                break
                            }
                            depth -= 1
                        }
                        output.append(inner)
                    }
                } else {
                    // `${1}` or a choice or variable we do not expand: skip to the closing brace.
                    while let inner = characters.popFirst(), inner != "}" {}
                }
                continue
            }
            output.append(character)
        }
        let first = stops.keys.filter { $0 > 0 }.min() ?? 0
        cursor = stops[first]
        if cursor == output.utf16.count {
            cursor = nil
        }
        return ExpandedSnippet(text: output, cursor: cursor, selection: cursor == nil ? 0 : lengths[first] ?? 0)
    }
}

/// Snippet text made plain, where the cursor goes, and how much after it to select.
struct ExpandedSnippet: Equatable {
    let text: String
    let cursor: Int?
    let selection: Int
}

/// Narrows and orders suggestions by what has been typed: a prefix first, then the start of words inside the name
/// (`gA` for `getAttribute`), then letters in order, each group in the server's order.
public enum CompletionFilter {
    public static func apply(_ items: [ScratchCompletionItem], typed: String) -> [ScratchCompletionItem] {
        let query = typed.hasPrefix("$") ? String(typed.dropFirst()) : typed
        guard !query.isEmpty else {
            let (magic, plain) = items.sorted(by: order).reduce(into: (
                [ScratchCompletionItem](),
                [ScratchCompletionItem]()
            )) {
                if $1.filterText.hasPrefix("__") {
                    $0.0.append($1)
                } else {
                    $0.1.append($1)
                }
            }
            return plain + magic
        }
        return items.compactMap { item -> (Int, ScratchCompletionItem)? in
            var name = item.filterText
            if name.hasPrefix("$") {
                name.removeFirst()
            }
            // Magic methods (`__construct`) last, unless asked for.
            let magic = name.hasPrefix("__") && !query.hasPrefix("_") ? 10 : 0
            return score(name, query: query).map { ($0 + magic, item) }
        }
        .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : order($0.1, $1.1) }
        .map(\.1)
    }

    private static func order(_ lhs: ScratchCompletionItem, _ rhs: ScratchCompletionItem) -> Bool {
        lhs.sortText != rhs.sortText ? lhs.sortText < rhs.sortText : lhs.label < rhs.label
    }

    /// Lower is better; nil means no match.
    static func score(_ name: String, query: String) -> Int? {
        if name.hasPrefix(query) {
            return name == query ? 0 : 1
        }
        let lowerName = name.lowercased()
        let lowerQuery = query.lowercased()
        if lowerName.hasPrefix(lowerQuery) {
            return 2
        }
        if matchesWordStarts(name, query: lowerQuery) {
            return 3
        }
        var rest = lowerQuery[...]
        for character in lowerName where character == rest.first {
            rest = rest.dropFirst()
        }
        // Letters in order, but only when the first letter matches: "ap" should not find "map".
        return rest.isEmpty && lowerName.first == lowerQuery.first ? 4 : nil
    }

    /// Each query letter starts a word: after `_`, or an upper-case letter after a lower-case one.
    private static func matchesWordStarts(_ name: String, query: String) -> Bool {
        var starts: [Character] = []
        var previous: Character?
        for character in name {
            if previous == nil || previous == "_" || (character.isUppercase && previous?.isLowercase == true) {
                starts.append(Character(character.lowercased()))
            }
            previous = character
        }
        var rest = query[...]
        for start in starts where start == rest.first {
            rest = rest.dropFirst()
        }
        return rest.isEmpty
    }
}

/// Positions for the editor and the CLI.
public enum ScratchCompletionPosition {
    /// The identifier that ends at a UTF-16 offset: letters, digits and `_`, with a leading `$`.
    public static func wordRange(in code: String, at offset: Int, language: ScratchLanguage) -> NSRange {
        CompletionDocument.wordRange(in: code, at: offset, language: language)
    }

    /// A 1-based line and column, as people and the CLI count, as a UTF-16 offset.
    public static func offset(in code: String, line: Int, column: Int) -> Int {
        let document = CompletionDocument(code: code, language: .javascript)
        return document.offset(line: max(0, line - 1), character: max(0, column - 1)) ?? code.utf16.count
    }
}
