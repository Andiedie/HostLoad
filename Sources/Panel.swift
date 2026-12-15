import AppKit

private final class PanelScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }
}

@MainActor
final class DashboardPanel: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let scroll = PanelScrollView()
    private let table = NSTableView()
    private(set) var expanded: String?
    var onHost: ((String) -> Void)?
    var resize: ((NSSize) -> Void)?
    private let width: CGFloat = 432
    private let header: CGFloat = 78
    private let empty = NSTextField(labelWithString: "尚未选择主机，请在设置中添加。")
    private let onSettings: () -> Void
    private let onRefresh: () -> Void
    private let orderButton = NSPopUpButton()
    // Keep this view preference independent of edits in an open settings window.
    private let store: UserDefaults
    private var order: HostOrder
    private var fixedRows: [HostRow] = []
    private var rows: [HostRow] = []
    private var settings = Settings()
    private var now = Date()

    init(onSettings: @escaping () -> Void, onRefresh: @escaping () -> Void, store: UserDefaults = .standard) {
        self.onSettings = onSettings
        self.onRefresh = onRefresh
        self.store = store
        order = HostOrder(rawValue: store.integer(forKey: Settings.panelOrderKey)) ?? .fixed
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = Surface(.windowBackgroundColor, radius: 12)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        func pin(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            v.frame = NSRect(x: x, y: root.bounds.height-y-h, width: w, height: h)
            v.autoresizingMask = [.minYMargin]
            root.addSubview(v)
        }
        let title = NSTextField(labelWithString: "主机概览")
        title.font = .systemFont(ofSize: 15.5, weight: .semibold)
        pin(title, 17, 13, 72, 23)
        orderButton.controlSize = .small
        orderButton.font = .systemFont(ofSize: 12)
        orderButton.configureHostOrder(order)
        orderButton.setAccessibilityLabel("概览排序")
        orderButton.target = self
        orderButton.action = #selector(changeOrder)
        pin(orderButton, 92, 12, 164, 25)
        pin(TapButton(.zero, title: "全部刷新", icon: "arrow.clockwise", help: "全部刷新 ⇧⌘R", blue: true, action: onRefresh), 260, 9, 90, 31)
        pin(TapButton(.zero, title: "设置", icon: "gearshape", help: "设置 ⌘,", action: onSettings), 354, 9, 65, 31)
        pin(Surface(.separatorColor), 0, 48, width, 1)
        for (i, text) in ["主机", "1 分钟", "5 分钟", "15 分钟", "内存压力"].enumerated() {
            let label = NSTextField(labelWithString: text)
            label.textColor = InstrumentStyle.secondary
            label.font = .systemFont(ofSize: 11.5, weight: .medium)
            label.alignment = i == 0 ? .left : .center
            pin(label, [16, 134, 195, 256, 319][i], 56, [106, 61, 61, 61, 77][i], 18)
        }
        let column = NSTableColumn(identifier: .init("host"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = HostCell.height
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("主机负载与内存压力")
        table.dataSource = self
        table.delegate = self
        table.autoresizingMask = [.width]
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = table
        empty.textColor = .secondaryLabelColor

        scroll.frame = NSRect(x: 0, y: 6, width: width, height: max(1, root.bounds.height-header-6))
        scroll.autoresizingMask = [.width, .height]
        root.addSubview(scroll)
        empty.alignment = .center
        pin(empty, 0, 95, width, 24)
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = scroll.contentSize.width
        guard width > 0, let column = table.tableColumns.first else { return }
        if table.frame.width != width { table.setFrameSize(NSSize(width: width, height: table.frame.height)) }
        if abs(column.width - width) > 0.5 { column.width = width }
    }

    @objc private func changeOrder() {
        order = orderButton.selectedHostOrder
        store.set(order.rawValue, forKey: Settings.panelOrderKey)
        update(rows: fixedRows, settings: settings, now: now)
    }

    func update(rows fixedRows: [HostRow], settings: Settings, now: Date) {
        self.fixedRows = fixedRows
        let rows = order.ordered(fixedRows, settings: settings, now: now)
        let sameHosts = self.rows.elementsEqual(rows, by: { $0.id == $1.id })
        self.rows = rows
        self.settings = settings
        self.now = now
        if !rows.contains(where: { $0.id == expanded }) { expanded = nil }
        sizeToFit()
        _ = view
        let help = order.help(window: settings.menuWindow)
        if orderButton.toolTip != help { orderButton.toolTip = help }
        empty.isHidden = !rows.isEmpty
        if !sameHosts { table.reloadData(); return }
        let range = table.rows(in: table.visibleRect)
        guard range.location != NSNotFound else { return }
        for i in range.location..<min(NSMaxRange(range), rows.count) {
            if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? HostCell {
                configure(cell, rows[i])
            }
        }
    }

    private func sizeToFit() {
        let full = header + 6 + CGFloat(max(1, rows.count)) * HostCell.height + (expanded == nil ? 0 : HostCell.detail)
        let limit = ((isViewLoaded ? view.window?.screen : nil) ?? NSScreen.main)?.visibleFrame.height ?? 800
        let size = NSSize(width: width, height: min(full, max(150, limit-70)))
        if preferredContentSize != size {
            preferredContentSize = size
            if isViewLoaded, view.window == nil { view.setFrameSize(size) }
            resize?(size)
        }
    }

    func toggle(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        let previous = expanded
        expanded = previous == id ? nil : id
        sizeToFit()
        let indices = IndexSet(rows.indices.filter { rows[$0].id == previous || $0 == i })
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: indices)
            table.reloadData(forRowIndexes: indices, columnIndexes: IndexSet(integer: 0))
            view.layoutSubtreeIfNeeded()
            table.scrollRowToVisible(i)
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        HostCell.height + (rows[row].id == expanded ? HostCell.detail : 0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("HostCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? HostCell ?? HostCell(frame: .zero)
        cell.identifier = id
        configure(cell, rows[row])
        return cell
    }

    private func configure(_ cell: HostCell, _ row: HostRow) {
        cell.configure(row: row, settings: settings, now: now, open: expanded == row.id)
        cell.disclosure.tapped = { [weak self] in self?.toggle(row.id) }
        cell.refresh.tapped = { [weak self] in self?.onHost?(row.id) }
    }
}

private final class HostCell: NSTableCellView {
    static let height: CGFloat = 52
    static let detail: CGFloat = 88
    private let device = NSImageView()
    private let sampleTime = NSTextField(labelWithString: "")
    private let memoryDetail = NSTextField(labelWithString: "")
    private static let sampleDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private let name = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let info = NSTextField(labelWithString: "")
    private let values = (0..<3).map { _ in NSTextField(labelWithString: "") }
    private let memory = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    let disclosure = RowButton(.zero, action: {})
    let refresh = TapButton(.zero, icon: "arrow.clockwise", action: {})
    private let arrow = NSImageView()
    private let perCore = NSTextField(labelWithString: "")
    private var open = false
    private var details: [NSTextField] { [info, sampleTime, memoryDetail, perCore, state] }

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 13.5, weight: .semibold)
        memory.font = .systemFont(ofSize: 11.5, weight: .medium)
        memory.alignment = .center
        for field in details {
            field.font = .systemFont(ofSize: 12)
            field.textColor = InstrumentStyle.secondary
        }
        for v in values {
            v.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            v.alignment = .center
        }
        for v in values + details + [name, memory] {
            v.lineBreakMode = .byTruncatingTail
            addSubview(v)
        }
        sampleTime.alignment = .right
        state.alignment = .right
        device.contentTintColor = .labelColor
        arrow.contentTintColor = .secondaryLabelColor
        disclosure.excluded = refresh
        for v in [device, arrow, disclosure, refresh] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        device.frame = NSRect(x: 17, y: 14, width: 19, height: 23)
        name.frame = NSRect(x: 41, y: 16, width: 77, height: 20)
        arrow.frame = NSRect(x: 119, y: 18, width: 11, height: 15)
        for (i, field) in values.enumerated() { field.frame = NSRect(x: 134 + 61*i, y: 16, width: 61, height: 20) }
        memory.frame = NSRect(x: 317, y: 17, width: 81, height: 19)
        disclosure.frame = NSRect(x: 6, y: 2, width: 420, height: bounds.height-4)
        refresh.frame = NSRect(x: 394, y: 11, width: 29, height: 30)
        info.frame = NSRect(x: 28, y: 58, width: 267, height: 18)
        sampleTime.frame = NSRect(x: 296, y: 58, width: 108, height: 18)
        perCore.frame = NSRect(x: 28, y: 80, width: 275, height: 18)
        state.frame = NSRect(x: 306, y: 80, width: 98, height: 18)
        memoryDetail.frame = NSRect(x: 28, y: 102, width: 376, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.separatorColor.setFill()
        NSRect(x: 17, y: 0, width: bounds.width-34, height: 0.5).fill()
        if open {
            NSColor.labelColor.withAlphaComponent(0.048).setFill()
            NSBezierPath(roundedRect: NSRect(x: 16, y: 48, width: 400, height: 81), xRadius: 9, yRadius: 9).fill()
        }
    }

    private static func formatRate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond == 0 { return "0 B/s" }
        if bytesPerSecond < 1024 { return bytesPerSecond < 1 ? "<1 B/s" : String(format: "%.0f B/s", bytesPerSecond) }
        if bytesPerSecond < 1_048_576 { return String(format: "%.1f KiB/s", bytesPerSecond / 1024) }
        return String(format: "%.1f MiB/s", bytesPerSecond / 1_048_576)
    }

    func configure(row: HostRow, settings: Settings, now: Date, open: Bool) {
        self.open = open
        needsDisplay = true
        for field in details { field.isHidden = !open }
        arrow.image = InstrumentStyle.icon(open ? "chevron.down" : "chevron.right", size: 10)
        let metrics = HostMetrics(row: row, now: now, interval: settings.interval)
        name.stringValue = row.title
        name.toolTip = row.title
        disclosure.toolTip = nil
        refresh.toolTip = row.error == nil ? "刷新" : "重试"
        refresh.setAccessibilityLabel((refresh.toolTip ?? "刷新") + " " + row.title)
        disclosure.setAccessibilityLabel((open ? "收起 " : "展开 ") + row.title + "，" + metrics.state)
        perCore.stringValue = "每核负载  —"
        name.textColor = metrics.muted ? .secondaryLabelColor : .labelColor
        state.stringValue = "●  " + metrics.state
        state.toolTip = metrics.sampleHelp
        state.textColor = metrics.muted ? InstrumentStyle.secondary : InstrumentStyle.levels[0]
        state.font = .systemFont(ofSize: 11, weight: .medium)
        let symbol = row.id == "local" ? "laptopcomputer" : (row.reading?.platform == "Darwin" ? "desktopcomputer" : "server.rack")
        if device.identifier?.rawValue != symbol {
            device.image = InstrumentStyle.icon(symbol, size: 15)
            device.identifier = .init(symbol)
        }
        var metadata = "尚无成功采样"
        sampleTime.stringValue = ""
        sampleTime.toolTip = nil
        if let reading = row.reading {
            metadata = "\(reading.platform == "Darwin" ? "macOS" : reading.platform)  ·  \(reading.cores) 核"
            sampleTime.stringValue = "采样 " + Self.sampleDate.string(from: reading.date)
            sampleTime.toolTip = DateFormatter.localizedString(from: reading.date, dateStyle: .medium, timeStyle: .medium)
        }
        let destination = row.id.hasPrefix("ssh:") ? String(row.id.dropFirst(4)) : "本机"
        info.stringValue = row.error ?? metadata + (destination == row.title ? "" : "  ·  " + destination)
        if let r = row.reading, r.cores > 0 {
            perCore.stringValue = "每核负载   " + r.loads.map { String(format: "%.2f", $0 / Double(r.cores)) }.joined(separator: "   /   ")
        }
        info.toolTip = row.error.map { metadata + " · " + $0 } ?? metadata
        for i in values.indices {
            let value = metrics.load(at: i, thresholds: settings.thresholds)
            values[i].stringValue = value.text + (i == settings.menuWindow ? (metrics.loadDirection(at: i).map { " " + $0.symbol } ?? "") : "")
            values[i].textColor = value.color
            let description = metrics.loadHelp(at: i, thresholds: settings.thresholds)
            values[i].toolTip = description
            values[i].setAccessibilityLabel(description)
        }
        let mac = row.reading?.platform == "Darwin"
        let pressure = metrics.memory
        memory.stringValue = metrics.muted ? "◌  " + metrics.state : pressure.token + "  " + pressure.verdict
        memory.textColor = pressure.color
        let explanation = metrics.memoryHelp
        memory.toolTip = explanation
        memory.setAccessibilityLabel(memory.stringValue + "。" + explanation)
        guard let reading = row.reading else {
            memoryDetail.stringValue = ""
            memoryDetail.toolTip = nil
            memoryDetail.setAccessibilityLabel(nil)
            return
        }
        let detail: String
        if mac {
            let compressed = reading.compressedBytes.map { String(format: "%.2f GiB", Double($0) / 1_073_741_824) } ?? "—"
            let rate = reading.swapOutBytesPerSecond.map(Self.formatRate) ?? "—"
            detail = "压缩 \(compressed)  ·  换出 \(rate)"
            let swap = reading.swapOutBytesPerSecond.map { $0 == 0 ? "这段时间没有新换出。" : "这段时间有内存页被写到磁盘。" } ?? "需要两次有换出计数的连续采样才能计算。"
            memoryDetail.toolTip = "压缩器占用 \(compressed) 物理内存，用来存放压缩后的内存页。换出 \(rate) 是两次连续采样间写到磁盘的平均速率。\(swap)"
        } else {
            let psi = reading.psi.map { String(format: "%.2f%%", $0) } ?? "—"
            detail = "可用 " + reading.capacityFigures + "  ·  PSI " + psi
            memoryDetail.toolTip = reading.capacityDescription + "。可用内存是 Linux 估计能供新应用使用、无需换出的容量，包含可回收的缓存。\n" + explanation
        }
        if metrics.muted { memoryDetail.toolTip = metrics.sampleHelp + "\n" + (mac ? (memoryDetail.toolTip ?? detail) : reading.capacityDescription) }
        memoryDetail.stringValue = detail
        memoryDetail.setAccessibilityLabel(memoryDetail.toolTip ?? detail)
    }
}