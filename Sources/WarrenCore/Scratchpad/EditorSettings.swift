// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How the scratchpad editor looks and behaves, chosen by the user. Kept in `config/scratchpad/editor.json`.
public struct EditorSettings: Codable, Equatable, Sendable {
    /// A font family name, or nil for the system's monospaced font.
    public var fontFamily: String?
    public var fontSize: Double
    /// A theme id, or `automatic` to follow the system's light or dark appearance.
    public var theme: String
    /// Format the code before each run.
    public var formatOnRun: Bool
    /// Switch the language when the code clearly is another one.
    public var detectLanguage: Bool
    /// Show suggestions while typing (⌃Space shows them either way). See spec 049.
    public var completeAsYouType: Bool
    /// Show each top-level line's value at the end of the line after a run. See spec 051.
    public var showLineValues: Bool

    public static let automaticTheme = "automatic"
    public static let standard = EditorSettings(
        fontFamily: nil, fontSize: 13, theme: automaticTheme, formatOnRun: false, detectLanguage: true,
        completeAsYouType: true, showLineValues: true
    )

    public init(
        fontFamily: String?, fontSize: Double, theme: String, formatOnRun: Bool, detectLanguage: Bool,
        completeAsYouType: Bool = true, showLineValues: Bool = true
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.theme = theme
        self.formatOnRun = formatOnRun
        self.detectLanguage = detectLanguage
        self.completeAsYouType = completeAsYouType
        self.showLineValues = showLineValues
    }

    /// Missing fields (from an older file) take their standard values.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = Self.standard
        fontFamily = try container.decodeIfPresent(String.self, forKey: .fontFamily)
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? standard.fontSize
        theme = try container.decodeIfPresent(String.self, forKey: .theme) ?? standard.theme
        formatOnRun = try container.decodeIfPresent(Bool.self, forKey: .formatOnRun) ?? standard.formatOnRun
        detectLanguage = try container.decodeIfPresent(Bool.self, forKey: .detectLanguage) ?? standard.detectLanguage
        completeAsYouType = try container.decodeIfPresent(Bool.self, forKey: .completeAsYouType)
            ?? standard.completeAsYouType
        showLineValues = try container.decodeIfPresent(Bool.self, forKey: .showLineValues) ?? standard.showLineValues
    }
}

public extension ScratchStore {
    private var settingsFile: URL {
        paths.scratchpadDirectory.appendingPathComponent("editor.json")
    }

    func editorSettings() -> EditorSettings {
        guard let data = try? Data(contentsOf: settingsFile),
              let settings = try? JSONDecoder().decode(EditorSettings.self, from: data) else { return .standard }
        return settings
    }

    func setEditorSettings(_ settings: EditorSettings) throws {
        try FileManager.default.createDirectory(at: paths.scratchpadDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: settingsFile, options: .atomic)
    }
}
