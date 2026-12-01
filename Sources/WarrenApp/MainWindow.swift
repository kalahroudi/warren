// SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var runtimes: RuntimesModel
    @ObservedObject var setupRun: SetupRunModel
    @ObservedObject var siteRun: SiteRunModel
    @ObservedObject var share: ShareModel
    @ObservedObject var agents: AgentsModel
    let addSite: () -> Void
    let openScratchpad: (String?) -> Void

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $model.section) { section in
                HStack {
                    Label(section.rawValue, systemImage: section.symbol)
                    if model.snapshot.previewSections.contains(section.rawValue) {
                        Spacer()
                        Text("Preview").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 240)
            .safeAreaInset(edge: .bottom) {
                Text(model.snapshot.isLive ? "Sites and network are live" : "Preview · demo data")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 960, minHeight: 620)
        .toolbar {
            if model.snapshot.isLive {
                ToolbarItem {
                    Button { openScratchpad(nil) } label: { Label("Scratchpad", systemImage: "curlybraces") }
                        .help("Run PHP, TypeScript or JavaScript snippets")
                }
            }
        }
        .sheet(item: $setupRun.pendingValues) { pending in
            ValuesSheet(pending: pending) { values in
                setupRun.resolve(pending, values: values)
            }
            .interactiveDismissDisabled()
        }
        .sheet(item: $siteRun.pendingApproval) { approval in
            ApprovalSheet(approval: approval) { approved, trust in
                siteRun.resolve(approval, approved: approved, trust: trust)
            }
            .interactiveDismissDisabled()
        }
        .sheet(item: $share.sheet) { target in
            ShareSheet(target: target, share: share) { share.sheet = nil }
        }
        .sheet(item: $setupRun.pendingApproval) { approval in
            ApprovalSheet(approval: approval) { approved, trust in
                setupRun.resolve(approval, approved: approved, trust: trust)
            }
            .interactiveDismissDisabled()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .sites: SitesView(
                model: model, runtimes: runtimes, setupRun: setupRun, siteRun: siteRun, share: share, addSite: addSite,
                openScratchpad: { openScratchpad($0) }
            )
        case .services: ServicesView(model: model)
        case .runtimes: RuntimesView(model: model, runtimes: runtimes)
        case .agents: AgentsView(model: model, agents: agents)
        case .storage: StorageView(model: model)
        }
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String
    var preview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 22, weight: .semibold))
                if preview {
                    Chip(text: "Preview · demo data", tint: .orange)
                }
            }
            Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}
