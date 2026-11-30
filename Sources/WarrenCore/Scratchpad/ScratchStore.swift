// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A snippet saved under a name.
public struct SavedSnippet: Equatable, Identifiable, Sendable {
    public let name: String
    public let language: ScratchLanguage
    public let file: URL

    public var id: String {
        file.lastPathComponent
    }
}

/// Keeps the scratchpad's code on disk: the last code in each context (standalone or a site) with its language, so the
/// editor reopens where it was, and snippets saved under a name. Plain files under `config/scratchpad/`, so they can be
/// read and backed up.
public struct ScratchStore: Sendable {
    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    private var lastDirectory: URL {
        paths.scratchpadDirectory.appendingPathComponent("last", isDirectory: true)
    }

    private var savedDirectory: URL {
        paths.scratchpadDirectory.appendingPathComponent("saved", isDirectory: true)
    }

    private var selectionFile: URL {
        paths.scratchpadDirectory.appendingPathComponent("selection.json")
    }

    func lastFile(_ language: ScratchLanguage, _ context: ScratchContext) -> URL {
        lastDirectory.appendingPathComponent("\(context.key).\(language.fileExtension)")
    }

    // MARK: Last code

    /// The code last run or edited in a context, and its language. Nil before anything was written there.
    public func last(_ context: ScratchContext) -> (language: ScratchLanguage, code: String)? {
        for language in ScratchLanguage.allCases {
            if let code = try? String(contentsOf: lastFile(language, context), encoding: .utf8) {
                return (language, code)
            }
        }
        return nil
    }

    /// Keeps one file per context, named for the code's language.
    public func setLast(_ code: String, language: ScratchLanguage, context: ScratchContext) throws {
        try FileManager.default.createDirectory(at: lastDirectory, withIntermediateDirectories: true)
        try Data(code.utf8).write(to: lastFile(language, context), options: .atomic)
        for other in ScratchLanguage.allCases where other != language {
            try? FileManager.default.removeItem(at: lastFile(other, context))
        }
    }

    // MARK: Selection

    public struct Selection: Codable, Equatable, Sendable {
        public var language: ScratchLanguage
        public var context: String

        public init(language: ScratchLanguage, context: ScratchContext) {
            self.language = language
            self.context = context.key
        }

        public var scratchContext: ScratchContext {
            ScratchContext(key: context)
        }
    }

    /// The language and context the window showed last.
    public func selection() -> Selection {
        guard let data = try? Data(contentsOf: selectionFile),
              let selection = try? JSONDecoder().decode(Selection.self, from: data)
        else { return Selection(language: .php, context: .standalone) }
        return selection
    }

    public func setSelection(_ selection: Selection) throws {
        try FileManager.default.createDirectory(at: paths.scratchpadDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(selection).write(to: selectionFile, options: .atomic)
    }

    // MARK: Saved snippets

    /// Saved snippets, by name.
    public func saved() -> [SavedSnippet] {
        let files = (try? FileManager.default.contentsOfDirectory(at: savedDirectory, includingPropertiesForKeys: nil))
            ?? []
        return files.compactMap { file -> SavedSnippet? in
            guard let language = ScratchLanguage(name: file.pathExtension) else { return nil }
            return SavedSnippet(name: file.deletingPathExtension().lastPathComponent, language: language, file: file)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Saves under a name, replacing a snippet of the same name and language.
    @discardableResult
    public func save(_ code: String, name: String, language: ScratchLanguage) throws -> SavedSnippet {
        let clean = Self.fileName(name)
        guard !clean.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: savedDirectory, withIntermediateDirectories: true)
        let file = savedDirectory.appendingPathComponent("\(clean).\(language.fileExtension)")
        try Data(code.utf8).write(to: file, options: .atomic)
        return SavedSnippet(name: clean, language: language, file: file)
    }

    public func load(_ snippet: SavedSnippet) throws -> String {
        try String(contentsOf: snippet.file, encoding: .utf8)
    }

    public func delete(_ snippet: SavedSnippet) throws {
        try FileManager.default.removeItem(at: snippet.file)
    }

    /// Letters, digits, spaces, dashes and underscores; anything else becomes a dash.
    static func fileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let mapped = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: " -")).prefix(80)
            .description
    }
}
