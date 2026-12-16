// SPDX-License-Identifier: Apache-2.0

import AppKit
import SwiftUI
import WarrenCore

/// Installing, starting, stopping and removing services from the Services page. Slow work runs off the main thread
/// and reports progress in one line; the page's state itself comes from the app's regular refresh.
@MainActor
final class ServicesModel: ObservableObject {
    struct Busy: Equatable {
        let id: String
        var progress: String
    }

    struct Removal: Identifiable {
        let id: String
        let name: String
        let folder: String
        let bytes: Int64
    }

    @Published private(set) var busy: Busy?
    @Published var message: String?
    @Published var removal: Removal?

    private let paths = WarrenPaths.fromEnvironment()
    private var manager: ServiceManager {
        ServiceManager(paths: paths)
    }

    /// Versions offered that are not installed yet.
    func offered(installed: [Service]) -> [ServiceRelease] {
        let ids = Set(installed.map(\.id))
        return ServiceCatalog.releases.filter { !ids.contains($0.instanceID) && $0.kind != .spam }
    }

    func install(_ release: ServiceRelease, then refresh: @escaping () -> Void) {
        run(release.instanceID, "Installing \(release.label)", refresh: refresh) { manager, progress in
            try await manager.install(release.kind, line: release.line, onProgress: progress)
            try await manager.start(release.instanceID, onProgress: progress)
        }
    }

    func setRunning(_ id: String, _ running: Bool, then refresh: @escaping () -> Void) {
        run(id, running ? "Starting" : "Stopping", refresh: refresh) { manager, progress in
            if running {
                try await manager.start(id, onProgress: progress)
            } else {
                try await manager.stop(id)
            }
        }
    }

    func askToRemove(_ service: Service) {
        let manager = manager
        removal = Removal(
            id: service.id, name: service.name, folder: paths.serviceHome(service.id).path,
            bytes: manager.dataSize(service.id)
        )
    }

    func remove(_ id: String, deleteData: Bool, then refresh: @escaping () -> Void) {
        removal = nil
        run(id, "Removing", refresh: refresh) { manager, _ in
            try await manager.remove(id, deleteData: deleteData)
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func showLog(_ id: String) {
        guard let url = try? manager.logs(of: id) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            message = "There is no log yet. It appears after the first start."
        }
    }

    private func run(
        _ id: String, _ label: String, refresh: @escaping () -> Void,
        work: @escaping @Sendable (ServiceManager, @escaping @Sendable (String) -> Void) async throws -> Void
    ) {
        guard busy == nil else { return }
        message = nil
        busy = Busy(id: id, progress: label)
        let manager = manager
        Task {
            do {
                try await work(manager) { line in
                    Task { @MainActor [weak self] in self?.busy?.progress = line }
                }
            } catch {
                message = error.localizedDescription
            }
            busy = nil
            refresh()
        }
    }
}

struct ServicesView: View {
    @ObservedObject var model: AppModel
    @StateObject private var services = ServicesModel()
    @StateObject private var mail = MailModel()
    @State private var deleteData = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                PageHeader(title: "Services",
                           subtitle: "Databases, Redis, mail, S3 storage and search, one click away. Nothing runs until you start it.",
                           preview: model.snapshot.previewSections.contains("Services"))
                Spacer()
                if model.snapshot.isLive {
                    addMenu
                }
            }
            if let busy = services.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy.progress).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let message = services.message {
                Text(message).font(.system(size: 12.5)).foregroundStyle(.red).textSelection(.enabled)
            }
            if model.snapshot.services.isEmpty {
                empty
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                    ForEach(model.snapshot.services) { card($0) }
                }
                if model.snapshot.isLive {
                    MailPanel(model: mail)
                }
            }
            Spacer()
        }
        .padding(24)
        .task(id: model.snapshot.services.map { "\($0.id) \($0.runState.label)" }) { mail.reload() }
        .sheet(item: $services.removal) { removal in removeSheet(removal) }
    }

    private var empty: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("No services yet").font(.system(size: 14, weight: .semibold))
                Text(
                    "Add one from the menu above, or run a site's setup: a project that wants a database, Redis, "
                        + "mail, S3 storage or search gets it installed and started for it."
                )
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        }
    }

    private var addMenu: some View {
        Menu("Add a service") {
            ForEach(services.offered(installed: model.snapshot.services), id: \.instanceID) { release in
                Button("\(release.label) · about \(release.downloadMB) MB") {
                    services.install(release) { model.refresh() }
                }
            }
        }
        .fixedSize()
        .disabled(services.busy != nil)
    }

    private func card(_ service: Service) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.name).font(.system(size: 14.5, weight: .semibold))
                        Text(service.version.isEmpty ? service.kind : "\(service.kind) · \(service.version)")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.snapshot.isLive {
                        ServiceToggle(isOn: service.runState == .running || service.runState == .starting) {
                            services.setRunning(service.id, $0) { model.refresh() }
                        }
                        .disabled(services.busy != nil)
                    } else {
                        ServiceToggle(isOn: service.running) { model.setService(service.id, running: $0) }
                    }
                }
                HStack {
                    StatusDot(running: service.runState == .running, warning: service.runState == .crashed)
                    Text(service.runState.label)
                    Spacer()
                    Text(verbatim: "127.0.0.1:" + String(service.port))
                }
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                if service.runState == .running, service.memoryMB > 0 {
                    Text("\(service.memoryMB) MB in memory").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                if !service.databases.isEmpty {
                    Text((service.kind == "Object storage" ? "Buckets: " : "Databases: ") + service.databases
                        .sorted { $0.key < $1.key }.map(\.value)
                        .joined(separator: ", "))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                if model.snapshot.isLive {
                    actions(service)
                }
            }
        }
    }

    private func actions(_ service: Service) -> some View {
        HStack(spacing: 8) {
            if let web = service.webURL, let url = URL(string: web) {
                Button("Open") { NSWorkspace.shared.open(url) }
                    .disabled(service.runState != .running)
            }
            if let url = service.url {
                Button("Copy URL") { services.copy(url) }
                    .help(url)
            }
            if let secret = service.secret {
                Button("Copy key") { services.copy(secret) }
                    .help("The key sites and the web console sign in with")
            }
            Menu("More") {
                Button("Show log") { services.showLog(service.id) }
                Divider()
                Button("Remove…") { services.askToRemove(service) }
            }
            .fixedSize()
        }
        .controlSize(.small)
        .disabled(services.busy != nil)
    }

    private func removeSheet(_ removal: ServicesModel.Removal) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remove \(removal.name)?").font(.system(size: 16, weight: .semibold))
            Text("Warren stops it and removes the program. Sites that use it will not reach it until you add it again.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            Toggle(isOn: $deleteData) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        "Also delete its data (\(ByteCountFormatter.string(fromByteCount: removal.bytes, countStyle: .file)))"
                    )
                    Text(removal.folder).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            if deleteData {
                Text("Every database in it is deleted. This cannot be undone.")
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { services.removal = nil }
                    .keyboardShortcut(.cancelAction)
                Button(deleteData ? "Remove and delete data" : "Remove") {
                    services.remove(removal.id, deleteData: deleteData) { model.refresh() }
                    deleteData = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
