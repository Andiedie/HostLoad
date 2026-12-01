import AppKit

struct HostRow {
    var id: String
    var title: String
    var reading: Reading?
    var error: String?
    var previousLoads: [Double]? = nil
}

extension Reading {
    var capacityFigures: String {
        let gib: (UInt64) -> String = { String(format: "%.1f", Double($0) / 1_073_741_824) }
        return "\(availableBytes.map(gib) ?? "—") / \(totalBytes.map(gib) ?? "—") GiB"
    }

    var capacityDescription: String { "可用 / 总内存  " + capacityFigures }

    var compressorDescription: String {
        "压缩器占用  " + (compressedBytes.map { String(format: "%.2f GiB", Double($0) / 1_073_741_824) } ?? "—")
    }
}

struct HostMetrics {
    // PSI some avg60 is the percentage of time at least one task stalled on memory.
    static let psiWarning = 10.0
    private static let tints = InstrumentStyle.levels
    let row: HostRow
    let state: String
    let muted: Bool

    init(row: HostRow, now: Date, interval: Int) {
        self.row = row
        if row.error != nil { state = "离线" }
        else if let reading = row.reading {
            state = now.timeIntervalSince(reading.date) > Double(max(1, interval)) * 1.5 ? "采样已过期" : "在线"
        } else { state = "等待采样" }
        muted = state != "在线"
    }

    private func loadLevel(at index: Int, thresholds: [Double]) -> Int? {
        guard !muted, let r = row.reading, r.cores > 0, r.loads.indices.contains(index),
              r.loads[index].isFinite, r.loads[index] >= 0 else { return nil }
        let ratio = r.loads[index] / Double(r.cores)
        return min(3, thresholds.prefix(while: { ratio >= $0 }).count)
    }

    func load(at index: Int, thresholds: [Double]) -> (text: String, color: NSColor, level: String) {
        guard let reading = row.reading, reading.loads.indices.contains(index) else {
            return ("—", .secondaryLabelColor, "无数据")
        }
        let load = reading.loads[index]
        guard load.isFinite, load >= 0 else { return ("—", .secondaryLabelColor, "无数据") }
        let text = String(format: load < 10_000 ? "%.2f" : "%.1e", load)
        guard let level = loadLevel(at: index, thresholds: thresholds) else { return (text, .secondaryLabelColor, muted ? "上次采样" : "核心数未知") }
        return (text, Self.tints[level], ["正常", "偏高", "高", "很高"][level])
    }

    func loadDirection(at index: Int) -> (symbol: String, name: String)? {
        guard !muted, let current = row.reading?.loads, let previous = row.previousLoads,
              current.indices.contains(index), previous.indices.contains(index) else { return nil }
        let before = previous[index], after = current[index]
        guard before.isFinite, after.isFinite, before >= 0, after >= 0 else { return nil }
        let difference = after - before
        let deadband = max(0.10, before * 0.05)
        if abs(difference) <= deadband { return ("→", "平稳") }
        return difference > 0 ? ("↑", "上升") : ("↓", "下降")
    }

    private enum Pressure: Int { case normal, warning, critical }

    private var measuredPressure: Pressure? {
        guard let r = row.reading else { return nil }
        if r.platform == "Darwin" {
            switch r.pressure {
            case 1: return .normal
            case 2: return .warning
            case 4: return .critical
            default: return nil
            }
        }
        guard let psi = r.psi, (0...100).contains(psi) else { return nil }
        return psi >= Self.psiWarning ? .warning : .normal
    }

    func menuPriority(_ settings: Settings) -> Int {
        guard !muted else { return 0 }
        let pressure = measuredPressure?.rawValue ?? 0
        guard settings.menuOrder == .pressureFirst else { return pressure }
        let load = loadLevel(at: settings.menuWindow, thresholds: settings.thresholds) ?? 0
        return max(pressure, load - 1)
    }

