// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// "Share acme.test": pick how people reach the site, who may open it, and confirm. Laid out after the approved
/// Share mockup; only the ways that work today are shown. See specs 023 and 026.
struct ShareSheet: View {
    let target: ShareTarget
    @ObservedObject var share: ShareModel
    let close: () -> Void

    @State private var kind: ShareKind = .cloudflareQuick
    @State private var zoneID = ""
    @State private var label = ""
    @State private var protect = false
    @State private var people = ""
    @State private var connecting = false
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share \(target.domain)").font(.system(size: 19, weight: .semibold))
                    Text("Pick how people reach your local site. You can switch any time.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(alignment: .top, spacing: 12) {
                option(.cloudflareQuick, tag: "No account",
                       text: "A random public https link on trycloudflare.com, over a Cloudflare tunnel. Good for "
                           + "webhooks, phones and quick demos. The link changes each time you share.",
                       sample: "https://random-words.trycloudflare.com", note: "Nothing to set up")
                option(.cloudflareDomain, tag: "Your account",
                       text: "A name on a domain in your own Cloudflare account. Optionally only people you list "
                           + "can open it, after signing in with Cloudflare Access.",
                       sample: "https://\(hostname.isEmpty ? "preview.yourcompany.com" : hostname)",
                       note: share.account.map { "Connected: \($0.accountName)" } ?? "Needs your Cloudflare account")
            }
            HStack(alignment: .top, spacing: 14) {
                Card { whoCanOpen }
                Card { statusPanel }
            }
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 10) {
                Text("Stop sharing at any time. While Warren's tunnel runs, the link keeps working even if the "
                    + "Warren window is closed.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if share.statuses[target.id] ?? .off != .off {
                    Button("Stop sharing") { share.stop(target.id) }
                }
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("Share") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canShare)
            }
        }
        .padding(26)
        .frame(width: 820, height: 600)
        .onAppear(perform: prefill)
        .task { await share.loadZones() }
        .onChange(of: share.zones) { _, _ in prefillZone() }
        .sheet(isPresented: $connecting) {
            ConnectCloudflareSheet(share: share) { connecting = false }
        }
        .alert(confirmTitle, isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Make it public") {
                share.share(target.id, request)
                close()
            }
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Options

    private func option(_ option: ShareKind, tag: String, text: String, sample: String, note: String) -> some View {
        let selected = kind == option
        return Button { kind = option } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text("Cf").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 28, height: 28)
                        .background(Color.orange.opacity(option == .cloudflareQuick ? 0.9 : 0.6),
                                    in: RoundedRectangle(cornerRadius: 8))
                    Text(option == .cloudflareQuick ? "Cloudflare · quick link" : "Cloudflare · your domain")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Chip(text: tag, tint: .warrenAccent)
                }
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 52, alignment: .top)
                Text(sample).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.warrenAccent.opacity(0.09) : Color.warrenCard,
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.warrenAccent.opacity(0.6) : Color.warrenHairline, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
    }

    // MARK: Who can open it

    private var whoCanOpen: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Who can open it")
            if kind == .cloudflareQuick {
                Text("Anyone with the link. Quick links cannot ask visitors to sign in; use your domain for that.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if share.account == nil {
                Text("Connect your Cloudflare account to pick a domain.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Connect Cloudflare…") { connecting = true }
            } else {
                domainFields
            }
        }
    }

    @ViewBuilder
    private var domainFields: some View {
        HStack(spacing: 4) {
            TextField("name", text: $label).textFieldStyle(.roundedBorder).frame(width: 130)
                .accessibilityLabel("Name")
            Text(".").foregroundStyle(.secondary)
            Picker("", selection: $zoneID) {
                ForEach(share.zones) { zone in Text(zone.name).tag(zone.id) }
            }
            .labelsHidden()
        }
        if share.zones.isEmpty {
            Text("No domains found in \(share.account?.accountName ?? "the account"). Add one in Cloudflare first.")
                .font(.system(size: 11.5)).foregroundStyle(.orange)
        }
        Toggle("Protect with Cloudflare Access", isOn: $protect).font(.system(size: 12.5))
        if protect {
            TextField("ana@example.com, @example.com", text: $people).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Allowed emails")
            Text("Listed addresses, or everyone at a domain (@example.com), sign in with a code sent to their email.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Text("Cloudflare: \(share.account?.accountName ?? "")").font(.system(size: 11)).foregroundStyle(.secondary)
            Button("Disconnect") { Task { try? await share.disconnect() } }.font(.system(size: 11))
        }
    }

    // MARK: Status

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Status")
            switch share.status(target.id) {
            case .off:
                Text("Not shared.").font(.system(size: 13))
            case .connecting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").font(.system(size: 13))
                }
            case let .live(url):
                HStack(spacing: 8) {
                    Circle().fill(Color.warrenAccent).frame(width: 8, height: 8)
                    Text("Tunnel connected").font(.system(size: 13))
                }
                PublicLinkRow(url: url)
            case let .failed(cause):
                Text(cause).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }
            if let failure = share.failures[target.id] {
                Text(failure).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }
        }
    }

    // MARK: Request

    private var zoneName: String? {
        share.zones.first { $0.id == zoneID }?.name
    }

    private var hostname: String {
        guard let zoneName, !label.isEmpty else { return "" }
        return "\(label.lowercased()).\(zoneName)"
    }

    private var access: ShareAccess {
        protect ? ShareAccess.parse(people) : ShareAccess()
    }

    private var canShare: Bool {
        guard !share.busy.contains(target.id) else { return false }
        if kind == .cloudflareQuick {
            return true
        }
        return share.account != nil && !hostname.isEmpty && (!protect || !access.isOpen)
    }

    private var request: ShareRequest {
        kind == .cloudflareQuick ? ShareRequest(kind: .cloudflareQuick)
            : ShareRequest(kind: .cloudflareDomain, hostname: hostname, zoneID: zoneID, access: access)
    }

    private var confirmTitle: String {
        "Make \(target.domain) reachable from the internet?"
    }

    private var confirmMessage: String {
        if kind == .cloudflareDomain, !access.isOpen {
            return "\(hostname) will lead to this site on your Mac. Only \(access.text) can open it, after "
                + "signing in with a code sent to their email."
        }
        let link = kind == .cloudflareQuick ? "a random trycloudflare.com link" : hostname
        return "Anyone who has \(link) can open this site on your Mac and use it as you can locally, including "
            + "forms and any admin pages, until you stop sharing."
    }

    private func prefill() {
        guard let record = share.records[target.id] else { return }
        kind = record.kind
        protect = !record.access.isOpen
        people = record.access.text
        if let host = record.hostname, let zone = record.zoneID {
            zoneID = zone
            label = String(host.split(separator: ".").first ?? "")
        }
    }

    private func prefillZone() {
        if zoneID.isEmpty || !share.zones.contains(where: { $0.id == zoneID }) {
            zoneID = share.zones.first?.id ?? ""
        }
        if label.isEmpty {
            label = target.id
        }
    }
}

