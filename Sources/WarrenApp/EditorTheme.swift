// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// A colour palette for the scratchpad editor and the values it shows.
struct EditorTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let dark: Bool
    let background: NSColor
    let text: NSColor
    let selection: NSColor
    let colors: [SyntaxToken.Kind: NSColor]

    static let all: [EditorTheme] = [daylight, midnight, paper, dusk, contrast]

    /// The theme for a setting: a named one, or for `automatic` Daylight or Midnight by the system's appearance.
    static func resolve(_ id: String, dark: Bool) -> EditorTheme {
        if let theme = all.first(where: { $0.id == id }) {
            return theme
        }
        return dark ? midnight : daylight
    }

    static let daylight = EditorTheme(
        id: "daylight", name: "Daylight", dark: false, background: hex(0xFFFFFF), text: hex(0x1F2328),
        selection: hex(0xCCE2FF), colors: [
            .keyword: hex(0xB4245D), .string: hex(0x1A7F37), .number: hex(0x0550AE), .comment: hex(0x6E7781),
            .variable: hex(0x8250DF), .type: hex(0x953800), .function: hex(0x0E6E8A), .tag: hex(0xB4245D),
        ]
    )

    static let midnight = EditorTheme(
        id: "midnight", name: "Midnight", dark: true, background: hex(0x1B1D23), text: hex(0xD7DAE0),
        selection: hex(0x2F4A6E), colors: [
            .keyword: hex(0xF97583), .string: hex(0x9ECE6A), .number: hex(0x79B8FF), .comment: hex(0x7A8290),
            .variable: hex(0xD2A8FF), .type: hex(0xFFAB70), .function: hex(0x6CC6E0), .tag: hex(0xF97583),
        ]
    )

    static let paper = EditorTheme(
        id: "paper", name: "Paper", dark: false, background: hex(0xFBF7EE), text: hex(0x3B3227),
        selection: hex(0xEADFC6), colors: [
            .keyword: hex(0x9A3E26), .string: hex(0x5F7A1F), .number: hex(0x2E6C9C), .comment: hex(0x9A8E7A),
            .variable: hex(0x7B4D9E), .type: hex(0xA2611A), .function: hex(0x2B7A78), .tag: hex(0x9A3E26),
        ]
    )

    static let dusk = EditorTheme(
        id: "dusk", name: "Dusk", dark: true, background: hex(0x262335), text: hex(0xE6E1F0),
        selection: hex(0x463E63), colors: [
            .keyword: hex(0xFF7EDB), .string: hex(0xFFD580), .number: hex(0xF97E72), .comment: hex(0x8A82A8),
            .variable: hex(0x72F1B8), .type: hex(0xFEDE5D), .function: hex(0x36F9F6), .tag: hex(0xFF7EDB),
        ]
    )

    static let contrast = EditorTheme(
        id: "contrast", name: "High contrast", dark: true, background: hex(0x000000), text: hex(0xFFFFFF),
        selection: hex(0x264F78), colors: [
            .keyword: hex(0xFF9CF0), .string: hex(0xA6FF8F), .number: hex(0x8FD3FF), .comment: hex(0xB0B0B0),
            .variable: hex(0xFFD27F), .type: hex(0xFFB38A), .function: hex(0x7FFFE5), .tag: hex(0xFF9CF0),
        ]
    )

    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1
        )
    }

    /// The editor font for the settings: the family at the size, or the system's monospaced font.
    static func font(_ settings: EditorSettings) -> NSFont {
        let size = CGFloat(settings.fontSize)
        if let family = settings.fontFamily,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Monospaced font families installed on this Mac.
    static var monospacedFamilies: [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
        return families.filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Colours `text` for display in SwiftUI (the Value box).
    func attributed(_ text: String, language: ScratchLanguage, font: NSFont) -> AttributedString {
        let string = NSMutableAttributedString(string: text, attributes: [.foregroundColor: self.text, .font: font])
        for token in SyntaxHighlighter.tokens(text, language: language) {
            if let color = colors[token.kind] {
                string.addAttribute(.foregroundColor, value: color, range: token.range)
            }
        }
        return (try? AttributedString(string, including: \.appKit)) ?? AttributedString(text)
    }

    /// Colours a text storage in place: base colour and font first, then each token.
    func apply(to storage: NSTextStorage, language: ScratchLanguage, font: NSFont) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.foregroundColor: text, .font: font], range: whole)
        for token in SyntaxHighlighter.tokens(storage.string, language: language) {
            guard NSMaxRange(token.range) <= storage.length, let color = colors[token.kind] else { continue }
            storage.addAttribute(.foregroundColor, value: color, range: token.range)
            if token.kind == .comment {
                storage.addAttribute(
                    .font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: token.range
                )
            }
        }
        storage.endEditing()
    }
}
