// SPDX-License-Identifier: Apache-2.0

import AppKit

/// Warren runs once. A second launch (a double-click, `open`, a dev build next to an installed one, or the bare
/// executable from a SwiftPM build folder) hands over to the copy that is already running and exits before it creates
/// any state, so two copies never fight over the menu bar, the proxy or the sites.
enum SingleInstance {
    /// Posted to the running copy so it shows its main window, or the window named in `WARREN_OPEN`.
    static let showNotification = Notification.Name("dev.warren.app.show")

    static let bundleID = "dev.warren.app"

    /// Held for the life of the process. Every copy takes it, bundled or not, so an executable without a bundle
    /// identifier is caught too.
    private nonisolated(unsafe) static var lock: Int32 = -1

    /// The lock file: one per user, outside any `WARREN_HOME`, so copies with different state folders still see
    /// each other.
    static var lockURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Warren/instance.lock")
    }

    /// Returns when this is the only copy. Otherwise activates the other one and exits. Waits up to three seconds
    /// first, because an update relaunch starts the new copy while the old one is still quitting.
    @MainActor
    static func ensure() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let id = Bundle.main.bundleIdentifier ?? bundleID
        func others() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
        }
        let deadline = Date().addingTimeInterval(3)
        var locked = takeLock()
        while !locked || !others().isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            locked = locked || takeLock()
        }
        guard !locked || !others().isEmpty else { return }
        others().first?.activate()
        DistributedNotificationCenter.default().postNotificationName(
            showNotification, object: ProcessInfo.processInfo.environment["WARREN_OPEN"] ?? "main",
            userInfo: nil, deliverImmediately: true
        )
        exit(0)
    }

    /// An exclusive `flock` on the lock file. The system releases it when the process ends, however it ends.
    private static func takeLock() -> Bool {
        if lock >= 0 {
            return true
        }
        let url = lockURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return true }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return false
        }
        lock = descriptor
        return true
    }
}
