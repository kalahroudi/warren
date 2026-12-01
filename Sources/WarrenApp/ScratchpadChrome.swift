// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The context's snippets as tabs above the editor: click to switch, × to close, + (⌘T) for a new one. See spec 051.
struct TabBar: View {
    @ObservedObject var model: ScratchpadModel

    var body: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.tabs.tabs) { tab in
                        tabButton(tab)
                    }
                }
            }
            Button { model.newTab() } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .help("New snippet (⌘T)")
                .accessibilityLabel("New snippet")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private func tabButton(_ tab: ScratchTab) -> some View {
        let selected = tab.id == model.tabs.selected
        return HStack(spacing: 4) {
            Text(tab.name)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .lineLimit(1)
            if model.tabs.tabs.count > 1 {
                Button { model.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close \(tab.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.primary.opacity(0.09) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selectTab(tab.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// One thing the command palette can do.
struct PaletteCommand: Identifiable {
    let id = UUID()
    let title: String
    var detail: String?
    let action: () -> Void
}

/// ⌘⇧P: everything the Scratchpad can do, found by typing part of its name.
struct CommandPalette: View {
    let commands: [PaletteCommand]
    let dismiss: () -> Void
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    private var matches: [PaletteCommand] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return commands }
        return commands.filter { command in
            let title = (command.title + " " + (command.detail ?? "")).lowercased()
            return words.allSatisfy { title.contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Type a command", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .padding(12)
                .focused($focused)
                .onSubmit(run)
                .onChange(of: query) { selection = 0 }
                .onKeyPress(.downArrow) {
                    selection = min(selection + 1, max(0, matches.count - 1))
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selection = max(selection - 1, 0)
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }
            Divider()
            ScrollViewReader { proxy in
                List(Array(matches.enumerated()), id: \.element.id) { index, command in
                    HStack {
                        Text(command.title)
                        Spacer()
                        if let detail = command.detail {
                            Text(detail).foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 12.5))
                    .padding(.vertical, 2)
                    .listRowBackground(index == selection ? Color.accentColor.opacity(0.2) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selection = index
                        run()
                    }
                    .id(index)
                }
                .listStyle(.plain)
                .onChange(of: selection) { proxy.scrollTo(selection) }
            }
        }
        .frame(width: 480, height: 360)
        .onAppear { focused = true }
    }

    private func run() {
        guard matches.indices.contains(selection) else { return }
        let command = matches[selection]
        dismiss()
        DispatchQueue.main.async { command.action() }
    }
}

extension ScratchpadView {
    /// What the command palette offers, for the current state.
    var commands: [PaletteCommand] {
        var list: [PaletteCommand] = [
            PaletteCommand(title: "Run", detail: "⌘↩") { model.run() },
            PaletteCommand(title: "Format", detail: "⌥⇧F") { model.format() },
            PaletteCommand(title: "Clear the output") { model.clear() },
            PaletteCommand(title: "New snippet tab", detail: "⌘T") { model.newTab() },
        ]
        if model.running {
            list.insert(PaletteCommand(title: "Stop", detail: "⌘.") { model.stop() }, at: 1)
        }
        if model.tabs.tabs.count > 1 {
            list.append(PaletteCommand(title: "Close this tab") { model.closeTab(model.tabs.selected) })
            for tab in model.tabs.tabs where tab.id != model.tabs.selected {
                list.append(PaletteCommand(title: "Go to \(tab.name)", detail: "Tab") { model.selectTab(tab.id) })
            }
        }
        for language in ScratchLanguage.allCases where language != model.language {
            list.append(PaletteCommand(title: "Switch to \(language.displayName)", detail: "Language") {
                model.select(language: language)
            })
        }
        if model.context != .standalone {
            list
                .append(PaletteCommand(title: "Run standalone", detail: "Context") { model.select(context: .standalone)
                })
        }
        for site in model.sites where model.context != .site(site.id) {
            list.append(PaletteCommand(title: "Run in \(site.name)", detail: "Context") {
                model.select(context: .site(site.id))
            })
        }
        for snippet in model.saved {
            list.append(PaletteCommand(
                title: "Open \(snippet.name)",
                detail: "Snippet · \(snippet.language.displayName)"
            ) {
                model.load(snippet)
            })
        }
        if model.assistantReady {
            list.append(PaletteCommand(title: "Write code from a description", detail: "⌘K") { model.beginWriting() })
            if model.result?.error != nil {
                list.append(PaletteCommand(title: "Explain and fix the error") { model.explainError() })
            }
        }
        if model.canRefreshLaravel {
            list.append(PaletteCommand(title: "Refresh Laravel suggestions") { model.refreshLaravel() })
        }
        list.append(PaletteCommand(
            title: model.settings.completeAsYouType ? "Stop suggesting as you type" : "Suggest as you type",
            detail: "Setting"
        ) { model.settings.completeAsYouType.toggle() })
        list.append(PaletteCommand(
            title: model.settings.showLineValues ? "Hide line values" : "Show line values", detail: "Setting"
        ) { model.settings.showLineValues.toggle() })
        return list
    }
}