/// One-time setup for "Your domain": make an API token in the Cloudflare dashboard, paste it, pick the account.
/// The token goes to the Keychain.
struct ConnectCloudflareSheet: View {
    @ObservedObject var share: ShareModel
    let close: () -> Void

    @State private var token = ""
    @State private var accounts: [CloudflareAccountInfo] = []
    @State private var accountID = ""
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect Cloudflare").font(.system(size: 17, weight: .semibold))
            Text("Warren needs an API token from your Cloudflare account. It is kept in your Keychain and used only "
                + "to manage Warren's tunnel, the DNS names and the Access apps for sites you share.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Create a token with these permissions:").font(.system(size: 12.5, weight: .medium))
                ForEach(CloudflareAPI.requiredPermissions, id: \.self) { permission in
                    Text("• \(permission)").font(.system(size: 12))
                }
                Button("Open Cloudflare to create the token") { NSWorkspace.shared.open(CloudflareAPI.createTokenURL) }
                Text("The link fills in what it can. Check the list above on the form before you create the token.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("2. Paste the token:").font(.system(size: 12.5, weight: .medium))
                SecureField("API token", text: $token).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API token")
            }
            if accounts.count > 1 {
                Picker("Account", selection: $accountID) {
                    ForEach(accounts) { account in Text(account.name).tag(account.id) }
                }
            }
            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(accounts.isEmpty ? "Check token" : "Connect") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || token.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onChange(of: token) { _, _ in
            accounts = []
            failure = nil
        }
    }

    private func submit() {
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                if accounts.isEmpty {
                    accounts = try await share.accounts(token: token)
                    accountID = accounts.first?.id ?? ""
                    if accounts.count > 1 {
                        return
                    }
                }
                guard let account = accounts.first(where: { $0.id == accountID }) else { return }
                try await share.connect(token: token, account: account)
                close()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
