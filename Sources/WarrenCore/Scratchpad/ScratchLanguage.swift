// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A language the scratchpad runs. See spec 047.
public enum ScratchLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case php
    case typescript = "ts"
    case javascript = "js"

    public var id: String {
        rawValue
    }

    public var displayName: String {
        switch self {
        case .php: "PHP"
        case .typescript: "TypeScript"
        case .javascript: "JavaScript"
        }
    }

    /// The extension a saved snippet gets.
    public var fileExtension: String {
        switch self {
        case .php: "php"
        case .typescript: "ts"
        case .javascript: "js"
        }
    }

    /// The extension a snippet runs with. Always an ES module, so `import` and top-level `await` work.
    var moduleExtension: String {
        switch self {
        case .php: "php"
        case .typescript: "mts"
        case .javascript: "mjs"
        }
    }

    /// Accepts `php`, `ts`, `typescript`, `js`, `javascript`, or a file extension.
    public init?(name: String) {
        switch name.lowercased() {
        case "php": self = .php
        case "ts", "typescript", "mts", "cts", "tsx": self = .typescript
        case "js", "javascript", "mjs", "cjs": self = .javascript
        default: return nil
        }
    }

    /// What the editor shows the first time, before anything was saved.
    public var starter: String {
        switch self {
        case .php:
            """
            <?php

            $languages = ['PHP', 'TypeScript', 'JavaScript'];
            echo "Hello from PHP " . PHP_VERSION . "\\n";

            array_map(fn ($name) => strtoupper($name), $languages)
            """
        case .typescript:
            """
            type Language = { name: string; typed: boolean };

            const languages: Language[] = [
              { name: "PHP", typed: false },
              { name: "TypeScript", typed: true },
            ];
            console.log(`Hello from Node ${process.version}`);

            languages.filter((language) => language.typed)
            """
        case .javascript:
            """
            const languages = ["PHP", "TypeScript", "JavaScript"];
            console.log(`Hello from Node ${process.version}`);

            languages.map((name) => name.toUpperCase())
            """
        }
    }
}

/// Where a snippet runs: on its own, or inside a registered site with the site's code available.
public enum ScratchContext: Hashable, Codable, Sendable {
    case standalone
    case site(String)

    /// A file-name-safe key: `standalone` or `site-<id>`.
    public var key: String {
        switch self {
        case .standalone: "standalone"
        case let .site(id): "site-\(id)"
        }
    }

    public init(key: String) {
        self = key.hasPrefix("site-") ? .site(String(key.dropFirst(5))) : .standalone
    }

    public var siteID: String? {
        if case let .site(id) = self {
            return id
        }
        return nil
    }
}
