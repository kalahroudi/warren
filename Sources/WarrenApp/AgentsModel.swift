// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore

/// The Agents page and the approval panel. The approvals folder is watched with a file-system event source, so
/// nothing polls while no agent is waiting; the page reloads clients and activity when it is shown.
@MainActor
final class AgentsModel: ObservableObject {
    @Published private(set) var clients: [AgentClientStatus] = []
    @Published private(set) var policies = AgentPolicies()
    @Published private(set) var activity: [AgentActivityEntry] = []
    @Published private(set) var pending: [AgentApprovalRequest] = []
    @Published private(set) var command: AgentCommand
    @Published private(set) var commandInstalled = false
    @Published private(set) var busy: AgentClientKind?
    @Published var message: String?

    let enabled: Bool
    private let paths: WarrenPaths
    private let approvals: AgentApprovals
    private var watcher: DispatchSourceFileSystemObject?
    /// Called when a request arrives, so the app can show the approval panel.
    var onPending: (() -> Void)?

    /// With `enabled` false (demo mode) the model never touches the disk.
    init(paths: WarrenPaths, enabled: Bool) {
        self.paths = paths
        self.enabled = enabled
        approvals = AgentApprovals(paths: paths)
        command = AgentCommand(paths: paths)
    }

    /// At launch: points `~/Warren/bin/warren` at the CLI inside this app, and starts watching for approvals.
    func start() {
        guard enabled else { return }
        if let binary = Self.bundledCLI() {
            do {
                try AgentCommand.installLink(to: binary, paths: paths)
            } catch {
                message = "Could not link the warren command: \(error.localizedDescription)"
            }
        }
        commandInstalled = AgentCommand.isInstalled(paths)
        watchApprovals()
        reloadPending()
    }

    /// The `warren` CLI shipped with the app: `Contents/Helpers/warren` in a bundle, or next to the executable in a
    /// SwiftPM build folder.
    static func bundledCLI() -> URL? {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/warren"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("warren"),
        ].compactMap(\.self)
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func reload() {
        guard enabled else { return }
        policies = AgentPolicies.load(paths)
        activity = AgentActivityLog(paths: paths).recent(20)
        commandInstalled = AgentCommand.isInstalled(paths)
        let clients = AgentClients(paths: paths)
        Task.detached(priority: .userInitiated) {
            let statuses = clients.statuses()
            await MainActor.run { self.clients = statuses }
        }
    }

    // MARK: Approvals

    private func watchApprovals() {
        let directory = approvals.directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reloadPending() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    func reloadPending() {
        let before = Set(pending.map(\.id))
        pending = approvals.pending()
        if pending.contains(where: { !before.contains($0.id) }) {
            onPending?()
            activity = AgentActivityLog(paths: paths).recent(20)
        }
    }

    /// `always` also switches the tool's group to Auto, when the group allows it.
    func answer(_ request: AgentApprovalRequest, approved: Bool, trust: Bool = false, always: Bool = false) {
        do {
            try approvals.answer(request.id, with: AgentApprovalDecision(approved: approved, trust: trust))
            if approved, always, let group = request.group {
                setPolicy(.auto, for: group)
            }
        } catch {
            message = "Could not answer: \(error.localizedDescription)"
        }
        pending.removeAll { $0.id == request.id }
    }

    // MARK: Policies and clients

    func setPolicy(_ policy: AgentPolicy, for group: AgentToolGroup) {
        var updated = AgentPolicies.load(paths)
        updated.set(policy, for: group)
        do {
            try updated.save(paths)
            policies = updated
        } catch {
            message = "Could not save: \(error.localizedDescription)"
        }
    }

    func setUp(_ kind: AgentClientKind, remove: Bool = false) {
        busy = kind
        message = nil
        let clients = AgentClients(paths: paths)
        Task.detached(priority: .userInitiated) {
            var problem: String?
            do {
                if remove {
                    try clients.remove(kind)
                } else {
                    try clients.setUp(kind)
                }
            } catch {
                problem = error.localizedDescription
            }
            let statuses = clients.statuses()
            await MainActor.run {
                self.busy = nil
                self.clients = statuses
                self.message = problem ?? (remove ? "Removed Warren from \(kind.name)."
                    : "\(kind.name) is set up. Restart it, or start a new session, to load Warren.")
            }
        }
    }
}
