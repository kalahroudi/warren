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
        context.coordinator.completion.view = view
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
        if view.string != text {
            context.coordinator.completion.cancel()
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
            inserted = nil
        }

        func textViewDidChangeSelection(_: Notification) {
            completion.selectionChanged()
        }
    }
}

/// Runs on ⌘↩, formats on ⌥⇧F, and indents with spaces.
final class CodeTextView: NSTextView {
    var onRun: (() -> Void)?
    var onFormat: (() -> Void)?
    var completion: CompletionController?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if completion?.handle(keyCode: event.keyCode, modifiers: modifiers) == true {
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
        return super.resignFirstResponder()
    }

    override func insertTab(_: Any?) {
        insertText("    ", replacementRange: selectedRange())
    }
}