    var memory: (text: String, token: String, color: NSColor, verdict: String) {
        guard let reading = row.reading else { return ("内存压力未知", "◌", .secondaryLabelColor, "内存未知") }
        let value: (String, String, NSColor, String)
        if reading.platform == "Darwin" {
            switch measuredPressure {
            case .normal: value = ("内存压力正常", "●", Self.tints[0], "内存正常")
            case .warning: value = ("内存压力警告", "▲", Self.tints[2], "内存吃紧")
            case .critical: value = ("内存压力严重", "◆", Self.tints[3], "内存严重不足")
            default: value = ("内存压力未知", "◌", .secondaryLabelColor, "内存未知")
            }
        } else if let pressure = measuredPressure, let psi = reading.psi {
            let number = String(format: "%.2f%%", psi)
            let elevated = pressure == .warning
            value = ("内存 PSI (60 秒) \(number)", elevated ? "▲" : "●", Self.tints[elevated ? 2 : 0], elevated ? "内存吃紧" : "内存正常")
        } else { value = ("内存 PSI 不可用", "◌", .secondaryLabelColor, "内存未知") }
        return muted ? ("上次采样 · " + value.0, "◌", .secondaryLabelColor, "内存未知") : value
    }

    var sampleHelp: String {
        if let error = row.error { return "采样失败（\(error)）。已有读数来自上次成功采样，当前状态未知。" }
        if row.reading == nil { return "正在等待这台主机的首次有效读数。" }
        if muted { return "上次成功采样已过期，当前状态未知。" }
        return "最近一次采样成功，读数仍在有效期内。"
    }

    var memoryHelp: String {
        guard !muted, let reading = row.reading else { return sampleHelp }
        if reading.platform == "Darwin" {
            switch reading.pressure {
            case 1: return "macOS 报告压力正常，当前内存可以满足应用需要。"
            case 2: return "macOS 已发出内存压力警告，可供应用周转的内存余量变小。若警告持续且换出增加，切换应用时响应可能变慢。"
            case 4: return "macOS 报告严重内存压力，系统很难为应用腾出内存，操作可能明显变慢。"
            default: return "这次采样没有有效的 macOS 内存压力等级，无法判断余量。"
            }
        }
        let status = memory
        guard status.token != "◌", let psi = reading.psi else { return "这次采样没有取得有效的 Linux 内存 PSI，无法判断任务是否在等待内存。" }
        let percent = String(format: "%.2f%%", psi)
        let threshold = String(format: "%.0f%%", Self.psiWarning)
        let verdict = psi >= Self.psiWarning ? "已达到 HostLoad 的 \(threshold) 提示线，受影响的任务会变慢。" : "低于 HostLoad 的 \(threshold) 提示线。"
        return "Linux 内存 PSI 为 \(percent)。这是至少一个任务因内存压力而停顿的时间占比（60 秒平滑平均）。\(verdict)"
    }

    func loadHelp(at index: Int, thresholds: [Double]) -> String {
        let value = load(at: index, thresholds: thresholds)
        let title = "\([1, 5, 15][index]) 分钟平均负载 \(value.text)"
        guard !muted, let r = row.reading, r.cores > 0, value.text != "—" else {
            return title + "。" + (muted ? sampleHelp : "缺少有效负载或核心数，无法分级。")
        }
        let ratio = String(format: "%.2f", r.loads[index] / Double(r.cores))
        let meaning = r.platform == "Linux" ? "负载统计可运行以及不可中断等待中的任务。" : "负载反映正在运行或等待 CPU 的工作量。"
        var help = "\(title)。\(meaning)按 \(r.cores) 个逻辑核心折算为每核 \(ratio)，按当前设置属于「\(value.level)」。"
        if let direction = loadDirection(at: index), let before = row.previousLoads?[index] {
            let previous = String(format: "%.2f", before)
            help += "\n\(direction.symbol) \(direction.name) · 同一周期上次为 \(previous)。变化不超过上次的 5% 或 0.10（取较大值）时显示平稳。"
        } else { help += "\n趋势需要两次连续有效采样。" }
        return help
    }
}

