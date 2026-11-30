// SPDX-License-Identifier: Apache-2.0

import Foundation

/// One coloured stretch of a snippet.
public struct SyntaxToken: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case keyword, string, number, comment, variable, type, function, tag
    }

    public let kind: Kind
    /// In UTF-16 units, as `NSTextStorage` and `NSString` count.
    public let range: NSRange
}

/// A small lexical highlighter for PHP, TypeScript and JavaScript: comments, strings, numbers, keywords, PHP variables,
/// type-like names and called functions. One linear pass over the text, so it can run on every keystroke. It colours
/// by token, not by grammar: good enough for snippets, and it never stops the editor when the code is incomplete.
/// See spec 047 for why this is not tree-sitter.
public enum SyntaxHighlighter {
    /// Text longer than this is not coloured, so a pasted log never slows typing.
    public static let limit = 200_000

    public static func tokens(_ text: String, language: ScratchLanguage) -> [SyntaxToken] {
        let units = Array(text.utf16)
        guard units.count <= limit else { return [] }
        var lexer = Lexer(units: units, php: language == .php)
        return lexer.run()
    }

    static let phpKeywords: Set = [
        "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class", "clone", "const", "continue",
        "declare", "default", "do", "echo", "else", "elseif", "empty", "enum", "extends", "false", "final", "finally",
        "fn", "for", "foreach", "function", "global", "goto", "if", "implements", "include", "include_once",
        "instanceof", "insteadof", "interface", "isset", "list", "match", "namespace", "new", "null", "or", "print",
        "private", "protected", "public", "readonly", "require", "require_once", "return", "self", "static", "switch",
        "throw", "trait", "true", "try", "unset", "use", "var", "while", "xor", "yield", "parent", "int", "string",
        "bool", "float", "void", "mixed", "never", "iterable", "object",
    ]

    static let scriptKeywords: Set = [
        "abstract", "any", "as", "async", "await", "boolean", "break", "case", "catch", "class", "const", "continue",
        "debugger", "declare", "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally",
        "for", "from", "function", "get", "if", "implements", "import", "in", "instanceof", "interface", "keyof", "let",
        "namespace", "never", "new", "null", "number", "of", "private", "protected", "public", "readonly", "return",
        "satisfies", "set", "static", "string", "super", "switch", "this", "throw", "true", "try", "type", "typeof",
        "undefined", "unknown", "var", "void", "while", "with", "yield", "bigint", "symbol", "object",
    ]

    private struct Lexer {
        let units: [UInt16]
        let php: Bool
        var tokens: [SyntaxToken] = []

        init(units: [UInt16], php: Bool) {
            self.units = units
            self.php = php
        }

        private func at(_ index: Int) -> UInt16? {
            index < units.count ? units[index] : nil
        }

        private mutating func add(_ kind: SyntaxToken.Kind, _ start: Int, _ end: Int) {
            tokens.append(SyntaxToken(kind: kind, range: NSRange(location: start, length: end - start)))
        }

        mutating func run() -> [SyntaxToken] {
            var index = 0
            while index < units.count {
                index = step(index)
            }
            return tokens
        }

        private mutating func step(_ index: Int) -> Int {
            let unit = units[index]
            let next = at(index + 1)
            if unit == slash, next == slash || next == star {
                return comment(index)
            }
            if php, unit == hash, next != bracket {
                return comment(index)
            }
            if unit == quote || unit == apostrophe || (!php && unit == backtick) {
                let end = string(index + 1, closing: unit)
                add(.string, index, end)
                return end
            }
            if php, unit == less, startsWith("<?php", at: index) {
                add(.tag, index, index + 5)
                return index + 5
            }
            if php, unit == question, next == greater {
                add(.tag, index, index + 2)
                return index + 2
            }
            if isDigit(unit), !(index > 0 && isIdentifier(units[index - 1])) {
                var end = index + 1
                while end < units.count, isIdentifier(units[end]) || units[end] == dot {
                    end += 1
                }
                add(.number, index, end)
                return end
            }
            if php, unit == dollar, let first = next, isIdentifierStart(first) {
                let end = identifierEnd(index + 1)
                add(.variable, index, end)
                return end
            }
            if isIdentifierStart(unit) {
                return word(index)
            }
            return index + 1
        }

