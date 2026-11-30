// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Consent for running snippets inside a site, through the same approval and trust record as setup commands (012).
public struct ScratchConsent: Sendable {
    public let paths: WarrenPaths

    public init(paths: WarrenPaths) {
        self.paths = paths
    }

    /// True when the run needs no question: a standalone run, or a site that trusts this kind of run.
    public func isTrusted(_ setup: ScratchSetup) -> Bool {
        guard let id = setup.context.siteID else { return true }
        let trusted = (try? SiteRegistry(paths: paths).trustedCommands(id: id)) ?? []
        return trusted.contains(setup.approvalCommand)
    }

    /// Asks unless trusted. Returns whether the run may go ahead; "Trust" on the sheet is remembered for the site.
    public func confirm(_ setup: ScratchSetup, approve: PlanRunner.Approval) async -> Bool {
        guard !isTrusted(setup), let id = setup.context.siteID else { return true }
        let step = setup.approvalStep
        let decision = await approve([step])
        guard decision.approved.contains(step.id) else { return false }
        if decision.trust {
            let registry = SiteRegistry(paths: paths)
            let trusted = (try? registry.trustedCommands(id: id)) ?? []
            try? registry.setTrustedCommands(id: id, trusted + [setup.approvalCommand])
        }
        return true
    }
}