struct StatusSummary {
    enum HelpTarget: Equatable {
        case memory(Int), load(Int), more(Int), overview
    }
    struct HelpRegion: Equatable {
        let rect: NSRect
        let target: HelpTarget
    }

    struct Column {
        let label: NSAttributedString
        let value: NSAttributedString
        var width: CGFloat { ceil(max(label.size().width, value.size().width)) }
    }

    private(set) var columns = [Column]()
    private(set) var overflow: NSAttributedString?
    private(set) var width: CGFloat = 0
    let accessibility: String
    private let gap: CGFloat

    static func ordered(_ rows: [HostRow], settings: Settings, now: Date) -> [HostRow] {
        guard settings.menuOrder != .fixed else { return rows }
        var critical = [HostRow](), warning = [HostRow](), other = [HostRow]()
        for row in rows {
            switch HostMetrics(row: row, now: now, interval: settings.interval).menuPriority(settings) {
            case 2: critical.append(row)
            case 1: warning.append(row)
            default: other.append(row)
            }
        }
        return critical + warning + other
    }

    init(orderedRows rows: [HostRow], settings: Settings, now: Date) {
        let compact = settings.menuStyle == 1
        gap = compact ? 4 : 6
        let index = (0...2).contains(settings.menuWindow) ? settings.menuWindow : 0
        let nameFont = NSFont.systemFont(ofSize: 9, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: compact ? 10.5 : 11, weight: .semibold)
        let memoryFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        func text(_ value: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
        }
        var details = ["HostLoad · \(rows.count) 台主机"]
        for row in rows.prefix(settings.menuHostLimit) {
            let metrics = HostMetrics(row: row, now: now, interval: settings.interval)
            let load = metrics.load(at: index, thresholds: settings.thresholds)
            let memory = metrics.memory
            var detail = "\(row.title) · \(metrics.state) · \([1, 5, 15][index]) 分钟负载 \(load.text)（\(load.level)）"
            let direction = metrics.loadDirection(at: index)
            if let direction { detail += " · 较上次采样" + direction.name }
            if settings.showMemory { detail += " · " + memory.text }
            details.append(detail)
            guard settings.menuStyle != 2 else { continue }
            let maxChars = compact ? 6 : 9
            let name = row.title.count > maxChars ? String(row.title.prefix(maxChars - 1)) + "…" : row.title
            let label = NSMutableAttributedString(attributedString: text(name, nameFont, metrics.muted ? .secondaryLabelColor : .labelColor))
            let number: String
            if compact, let loads = row.reading?.loads, loads.indices.contains(index), (0..<10_000).contains(loads[index]) {
                number = String(format: "%.1f", loads[index])
            } else { number = load.text }
            let value = NSMutableAttributedString(attributedString: text(number, valueFont, load.color))
            if let direction { value.append(text(" " + direction.symbol, memoryFont, .labelColor)) }
            if settings.showMemory {
                label.append(text(" " + memory.token, memoryFont, memory.color))
            }
            let column = Column(label: label, value: value)
            width += (columns.isEmpty ? 0 : gap) + column.width
            columns.append(column)
        }
        if settings.showOverflow, settings.menuStyle != 2, rows.count > columns.count {
            let more = text("+\(rows.count - columns.count)", nameFont, .secondaryLabelColor)
            overflow = more
            width += (columns.isEmpty ? 0 : gap) + ceil(more.size().width)
        }
        accessibility = details.joined(separator: "\n")
    }