        private mutating func word(_ start: Int) -> Int {
            let end = identifierEnd(start)
            let text = String(utf16CodeUnits: Array(units[start ..< end]), count: end - start)
            let keywords = php ? SyntaxHighlighter.phpKeywords : SyntaxHighlighter.scriptKeywords
            let previous = start > 0 ? units[start - 1] : 0
            if keywords.contains(php ? text.lowercased() : text), previous != dot, previous != greater {
                add(.keyword, start, end)
                return end
            }
            var after = end
            while after < units.count, units[after] == space || units[after] == tab {
                after += 1
            }
            if at(after) == paren {
                add(.function, start, end)
            } else if let first = text.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) {
                add(.type, start, end)
            }
            return end
        }

        private mutating func comment(_ start: Int) -> Int {
            var end = start + 1
            if units[start] == slash, at(start + 1) == star {
                end = start + 2
                while end < units.count, !(units[end] == star && at(end + 1) == slash) {
                    end += 1
                }
                end = min(end + 2, units.count)
            } else {
                while end < units.count, units[end] != newline {
                    end += 1
                }
            }
            add(.comment, start, end)
            return end
        }

        private func string(_ start: Int, closing: UInt16) -> Int {
            var index = start
            while index < units.count {
                if units[index] == backslash {
                    index += 2
                    continue
                }
                if units[index] == closing {
                    return index + 1
                }
                if units[index] == newline, closing != backtick, !php {
                    return index
                }
                index += 1
            }
            return units.count
        }

        private func identifierEnd(_ start: Int) -> Int {
            var end = start
            while end < units.count, isIdentifier(units[end]) {
                end += 1
            }
            return max(end, start + 1)
        }

        private func startsWith(_ text: String, at index: Int) -> Bool {
            let pattern = Array(text.utf16)
            guard index + pattern.count <= units.count else { return false }
            return zip(units[index ..< index + pattern.count], pattern).allSatisfy { unit, expected in
                (unit | 0x20) == (expected | 0x20)
            }
        }

        private func isDigit(_ unit: UInt16) -> Bool {
            unit >= 48 && unit <= 57
        }

        private func isIdentifierStart(_ unit: UInt16) -> Bool {
            (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == underscore || unit > 127
                || (!php && unit == dollar)
        }

        private func isIdentifier(_ unit: UInt16) -> Bool {
            isIdentifierStart(unit) || isDigit(unit)
        }
    }
}

private let slash = UInt16(UInt8(ascii: "/"))
private let star = UInt16(UInt8(ascii: "*"))
private let hash = UInt16(UInt8(ascii: "#"))
private let bracket = UInt16(UInt8(ascii: "["))
private let quote = UInt16(UInt8(ascii: "\""))
private let apostrophe = UInt16(UInt8(ascii: "'"))
private let backtick = UInt16(UInt8(ascii: "`"))
private let less = UInt16(UInt8(ascii: "<"))
private let greater = UInt16(UInt8(ascii: ">"))
private let question = UInt16(UInt8(ascii: "?"))
private let dollar = UInt16(UInt8(ascii: "$"))
private let dot = UInt16(UInt8(ascii: "."))
private let underscore = UInt16(UInt8(ascii: "_"))
private let backslash = UInt16(UInt8(ascii: "\\"))
private let newline = UInt16(UInt8(ascii: "\n"))
private let space = UInt16(UInt8(ascii: " "))
private let tab = UInt16(UInt8(ascii: "\t"))
private let paren = UInt16(UInt8(ascii: "("))
