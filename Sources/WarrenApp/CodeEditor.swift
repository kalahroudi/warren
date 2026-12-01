// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// The scratchpad's code editor: a plain NSTextView with syntax colouring, the user's font and theme, no smart quotes
/// or autocorrect. ⌘↩ runs, ⌥⇧F formats, Tab inserts spaces, ⌃Space suggests (spec 049).
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    let language: ScratchLanguage
    let theme: EditorTheme
    let font: NSFont
    var editable = true
    var run: () -> Void = {}
    var format: () -> Void = {}
    /// Suggestions at an offset (spec 049); nil turns completion off.
    var complete: CompletionController.Provider?
    var completeAsYouType = true
    /// Grey text at the cursor from the assistant (spec 050); nil turns it off.
    var suggest: InlineSuggestionController.Provider?
    /// Hears the selection, for writing code from a description (spec 050).
    var onSelection: ((NSRange) -> Void)?
    /// Values to show at the end of lines (spec 051).
    var lineValues: [ScratchLineValue] = []

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let view = CodeTextView()
        view.onRun = { context.coordinator.parent.run() }
        view.onFormat = { context.coordinator.parent.format() }
        view.completion = context.coordinator.completion
        view.inline = context.coordinator.inline
        context.coordinator.completion.view = view
        context.coordinator.inline.view = view
        view.isRichText = false
        view.allowsUndo = true
        view.isEditable = editable
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 8, height: 10)
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude
        )
        view.string = text
        view.delegate = context.coordinator
        view.setAccessibilityLabel("Code")
        scroll.documentView = view
        style(view, scroll: scroll)
        context.coordinator.configureCompletion()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let previous = context.coordinator.parent
        context.coordinator.parent = self
        guard let view = scroll.documentView as? CodeTextView else { return }
        context.coordinator.configureCompletion()
        if view.lineValues != lineValues {
            view.lineValues = lineValues
        }
        if view.string != text {
            context.coordinator.completion.cancel()
            context.coordinator.inline.dismiss()
            // Undoable, so a format can be taken back with ⌘Z.
            let whole = NSRange(location: 0, length: (view.string as NSString).length)
            if view.shouldChangeText(in: whole, replacementString: text) {
                view.replaceCharacters(in: whole, with: text)
                view.didChangeText()
            }
            style(view, scroll: scroll)
        } else if previous.language != language || previous.theme != theme || previous.font != font {
            style(view, scroll: scroll)
        }
    }

    private func style(_ view: NSTextView, scroll: NSScrollView) {
        view.backgroundColor = theme.background
        scroll.backgroundColor = theme.background
        view.insertionPointColor = theme.text
        view.selectedTextAttributes = [.backgroundColor: theme.selection]
        view.typingAttributes = [.foregroundColor: theme.text, .font: font]
        if let storage = view.textStorage {
            theme.apply(to: storage, language: language, font: font)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        let completion = CompletionController()
        let inline = InlineSuggestionController()
        /// What the last edit typed, for deciding whether to suggest.
        private var inserted: String?

        init(_ parent: CodeEditor) {
            self.parent = parent
        }

        func configureCompletion() {
            completion.provider = parent.complete
            completion.asYouType = parent.completeAsYouType && parent.complete != nil
            completion.language = parent.language
            completion.theme = parent.theme
            completion.font = parent.font
            inline.provider = parent.suggest
            inline.enabled = parent.suggest != nil
            inline.isBlocked = { [weak completion] in completion?.isShowing ?? false }
            (completion.view as? CodeTextView)?.ghostStyle = GhostStyle(
                font: parent.font, color: parent.theme.colors[.comment] ?? .gray, background: parent.theme.background
            )
        }

        func textView(_: NSTextView, shouldChangeTextIn _: NSRange, replacementString text: String?) -> Bool {
            inserted = text
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            if let storage = view.textStorage {
                parent.theme.apply(to: storage, language: parent.language, font: parent.font)
            }
            parent.text = view.string
            if let typed = inserted, parent.complete != nil {
                completion.textChanged(inserted: typed)
            }
            // Typing asks the assistant; pasting, formatting or inserting written code does not.
            if let typed = inserted, (typed as NSString).length <= 40 {
                inline.textChanged(inserted: typed)
            } else {
                inline.dismiss()
            }
            inserted = nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            completion.selectionChanged()
            inline.selectionChanged()
            if let view = notification.object as? NSTextView {
                parent.onSelection?(view.selectedRange())
            }
        }
    }
}

/// Runs on ⌘↩, formats on ⌥⇧F, and indents with spaces.
final class CodeTextView: NSTextView {
    var onRun: (() -> Void)?
    var onFormat: (() -> Void)?
    var completion: CompletionController?
    var inline: InlineSuggestionController?
    /// The assistant's suggestion at the cursor, drawn in grey (spec 050).
    var ghost: (text: String, location: Int)? {
        didSet { needsDisplay = true }
    }

