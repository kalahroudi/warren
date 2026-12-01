// SPDX-License-Identifier: Apache-2.0

import AppKit
import WarrenCore

/// Decides when the editor asks for suggestions, narrows them as the user types, and inserts the one picked. Typing
/// never waits for it: requests run in the background and a stale answer is dropped. See spec 049.
@MainActor
final class CompletionController {
    typealias Provider = (_ code: String, _ offset: Int) async -> ScratchCompletionList?

    weak var view: NSTextView?
    var provider: Provider?
    var asYouType = true
    var language: ScratchLanguage = .php
    var theme: EditorTheme = .daylight
    var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private let popup = CompletionPopup()
    private var request: Task<Void, Never>?
    /// The last list from the server, and the cursor it was asked for.
    private var list: ScratchCompletionList?
    private var requestedAt = 0
    private var inserting = false
    static let delay: UInt64 = 150_000_000

    init() {
        popup.onPick = { [weak self] item in self?.accept(item) }
    }

    var isShowing: Bool {
        popup.isVisible
    }

    // MARK: Events from the editor

    /// The user typed or deleted. `inserted` is the text typed, empty for a deletion.
    func textChanged(inserted: String) {
        guard !inserting, let view else { return }
        let cursor = view.selectedRange().location
        if inserted.isEmpty {
            // A deletion narrows the list again, or closes it when the word is gone.
            if popup.isVisible, let list, cursor > list.wordRange.location {
                refilter()
            } else {
                cancel()
            }
            return
        }
        guard inserted.count <= 2 else {
            cancel()
            return
        }
        let text = view.string as NSString
        let previous = cursor >= 2 ? text.substring(with: NSRange(location: cursor - 2, length: 1)) : ""
        let last = inserted.last.map(String.init) ?? ""
        let trigger = Self.isTrigger(last, previous: previous, language: language)
        if trigger {
            if asYouType {
                ask(manual: false)
            } else {
                cancel()
            }
            return
        }
        guard Self.isWordCharacter(last) else {
            cancel()
            return
        }
        if popup.isVisible, let list, !list.isIncomplete,
           ScratchCompletionPosition.wordRange(in: view.string, at: cursor, language: language).location
           == list.wordRange.location
        {
            refilter()
        } else if asYouType {
            ask(manual: false)
        }
    }

    /// The cursor moved without typing: close the list when it left the word.
    func selectionChanged() {
        guard !inserting, popup.isVisible, let view, let list else { return }
        let selection = view.selectedRange()
        if selection.length > 0 || selection.location < list.wordRange.location
            || selection.location > (view.string as NSString).length
        {
            cancel()
        }
    }

    /// Handles a key while the list is open. Returns true when it used it.
    func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        if modifiers == .control, keyCode == 49 { // ⌃Space
            ask(manual: true)
            return true
        }
        guard popup.isVisible, modifiers.subtracting([.numericPad, .function]).isEmpty else { return false }
        switch keyCode {
        case 125: popup.move(by: 1)
        case 126: popup.move(by: -1)
        case 121: popup.move(by: CompletionPopup.visibleRows)
        case 116: popup.move(by: -CompletionPopup.visibleRows)
        case 36, 76, 48:
            if let item = popup.selected {
                accept(item)
            } else {
                cancel()
                return false
            }
        case 53: cancel()
        default: return false
        }
        return true
    }

    func cancel() {
        request?.cancel()
        request = nil
        list = nil
        popup.hide()
    }

    // MARK: Asking

    private func ask(manual: Bool) {
        guard let view, let provider else { return }
        request?.cancel()
        let code = view.string
        let cursor = view.selectedRange().location
        request = Task { [weak self] in
            if !manual {
                try? await Task.sleep(nanoseconds: Self.delay)
            }
            guard !Task.isCancelled else { return }
            let answer = await provider(code, cursor)
            guard !Task.isCancelled, let self, let view = self.view else { return }
            // Typing on since the request is fine, as long as the cursor is still in the same word.
            let now = view.selectedRange().location
            let word = ScratchCompletionPosition.wordRange(in: view.string, at: now, language: language)
            guard let answer, now >= cursor, word.location <= answer.wordRange.location else {
                cancel()
                return
            }
            list = answer
            requestedAt = cursor
            refilter()
        }
    }

    private func refilter() {
        guard let view, let list else { return }
        let cursor = view.selectedRange().location
        let text = view.string as NSString
        guard cursor >= list.wordRange.location, cursor <= text.length else {
            cancel()
            return
        }
        let typed = text.substring(with: NSRange(location: list.wordRange.location,
                                                 length: cursor - list.wordRange.location))
        let items = CompletionFilter.apply(list.items, typed: typed)
        // Nothing left, or the only suggestion is what is already there.
        guard !items.isEmpty, !(items.count == 1 && items[0].insertText == typed) else {
            popup.hide()
            return
        }
        let caret = view.firstRect(forCharacterRange: NSRange(location: list.wordRange.location, length: 0),
                                   actualRange: nil)
        popup.show(items, below: caret, in: view.window, theme: theme, font: font)
    }

    // MARK: Inserting

    private func accept(_ item: ScratchCompletionItem) {
        guard let view, let list else { return }
        let cursor = view.selectedRange().location
        let base = item.range ?? list.wordRange
        // What was typed after the request extends the range being replaced.
        let end = max(base.location, base.location + base.length + (cursor - requestedAt))
        let range = NSRange(location: base.location, length: min(end, (view.string as NSString).length) - base.location)
        var text = item.insertText
        let replaced = (view.string as NSString).substring(with: range)
        if language == .php, replaced.hasPrefix("$"), !text.hasPrefix("$"), item.range == nil {
            text = "$" + text
        }
        inserting = true
        defer { inserting = false }
        cancel()
        if view.shouldChangeText(in: range, replacementString: text) {
            view.replaceCharacters(in: range, with: text)
            view.didChangeText()
        }
        let caret = range.location + (item.cursorOffset ?? (text as NSString).length)
        view.setSelectedRange(NSRange(location: caret, length: item.cursorOffset == nil ? 0 : item.selectionLength))
    }

    // MARK: Characters

    static func isWordCharacter(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "$"
    }

    /// Characters after which members or names follow: `.` in scripts; `->`, `::`, `\` and `$` in PHP.
    static func isTrigger(_ last: String, previous: String, language: ScratchLanguage) -> Bool {
        switch language {
        case .php:
            last == "$" || last == "\\" || (last == ">" && previous == "-") || (last == ":" && previous == ":")
        case .typescript, .javascript:
            last == "."
        }
    }
}
