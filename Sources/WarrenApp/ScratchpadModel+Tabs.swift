// SPDX-License-Identifier: Apache-2.0

import Foundation
import WarrenCore

/// Editor tabs per context, and the values shown at the end of lines (spec 051).
extension ScratchpadModel {
    // MARK: Tabs

    func newTab() {
        saveNow()
        var updated = tabs
        _ = updated.add()
        try? store.setTabs(updated, context: context)
        loadCode(fallback: language)
    }

    func selectTab(_ id: String) {
        guard id != tabs.selected, tabs.tabs.contains(where: { $0.id == id }) else { return }
        saveNow()
        var updated = tabs
        updated.selected = id
        try? store.setTabs(updated, context: context)
        loadCode(fallback: language)
        refreshSetup()
    }

    func closeTab(_ id: String) {
        guard tabs.tabs.count > 1 else { return }
        if id == tabs.selected {
            saveNow()
        }
        var updated = tabs
        updated.close(id)
        store.removeTab(id, context: context)
        try? store.setTabs(updated, context: context)
        loadCode(fallback: language)
        refreshSetup()
    }

    /// Each top-level line's value from the last run, while the code is as it ran.
    var lineValues: [ScratchLineValue] {
        guard settings.showLineValues, let ranCode, ranCode == code else { return [] }
        return result?.lines ?? []
    }
}
