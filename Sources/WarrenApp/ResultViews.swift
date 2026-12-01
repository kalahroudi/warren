// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import WarrenCore
import WebKit

/// The ways a run's result can be looked at, beside the printed output. See spec 051.
enum ResultTab: String, CaseIterable, Identifiable {
    case output, table, tree, queries, logs, preview

    var id: String {
        rawValue
    }

    func title(_ result: ScratchResult?) -> String {
        switch self {
        case .output: "Output"
        case .table: "Table"
        case .tree: "Tree"
        case .queries: "Queries (\(result?.queries.count ?? 0))"
        case .logs: "Logs (\(result?.logs.count ?? 0))"
        case .preview: "Preview"
        }
    }

    /// The tabs a result has something for.
    static func available(_ result: ScratchResult?) -> [ResultTab] {
        guard let result else { return [.output] }
        var tabs: [ResultTab] = [.output]
        if result.structured?.table != nil {
            tabs.append(.table)
        }
        if let structured = result.structured, !structured.isLeaf {
            tabs.append(.tree)
        }
        if !result.queries.isEmpty {
            tabs.append(.queries)
        }
        if !result.logs.isEmpty {
            tabs.append(.logs)
        }
        if result.html != nil {
            tabs.append(.preview)
        }
        return tabs
    }
}

/// A list of records as a table: one column per key.
struct ValueTable: View {
    let table: (columns: [String], rows: [[String]])

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(table.columns, id: \.self) { column in
                        cell(column, header: true)
                    }
                }
                Divider()
                ForEach(table.rows.indices, id: \.self) { index in
                    GridRow {
                        ForEach(table.rows[index].indices, id: \.self) { column in
                            cell(table.rows[index][column], header: false)
                        }
                    }
                    .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                }
            }
            .padding(10)
        }
    }

    private func cell(_ text: String, header: Bool) -> some View {
        Text(text.replacingOccurrences(of: "\n", with: " "))
            .font(.system(size: 12, weight: header ? .semibold : .regular, design: .monospaced))
            .lineLimit(1)
            .frame(maxWidth: 320, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .textSelection(.enabled)
    }
}

/// The value as an outline: lists, maps and objects open to their entries.
struct ValueTree: View {
    let node: ScratchValueNode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ValueTreeRow(key: nil, node: node, expanded: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ValueTreeRow: View {
    let key: String?
    let node: ScratchValueNode
    @State var expanded: Bool

    init(key: String?, node: ScratchValueNode, expanded: Bool = false) {
        self.key = key
        self.node = node
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        if let entries = node.entries {
            DisclosureGroup(isExpanded: $expanded) {
                ForEach(entries.indices, id: \.self) { index in
                    ValueTreeRow(key: entries[index].key, node: entries[index].value)
                }
                if let count = node.count, count > entries.count {
                    Text("… \(count - entries.count) more").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            } label: {
                line(node.summary, secondary: true)
            }
        } else {
            line(node.summary, secondary: node.kind == "null")
                .padding(.leading, 18)
        }
    }

    private func line(_ value: String, secondary: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let key {
                Text(key).foregroundStyle(Color.warrenAccent)
            }
            Text(value).foregroundStyle(secondary ? .secondary : .primary)
                .lineLimit(node.kind == "string" ? 6 : 1)
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }
}

/// The queries the snippet made, with their bindings and time.
struct QueryList: View {
    let queries: [ScratchQuery]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                Text(String(format: "%d queries · %.2f ms", queries.count, queries.reduce(0) { $0 + $1.timeMs }))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                ForEach(queries.indices, id: \.self) { index in
                    let query = queries[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(query.sql)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Text(String(format: "%.2f ms", query.timeMs))
                            if let connection = query.connection {
                                Text(connection)
                            }
                            if !query.bindings.isEmpty {
                                Text("bindings: " + query.bindings.joined(separator: ", "))
                                    .lineLimit(2)
                            }
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Divider()
                }
            }
            .padding(12)
        }
    }
}

/// What the snippet logged.
struct LogList: View {
    let logs: [ScratchLog]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(logs.indices, id: \.self) { index in
                    let log = logs[index]
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(log.level.uppercased())
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Self.tint(log.level))
                            .frame(width: 70, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(log.message).font(.system(size: 12, design: .monospaced))
                            if let context = log.context {
                                Text(context).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            }
                        }
                        .textSelection(.enabled)
                    }
                }
            }
            .padding(12)
        }
    }

    private static func tint(_ level: String) -> Color {
        switch level.lowercased() {
        case "emergency", "alert", "critical", "error": .red
        case "warning": .orange
        case "notice", "info": Color.warrenAccent
        default: .secondary
        }
    }
}

/// Renders a mail, a view or a page the snippet returned. Scripts and links do not run.
struct HTMLPreview: NSViewRepresentable {
    let html: String

    func makeNSView(context _: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = Blocker.shared
        view.setAccessibilityLabel("Preview")
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context _: Context) {
        view.loadHTMLString(html, baseURL: nil)
    }

    /// Lets the page itself load and stops clicks from navigating the preview away.
    final class Blocker: NSObject, WKNavigationDelegate {
        static let shared = Blocker()

        func webView(
            _: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }
    }
}
