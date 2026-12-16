// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// What the Services page shows for mail testing and lets the user change: spam scoring, the release relay, POP3 and
/// the shared links. Slow work runs off the main thread. See spec 052.
@MainActor
final class MailModel: ObservableObject {
    @Published private(set) var status: MailStatus?
    @Published private(set) var busy: String?
    @Published var message: String?
    /// A new POP3 password, shown once.
    @Published var pop3Credentials: MailPOP3Credentials?
    @Published var editingRelay = false

    private let paths = WarrenPaths.fromEnvironment()
    private var mail: MailTesting {
        MailTesting(paths: paths)
    }

    func reload() {
        let mail = mail
        Task.detached {
            let status = mail.status()
            await MainActor.run { self.status = status }
        }
    }

    private func run(_ label: String, _ work: @escaping @Sendable (MailTesting) async throws -> Void) {
        guard busy == nil else { return }
        busy = label
        message = nil
        let mail = mail
        Task {
            do {
                try await work(mail)
            } catch {
                message = error.localizedDescription
            }
            busy = nil
            reload()
        }
    }

    func setSpam(_ enabled: Bool) {
        run(enabled ? "Installing spam scoring" : "Turning off spam scoring") { try await $0.setSpam(enabled) }
    }

    func setPOP3(_ enabled: Bool) {
        run(enabled ? "Turning on POP3" : "Turning off POP3") { mail in
            if enabled {
                let credentials = try mail.enablePOP3()
                try await mail.apply()
                await MainActor.run {
                    if credentials.password != nil {
                        self.pop3Credentials = credentials
                    }
                }
            } else {
                try mail.disablePOP3()
                try await mail.apply()
            }
        }
    }

    func newPOP3Password() {
        run("Making a new POP3 password") { mail in
            let credentials = try mail.rotatePOP3()
            try await mail.apply()
            await MainActor.run { self.pop3Credentials = credentials }
        }
    }

    func saveRelay(_ relay: MailRelay, password: String) {
        run("Saving the relay") { mail in
            try mail.setRelay(relay, password: password.isEmpty ? nil : password)
            try await mail.apply()
        }
    }

    func clearRelay() {
        run("Removing the relay") { mail in
            try mail.clearRelay()
            try await mail.apply()
        }
    }

    func stopShare(_ id: String) {
        run("Stopping the link") { try await MailShareService(paths: $0.paths).stop(id) }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct MailPanel: View {
    @ObservedObject var model: MailModel
    @State private var host = ""
    @State private var port = "587"
    @State private var user = ""
    @State private var password = ""
    @State private var security = MailRelaySecurity.startTLS
    @State private var allowed = ""

    var body: some View {
        if let status = model.status, status.inbox.installed {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mail testing").font(.system(size: 14.5, weight: .semibold))
                        Text("Mailpit catches what your sites send. Everything stays on this Mac unless you release or "
                            + "share a message.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if let busy = model.busy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(busy).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                    }
                    if let message = model.message {
                        Text(message).font(.system(size: 12.5)).foregroundStyle(.red).textSelection(.enabled)
                    }
                    Divider()
                    row(
                        "Inbox per site",
                        detail: "Each site's mail is filed under its id. Mail with no login stays in All.",
                        state: "On"
                    )
                    Divider()
                    toggleRow("Spam score", detail: "Scores a message with SpamAssassin. Runs only while Mailpit does.",
                              isOn: status.spam.enabled) { model.setSpam($0) }
                    Divider()
                    relayRow(status)
                    Divider()
                    pop3Row(status)
                    Divider()
                    sharesRow(status)
                }
            }
            .sheet(isPresented: $model.editingRelay) { relaySheet(status.relay) }
            .sheet(item: $model.pop3Credentials) { credentials in pop3Sheet(credentials) }
        }
    }

    private func row(_ title: String, detail: String, state: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(state).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func toggleRow(
        _ title: String, detail: String, isOn: Bool, change: @escaping (Bool) -> Void
    ) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            ServiceToggle(isOn: isOn, change: change).disabled(model.busy != nil)
        }
    }

