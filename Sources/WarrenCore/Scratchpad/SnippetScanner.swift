// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Finds where a snippet's top-level statements start and end: skips strings, comments, template literals,
/// heredocs and regular expressions, and tracks brackets. In JavaScript a line break ends a statement the way
/// automatic semicolon insertion does. Used by `SnippetSource`.
struct SnippetScanner {
    struct Segment: Equatable {
        let start: Int
        let end: Int
    }

    private enum Opener {
        case paren, bracket, brace, template, templateExpression
    }

    let text: [Character]
    let script: Bool
    private var result: [Segment] = []
    private var stack: [Opener] = []
    private var first: Int?
    private var last = 0
    private var block = false
    /// The last significant character before the current one, for regular expressions and line continuation.
    private var previous: Int?

    init(text: [Character], script: Bool) {
        self.text = text
        self.script = script
    }

    mutating func run() -> [Segment] {
        var index = 0
        while index < text.count {
            index = step(at: index)
        }
        close()
        return result
    }

    private func at(_ index: Int) -> Character? {
        index < text.count ? text[index] : nil
    }

    private mutating func mark(_ start: Int, _ end: Int) {
        if first == nil {
            first = start
            let word = String(text[start...].prefix(while: SnippetSource.isIdentifier))
            block = text[start] == "{" || SnippetSource.blockStatements.contains(word.lowercased())
        }
        last = end
        previous = end - 1
    }

    private mutating func close() {
        if let first {
            result.append(Segment(start: first, end: last))
        }
        first = nil
        block = false
    }

    /// Consumes one token starting at `index` and returns where the next one starts.
    private mutating func step(at index: Int) -> Int {
        let character = text[index]
        let next = at(index + 1)
        if stack.last == .template {
            return templateStep(at: index)
        }
        if character == "/", next == "/" || next == "*" {
            return skipComment(at: index)
        }
        if !script, character == "#", next != "[" {
            return skipComment(at: index)
        }
        if character.isNewline {
            if script, stack.isEmpty, first != nil, !continues(after: index) {
                close()
            }
            return index + 1
        }
        if character.isWhitespace {
            return index + 1
        }
        if character == "\"" || character == "'" {
            let end = skipQuoted(from: index + 1, quote: character)
            mark(index, end)
            return end
        }
        if script, character == "`" {
            mark(index, index + 1)
            stack.append(.template)
            return index + 1
        }
        if !script, character == "<", next == "<", at(index + 2) == "<" {
            let end = skipHeredoc(at: index)
            mark(index, end)
            return end
        }
        if script, character == "/", regexAllowed() {
            let end = skipRegex(from: index + 1)
            mark(index, end)
            return end
        }
        return structureStep(character, at: index)
    }

    private mutating func structureStep(_ character: Character, at index: Int) -> Int {
        switch character {
        case "(", "[", "{":
            mark(index, index + 1)
            stack.append(character == "(" ? .paren : character == "[" ? .bracket : .brace)
        case ")", "]":
            mark(index, index + 1)
            if !stack.isEmpty {
                stack.removeLast()
            }
        case "}":
            if stack.last == .templateExpression {
                stack.removeLast()
                last = index + 1
                return index + 1
            }
            mark(index, index + 1)
            if !stack.isEmpty {
                stack.removeLast()
            }
            if stack.isEmpty, block {
                close()
            }
        case ";":
            if stack.isEmpty {
                close()
                previous = index
            } else {
                mark(index, index + 1)
            }
        default:
            mark(index, index + 1)
        }
        return index + 1
    }

    private mutating func templateStep(at index: Int) -> Int {
        let character = text[index]
        var end = index + 1
        if character == "\\" {
            end = min(index + 2, text.count)
        } else if character == "`" {
            stack.removeLast()
        } else if character == "$", at(index + 1) == "{" {
            stack.append(.templateExpression)
            end = index + 2
        }
        last = end
        previous = end - 1
        return end
    }

    private func skipComment(at index: Int) -> Int {
        if text[index] == "/", at(index + 1) == "*" {
            var position = index + 2
            while position < text.count, !(text[position] == "*" && at(position + 1) == "/") {
                position += 1
            }
            return min(position + 2, text.count)
        }
        var position = index
        while position < text.count, !text[position].isNewline {
            position += 1
        }
        return position
    }

    private func skipQuoted(from start: Int, quote: Character) -> Int {
        var position = start
        while position < text.count {
            if text[position] == "\\" {
                position += 2
                continue
            }
            if text[position] == quote {
                return position + 1
            }
            position += 1
        }
        return text.count
    }

    /// `<<<ID`, `<<<"ID"` or `<<<'ID'`, up to the line that starts (after indentation) with `ID`.
    private func skipHeredoc(at index: Int) -> Int {
        var position = index + 3
        while position < text.count, text[position] == " " || text[position] == "\t" {
            position += 1
        }
        if position < text.count, text[position] == "\"" || text[position] == "'" {
            position += 1
        }
        let label = String(text[position...].prefix(while: SnippetSource.isIdentifier))
        guard !label.isEmpty else { return index + 3 }
        while position < text.count, !text[position].isNewline {
            position += 1
        }
        while position < text.count {
            position += 1
            var start = position
            while start < text.count, text[start] == " " || text[start] == "\t" {
                start += 1
            }
            let end = start + label.count
            if end <= text.count, String(text[start ..< end]) == label,
               at(end).map({ !SnippetSource.isIdentifier($0) }) ?? true
            {
                return end
            }
            while position < text.count, !text[position].isNewline {
                position += 1
            }
        }
        return text.count
    }

    private func skipRegex(from start: Int) -> Int {
        var position = start
        var inClass = false
        while position < text.count, !text[position].isNewline {
            let character = text[position]
            if character == "\\" {
                position += 2
                continue
            }
            if character == "[" {
                inClass = true
            } else if character == "]" {
                inClass = false
            } else if character == "/", !inClass {
                return position + 1
            }
            position += 1
        }
        return position
    }

    /// A `/` starts a regular expression after an operator, an opening bracket, or a keyword such as `return`.
    private func regexAllowed() -> Bool {
        guard let previous else { return true }
        let character = text[previous]
        if "(,=:[!&|?{};+-*%<>~^".contains(character) {
            return true
        }
        guard SnippetSource.isIdentifier(character) else { return false }
        var start = previous
        while start > 0, SnippetSource.isIdentifier(text[start - 1]) {
            start -= 1
        }
        let word = String(text[start ... previous])
        return ["return", "typeof", "case", "do", "else", "in", "of", "new", "delete", "void", "throw", "yield",
                "await"].contains(word)
    }

    /// In JavaScript a line break ends a statement unless the line ends with an operator or the next line starts
    /// with one (or with `(`, `[` or a template, which JavaScript also joins to the line before).
    private func continues(after newline: Int) -> Bool {
        if let previous {
            let character = text[previous]
            let doubled = previous > 0 && text[previous - 1] == character
            if "+-".contains(character) {
                if !doubled {
                    return true
                }
            } else if "*/%=&|^<>?:,.([{!~".contains(character) {
                return true
            }
        }
        guard let upcoming = nextSignificant(from: newline + 1) else { return false }
        return ".?:+-*/%=&|^<>,)]}([`".contains(upcoming)
    }

    private func nextSignificant(from start: Int) -> Character? {
        var position = start
        while position < text.count {
            let character = text[position]
            if character.isWhitespace {
                position += 1
            } else if character == "/", at(position + 1) == "/" || at(position + 1) == "*" {
                position = skipComment(at: position)
            } else {
                return character
            }
        }
        return nil
    }
}
