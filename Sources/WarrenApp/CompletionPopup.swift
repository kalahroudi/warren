// SPDX-License-Identifier: Apache-2.0

import AppKit
import WarrenCore

/// The list of suggestions under the cursor: a borderless panel with a table, never key, so typing stays in the
/// editor. The editor moves the selection and accepts with its own keys. See spec 049.
@MainActor
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel: NSPanel
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private(set) var items: [ScratchCompletionItem] = []
    private var theme: EditorTheme = .daylight
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    var onPick: ((ScratchCompletionItem) -> Void)?
    static let visibleRows = 9
    static let width: CGFloat = 460

    override init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        super.init()
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.width = Self.width
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.selectionHighlightStyle = .regular
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Suggestions")

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let container = NSVisualEffectView()
        container.material = .menu
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 7
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.5
        container.layer?.borderColor = NSColor.separatorColor.cgColor
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
        panel.contentView = container
    }

    var isVisible: Bool {
        panel.isVisible
    }

    var selected: ScratchCompletionItem? {
        let row = table.selectedRow
        return items.indices.contains(row) ? items[row] : nil
    }

    /// Shows the items below `caret` (a screen rectangle for the start of the word), above it when there is no room.
    func show(_ items: [ScratchCompletionItem], below caret: NSRect, in window: NSWindow?, theme: EditorTheme,
              font: NSFont)
    {
        self.items = items
        self.theme = theme
        self.font = font
        table.rowHeight = ceil(font.ascender - font.descender + font.leading) + 6
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.scrollRowToVisible(0)
        let rows = min(items.count, Self.visibleRows)
        let height = CGFloat(rows) * table.rowHeight + 6
        var origin = NSPoint(x: caret.minX - 28, y: caret.minY - height - 2)
        if let screen = window?.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if origin.y < visible.minY {
                origin.y = caret.maxY + 2
            }
            origin.x = min(max(origin.x, visible.minX), visible.maxX - Self.width)
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Self.width, height: height)), display: true)
        if let window, panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        items = []
    }

    func move(by offset: Int) {
        guard !items.isEmpty else { return }
        let row = min(max(table.selectedRow + offset, 0), items.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        guard let item = selected else { return }
        onPick?(item)
    }

    // MARK: Table

    func numberOfRows(in _: NSTableView) -> Int {
        items.count
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = CompletionRow()
        cell.configure(item, theme: theme, font: font)
        return cell
    }
}

/// One suggestion: a kind badge, the name, and its detail in grey.
private final class CompletionRow: NSView {
    private let badge = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        for field in [badge, label, detail] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            addSubview(field)
        }
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.alignment = .right
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    func configure(_ item: ScratchCompletionItem, theme: EditorTheme, font: NSFont) {
        let tint = Self.tint(item.kind, theme: theme)
        badge.stringValue = item.kind.badge
        badge.font = .monospacedSystemFont(ofSize: max(9, font.pointSize - 3), weight: .semibold)
        badge.textColor = tint
        badge.layer?.backgroundColor = tint.withAlphaComponent(0.14).cgColor
        label.stringValue = item.label
        label.font = font
        label.textColor = .labelColor
        detail.stringValue = item.detail.map { $0.replacingOccurrences(of: "\n", with: " ") } ?? ""
        detail.font = .systemFont(ofSize: max(9, font.pointSize - 2))
        detail.textColor = .secondaryLabelColor
        toolTip = item.documentation
        setAccessibilityLabel([item.label, item.detail].compactMap(\.self).joined(separator: ", "))
    }

    private static func tint(_ kind: ScratchCompletionKind, theme: EditorTheme) -> NSColor {
        let token: SyntaxToken.Kind = switch kind {
        case .method, .function, .constructor: .function
        case .property, .variable: .variable
        case .class, .interface, .enum, .module: .type
        case .keyword: .keyword
        case .constant: .number
        case .snippet, .other: .comment
        }
        return theme.colors[token] ?? theme.text
    }
}
