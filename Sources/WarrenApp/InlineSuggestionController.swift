// SPDX-License-Identifier: Apache-2.0

import AppKit
import WarrenCore

/// Grey text at the cursor from the assistant's model (spec 050). Asked for once typing pauses at the end of a line;
/// Tab takes it, ⌥→ takes its next word, Esc or any other edit drops it. Typing what it shows keeps the rest.
@MainActor
final class InlineSuggestionController {
    typealias Provider = (_ code: String, _ offset: Int) async -> String?

    weak var view: CodeTextView?
    var provider: Provider?
    var enabled = false
    /// True while the suggestion list (spec 049) is open: that list has the keys then.
    var isBlocked: () -> Bool = { false }
    private var request: Task<Void, Never>?
    static let delay: UInt64 = 450_000_000

    /// The suggestion and where it goes.
    private(set) var ghost: (text: String, location: Int)? {
        didSet { view?.ghost = ghost }
    }

    /// The user typed (or deleted, `inserted` empty).
    func textChanged(inserted: String) {
        request?.cancel()
        guard let view else { return }
        let cursor = view.selectedRange().location
        // Typing what the suggestion shows keeps the rest of it.
        if let ghost, !inserted.isEmpty, ghost.text.hasPrefix(inserted),
           cursor == ghost.location + (inserted as NSString).length
        {
            let rest = String(ghost.text.dropFirst(inserted.count))
            self.ghost = rest.isEmpty ? nil : (rest, cursor)
            return
        }
        ghost = nil
        schedule()
    }

    func selectionChanged() {
        guard let ghost, let view else { return }
        let selection = view.selectedRange()
        if selection.length > 0 || selection.location != ghost.location {
            dismiss()
        }
    }

    func dismiss() {
        request?.cancel()
        ghost = nil
    }

    /// Tab, ⌥→ and Esc while a suggestion shows. Returns true when used.
    func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let ghost else { return false }
        let plain = modifiers.subtracting([.numericPad, .function])
        switch (keyCode, plain) {
        case (48, []):
            insert(ghost.text)
            return true
        case (124, [.option]):
            insert(Self.nextWord(of: ghost.text))
            return true
        case (53, []):
            dismiss()
            return true
        default:
            return false
        }
    }

    /// The first word of a suggestion, with the spaces or punctuation before it: what ⌥→ takes.
    static func nextWord(of text: String) -> String {
        var taken = ""
        var seenWord = false
        for character in text {
            let isWord = character.isLetter || character.isNumber || character == "_" || character == "$"
            if seenWord, !isWord {
                break
            }
            if character == "\n", !taken.isEmpty {
                break
            }
            taken.append(character)
            seenWord = seenWord || isWord
        }
        return taken.isEmpty ? String(text.prefix(1)) : taken
    }

    private func insert(_ text: String) {
        guard let view, let ghost else { return }
        let rest = String(ghost.text.dropFirst(text.count))
        let range = NSRange(location: ghost.location, length: 0)
        self.ghost = nil
        guard view.shouldChangeText(in: range, replacementString: text) else { return }
        view.replaceCharacters(in: range, with: text)
        view.didChangeText()
        let caret = ghost.location + (text as NSString).length
        view.setSelectedRange(NSRange(location: caret, length: 0))
        if !rest.isEmpty {
            self.ghost = (rest, caret)
        }
    }

    // MARK: Asking

    private func schedule() {
        guard enabled, let provider, let view, !isBlocked() else { return }
        let code = view.string
        let selection = view.selectedRange()
        guard selection.length == 0, Self.atLineEnd(code, offset: selection.location),
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        request = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.delay)
            guard !Task.isCancelled else { return }
            let answer = await provider(code, selection.location)
            guard !Task.isCancelled, let self, let view = self.view, let answer, !self.isBlocked(),
                  view.string == code, view.selectedRange() == selection else { return }
            ghost = (answer, selection.location)
        }
    }

    /// Only closing brackets, quotes, `;` or spaces after the cursor on its line.
    static func atLineEnd(_ code: String, offset: Int) -> Bool {
        let text = code as NSString
        guard offset <= text.length else { return false }
        let lineEnd = text.range(of: "\n", range: NSRange(location: offset, length: text.length - offset)).location
        let end = lineEnd == NSNotFound ? text.length : lineEnd
        let rest = text.substring(with: NSRange(location: offset, length: end - offset))
        return rest.allSatisfy { " \t)]}'\";,".contains($0) }
    }
}
