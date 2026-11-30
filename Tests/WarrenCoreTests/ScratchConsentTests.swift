// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct ScratchConsentTests {
    @Test func standaloneNeverAsksAndASiteAsksUntilTrusted() async throws {
        let root = try temporaryDirectory("scratch-consent")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = WarrenPaths(root: root.appendingPathComponent("warren"))
        let folder = root.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let site = try SiteRegistry(paths: paths).add(path: folder.path)
        let consent = ScratchConsent(paths: paths)
        func setup(_ context: ScratchContext) -> ScratchSetup {
            ScratchSetup(
                language: .php, context: context, runtime: .php, version: "8.5.1",
                executable: URL(fileURLWithPath: "/r/php"), folder: folder, environment: [:], boot: .autoload,
                runner: nil, notes: [], siteName: site.name
            )
        }
        let asked = Counter()
        #expect(await consent.confirm(setup(.standalone)) { _ in asked.add(); return .none })
        #expect(asked.value == 0)

        #expect(await !consent.confirm(setup(.site(site.id))) { _ in asked.add(); return .none })
        #expect(await consent.confirm(setup(.site(site.id))) { steps in
            asked.add()
            return PlanApproval(approved: Set(steps.map(\.id)), trust: true)
        })
        #expect(asked.value == 2)
        #expect(consent.isTrusted(setup(.site(site.id))))
        #expect(await consent.confirm(setup(.site(site.id))) { _ in asked.add(); return .none })
        #expect(asked.value == 2)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.withLock { count }
    }

    func add() {
        lock.withLock { count += 1 }
    }
}
