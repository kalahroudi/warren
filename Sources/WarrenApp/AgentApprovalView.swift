// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The panel that floats up when an agent asks to do something: who asks, what happens, the exact commands or code,
/// and Allow or Deny. Requests are answered oldest first.
struct AgentApprovalPanel: View {
    @ObservedObject var agents: AgentsModel
    let close: () -> Void

    var body: some View {
        if let request = agents.pending.first {
            AgentApprovalView(request: request, waiting: agents.pending.count - 1) { approved, trust, always in
                agents.answer(request, approved: approved, trust: trust, always: always)
                if agents.pending.isEmpty {
                    close()
                }
            }
            .id(request.id)
        } else {
            VStack(spacing: 10) {
                Text("Nothing is waiting").font(.system(size: 14, weight: .semibold))
                Text("The agent stopped waiting, or the request timed out.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Close", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(28)
            .frame(width: 520)
        }
    }
}

struct AgentApprovalView: View {
    let request: AgentApprovalRequest
    let waiting: Int
    let decide: (_ approved: Bool, _ trust: Bool, _ always: Bool) -> Void
    @State private var trust = false
    /// Allow is enabled a moment after the request shows, so a click or key meant for something else never
    /// approves it.
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "cpu").foregroundStyle(Color.warrenAccent)
                Text("\(request.client) asks").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(remaining(at: context.date)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Text(request.title).font(.system(size: 17, weight: .semibold))
            Text(request.detail)
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !request.commands.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(request.commands.enumerated()), id: \.offset) { _, command in
                            Text(command)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Color.warrenCard, in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            }
            if request.canTrust {
                Toggle("Trust this project: run its commands without asking next time", isOn: $trust)
                    .font(.system(size: 12))
            }
            Text("Tool: \(request.tool)\(waiting > 0 ? " · \(waiting) more waiting" : "")")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                if let group = request.group, group.choices.contains(.auto) {
                    Button("Always allow") { decide(true, trust, true) }
                        .disabled(!ready)
                        .help("Allow this and let agents \(group.title.lowercased()) without asking from now on.")
                }
                Spacer()
                Button("Deny") { decide(false, false, false) }.keyboardShortcut(.cancelAction)
                // No Return shortcut: the user must click Allow on purpose.
                Button("Allow") { decide(true, trust, false) }.disabled(!ready)
            }
        }
        .padding(22)
        .frame(width: 520)
        .task {
            try? await Task.sleep(for: .seconds(1))
            ready = true
        }
    }

    private func remaining(at date: Date) -> String {
        let seconds = max(0, Int(request.expires.timeIntervalSince(date)))
        return String(format: "%d:%02d left", seconds / 60, seconds % 60)
    }
}