    func helpRegions(in bounds: NSRect, flipped: Bool, showMemory: Bool) -> [HelpRegion] {
        guard !bounds.isEmpty else { return [] }
        guard !columns.isEmpty else { return [HelpRegion(rect: bounds, target: .overview)] }
        var x = bounds.midX - width / 2
        var regions: [HelpRegion] = []
        for (index, column) in columns.enumerated() {
            let left = index == 0 ? bounds.minX : x - gap / 2
            x += column.width + gap
            let right = index == columns.count - 1 && overflow == nil ? bounds.maxX : x - gap / 2
            let rect = NSIntersectionRect(bounds, NSRect(x: left, y: bounds.minY, width: right - left, height: bounds.height))
            guard !rect.isEmpty else { continue }
            if showMemory {
                let (top, bottom) = rect.divided(atDistance: rect.height / 2, from: flipped ? .minYEdge : .maxYEdge)
                regions.append(HelpRegion(rect: top, target: .memory(index)))
                regions.append(HelpRegion(rect: bottom, target: .load(index)))
            } else { regions.append(HelpRegion(rect: rect, target: .load(index))) }
        }
        if overflow != nil, bounds.maxX > x - gap / 2 {
            regions.append(HelpRegion(rect: NSRect(x: x - gap / 2, y: bounds.minY, width: bounds.maxX - x + gap / 2, height: bounds.height), target: .more(columns.count)))
        }
        return regions
    }

    func image() -> NSImage? {
        guard width > 0 else { return nil }
        let height: CGFloat = 22
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for column in columns {
                column.label.draw(at: NSPoint(x: x, y: height - column.label.size().height + 0.5))
                column.value.draw(at: NSPoint(x: x, y: -1))
                x += column.width + gap
            }
            if let overflow { overflow.draw(at: NSPoint(x: x, y: floor((height - overflow.size().height) / 2))) }
            return true
        }
        image.cacheMode = .never
        return image
    }
}

