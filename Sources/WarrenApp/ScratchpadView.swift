// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// The Scratchpad window: code on the left, what it printed and its value on the right. See spec 047.
struct ScratchpadView: View {
    @ObservedObject var model: ScratchpadModel
    @State private var naming = false
    @State private var name = ""
    @State private var styling = false
    @State private var assisting = false
    @Environment(\.colorScheme) private var colorScheme

    private var theme: EditorTheme {
        EditorTheme.resolve(model.settings.theme, dark: colorScheme == .dark)
    }

    private var font: NSFont {
        EditorTheme.font(model.settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let problem = model.problem {
                problemBar(problem)
                Divider()
            }
            HSplitView {
                VStack(spacing: 0) {
                    WritingBar(model: model)
                    CodeEditor(
                        text: $model.code, language: model.language, theme: theme, font: font, run: model.run,
                        format: model.format, complete: { [weak model] code, offset in
                            await model?.suggestions(code: code, offset: offset)
                        }, completeAsYouType: model.settings.completeAsYouType,
                        suggest: model.assistantReady && model.assistant.inlineSuggestions
                            ? { [weak model] code, offset in await model?.inlineSuggestion(code: code, offset: offset) }
                            : nil,
                        onSelection: { [weak model] range in model?.editorSelection = range }
                    )
                    .accessibilityLabel("Code")
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                outputPane
                    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, minHeight: 480)
        .sheet(item: $model.pendingApproval) { approval in
            ApprovalSheet(approval: approval) { approved, trust in
                model.resolve(approval, approved: approved, trust: trust)
            }
            .interactiveDismissDisabled()
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Language", selection: Binding(get: { model.language }, set: { model.select(language: $0) })) {
                ForEach(ScratchLanguage.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("Context", selection: Binding(get: { model.context }, set: { model.select(context: $0) })) {
                Text("Standalone").tag(ScratchContext.standalone)
                if !model.sites.isEmpty {
                    Divider()
                    ForEach(model.sites, id: \.id) { site in
                        Text(site.name).tag(ScratchContext.site(site.id))
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Run on its own, or inside a site with its packages and app loaded")

            if let recognised = model.recognised {
                Text("Recognised as \(recognised.displayName)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .help("Pick another language to override; recognition then waits until you paste new code")
            }
            if let setup = model.setup {
                Chip(text: ([setup.label] + setup.notes).joined(separator: " · "), tint: .warrenAccent)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            assistantButton
            appearanceButton
            savedMenu
            Button { model.format() } label: {
                if model.formatting {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Format")
                }
            }
            .keyboardShortcut("f", modifiers: [.option, .shift])
            .disabled(model.formatting || model.running || model.setup == nil)
            .help("Format with the project's formatter, or Prettier or Pint (⌥⇧F)")
            Button("Clear") { model.clear() }
                .disabled(model.output.isEmpty && model.result == nil)
            if model.running {
                Button("Stop") { model.stop() }
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button { model.run() } label: { Label("Run", systemImage: "play.fill") }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.running || model.setup == nil)
                .help("Run (⌘↩)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var savedMenu: some View {
        Menu("Snippets") {
            Button("Save as…") {
                name = ""
                naming = true
            }
            if model.canRefreshLaravel {
                Button("Refresh Laravel suggestions") { model.refreshLaravel() }
                    .disabled(model.refreshingLaravel)
            }
            if !model.saved.isEmpty {
                Divider()
                ForEach(model.saved) { snippet in
                    Button("\(snippet.name) · \(snippet.language.displayName)") { model.load(snippet) }
                }
                Divider()
                Menu("Delete") {
                    ForEach(model.saved) { snippet in
                        Button(snippet.name) { model.delete(snippet) }
                    }
                }
            }
        }
        .fixedSize()
        .popover(isPresented: $naming, arrowEdge: .bottom) {
            HStack {
                TextField("Name", text: $name)
                    .frame(width: 200)
                    .onSubmit(saveNamed)
                Button("Save", action: saveNamed)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
    }

    /// The assistant's settings, and ⌘K to write code when it is set up (spec 050).
    private var assistantButton: some View {
        HStack(spacing: 4) {
            if model.assistantReady {
                Button { model.beginWriting() } label: { Label("Write", systemImage: "sparkles") }
                    .fixedSize()
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Write or change code from a description (⌘K)")
            }
            Button { assisting.toggle() } label: {
                Image(systemName: "brain")
            }
            .help("Model for suggestions and writing code")
            .accessibilityLabel("Assistant settings")
            .popover(isPresented: $assisting, arrowEdge: .bottom) {
                AssistantSettingsView(model: model)
            }
        }
    }

    private var appearanceButton: some View {
        Button { styling.toggle() } label: { Image(systemName: "textformat") }
            .help("Font, theme and editor options")
            .accessibilityLabel("Editor appearance")
            .popover(isPresented: $styling, arrowEdge: .bottom) {
                EditorAppearanceView(settings: $model.settings, language: model.language)
            }
    }

    private func saveNamed() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.save(as: name)
        naming = false
    }

    private func problemBar(_ problem: ScratchSetupError) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            Text(problem.localizedDescription).font(.system(size: 12.5))
            Spacer()
            if let installing = model.installing {
                ProgressView().controlSize(.small)
                Text(installing).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            } else if let install = problem.install {
                Button(install
                    .requested == "latest" ? "Install \(install.kind.displayName)" : "Install \(install.label)")
                {
                    model.installMissing()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Output

    private var outputPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.output.isEmpty, model.result == nil, !model.running {
                            Text(placeholder)
                                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !model.output.isEmpty {
                            Text(model.output.joined(separator: "\n"))
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let value = model.result?.value {
                            valueBox(value)
                        }
                        if let error = model.result?.error {
                            resultBox(label: error.line.map { "\(error.type) · line \($0)" } ?? error.type,
                                      text: error.message + (error.location.map { "\n\($0)" } ?? ""), tint: .red)
                            if model.assistantReady, model.explanation == nil {
                                Button { model.explainError() } label: {
                                    Label("Explain and fix", systemImage: "sparkles")
                                }
                                .controlSize(.small)
                            }
                            ExplanationBox(model: model)
                        }
                        if model.result?.timedOut == true {
                            Text("Stopped: the run took longer than 30 seconds.")
                                .font(.system(size: 12)).foregroundStyle(.orange)
                        }
                        if let message = model.message {
                            Text(message).font(.system(size: 12)).foregroundStyle(.orange)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(14)
                }
                .onChange(of: model.output.count) { proxy.scrollTo("end") }
                .onChange(of: model.result) { proxy.scrollTo("end") }
            }
            Divider()
            footer
        }
        .background(Color.warrenCard)
    }

    private var placeholder: String {
        model.context == .standalone
            ? "Write some code and press ⌘↩. What it prints shows here, then the value of its last line."
            : "Runs in \(model.contextName)'s folder with its packages loaded. Press ⌘↩ to run."
    }

    /// The value, coloured with the editor's palette (PHP dumps and inspected objects read like code).
    private func valueBox(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Value").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: theme.text))
            Text(theme.attributed(value, language: model.language, font: .monospacedSystemFont(
                ofSize: max(11, font.pointSize - 1), weight: .regular
            )))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(Color(nsColor: theme.background), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.warrenHairline))
    }

    private func resultBox(label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.running {
                ProgressView().controlSize(.small)
                Text("Running…")
            } else if let result = model.result {
                Text(result.stopped ? "Stopped" : result.succeeded ? "Done" : "Failed")
                Text(String(format: "%.1f ms", result.durationMs))
                if let bytes = result.memoryBytes {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory))
                }
                Text(result.runtime)
            }
            Spacer()
            if let status = model.completionStatus {
                Text(status)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(status)
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}

/// Font, size, theme and editor options, with a live preview. Changes apply at once and are kept.
struct EditorAppearanceView: View {
    @Binding var settings: EditorSettings
    let language: ScratchLanguage
    @Environment(\.colorScheme) private var colorScheme
    @State private var preview = ""
    private let families = EditorTheme.monospacedFamilies

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Picker("Font", selection: $settings.fontFamily) {
                    Text("System monospaced").tag(String?.none)
                    Divider()
                    ForEach(families, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Stepper(value: $settings.fontSize, in: 9 ... 28, step: 1) {
                    Text("Size \(Int(settings.fontSize)) pt")
                }
                Picker("Theme", selection: $settings.theme) {
                    Text("Automatic (follows the system)").tag(EditorSettings.automaticTheme)
                    Divider()
                    ForEach(EditorTheme.all) { Text($0.name).tag($0.id) }
                }
                Toggle("Format before each run", isOn: $settings.formatOnRun)
                Toggle("Recognise the language from the code", isOn: $settings.detectLanguage)
                Toggle("Suggest completions as you type", isOn: $settings.completeAsYouType)
                    .help("⌃Space shows suggestions either way")
            }
            .formStyle(.grouped)
            CodeEditor(
                text: $preview, language: language,
                theme: EditorTheme.resolve(settings.theme, dark: colorScheme == .dark),
                font: EditorTheme.font(settings), editable: false
            )
            .frame(height: 130)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Preview")
            HStack {
                Spacer()
                Button("Reset") { settings = .standard }
            }
        }
        .padding(14)
        .frame(width: 420)
        .onAppear { preview = Self.sample(language) }
        .onChange(of: language) { preview = Self.sample(language) }
    }

    private static func sample(_ language: ScratchLanguage) -> String {
        switch language {
        case .php:
            """
            <?php
            // Users who signed up this week
            $since = now()->subWeek();
            User::where('created_at', '>=', $since)->count();
            """
        case .typescript:
            """
            // Users who signed up this week
            type User = { name: string; joined: Date };
            const since = Date.now() - 7 * 86_400_000;
            users.filter((u: User) => u.joined.getTime() >= since).length;
            """
        case .javascript:
            """
            // Users who signed up this week
            const since = Date.now() - 7 * 86_400_000;
            users.filter((u) => u.joined >= since).length;
            """
        }
    }
}
