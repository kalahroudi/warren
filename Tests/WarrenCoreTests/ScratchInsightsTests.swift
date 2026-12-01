// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing
@testable import WarrenCore

struct LineValueRewriteTests {
    @Test func eachEarlierExpressionKeepsItsLine() {
        let php = SnippetSource.prepare("$a = 5;\necho $a;\n$b = [1, 2];\n\n$a * 2", language: .php, lineValues: true)
        #expect(php
            .code == "__warren_line(1, ($a = 5));\necho $a;\n__warren_line(3, ($b = [1, 2]));\n\nreturn ($a * 2);")
        #expect(php.capturesValue)
        #expect(php.original == "$a = 5;\necho $a;\n$b = [1, 2];\n\n$a * 2")

        let script = SnippetSource.prepare(
            "const a = 5;\nlet b = a * 2;\nb + 1;\nconsole.log(b)\nfunction f() {}\nb", language: .typescript,
            lineValues: true
        )
        #expect(script.code == """
        const a = 5;
        let b = a * 2;
        globalThis.__warrenLine(3, (b + 1));
        globalThis.__warrenLine(4, (console.log(b)))
        function f() {}
        globalThis.__warrenValue = await (b);
        """)
    }

    @Test func withoutLineValuesOnlyTheLastStatementChanges() {
        let prepared = SnippetSource.prepare("$a = 5;\n$a", language: .php)
        #expect(prepared.code == "$a = 5;\nreturn ($a);")
    }

    @Test func aMultiLineStatementIsNumberedFromItsFirstLine() {
        let prepared = SnippetSource.prepare("collect([1, 2])\n    ->map(fn ($n) => $n * 2);\n$x", language: .php,
                                             lineValues: true)
        #expect(prepared.code.hasPrefix("__warren_line(1, (collect([1, 2])\n    ->map(fn ($n) => $n * 2)));"))
    }
}

struct ValueNodeTests {
    private func leaf(_ text: String) -> ScratchValueNode {
        ScratchValueNode(kind: "string", text: text)
    }

    private func record(_ fields: [(String, String)]) -> ScratchValueNode {
        ScratchValueNode(kind: "map", count: fields.count,
                         entries: fields.map { ScratchValueEntry(key: $0.0, value: leaf($0.1)) })
    }

    @Test func recordsMakeATable() throws {
        let list = ScratchValueNode(kind: "list", label: "Illuminate\\Support\\Collection", count: 2, entries: [
            ScratchValueEntry(key: "0", value: record([("id", "1"), ("name", "Ada")])),
            ScratchValueEntry(key: "1", value: record([("id", "2"), ("email", "lin@example.com")])),
        ])
        let table = try #require(list.table)
        #expect(table.columns == ["id", "name", "email"])
        #expect(table.rows == [["1", "Ada", ""], ["2", "", "lin@example.com"]])
        #expect(list.summary == "Illuminate\\Support\\Collection (2)")
    }

    @Test func scalarsAndMixedListsAreNotTables() {
        #expect(leaf("x").table == nil)
        let mixed = ScratchValueNode(kind: "list", count: 2, entries: [
            ScratchValueEntry(key: "0", value: leaf("a")),
            ScratchValueEntry(key: "1", value: record([("id", "1")])),
        ])
        #expect(mixed.table == nil)
        #expect(ScratchValueNode(kind: "list", count: 30).summary == "array (30)")
    }

    @Test func aReportWithInsightsDecodes() throws {
        let json = #"""
        {"lines":[{"line":1,"value":"5"}],
         "structured":{"kind":"list","count":1,"entries":[{"key":"0","value":{"kind":"number","text":"1"}}]},
         "queries":[{"sql":"select 1","bindings":["'a'"],"timeMs":0.4,"connection":"sqlite"}],
         "logs":[{"level":"info","message":"hi","context":null}], "html":"<html></html>"}
        """#
        struct Insights: Decodable {
            let lines: [ScratchLineValue]
            let structured: ScratchValueNode
            let queries: [ScratchQuery]
            let logs: [ScratchLog]
            let html: String
        }
        let decoded = try JSONDecoder().decode(Insights.self, from: Data(json.utf8))
        #expect(decoded.lines == [ScratchLineValue(line: 1, value: "5")])
        #expect(decoded.structured.entries?.first?.value.text == "1")
        #expect(decoded.queries.first?.connection == "sqlite")
        #expect(decoded.logs.first?.context == nil)
    }
}

struct ScratchTabsTests {
    @Test func tabsAreAddedClosedAndKeptPerContext() throws {
        var tabs = ScratchTabs()
        #expect(tabs.tabs.map(\.name) == ["Snippet 1"])
        let second = tabs.add()
        #expect(second.name == "Snippet 2" && tabs.selected == second.id)
        let third = tabs.add()
        tabs.close(second.id)
        #expect(tabs.tabs.map(\.id) == [ScratchTab.first, third.id])
        tabs.close(third.id)
        #expect(tabs.selected == ScratchTab.first)
        tabs.close(ScratchTab.first)
        #expect(tabs.tabs.count == 1)
        #expect(ScratchTabs(tabs: tabs.tabs, selected: "gone").selected == ScratchTab.first)

        let root = try temporaryDirectory("scratch-tabs")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ScratchStore(paths: WarrenPaths(root: root))
        var saved = ScratchTabs()
        let other = saved.add()
        try store.setTabs(saved, context: .site("shop"))
        #expect(store.tabs(.site("shop")) == saved)
        #expect(store.tabs(.standalone) == ScratchTabs())
        try store.setLast("first", language: .php, context: .site("shop"))
        try store.setLast("second", language: .typescript, context: .site("shop"), tab: other.id)
        #expect(store.last(.site("shop"))?.code == "first")
        #expect(store.last(.site("shop"), tab: other.id)?.language == .typescript)
        // The first tab's file is the one from before tabs.
        #expect(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("config/scratchpad/last/site-shop.php").path
        ))
        store.removeTab(other.id, context: .site("shop"))
        #expect(store.last(.site("shop"), tab: other.id) == nil)
    }
}
