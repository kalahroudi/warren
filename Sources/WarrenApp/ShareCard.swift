// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// The Share card on the site page: off, connecting, live with the link, or what went wrong. See spec 023.
struct ShareCard: View {
    let site: Site
    let isLive: Bool
    @ObservedObject var share: ShareModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionLabel(text: "Share")
                    Spacer()
                    if isLive {
                        actions
                    }
                }
                content
                if let failure = share.failures[site.id] {
                    Text(failure).font(.system(size: 12)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: site.id) {
            guard isLive else { return }
            while !Task.isCancelled {
                await share.load(site.id)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private var status: ShareStatus {
        isLive ? share.status(site.id) : site.shareURL.map { .live(url: $0) } ?? .off
    }

    @ViewBuilder
    private var actions: some View {
        switch status {
        case .off:
            Button("Share…") { share.sheet = ShareTarget(id: site.id, domain: site.domain) }
        case .connecting:
            ProgressView().controlSize(.small)
        case .live, .failed:
            HStack(spacing: 8) {
                Button("Change…") { share.sheet = ShareTarget(id: site.id, domain: site.domain) }
                Button("Stop sharing") { share.stop(site.id) }
            }
            .disabled(share.busy.contains(site.id))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch status {
        case .off:
            Text("Not shared. Share it to give people outside this Mac a link to it.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
        case .connecting:
            Text("Connecting to Cloudflare…").font(.system(size: 12.5)).foregroundStyle(.secondary)
        case let .live(url):
            PublicLinkRow(url: url)
            Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case let .failed(cause):
            Text(cause).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        guard let record = share.records[site.id] else { return "Anyone with the link can open it." }
        let who = record.access.isOpen ? "Anyone with the link can open it"
            : "Only \(record.access.text) can open it, after signing in with Cloudflare Access"
        let stopped = site.state == .running ? "" : " The site is stopped, so visitors see a not-running page."
        return "\(record.kind.title) · \(who).\(stopped)"
    }
}

/// A public link with Copy and Open.
struct PublicLinkRow: View {
    let url: String

    var body: some View {
        HStack {
            Text(url).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).lineLimit(1)
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
            }
            Button("Open") { URL(string: url).map { _ = NSWorkspace.shared.open($0) } }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
    }
}