    var ghostStyle: GhostStyle?
    /// Each top-level line's value from the last run, drawn after the line (spec 051).
    var lineValues: [ScratchLineValue] = [] {
        didSet { needsDisplay = true }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if completion?.handle(keyCode: event.keyCode, modifiers: modifiers) == true {
            return
        }
        if inline?.handle(keyCode: event.keyCode, modifiers: modifiers) == true {
            return
        }
        if modifiers == .command, event.keyCode == 36 || event.keyCode == 76 {
            onRun?()
            return
        }
        // F with Option and Shift (which would otherwise type a character).
        if modifiers == [.option, .shift], event.keyCode == 3 {
            onFormat?()
            return
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        completion?.cancel()
        inline?.dismiss()
        return super.resignFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawLineValues()
        drawGhost()
    }

    /// "⇢ value" in a quiet colour after the end of each line that has one.
    private func drawLineValues() {
        guard !lineValues.isEmpty, let style = ghostStyle, let layoutManager, let textContainer else { return }
        let text = string as NSString
        var starts = [0]
        var index = 0
        while index < text.length {
            let found = text.range(of: "\n", range: NSRange(location: index, length: text.length - index))
            guard found.location != NSNotFound else { break }
            starts.append(found.location + 1)
            index = found.location + 1
        }
        var byLine: [Int: [String]] = [:]
        for value in lineValues {
            byLine[value.line, default: []].append(value.value)
        }
        let origin = textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: style.color.withAlphaComponent(0.85),
        ]
        for (line, values) in byLine where line >= 1 && line <= starts.count {
            let lineRange = text.lineRange(for: NSRange(location: starts[line - 1], length: 0))
            var content = lineRange
            if content.length > 0, text.character(at: content.location + content.length - 1) == 10 {
                content.length -= 1
            }
            let glyphs = layoutManager.glyphRange(forCharacterRange: content, actualCharacterRange: nil)
            let rect: NSRect = glyphs.length > 0
                ? layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
                : layoutManager.lineFragmentRect(
                    forGlyphAt: min(glyphs.location, max(0, layoutManager.numberOfGlyphs - 1)),
                    effectiveRange: nil
                )
            guard layoutManager.numberOfGlyphs > 0 else { return }
            let label = "⇢ " + values.joined(separator: ", ")
            let shown = label.count > 90 ? String(label.prefix(89)) + "…" : label
            NSAttributedString(string: shown, attributes: attributes)
                .draw(at: NSPoint(
                    x: origin.x + (glyphs.length > 0 ? rect.maxX : rect.minX) + 18,
                    y: origin.y + rect.minY
                ))
        }
    }

    /// The first line of the suggestion goes after the cursor; later lines start at the left edge below it, over a
    /// background so the code underneath does not show through.
    private func drawGhost() {
        guard let ghost, let style = ghostStyle, let layoutManager, let textContainer,
              ghost.location <= (string as NSString).length else { return }
        let caret: NSRect
        if ghost.location == (string as NSString).length, layoutManager.extraLineFragmentRect.height > 0 {
            caret = layoutManager.extraLineFragmentRect
        } else {
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: ghost.location, length: 0),
                                                  actualCharacterRange: nil)
            let index = min(glyphs.location, max(0, layoutManager.numberOfGlyphs - 1))
            let line = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil)
            let caretX = ghost.location == (string as NSString).length
                ? layoutManager.boundingRect(forGlyphRange: NSRange(location: index, length: 1), in: textContainer).maxX
                : layoutManager.location(forGlyphAt: glyphs.location).x
            caret = NSRect(x: caretX, y: line.minY, width: 0, height: line.height)
        }
        let origin = textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.font, .foregroundColor: style.color.withAlphaComponent(0.75),
        ]
        let lines = ghost.text.split(separator: "\n", omittingEmptySubsequences: false)
        let height = caret.height > 0 ? caret.height : style.font.ascender - style.font.descender + style.font.leading
        let left = origin.x + textContainer.lineFragmentPadding
        for (index, line) in lines.enumerated() {
            let top = origin.y + caret.minY + CGFloat(index) * height
            let start = index == 0 ? origin.x + caret.minX : left
            if index > 0 {
                style.background.setFill()
                NSRect(x: 0, y: top, width: bounds.width, height: height).fill()
            }
            NSAttributedString(string: String(line), attributes: attributes).draw(at: NSPoint(x: start, y: top))
        }
    }

    override func insertTab(_: Any?) {
        insertText("    ", replacementRange: selectedRange())
    }
}

/// How the assistant's suggestion is drawn: the editor's font, a quiet colour, and the editor's background behind
/// lines it draws over.
struct GhostStyle {
    let font: NSFont
    let color: NSColor
    let background: NSColor
}
