// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A snippet ready to run. Line numbers are those of the snippet as written: nothing is added before its first line
/// break, so an error on line 3 is reported on line 3.
public struct PreparedSnippet: Equatable, Sendable {
    /// The code to run: a leading `<?php` blanked out and, when the last statement is an expression, that statement
    /// rewritten so its value is kept.
    public let code: String
    /// True when the code reports the value of its last statement.
    public let capturesValue: Bool
    /// The code without the rewrite, to run instead when the rewritten code does not parse.
    public let original: String
}

/// Finds the last top-level statement of a snippet and, when it is an expression, rewrites it so the runner can show
/// its value, the way an interactive shell prints the value of what you typed.
///
/// This is a scanner, not a parser: it knows strings, comments, template literals, heredocs, regular expressions and
/// brackets, which is all it takes to find where top-level statements end. When it guesses wrong the rewritten code
/// fails to parse, and the runner runs the original instead (no value is shown, nothing runs twice).
public enum SnippetSource {
    /// The JavaScript global the rewritten last statement assigns to.
    static let valueName = "__warrenValue"
    /// The function each earlier top-level expression is passed through, to record its line's value (spec 051).
    static let phpLineFunction = "__warren_line"
    static let scriptLineFunction = "globalThis.__warrenLine"

    /// `lineValues` also rewrites each earlier top-level expression so its value is recorded with its line:
    /// `$x = 5;` becomes `__warren_line(1, ($x = 5));` on the same line.
    public static func prepare(_ code: String, language: ScratchLanguage, lineValues: Bool = false) -> PreparedSnippet {
        let original = language == .php ? blankOpeningTag(code) : code
        var characters = Array(original)
        let found = segments(characters, language: language)
        guard let last = found.last else {
            return PreparedSnippet(code: original, capturesValue: false, original: original)
        }
        let statement = String(characters[last.start ..< last.end])
        let kind = classify(statement, language: language)
        if kind == .expression {
            let replacement = language == .php
                ? "return (\(statement));"
                : "globalThis.\(valueName) = await (\(statement));"
            characters.replaceSubrange(last.start ..< last.end, with: Array(replacement))
        }
        if lineValues {
            // From the end, so earlier offsets stay right.
            for segment in found.dropLast().reversed() {
                let text = String(characters[segment.start ..< segment.end])
                guard classify(text, language: language) == .expression else { continue }
                let line = characters[..<segment.start].count { $0 == "\n" } + 1
                let function = language == .php ? phpLineFunction : scriptLineFunction
                characters.replaceSubrange(
                    segment.start ..< segment.end,
                    with: Array("\(function)(\(line), (\(text)))")
                )
            }
        }
        let rewritten = String(characters)
        return PreparedSnippet(code: rewritten, capturesValue: kind != .other, original: original)
    }

    /// Replaces a leading `<?php` with spaces, keeping lines and columns.
    static func blankOpeningTag(_ code: String) -> String {
        guard let start = code.firstIndex(where: { !$0.isWhitespace }),
              code[start...].lowercased().hasPrefix("<?php") else { return code }
        let end = code.index(start, offsetBy: 5)
        return code.replacingCharacters(in: start ..< end, with: "     ")
    }

    // MARK: Statements

    enum Kind: Equatable {
        case expression
        case returnStatement
        case other
    }

    static func classify(_ statement: String, language: ScratchLanguage) -> Kind {
        let words = leadingWords(statement)
        guard let first = statement.first else { return .other }
        if "{}@#<?".contains(first) {
            return .other
        }
        let word = words.first ?? ""
        let next = statement.dropFirst(word.count).drop(while: \.isWhitespace).first
        if language == .php {
            let lower = word.lowercased()
            if lower == "return" {
                return .returnStatement
            }
            if lower == "static" {
                return next == ":" || ["fn", "function"].contains(words.dropFirst().first?.lowercased() ?? "")
                    ? .expression : .other
            }
            return phpStatements.contains(lower) ? .other : .expression
        }
        if word == "import" {
            return next == "(" || next == "." ? .expression : .other
        }
        if word == "async" {
            return words.dropFirst().first == "function" ? .other : .expression
        }
        if word == "await", words.dropFirst().first == "using" {
            return .other
        }
        return scriptStatements.contains(word) ? .other : .expression
    }

    private static let phpStatements: Set = [
        "echo", "print", "if", "elseif", "else", "for", "foreach", "while", "do", "switch", "try", "catch", "finally",
        "function", "class", "abstract", "final", "readonly", "interface", "trait", "enum", "namespace", "use", "const",
        "throw", "global", "unset", "declare", "goto", "break", "continue",
    ]

    private static let scriptStatements: Set = [
        "const", "let", "var", "function", "class", "if", "for", "while", "do", "switch", "try", "return", "throw",
        "export", "break", "continue", "type", "interface", "enum", "declare", "namespace", "module", "abstract",
        "else", "catch", "finally", "debugger", "with", "using",
    ]

    /// Statements that end at their closing brace: `if (…) { … }`, `function f() { … }`, a block.
    static let blockStatements: Set = [
        "if", "for", "foreach", "while", "switch", "try", "function", "class", "interface", "trait", "enum",
        "namespace", "abstract", "final", "readonly", "else", "do", "export", "declare", "module",
    ]

    private static func leadingWords(_ text: String) -> [String] {
        text.split(whereSeparator: { !isIdentifier($0) }).prefix(2).map(String.init)
    }

    static func isIdentifier(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$"
    }

    /// The top-level statements, each as the range from its first to its last significant character (no comments,
    /// no trailing semicolon).
    static func segments(_ text: [Character], language: ScratchLanguage) -> [SnippetScanner.Segment] {
        var scanner = SnippetScanner(text: text, script: language != .php)
        return scanner.run()
    }
}