@MainActor
final class Dashboard: NSObject, NSPopoverDelegate, NSViewToolTipOwner {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let icon = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "HostLoad")
    private let onSettings: () -> Void
    private let onRefresh: () -> Void
    private let onQuit: () -> Void
    private var rows: [HostRow] = []
    private var settings = Settings()
    private var popover: NSPopover?
    private var lastUpdate: Date?
    private var menuRows: [HostRow] = []
    private var summary: StatusSummary?
    private var registeredRegions: [StatusSummary.HelpRegion] = []
    private var helpTargets: [NSView.ToolTipTag: StatusSummary.HelpTarget] = [:]

    init(onSettings: @escaping () -> Void, onRefresh: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.onSettings = onSettings
        self.onRefresh = onRefresh
        self.onQuit = onQuit
        super.init()
        item.button?.image = icon
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        if let button = item.button {
            button.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateHelpRegions), name: NSView.frameDidChangeNotification, object: button)
        }
        item.button?.setAccessibilityLabel("HostLoad 主机负载")
    }

    func update(rows: [HostRow], settings: Settings) {
        let now = Date()
        let ordered = StatusSummary.ordered(rows, settings: settings, now: now)
        let changed = menuChanged(rows: ordered, settings: settings, now: now)
        menuRows = ordered
        self.rows = rows
        self.settings = settings
        if let button = item.button, changed {
            let status = StatusSummary(orderedRows: ordered, settings: settings, now: now)
            summary = status
            button.image = status.image() ?? icon
            button.setAccessibilityLabel(status.accessibility)
            updateHelpRegions()
        }
        lastUpdate = now
        if let popover, popover.isShown, let panel = popover.contentViewController as? DashboardPanel {
            panel.update(rows: rows, settings: settings, now: now)
            if popover.contentSize != panel.preferredContentSize { popover.contentSize = panel.preferredContentSize }
        }
    }

    @objc private func updateHelpRegions() {
        guard let button = item.button, let summary else { return }
        let regions = summary.helpRegions(in: button.bounds, flipped: button.isFlipped, showMemory: settings.showMemory)
        guard regions != registeredRegions else { return }
        for tag in helpTargets.keys { button.removeToolTip(tag) }
        helpTargets.removeAll(keepingCapacity: true)
        registeredRegions = regions
        for region in regions {
            let tag = button.addToolTip(region.rect, owner: self, userData: nil)
            helpTargets[tag] = region.target
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let target = helpTargets[tag] else { return "HostLoad" }
        return help(for: target)
    }

    func help(for target: StatusSummary.HelpTarget) -> String {
        let rows = menuRows
        switch target {
        case .memory(let i), .load(let i):
            guard rows.indices.contains(i) else { return "等待采样" }
            let metrics = HostMetrics(row: rows[i], now: Date(), interval: settings.interval)
            if target == .memory(i) { return rows[i].title + " · " + metrics.memory.verdict + "\n" + metrics.memoryHelp }
            return rows[i].title + " · " + metrics.loadHelp(at: settings.menuWindow, thresholds: settings.thresholds)
        case .more(let visible):
            let extra = rows.dropFirst(visible)
            let names = extra.prefix(4).map(\.title).joined(separator: "、")
            return "另有 \(extra.count) 台主机（\(names)\(extra.count > 4 ? "等" : "")）。点开面板可查看各台读数。"
        case .overview:
            if rows.isEmpty { return "尚未选择主机。点开设置可添加主机。" }
            let index = settings.menuWindow
            let limit = settings.menuHostLimit
            let lines = rows.prefix(limit).map { row -> String in
                let metrics = HostMetrics(row: row, now: Date(), interval: settings.interval)
                let value = metrics.load(at: index, thresholds: settings.thresholds)
                let direction = metrics.loadDirection(at: index).map { " " + $0.symbol + $0.name } ?? ""
                let load = "\(row.title) · \([1, 5, 15][index]) 分钟负载 \(value.text)（\(value.level)）\(direction)"
                return settings.showMemory ? load + " · " + metrics.memory.verdict + "\n" + metrics.memoryHelp : load
            }
            return lines.joined(separator: "\n\n") + (settings.showOverflow && rows.count > limit ? "\n" + help(for: .more(limit)) : "")
        }
    }

    private func menuChanged(rows: [HostRow], settings: Settings, now: Date) -> Bool {
        guard let lastUpdate, menuRows.count == rows.count, self.settings.menuStyle == settings.menuStyle,
              self.settings.menuHostLimit == settings.menuHostLimit, self.settings.showOverflow == settings.showOverflow,
              self.settings.menuWindow == settings.menuWindow, self.settings.showMemory == settings.showMemory,
              self.settings.thresholds == settings.thresholds else { return true }
        // Hidden samples only require a redraw when their priority changes the visible rows.
        for (old, new) in zip(menuRows.prefix(settings.menuHostLimit), rows.prefix(settings.menuHostLimit)) {
            let before = HostMetrics(row: old, now: lastUpdate, interval: self.settings.interval)
            let after = HostMetrics(row: new, now: now, interval: settings.interval)
            let a = old.reading, b = new.reading
            if old.id != new.id || old.title != new.title || before.state != after.state || a?.cores != b?.cores || a?.loads != b?.loads { return true }
            if before.loadDirection(at: settings.menuWindow)?.symbol != after.loadDirection(at: settings.menuWindow)?.symbol { return true }
            if settings.showMemory, a?.platform != b?.platform || a?.pressure != b?.pressure || a?.psi != b?.psi { return true }
        }
        return false
    }

    @objc private func togglePanel() {
        if let popover, popover.isShown { popover.performClose(nil) }
        else { showPanel() }
    }

    func showPanel() {
        guard let button = item.button, popover?.isShown != true else { return }
        let panel = DashboardPanel(onSettings: { [weak self] in
            self?.popover?.performClose(nil)
            self?.onSettings()
        }, onRefresh: onRefresh, onQuit: onQuit)
        panel.update(rows: rows, settings: settings, now: Date())
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = panel
        popover.contentSize = panel.preferredContentSize
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover {
            popover = nil
        }
    }
}

