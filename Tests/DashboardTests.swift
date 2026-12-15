#if HOSTLOAD_DASHBOARD_TESTS
import AppKit

@main
struct DashboardTests {
    @MainActor static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let linux = Reading(date: now, platform: "Linux", cores: 4, loads: [0.8, 4, 8], pressure: nil, compressedBytes: nil, psi: nil)
        let hosts = (1...120).map { HostRow(id: "\($0)", title: "服务器-very-long-host-name-\($0)", reading: linux, error: nil) }
        var settings = Settings()
        settings.interval = 60
        settings.showMemory = true
        settings.menuWindow = 1
        var stacked = Settings()
        guard stacked.menuStyle == 3 else { print("FAIL stacked menu should be the new default"); exit(1) }
        stacked.menuHostLimit = 3
        let stack = StatusSummary(orderedRows: hosts, settings: stacked, now: now)
        let bar = stack.image()!
        precondition(bar.size.height == 20 && bar.size.width < 168 && stack.overflow?.string == "+117")
        for flip in [false, true] {
            let regions = stack.helpRegions(in: NSRect(x: 0, y: 0, width: stack.width+10, height: 22), flipped: flip, showMemory: true)
            precondition(regions.count == 7 && regions[6].target == .more(3))
            precondition(regions[0].target == .load(0) && regions[1].target == .memory(0))
            precondition((regions[0].rect.midY < regions[2].rect.midY) == flip)
            precondition(!regions[0].rect.intersects(regions[1].rect))
        }
        stacked.menuHostLimit = 5
        let groups = StatusSummary(orderedRows: hosts, settings: stacked, now: now)
        precondition(groups.width > stack.width && groups.columns.count == 5)
        precondition(groups.helpRegions(in: NSRect(x: 0, y: 0, width: groups.width, height: 22), flipped: true, showMemory: true).count == 11)
        let four = try! JSONDecoder().decode(Settings.self, from: Data(#"{"menuHostLimit":4}"#.utf8))
        let fourMenu = StatusSummary(orderedRows: Array(hosts.prefix(4)), settings: four, now: now)
        precondition(fourMenu.columns.count == 4 && fourMenu.overflow == nil, "A fourth host must have a full menu column even with long aliases")
        let metrics = HostMetrics(row: hosts[0], now: now, interval: 60)
        let loads = (0..<3).map { metrics.load(at: $0, thresholds: settings.thresholds) }
        precondition(loads.map(\.level) == ["正常", "高", "很高"])
        precondition(loads[0].color != loads[1].color && loads[1].color != loads[2].color)
        precondition(metrics.load(at: 3, thresholds: settings.thresholds).text == "—")
        let stale = HostMetrics(row: hosts[0], now: now.addingTimeInterval(360), interval: 60)
        precondition(stale.state == "采样已过期" && stale.load(at: 2, thresholds: settings.thresholds).color == .secondaryLabelColor)
        for style in [0, 1] {
            settings.menuStyle = style
            let summary = StatusSummary(orderedRows: hosts, settings: settings, now: now)
            let shown = summary.columns.count
            precondition(shown == settings.menuHostLimit)
            precondition(summary.columns.allSatisfy { !$0.value.string.contains("PSI") && $0.label.string.hasSuffix("◌") }, "PSI must use a compact marker; unavailable is distinct")
            precondition(summary.overflow?.string == "+\(hosts.count - shown)")
        }
        settings.menuStyle = 2
        let icon = StatusSummary(orderedRows: hosts, settings: settings, now: now)
        precondition(icon.image() == nil && icon.accessibility.contains("120"))
        print("Menu columns, load thresholds and overflow passed")

        _ = NSApplication.shared
        let suite = "HostLoad.dashboard-tests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let panel = DashboardPanel(onSettings: {}, onRefresh: {}, store: store)
        panel.update(rows: hosts, settings: settings, now: now)
        let root = panel.view
        root.layoutSubtreeIfNeeded()
        let scroll = root.subviews.compactMap { $0 as? NSScrollView }.first!
        let table = scroll.documentView as! NSTableView
        precondition(table.numberOfRows == 120 && scroll.hasVerticalScroller)
        func cellText(_ index: Int) -> String {
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true)!
            return cell.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        }
        precondition(cellText(119).contains("120") && cellText(119).contains("内存未知"), "Show one plain-language memory verdict when PSI is unavailable")
        var offline = hosts[0]
        offline.error = "SSH 超时"
        let darwin = Reading(date: now, platform: "Darwin", cores: 10, loads: [0.41, 8.1, 11.73],
                             pressure: 2, compressedBytes: 2_684_354_560, psi: nil)
        let local = HostRow(id: "local", title: "本机", reading: darwin, error: nil)
        let linuxWithPSI = Reading(date: now, platform: "Linux", cores: 10, loads: [1.01, 1.12, 1.46], pressure: nil, compressedBytes: nil, psi: 0.01)
        var classic = Settings(); classic.menuStyle = 0
        let defaultMenu = StatusSummary(orderedRows: [local, HostRow(id: "node", title: "node", reading: darwin, error: nil), HostRow(id: "build", title: "build", reading: linuxWithPSI, error: nil)], settings: classic, now: now)
        precondition(defaultMenu.width <= 165, "Three hosts including memory should fit in 165 points")
        precondition(defaultMenu.columns.map { $0.label.string.components(separatedBy: " ")[0] } == ["本机", "node", "build"])
        precondition(defaultMenu.columns.last?.label.string.hasSuffix("●") == true && defaultMenu.accessibility.contains("0.01%") && defaultMenu.overflow == nil)
        let node = HostRow(id: "node", title: "node", reading: darwin, error: nil)
        let build = HostRow(id: "build", title: "build", reading: linuxWithPSI, error: nil)
        var withPrevious = build
        withPrevious.previousLoads = [0.5, 1.13, 2.0]
        for (i, arrow) in ["↑", "→", "↓"].enumerated() {
            var window = Settings(); window.menuWindow = i
            let summary = StatusSummary(orderedRows: [withPrevious], settings: window, now: now)
            precondition(summary.columns[0].value.string.hasSuffix(arrow), "Selected load window must show its actual direction")
        }
        let dash = Dashboard(onSettings: {}, onRefresh: {}, onQuit: {})
        precondition(dash.contextMenu().items.map(\.title) == ["主机概览", "全部刷新", "设置", "", "退出 HostLoad"])
        var renamed = Settings()
        renamed.hosts = ["web"]
        renamed.names = ["ssh:web": "Lab"]
        renamed.ranking = ["ssh:web", "local"]
        dash.update(rows: [local, HostRow(id: "ssh:web", title: "web", reading: linux, error: nil)], settings: renamed)
        precondition(dash.help(for: .load(0)).hasPrefix("Lab ·"))
        dash.update(rows: [local, withPrevious], settings: Settings())
        let regions = defaultMenu.helpRegions(in: NSRect(x: 0, y: 0, width: defaultMenu.width + 12, height: 22), flipped: true, showMemory: true)
        precondition(regions.map(\.target) == [.memory(0), .load(0), .memory(1), .load(1), .memory(2), .load(2)])
        precondition(regions[0].rect.maxY == regions[1].rect.minY && regions[0].rect.maxX == regions[2].rect.minX)
        let loadRegions = defaultMenu.helpRegions(in: NSRect(x: 0, y: 0, width: defaultMenu.width, height: 22), flipped: false, showMemory: false)
        precondition(loadRegions.map(\.target) == [.load(0), .load(1), .load(2)])
        let liveDate = Date()
        func pressureRow(_ platform: String, _ pressure: Int?, _ psi: Double?) -> HostRow {
            let r = Reading(date: liveDate, platform: platform, cores: 10, loads: [1.0, 2, 3], pressure: pressure, compressedBytes: nil, psi: psi)
            return HostRow(id: platform, title: platform, reading: r, error: nil, previousLoads: [0.5, 2, 6])
        }
        for (level, word) in [(1, "满足"), (2, "警告"), (4, "严重")] {
            dash.update(rows: [pressureRow("Darwin", level, nil)], settings: Settings())
            precondition(dash.help(for: .memory(0)).contains(word))
        }
        for (psi, word): (Double?, String) in [(nil, "没有取得"), (0, "低于"), (10, "已达到"), (95, "已达到")] {
            dash.update(rows: [pressureRow("Linux", nil, psi)], settings: Settings())
            precondition(dash.help(for: .memory(0)).contains(word))
            precondition(dash.help(for: .load(0)).contains("↑ 上升") && dash.help(for: .load(0)).contains("上次为 0.50"))
        }
        let many = [local, node, build, pressureRow("Linux", nil, 0)]
        var three = Settings(); three.menuHostLimit = 3
        let overflow = StatusSummary(orderedRows: many, settings: three, now: now)
        precondition(overflow.helpRegions(in: NSRect(x: 0, y: 0, width: overflow.width + 12, height: 22), flipped: true, showMemory: true).last?.target == .more(overflow.columns.count))
        dash.update(rows: many, settings: three)
        precondition(dash.help(for: .more(3)).contains("Linux"))
        let iconHelp = dash.help(for: .overview)
        precondition(iconHelp.contains("分钟负载") && iconHelp.contains("内存") && iconHelp.contains("另有 1"), "The icon tooltip must retain load, memory and overflow")
        func named(_ name: String, _ base: HostRow) -> HostRow {
            var copy = base; copy.id = name; copy.title = name; return copy
        }
        var fleet = (1...10).map { named("h" + String($0), pressureRow("Darwin", 1, nil)) }
        fleet[7] = named("h8", pressureRow("Linux", nil, 10))
        fleet[9] = named("h10", pressureRow("Darwin", 4, nil))
        var ranked = three; ranked.menuOrder = .memoryFirst
        dash.update(rows: fleet, settings: ranked)
        precondition(dash.help(for: .memory(0)).hasPrefix("h10 ·") && dash.help(for: .memory(1)).hasPrefix("h8 ·"), "Pressure on hidden hosts must promote them into the correct tooltip slots")
        precondition(dash.help(for: .memory(2)).hasPrefix("h1 ·"))
        precondition(dash.help(for: .more(3)).contains("h2、h3") && dash.help(for: .overview).contains("另有 7 台"))
        var high = named("h7", fleet[0]); high.reading = Reading(date: liveDate, platform: "Linux", cores: 1, loads: [3, 0, 0], pressure: nil, compressedBytes: nil, psi: 0)
        fleet[6] = high; ranked.menuOrder = .pressureFirst
        dash.update(rows: fleet, settings: ranked)
        precondition(dash.help(for: .load(0)).hasPrefix("h7 ·") && dash.help(for: .load(1)).hasPrefix("h10 ·"))
        ranked.menuWindow = 1
        dash.update(rows: fleet, settings: ranked)
        precondition(dash.help(for: .load(0)).hasPrefix("h10 ·"))
        fleet[9].error = "掉线"; fleet[7] = named("h8", pressureRow("Linux", nil, 0))
        dash.update(rows: fleet, settings: ranked)
        precondition(dash.help(for: .memory(0)).hasPrefix("h1 ·"), "Recovery and offline samples must restore configured order")
        ranked.showOverflow = false
        dash.update(rows: fleet, settings: ranked)
        precondition(!dash.help(for: .overview).contains("另有"))
        for style in [0, 1] {
            ranked.menuStyle = style
            let summary = StatusSummary(orderedRows: fleet, settings: ranked, now: liveDate)
            precondition(summary.columns.count == 3 && summary.overflow == nil)
            let regions = summary.helpRegions(in: NSRect(x: 0,y: 0,width: summary.width,height: 22), flipped: true, showMemory: true)
            precondition(regions.count == 6 && regions.last?.target == .load(2))
        }
        var lost = local
        lost.error = "SSH 超时"
        dash.update(rows: [lost], settings: Settings())
        precondition(dash.help(for: .overview).contains("SSH 超时"))
        withPrevious.error = "离线"
        let staleStatus = StatusSummary(orderedRows: [withPrevious], settings: Settings(), now: now)
        precondition(staleStatus.columns[0].label.string.hasSuffix("◌") && !staleStatus.columns[0].value.string.contains("↑"))
        var compact = Settings()
        compact.menuStyle = 1
        let narrow = StatusSummary(orderedRows: [local, node, build], settings: compact, now: now)
        precondition(narrow.columns.count == 3 && narrow.overflow == nil && narrow.width < defaultMenu.width)
        compact.showMemory = false
        let loadOnly = StatusSummary(orderedRows: [local, node, build], settings: compact, now: now)
        precondition(loadOnly.columns.count == 3 && loadOnly.columns[0].label.string == "本机")
        precondition(loadOnly.columns[2].value.string == "1.0" && !loadOnly.accessibility.contains("PSI"))
        panel.update(rows: [local, offline], settings: settings, now: now)
        precondition(panel.preferredContentSize.width <= 440)
        var refreshes = [String]()
        panel.onHost = { refreshes.append($0) }
        panel.toggle(local.id)
        precondition(panel.expanded == local.id && table.rect(ofRow: 0).height > table.rect(ofRow: 1).height)
        panel.update(rows: [local, offline], settings: settings, now: now)
        precondition(panel.expanded == local.id)
        let buttons = table.view(atColumn: 0, row: 1, makeIfNecessary: true)!.subviews.compactMap { $0 as? NSButton }
        buttons.first { $0.toolTip == "重试" }!.performClick(nil)
        precondition(refreshes == [offline.id] && panel.expanded == local.id)
        precondition(cellText(0).contains("▲  内存吃紧") && cellText(0).contains("2.50 GiB") && cellText(0).contains("换出"))
        precondition(!cellText(0).contains("警告或严重") && !cellText(1).contains("任务等待内存的时间占比"))
        func tip(_ row: Int, starting label: String) -> String {
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)!
            return cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix(label) }?.toolTip ?? ""
        }
        precondition(tip(0, starting: "▲").contains("macOS") && tip(0, starting: "▲").contains("响应"), "Hover must explain why the Mac reports warning and what the user may notice")
        precondition(tip(0, starting: "压缩").contains("物理内存") && tip(0, starting: "压缩").contains("连续采样"))
        precondition(tip(1, starting: "◌").contains("上次") && !tip(1, starting: "◌").contains("低于"))
        let chart = table.view(atColumn: 0, row: 0, makeIfNecessary: true)!.subviews.first { $0.accessibilityLabel()?.contains("内存压力趋势") == true }
        precondition(chart == nil, "The panel should no longer have a memory trend chart")
        panel.update(rows: Array(hosts.prefix(4)), settings: settings, now: now)
        let panelWindow = NSWindow(contentRect: NSRect(origin: .zero, size: panel.preferredContentSize), styleMask: [.borderless], backing: .buffered, defer: false)
        panelWindow.contentView = panel.view
        // Simulate AppKit restoring a mouse user's preferred style on attachment.
        scroll.scrollerStyle = .legacy
        precondition(scroll.scrollerStyle == .overlay && scroll.verticalScroller?.scrollerStyle == .overlay && scroll.autohidesScrollers, "Long lists use a native overlay scroller in a window")
        precondition(panel.preferredContentSize.height >= min(70 + table.rowHeight * 4, (NSScreen.main?.visibleFrame.height ?? 800) - 55), "Four hosts should fit without scrolling when the screen permits")
        panel.update(rows: [local, offline], settings: settings, now: now)
        panel.toggle(offline.id)
        let failure = cellText(1)
        precondition(failure.contains("离线") && failure.contains("采样") && failure.contains("SSH 超时"))
        panel.update(rows: hosts, settings: settings, now: now)
        panelWindow.setContentSize(panel.preferredContentSize)
        panelWindow.layoutIfNeeded()
        panel.toggle(hosts.last!.id)
        table.scrollRowToVisible(119)
        precondition(table.visibleRect.intersects(table.rect(ofRow: 119)) && panel.expanded == hosts.last!.id)
        panel.update(rows: Array(hosts.prefix(6)), settings: settings, now: now)
        precondition(panel.expanded == nil && panel.preferredContentSize.height <= 410)
        precondition(panel.preferredContentSize.height >= min(80 + table.rowHeight * 6, (NSScreen.main?.visibleFrame.height ?? 800) - 70))
        panel.update(rows: [], settings: settings, now: now)
        precondition(table.numberOfRows == 0 && panel.expanded == nil)
        print("Offscreen AppKit host list, last sample metadata, compressor size, missing PSI and empty state passed")

        panel.update(rows: [local, build, offline], settings: settings, now: now)
        guard let order = root.subviews.compactMap({ $0 as? NSPopUpButton }).first,
              order.accessibilityLabel() == "概览排序" else {
            print("FAIL overview needs its own sort control")
            exit(1)
        }
        func choose(_ title: String) {
            guard order.itemTitles.contains(title) else { print("FAIL missing sort option \(title)"); exit(1) }
            order.selectItem(withTitle: title)
            precondition(NSApp.sendAction(order.action!, to: order.target, from: order))
        }
        precondition(order.titleOfSelectedItem == "固定顺序" && cellText(0).contains("本机"))
        panel.toggle(local.id)
        choose("1 分钟负载 ↓")
        precondition(cellText(0).contains("build") && cellText(1).contains("本机") && cellText(2).contains("离线"))
        precondition(panel.expanded == local.id && table.rect(ofRow: 1).height > table.rect(ofRow: 0).height)
        let reopened = DashboardPanel(onSettings: {}, onRefresh: {}, store: store)
        reopened.update(rows: [local, build], settings: settings, now: now)
        let restored = reopened.view.subviews.compactMap { $0 as? NSPopUpButton }.first!
        guard restored.titleOfSelectedItem == "1 分钟负载 ↓" else {
            print("FAIL closing and reopening the overview lost its sort order")
            exit(1)
        }
        choose("固定顺序")
        precondition(cellText(0).contains("本机") && cellText(1).contains("build"))

        func sample(_ name: String, _ cores: Int, _ loads: [Double], psi: Double? = 0, date: Date? = nil) -> HostRow {
            let reading = Reading(date: date ?? now, platform: "Linux", cores: cores, loads: loads,
                                  pressure: nil, compressedBytes: nil, psi: psi)
            return HostRow(id: "ssh:" + name, title: name, reading: reading, error: nil)
        }
        let a = sample("box10", 8, [8, 5, 1])
        let b = sample("box2", 2, [4, 1, 3])
        let c = sample("box3", 4, [1, 6, 4], psi: 12)
        func expectOrder(_ expected: [HostRow]) {
            precondition(table.numberOfRows == expected.count)
            for (i, row) in expected.enumerated() {
                precondition(cellText(i).contains(row.title), "Unexpected host in row \(i) for \(order.title)")
            }
        }
        panel.update(rows: [c, a, b], settings: settings, now: now)
        for (title, expected) in [("1 分钟负载 ↓", [a,b,c]), ("5 分钟负载 ↓", [c,a,b]), ("15 分钟负载 ↓", [c,b,a]),
                                  ("1 分钟每核负载 ↓", [b,a,c]), ("5 分钟每核负载 ↓", [c,a,b]), ("15 分钟每核负载 ↓", [b,c,a])] {
            choose(title)
            expectOrder(expected)
        }
        let old = sample("old", 4, [90, 90, 90], date: now.addingTimeInterval(-360))
        let invalid = sample("bad", 1, [.nan, -1])
        let pending = HostRow(id: "wait", title: "waiting", reading: nil, error: nil)
        let tied = sample("tie", 2, [4, 1, 3])
        panel.update(rows: [old, tied, invalid, pending, a, b], settings: settings, now: now)
        expectOrder([tied, b, a, old, invalid, pending])
        choose("1 分钟负载 ↓")
        expectOrder([a, tied, b, old, invalid, pending])
        let hotter = sample("box2", 2, [11, 1, 3])
        panel.update(rows: [a, hotter], settings: settings, now: now)
        expectOrder([hotter, a])
        var prefs = Settings()
        prefs.menuOrder = .fixed
        prefs.menuHostLimit = 1
        panel.update(rows: [a, b, c], settings: prefs, now: now)
        choose("内存压力或高负载优先")
        precondition(!order.itemTitles.contains("跟随菜单栏"))
        guard order.toolTip?.contains("1 分钟") == true, order.toolTip?.contains("每核负载") == true else {
            print("FAIL overview must explain the current high-load period without opening settings")
            exit(1)
        }
        expectOrder([b, a, c])
        prefs.menuOrder = .memoryFirst
        panel.update(rows: [a, b, c], settings: prefs, now: now)
        expectOrder([b, a, c])
        prefs.menuWindow = 1
        panel.update(rows: [a, b, c], settings: prefs, now: now)
        precondition(order.toolTip?.contains("5 分钟") == true)
        expectOrder([c, a, b])
        choose("内存压力优先")
        expectOrder([c, a, b])
        choose("主机名称")
        expectOrder([b, c, a])
        let first = table.view(atColumn: 0, row: 0, makeIfNecessary: true)!
        first.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "刷新" }!.performClick(nil)
        precondition(refreshes == [offline.id, b.id])
        choose("固定顺序")
        expectOrder([a, b, c])
        precondition(order.cell!.cellSize.width <= order.frame.width)
        precondition(root.subviews.filter { $0 !== order && !$0.isHidden }.allSatisfy { !$0.frame.intersects(order.frame) })
        print("PASS independent overview order, persistence, live ranking, ties and row actions")
    }
}
#endif