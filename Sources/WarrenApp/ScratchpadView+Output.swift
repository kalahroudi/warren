// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The output pane's printed output, value and error boxes, and footer.
extension ScratchpadView {
    var printedOutput: some View {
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
        }
    }

    var placeholder: String {
        model.context == .standalone
            ? "Write some code and press ⌘↩. What it prints shows here, then the value of its last line."
            : "Runs in \(model.contextName)'s folder with its packages loaded. Press ⌘↩ to run."
    }

    /// The value, coloured with the editor's palette (PHP dumps and inspected objects read like code).
    func valueBox(_ value: String) -> some View {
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

    func resultBox(label: String, text: String, tint: Color) -> some View {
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

    var footer: some View {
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