// AppKit reapplies the preferred scroller style when the view enters a window.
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
    private let countLabel = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "尚未选择主机，请在设置中添加。")
    private let onSettings: () -> Void
    private let onRefresh: () -> Void
    private let onQuit: () -> Void
    private var rows: [HostRow] = []
    private var settings = Settings()
    private var now = Date()

    init(onSettings: @escaping () -> Void, onRefresh: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.onSettings = onSettings
        self.onRefresh = onRefresh
        self.onQuit = onQuit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = Surface(InstrumentStyle.canvas)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        let heading = NSTextField(labelWithString: "HostLoad")
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        countLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        countLabel.textColor = InstrumentStyle.secondary
        let title = NSStackView(views: [heading, countLabel])
        title.orientation = .vertical
        title.alignment = .leading
        title.spacing = 1
        let mark = HostLoadMark()
        mark.widthAnchor.constraint(equalToConstant: 37).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 37).isActive = true
        let header = NSStackView(views: [mark, title])
        header.spacing = 10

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

        func button(_ title: String, symbol: String, action: Selector) -> NSButton {
            let button = NSButton(image: InstrumentStyle.icon(symbol, size: 14) ?? NSImage(), target: self, action: action)
            button.bezelStyle = .accessoryBarAction
            button.imagePosition = .imageOnly
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true
            return button
        }
        let refresh = button("立即采样", symbol: "arrow.clockwise", action: #selector(refreshPressed))
        let prefs = button("设置", symbol: "slider.horizontal.3", action: #selector(settingsPressed))
        let more = button("更多操作", symbol: "ellipsis", action: #selector(morePressed(_:)))
        let actions = NSStackView(views: [refresh, prefs, more])
        actions.spacing = 3
        for element in [header, scroll, empty, actions] as [NSView] {
            element.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(element)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 17),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 13),
            actions.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -13),
            actions.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 64),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = scroll.contentSize.width
        guard width > 0, let column = table.tableColumns.first else { return }
        if table.frame.width != width { table.setFrameSize(NSSize(width: width, height: table.frame.height)) }
        if abs(column.width - width) > 0.5 { column.width = width }
    }

    func update(rows: [HostRow], settings: Settings, now: Date) {
        let sameHosts = self.rows.elementsEqual(rows, by: { $0.id == $1.id })
        self.rows = rows
        self.settings = settings
        self.now = now
        let height = rows.isEmpty ? 145 : 70 + CGFloat(min(rows.count, 5)) * HostCell.height
        let screenLimit = (NSScreen.main?.visibleFrame.height ?? 800) - 55
        let size = NSSize(width: 478, height: min(height, max(145, screenLimit)))
        if preferredContentSize != size { preferredContentSize = size }
        _ = view
        let online = rows.filter { !HostMetrics(row: $0, now: now, interval: settings.interval).muted }.count
        countLabel.stringValue = "\(online)/\(rows.count) 台在线  ·  每 \(settings.interval) 秒采样"
        empty.isHidden = !rows.isEmpty
        if !sameHosts { table.reloadData(); return }
        let range = table.rows(in: table.visibleRect)
        guard range.location != NSNotFound, range.location < rows.count else { return }
        for index in range.location..<min(NSMaxRange(range), rows.count) {
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HostCell {
                cell.configure(row: rows[index], settings: settings, now: now)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("HostCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? HostCell ?? HostCell(frame: .zero)
        cell.identifier = id
        cell.configure(row: rows[row], settings: settings, now: now)
        return cell
    }

    @objc private func morePressed(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "退出 HostLoad", action: #selector(quitPressed), keyEquivalent: "q").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }
    @objc private func refreshPressed() { onRefresh() }
    @objc private func settingsPressed() { onSettings() }
    @objc private func quitPressed() { onQuit() }
}

private final class HostCell: NSTableCellView {
    static let height: CGFloat = 145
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
    private let windows = ["1 分钟", "5 分钟", "15 分钟"].map(NSTextField.init(labelWithString:))
    private let values = (0..<3).map { _ in NSTextField(labelWithString: "") }
    private let memory = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 15.5, weight: .semibold)
        state.alignment = .right
        sampleTime.alignment = .right
        for field in windows + [state, info, sampleTime, memoryDetail] {
            field.font = .systemFont(ofSize: 11, weight: .regular)
            field.textColor = InstrumentStyle.secondary
        }
        for value in values { value.font = .monospacedDigitSystemFont(ofSize: 23, weight: .semibold) }
        memory.font = .systemFont(ofSize: 14, weight: .semibold)
        device.imageScaling = .scaleNone
        device.contentTintColor = InstrumentStyle.accent
        addSubview(device)
        for field in [name, state, info, memory, sampleTime, memoryDetail] + windows + values {
            field.lineBreakMode = .byTruncatingTail
            addSubview(field)
        }
        memoryDetail.alignment = .right
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let margin: CGFloat = 17
        let width = max(0, bounds.width - 2 * margin)
        device.frame = NSRect(x: margin, y: 13, width: 32, height: 32)
        name.frame = NSRect(x: margin + 40, y: 10, width: max(0, width - 140), height: 21)
        info.frame = NSRect(x: margin + 40, y: 31, width: max(0, width - 138), height: 16)
        state.frame = NSRect(x: margin + width - 88, y: 11, width: 88, height: 18)
        sampleTime.frame = NSRect(x: margin + width - 90, y: 31, width: 90, height: 15)
        for i in windows.indices {
            let left = margin + CGFloat(i) * width / 3
            values[i].frame = NSRect(x: left, y: 51, width: width / 3 - 6, height: 30)
            windows[i].frame = NSRect(x: left, y: 81, width: width / 3 - 6, height: 17)
        }
        let verdictWidth = min(width, 116)
        memory.frame = NSRect(x: margin, y: 109, width: verdictWidth, height: 22)
        memoryDetail.frame = NSRect(x: memory.frame.maxX + 6, y: 112, width: max(0, width - verdictWidth - 6), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let rect = NSRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: bounds.height - 7)
        let card = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        InstrumentStyle.card.setFill(); card.fill()
        InstrumentStyle.line.setStroke(); card.lineWidth = 0.7; card.stroke()
        let tile = NSBezierPath(roundedRect: device.frame, xRadius: 8, yRadius: 8)
        InstrumentStyle.accentWash.setFill(); tile.fill()
        InstrumentStyle.line.setFill()
        NSRect(x: 17, y: 102, width: max(0, bounds.width - 34), height: 0.7).fill()
    }

    private static func formatRate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond == 0 { return "0 B/s" }
        if bytesPerSecond < 1024 { return bytesPerSecond < 1 ? "<1 B/s" : String(format: "%.0f B/s", bytesPerSecond) }
        if bytesPerSecond < 1_048_576 { return String(format: "%.1f KiB/s", bytesPerSecond / 1024) }
        return String(format: "%.1f MiB/s", bytesPerSecond / 1_048_576)
    }

    func configure(row: HostRow, settings: Settings, now: Date) {
        let metrics = HostMetrics(row: row, now: now, interval: settings.interval)
        name.stringValue = row.title
        name.toolTip = row.title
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
        info.stringValue = row.error ?? metadata
        info.toolTip = row.error.map { metadata + " · " + $0 } ?? metadata
        for i in values.indices {
            let value = metrics.load(at: i, thresholds: settings.thresholds)
            values[i].stringValue = value.text
            values[i].textColor = value.color
            let description = metrics.loadHelp(at: i, thresholds: settings.thresholds)
            values[i].toolTip = description
            windows[i].toolTip = description
            values[i].setAccessibilityLabel(description)
        }
        let mac = row.reading?.platform == "Darwin"
        let pressure = metrics.memory
        memory.stringValue = pressure.token + "  " + pressure.verdict
        memory.textColor = pressure.color
        let explanation = metrics.memoryHelp
        memory.toolTip = explanation
        memory.setAccessibilityLabel(pressure.verdict + "。" + explanation)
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
