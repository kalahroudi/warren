// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The assistant's settings: which server, which model, what it may do. See spec 050.
struct AssistantSettingsView: View {
    @ObservedObject var model: ScratchpadModel
    @State private var key = ""
    @State private var endpoint = ""

    private var settings: Binding<AssistantSettings> {
        Binding(get: { model.assistant }, set: { model.setAssistant($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Use a model for suggestions and writing code", isOn: settings.enabled)
                .toggleStyle(.switch)
                .font(.headline)
            Text("""
            Works with an OpenAI-compatible model server, such as one running on this Mac. Your code is sent to \
            it when you pause typing, press ⌘K, or ask about an error.
            """)
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Server", text: $endpoint, prompt: Text(AssistantSettings.defaultEndpoint))
                    .onSubmit(commitEndpoint)
                HStack {
                    SecureField(
                        "API key",
                        text: $key,
                        prompt: Text(model.hasAPIKey ? "Saved in the Keychain" : "If the server needs one")
                    )
                    .onSubmit { model.saveAPIKey(key)
                        key = ""
                    }
                    Button("Save") {
                        model.saveAPIKey(key)
                        key = ""
                    }
                    .disabled(key.isEmpty && !model.hasAPIKey)
                }
                HStack {
                    Picker("Model", selection: settings.model) {
                        Text("None").tag(String?.none)
                        ForEach(modelChoices, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    Button("Load models") {
                        commitEndpoint()
                        model.loadModels()
                    }
                }
                Picker("For suggestions while typing", selection: settings.inlineModel) {
                    Text("Same model").tag(String?.none)
                    ForEach(modelChoices, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                Toggle("Suggest code while typing (Tab accepts)", isOn: settings.inlineSuggestions)
                Toggle("Allow a server on another machine", isOn: settings.allowRemote)
                    .help("Off: only an address on this Mac is used, so code never leaves it.")
            }
            .formStyle(.grouped)
            .disabled(!model.assistant.enabled)
            if let status = model.assistantStatus {
                Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("A small model made for code (a coder model of 1 to 3B parameters) makes suggestions while typing "
                + "faster; a larger one writes better code with ⌘K.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 460)
        .onAppear {
            endpoint = model.assistant.endpoint
            if model.assistant.enabled, model.availableModels.isEmpty {
                model.loadModels()
            }
        }
    }

    /// The models from the server, plus the chosen ones when the server has not been asked yet.
    private var modelChoices: [String] {
        var names = model.availableModels
        for chosen in [model.assistant.model, model.assistant.inlineModel].compactMap(\.self)
            where !names.contains(chosen)
        {
            names.append(chosen)
        }
        return names
    }

    private func commitEndpoint() {
        let trimmed = endpoint.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != model.assistant.endpoint else { return }
        var updated = model.assistant
        updated.endpoint = trimmed
        model.setAssistant(updated)
    }
}

/// ⌘K: describe the code, see it written, then put it in the editor or drop it.
struct WritingBar: View {
    @ObservedObject var model: ScratchpadModel
    @FocusState private var focused: Bool

    var body: some View {
        if let request = model.writing {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Color.warrenAccent)
                    TextField(
                        request.selection
                            .length > 0 ? "How should the selected code change?" : "Describe the code to write",
                        text: Binding(get: { model.writing?.instruction ?? "" },
                                      set: { model.writing?.instruction = $0 })
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit {
                        if request.output.isEmpty || request.running {
                            model.sendWriting()
                        } else {
                            model.acceptWriting()
                        }
                    }
                    if request.running {
                        ProgressView().controlSize(.small)
                    }
                    Button("Cancel") { model.cancelWriting() }
                        .keyboardShortcut(.cancelAction)
                    if !request.output.isEmpty, !request.running {
                        Button(request.selection.length > 0 ? "Replace" : "Insert") { model.acceptWriting() }
                            .keyboardShortcut(.return, modifiers: [])
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Write") { model.sendWriting() }
                            .disabled(request.running || request.instruction.trimmingCharacters(in: .whitespaces)
                                .isEmpty)
                    }
                }
                if !request.output.isEmpty {
                    ScrollView {
                        Text(request.output)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: min(220, CGFloat(request.output.split(separator: "\n").count) * 16 + 8))
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                }
                if let error = request.error {
                    Text(error).font(.system(size: 11.5)).foregroundStyle(.orange)
                }
            }
            .padding(10)
            .background(.bar)
            .onAppear { focused = true }
        }
    }
}

/// The model's explanation of the error, and the corrected snippet to apply.
struct ExplanationBox: View {
    @ObservedObject var model: ScratchpadModel

    var body: some View {
        if let explanation = model.explanation {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Explanation", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if explanation.running {
                        ProgressView().controlSize(.small)
                    }
                    Button { model.dismissExplanation() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Close the explanation")
                }
                Text(explanation.prose.isEmpty && explanation.running ? "Thinking…" : explanation.prose)
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix = explanation.fix {
                    Text(fix)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    HStack {
                        Spacer()
                        Button("Apply the fix") { model.applyFix() }
                            .help("Replaces the code with the corrected snippet (⌘Z takes it back)")
                    }
                }
                if let error = explanation.error {
                    Text(error).font(.system(size: 11.5)).foregroundStyle(.orange)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.warrenAccent.opacity(0.06)))
        }
    }
}