    private func relayRow(_ status: MailStatus) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Release to a real address").font(.system(size: 13, weight: .medium))
                if let relay = status.relay {
                    Text("Through \(relay.host):\(relay.port)"
                        + (relay.allowedRecipients.map { ", only to \($0)" } ?? ", to any address you name")
                        + ". The password is in your Keychain.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                } else {
                    Text("Not set up. A message is only ever sent when you release it, to the addresses you name.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Button(status.relay == nil ? "Set up…" : "Change…") {
                    load(status.relay)
                    model.editingRelay = true
                }
                if status.relay != nil {
                    Button("Remove") { model.clearRelay() }
                }
            }
            .controlSize(.small).disabled(model.busy != nil)
        }
    }

    private func pop3Row(_ status: MailStatus) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("POP3 for mail clients").font(.system(size: 13, weight: .medium))
                if let pop3 = status.pop3 {
                    Text(
                        "\(pop3.host):\(pop3.port), user \(pop3.username). Its password was shown once when it was made."
                    )
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                } else {
                    Text("Lets any mail client on this Mac read the inbox. Off until you turn it on.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                if status.pop3 != nil {
                    Button("New password") { model.newPOP3Password() }.controlSize(.small)
                }
                ServiceToggle(isOn: status.pop3 != nil) { model.setPOP3($0) }
            }
            .disabled(model.busy != nil)
        }
    }

    private func sharesRow(_ status: MailStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Shared links").font(.system(size: 13, weight: .medium))
                Text(status.shares.isEmpty
                    ? "Nothing is shared. Sugar and `warren mail share` make read-only links that expire."
                    : "Read only, and each ends by itself.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(status.shares) { share in
                HStack {
                    Text("\(share.scope) · until \(share.expires.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 12))
                    Spacer()
                    if let url = share.url {
                        Button("Copy link") { model.copy(url) }
                    }
                    Button("Stop") { model.stopShare(share.id) }
                }
                .controlSize(.small).disabled(model.busy != nil)
            }
        }
    }

    // MARK: Sheets

    private func load(_ relay: MailStatus.Relay?) {
        host = relay?.host ?? ""
        port = String(relay?.port ?? 587)
        user = relay?.username ?? ""
        password = ""
        security = relay.flatMap { MailRelaySecurity(rawValue: $0.security) } ?? .startTLS
        allowed = relay?.allowedRecipients ?? ""
    }

    private func relaySheet(_ current: MailStatus.Relay?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Release to a real address").font(.system(size: 16, weight: .semibold))
            Text("An SMTP server Mailpit sends released messages through. Nothing goes out unless you release a "
                + "message yourself.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            Form {
                TextField("Server", text: $host, prompt: Text("smtp.example.com"))
                TextField("Port", text: $port)
                Picker("Security", selection: $security) {
                    Text("STARTTLS").tag(MailRelaySecurity.startTLS)
                    Text("TLS").tag(MailRelaySecurity.tls)
                    Text("None (this Mac or a trusted network)").tag(MailRelaySecurity.none)
                }
                TextField("User name", text: $user, prompt: Text("optional"))
                SecureField("Password", text: $password,
                            prompt: Text(current?.passwordStored == true ? "kept in the Keychain" : "optional"))
                TextField("Only send to", text: $allowed, prompt: Text("@example\\.com$"))
            }
            Text(allowed.isEmpty
                ? "With nothing here a message can go to any address you name. A pattern such as @example\\.com$ limits it."
                : "Only addresses matching this pattern can be released to.")
                .font(.system(size: 11.5)).foregroundStyle(allowed.isEmpty ? .orange : .secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.editingRelay = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.editingRelay = false
                    model.saveRelay(
                        MailRelay(
                            host: host, port: Int(port) ?? 587, username: user.isEmpty ? nil : user,
                            security: security, allowedRecipients: allowed.isEmpty ? nil : allowed
                        ),
                        password: password
                    )
                }
                .keyboardShortcut(.defaultAction).disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 460)
    }

    private func pop3Sheet(_ credentials: MailPOP3Credentials) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("POP3 is on").font(.system(size: 16, weight: .semibold))
            Text("Add this account to a mail client. The password is shown only now; Warren keeps it in the Keychain.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                field("Server", "\(credentials.host)")
                field("Port", String(credentials.port))
                field("User name", credentials.username)
                field("Password", credentials.password ?? "")
                Text("No encryption: it is reachable from this Mac only.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            HStack {
                Button("Copy password") { model.copy(credentials.password ?? "") }
                Spacer()
                Button("Done") { model.pop3Credentials = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 420)
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).frame(width: 80, alignment: .leading).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
        }
        .font(.system(size: 12.5))
    }
}

extension MailPOP3Credentials: Identifiable {
    public var id: String {
        "\(host):\(port)"
    }
}
