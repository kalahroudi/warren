// SPDX-License-Identifier: Apache-2.0

import AppKit

/// Warren runs once. A second launch (a double-click, `open`, a dev build next to an installed one) hands over to the
/// copy that is already running and exits before it creates any state, so two copies never fight over the menu bar,
/// the proxy or the sites.
enum SingleInstance {
    /// Posted to the running copy so it shows its main window, or the window named in `WARREN_OPEN`.
    static let showNotification = Notification.Name("dev.warren.app.show")

    /// Returns when this is the only copy. Otherwise activates the other one and exits. Waits up to three seconds
    /// first, because an update relaunch starts the new copy while the old one is still quitting.
    @MainActor
    static func ensure(bundleID: String? = Bundle.main.bundleIdentifier) {
        guard let bundleID else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func others() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
        }
        let deadline = Date().addingTimeInterval(3)
        while !others().isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        guard let running = others().first else { return }
        running.activate()
        DistributedNotificationCenter.default().postNotificationName(
            showNotification, object: ProcessInfo.processInfo.environment["WARREN_OPEN"] ?? "main",
            userInfo: nil, deliverImmediately: true
        )
        exit(0)
    }
}
