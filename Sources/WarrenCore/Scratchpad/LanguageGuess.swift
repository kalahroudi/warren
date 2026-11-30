// SPDX-License-Identifier: Apache-2.0

import Foundation

public extension ScratchLanguage {
    /// Recognises PHP, TypeScript or JavaScript from a snippet: `<?php`, `$variables`, `->` and `use App\…;` point to
    /// PHP; `import`, `console.` and arrow functions to a script, and type annotations, `interface` and `type X =` to
    /// TypeScript. Nil when the code is too short or says nothing either way, so the current choice stays.
    static func guess(_ code: String) -> ScratchLanguage? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { return nil }
        if text.lowercased().hasPrefix("<?php") {
            return .php
        }
        let php = score(text, LanguageSignals.php)
        let script = score(text, LanguageSignals.script)
        let typed = score(text, LanguageSignals.typescript)
        if php > script + typed, php >= 2 {
            return .php
        }
        if typed >= 2, typed + script > php {
            return .typescript
        }
        if script >= 2, script > php {
            return .javascript
        }
        return nil
    }

    private static func score(_ text: String, _ signals: [LanguageSignals.Signal]) -> Int {
        signals.reduce(0) { total, signal in
            total + (text.contains(signal.pattern) ? signal.weight : 0)
        }
    }
}

/// Weighted patterns. Each one found counts once.
private enum LanguageSignals {
    struct Signal: @unchecked Sendable {
        let pattern: Regex<AnyRegexOutput>
        let weight: Int
    }

    private static func compile(_ list: [(String, Int)]) -> [Signal] {
        list.compactMap { pattern, weight in (try? Regex(pattern)).map { Signal(pattern: $0, weight: weight) } }
    }

    static let php = compile([
        (#"\$[A-Za-z_]\w*\s*(=|->|\[|;|\))"#, 2),
        (#"->\w+\s*\("#, 2),
        (#"::\w+\s*\("#, 1),
        (#"(?m)^\s*use\s+[A-Z]\w*\\[\w\\]+;"#, 3),
        (#"(?m)^\s*namespace\s+[A-Z][\w\\]*;"#, 3),
        (#"(?m)^\s*echo\s"#, 2),
        (#"\bfunction\s*\w*\s*\(\s*(\?|[A-Za-z_\\]+\s+)?\$"#, 3),
        (#"\bfn\s*\(.*\)\s*=>"#, 2),
        (#"\b(array_\w+|str_\w+|var_dump|print_r|isset|empty)\s*\("#, 2),
        (#"\bnew\s+[A-Z]\w*\\"#, 2),
        (#"\s\.\s['"$]"#, 1),
    ])

    static let script = compile([
        (#"(?m)^\s*import\s+.+\s+from\s+['"]"#, 3),
        (#"(?m)^\s*import\s+['"]"#, 3),
        (#"(?m)^\s*export\s+(default|const|function|class|async)"#, 3),
        (#"\bconsole\.\w+\("#, 3),
        (#"(?m)^\s*(const|let|var)\s+[A-Za-z_]\w*\s*="#, 2),
        (#"=>\s*[{(\w]"#, 1),
        (#"\bawait\s+\w"#, 1),
        (#"\brequire\(['"]"#, 2),
        (#"\b(document|window|process)\.\w+"#, 2),
        (#"===|!=="#, 1),
    ])

    static let typescript = compile([
        (#"(?m)^\s*(export\s+)?interface\s+[A-Z]\w*"#, 3),
        (#"(?m)^\s*(export\s+)?type\s+[A-Z]\w*\s*(<[^>]*>)?\s*="#, 3),
        (#"(?m)^\s*(export\s+)?enum\s+[A-Z]\w*\s*\{"#, 3),
        (#"\b(const|let|var)\s+\w+\s*:\s*[A-Za-z_][\w<>\[\]|, ]*\s*="#, 3),
        (#"\(\s*\w+\s*:\s*(string|number|boolean|unknown|any|[A-Z]\w*)"#, 3),
        (#"\)\s*:\s*(string|number|boolean|void|Promise<|[A-Z]\w*)"#, 2),
        (#"\bas\s+(const|string|number|unknown|any|[A-Z]\w*)\b"#, 2),
        (#"\b(readonly|satisfies|keyof|implements)\b"#, 2),
    ])
}
