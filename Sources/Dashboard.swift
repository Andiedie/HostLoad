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

    func priority(_ settings: Settings, includeLoad: Bool) -> Int {
        guard !muted else { return 0 }
        let pressure = measuredPressure?.rawValue ?? 0
        guard includeLoad else { return pressure }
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

extension Settings {
    func present(_ rows: [HostRow]) -> [HostRow] {
        var result = rows.map { row -> HostRow in
            var copy = row
            if let name = names[row.id], !name.isEmpty { copy.title = name }
            return copy
        }
        if !ranking.isEmpty {
            let order = Dictionary(uniqueKeysWithValues: orderedIDs.enumerated().map { ($1, $0) })
            result.sort { order[$0.id, default: Int.max] < order[$1.id, default: Int.max] }
        }
        return result
    }
}

extension HostOrder {
    func ordered(_ rows: [HostRow], settings: Settings, now: Date) -> [HostRow] {
        let index: Int
        switch self {
        case .fixed: return rows
        case .name: return rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .memoryFirst, .pressureFirst:
            var critical = [HostRow](), warning = [HostRow](), other = [HostRow]()
            for row in rows {
                let metrics = HostMetrics(row: row, now: now, interval: settings.interval)
                switch metrics.priority(settings, includeLoad: self == .pressureFirst) {
                case 2: critical.append(row)
                case 1: warning.append(row)
                default: other.append(row)
                }
            }
            return critical + warning + other
        case .load1, .perCore1: index = 0
        case .load5, .perCore5: index = 1
        case .load15, .perCore15: index = 2
        }
        let perCore = self == .perCore1 || self == .perCore5 || self == .perCore15
        // Compute one sort key per host. Swift's stable sort keeps the configured order for ties.
        return rows.map { row -> (row: HostRow, key: Double) in
            let metrics = HostMetrics(row: row, now: now, interval: settings.interval)
            guard !metrics.muted, let r = row.reading, r.loads.indices.contains(index),
                  r.loads[index].isFinite, r.loads[index] >= 0, !perCore || r.cores > 0 else { return (row, -1) }
            return (row, perCore ? r.loads[index] / Double(r.cores) : r.loads[index])
        }.sorted { $0.key > $1.key }.map(\.row)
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
            if settings.menuStyle == 3 {
                var ratio: Double?
                if !metrics.muted, let r = row.reading, r.cores > 0, r.loads.indices.contains(index), r.loads[index].isFinite, r.loads[index] >= 0 {
                    ratio = r.loads[index] / Double(r.cores)
                }
                lines.append(Line(name: row.title, value: load.text, arrow: direction?.symbol ?? "", token: settings.showMemory ? memory.token : "", ink: load.color, memory: memory.color, ratio: ratio))
            }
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
        if !lines.isEmpty { width = CGFloat(groupCount) * groupWidth + (overflow.map { ceil($0.size().width) + 5 } ?? 0) }
    }

    private struct Line {
        let name: String, value: String, arrow: String, token: String
        let ink: NSColor, memory: NSColor
        let ratio: Double?
    }
    private var lines = [Line]()
    private var depth: Int { min(3, lines.count) }
    private var groupWidth: CGFloat {
        (depth == 3 ? 124 : depth == 2 ? 138 : 158) + (lines.first?.token.isEmpty == false ? 11 : 0)
    }
    private var groupCount: Int { (lines.count + 2) / 3 }

    private func stackRegions(_ bounds: NSRect, _ flipped: Bool, _ memory: Bool) -> [HelpRegion] {
        let x = bounds.midX - width / 2, step = bounds.height / CGFloat(depth)
        var result = [HelpRegion]()
        for i in lines.indices {
            let y = bounds.minY + CGFloat(flipped ? i % 3 : depth - 1 - i % 3) * step
            let start = x + CGFloat(i / 3) * groupWidth
            let region = bounds.intersection(NSRect(x: start, y: y, width: groupWidth, height: step))
            guard !region.isEmpty else { continue }
            let (marker, load) = region.divided(atDistance: memory ? 12 : 0, from: .maxXEdge)
            result.append(HelpRegion(rect: load, target: .load(i)))
            if memory { result.append(HelpRegion(rect: marker, target: .memory(i))) }
        }
        if overflow != nil {
            let left = x + CGFloat(groupCount) * groupWidth
            if left < bounds.maxX {
                result.append(HelpRegion(rect: NSRect(x: left, y: bounds.minY, width: bounds.maxX - left, height: bounds.height), target: .more(lines.count)))
            }
        }
        return result
    }

    private func stackImage() -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: 20), flipped: true) { rect in
            let font = NSFont.monospacedDigitSystemFont(ofSize: depth == 3 ? 6.5 : depth == 2 ? 8 : 10, weight: .semibold)
            let trackH: CGFloat = depth == 3 ? 3 : depth == 2 ? 4 : 6
            let nameW: CGFloat = depth == 3 ? 34 : depth == 2 ? 40 : 48
            let trackW: CGFloat = 47
            let spacing: CGFloat = depth == 3 ? 7 : 10
            let scale = max(1, abs(NSGraphicsContext.current?.cgContext.ctm.a ?? 2))
            func aligned(_ n: CGFloat) -> CGFloat { (n * scale).rounded() / scale }
            for (i, line) in lines.enumerated() {
                let x = CGFloat(i / 3) * groupWidth + 2
                let y = rect.midY + (CGFloat(i % 3) - CGFloat(depth - 1) / 2) * spacing
                let end = x + groupWidth - (line.token.isEmpty ? 5 : 16)
                func draw(_ text: String, _ left: CGFloat, _ w: CGFloat, _ ink: NSColor, right: Bool = false) {
                    let style = NSMutableParagraphStyle()
                    style.alignment = right ? .right : .left
                    style.lineBreakMode = .byTruncatingMiddle
                    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
                    let h = string.size().height
                    string.draw(with: NSRect(x: aligned(left), y: aligned(y - h/2), width: w, height: ceil(h)+1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                }
                draw(line.name, x, nameW, line.ratio == nil ? .secondaryLabelColor : .labelColor)
                let track = NSRect(x: x + nameW + 3, y: aligned(y - trackH/2), width: trackW, height: trackH)
                func pill(_ width: CGFloat, _ color: NSColor) {
                    guard width > 0 else { return }
                    var fill = track
                    fill.size.width = width
                    color.setFill()
                    NSBezierPath(roundedRect: fill, xRadius: trackH/2, yRadius: trackH/2).fill()
                }
                pill(trackW, NSColor.labelColor.withAlphaComponent(0.16))
                if let ratio = line.ratio {
                    pill(aligned(trackW * min(1, max(0, ratio / 2))), line.ink)
                    NSColor.labelColor.withAlphaComponent(0.75).setFill()
                    NSRect(x: aligned(track.midX), y: track.minY-0.5, width: 1/scale, height: trackH+1).fill()
                }
                draw(line.value, track.maxX+2, end-8-track.maxX-2, line.ink, right: true)
                draw(line.arrow, end-8, 9, .labelColor, right: true)
                draw(line.token, end+4, 11, line.memory)
            }
            if let overflow { overflow.draw(at: NSPoint(x: CGFloat(groupCount)*groupWidth+3, y: aligned(rect.midY - overflow.size().height/2))) }
            return true
        }
        image.cacheMode = .never
        image.isTemplate = false
        return image
    }

    func helpRegions(in bounds: NSRect, flipped: Bool, showMemory: Bool) -> [HelpRegion] {
        guard !bounds.isEmpty else { return [] }
        guard !columns.isEmpty else { return [HelpRegion(rect: bounds, target: .overview)] }
        if !lines.isEmpty { return stackRegions(bounds, flipped, showMemory) }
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
        if !lines.isEmpty { return stackImage() }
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
    private var keyMonitor: Any?
    var onHost: ((String) -> Void)?
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let icon = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "HostLoad")
    private let onSettings: () -> Void
    private let onRefresh: () -> Void
    private let onQuit: () -> Void
    private var rows: [HostRow] = []
    private var settings = Settings()
    private(set) var popover: NSPopover?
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
            button.imageScaling = .scaleNone
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateHelpRegions), name: NSView.frameDidChangeNotification, object: button)
        }
        item.button?.setAccessibilityLabel("HostLoad 主机负载")
    }

    func update(rows: [HostRow], settings: Settings) {
        let now = Date()
        let rows = settings.present(rows)
        let ordered = settings.menuOrder.ordered(rows, settings: settings, now: now)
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
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            dismissPanel()
            guard let button = item.button else { return }
            contextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }
        if let popover, popover.isShown { popover.performClose(nil) }
        else { showPanel() }
    }

    @objc func showPanel() {
        guard let button = item.button, popover?.isShown != true else { return }
        let panel = DashboardPanel(onSettings: { [weak self] in
            self?.popover?.performClose(nil)
            self?.onSettings()
        }, onRefresh: onRefresh)
        panel.onHost = onHost
        panel.resize = { [weak self] size in
            guard let self, let pop = self.popover, pop.isShown else { return }
            pop.contentSize = size
            self.keepPanelVisible()
        }
        panel.update(rows: rows, settings: settings, now: Date())
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = panel
        popover.contentSize = panel.preferredContentSize
        self.popover = popover
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard popover.isShown, let window = popover.contentViewController?.view.window else { return }
        window.makeKey()
        button.highlight(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover?.isShown == true else { return event }
            if event.keyCode == 53 {
                self.popover?.performClose(nil)
                return nil
            }
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case ",":
                    self.openSettings()
                    return nil
                case "r":
                    if !event.modifierFlags.contains(.shift), let selected = (self.popover?.contentViewController as? DashboardPanel)?.expanded {
                        self.onHost?(selected)
                    } else { self.onRefresh() }
                    return nil
                case "q":
                    self.onQuit()
                    return nil
                default: break
                }
            }
            return event
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismissPanel),
            name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismissPanel),
            name: NSWindow.didResignKeyNotification, object: window)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(dismissPanel), name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)
        workspace.addObserver(
            self, selector: #selector(frontAppChanged(_:)), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        keepPanelVisible()
    }
    // A menu extra can show without ever owning the key window, so a resign event alone is insufficient.
    @objc private func frontAppChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        dismissPanel()
    }
    @objc private func dismissPanel() { popover?.performClose(nil) }
    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        item.button?.highlight(false)
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspace.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }
    private func keepPanelVisible() {
        guard let pop = popover, pop.isShown, let window = pop.contentViewController?.view.window else { return }
        let rect = window.frame
        let screens = NSScreen.screens
        if !screens.contains(where: { $0.frame.contains(rect) }) {
            let anchor = item.button?.window?.frame ?? .zero
            let screen =
                screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
                ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? screens.first
            guard let screen else { return }
            let visible = screen.visibleFrame.insetBy(dx: 6, dy: 3)
            let x = screen.frame.intersects(anchor) ? anchor.midX - rect.width / 2 : visible.maxX - rect.width
            let top = min(visible.maxY, screen.frame.maxY - NSStatusBar.system.thickness - 4)
            window.setFrameOrigin(
                NSPoint(
                    x: max(visible.minX, min(visible.maxX - rect.width, x)),
                    y: max(visible.minY, top - rect.height)))
        }
    }
    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let rows: [(String, Selector, String)] = [
            ("主机概览", #selector(showPanel), ""), ("全部刷新", #selector(refreshAll), "r"),
            ("设置", #selector(openSettings), ","), ("退出 HostLoad", #selector(quit), "q"),
        ]
        for (index, r) in rows.enumerated() {
            if index == 3 { menu.addItem(.separator()) }
            let option = menu.addItem(withTitle: r.0, action: r.1, keyEquivalent: r.2)
            option.target = self
        }
        return menu
    }
    @objc private func refreshAll() { onRefresh() }
    @objc private func openSettings() { dismissPanel(); onSettings() }
    @objc private func quit() { onQuit() }
    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === popover {
            popover = nil
        }
    }
}