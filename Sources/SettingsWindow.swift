import AppKit
import ServiceManagement

// The Login Items pane is the source of truth, including changes made outside this app.
struct LoginItem {
    let status: () -> SMAppService.Status
    let set: (Bool) throws -> Void
    let openSettings: () -> Void
    static let system = LoginItem(
        status: {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return .notFound }
            return SMAppService.mainApp.status
        },
        set: { enabled in
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        }, openSettings: { SMAppService.openSystemSettingsLoginItems() })
}

final class OverlayScroll: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }
}
final class SettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTabViewDelegate {
    private enum Page: Int { case display, hosts, sampling, ssh }

    private let onApply: (Settings) -> Void
    private var selection: [String]
    private var discovered: [String] = []
    private var retainedHosts: [String]
    private var filteredHosts: [String] = []
    private let tabs = NSTabView()
    private let navigation = NSSegmentedControl(labels: ["菜单栏", "主机", "采样", "SSH"], trackingMode: .selectOne, target: nil, action: nil)
    private let ranks = NSTableView()
    private let preview = NSImageView()
    private let loginToggle = NSButton(checkboxWithTitle: "开机启动", target: nil, action: nil)
    private let loginApproval = NSButton(title: "打开登录项", target: nil, action: nil)
    private let login: LoginItem
    private let discover: () -> [String]
    private var current: Settings
    private var samples: [HostRow]
    private let destinations = NSPopUpButton()
    private let test = NSButton(title: "测试连接", target: nil, action: nil)
    private let outcome = NSTextField(wrappingLabelWithString: "")
    private var probe: Collector?
    private let pasteType = NSPasteboard.PasteboardType("fun.ssoo.HostLoad.row")
    private let local = NSButton(checkboxWithTitle: "监控本机", target: nil, action: nil)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let manual = NSTextField()
    private let hostStatus = NSTextField(labelWithString: "")
    private let interval = NSTextField()
    private let timeout = NSTextField()
    private let agent = NSTextField()
    private let hostLimit = NSTextField()
    private let overflow = NSButton(checkboxWithTitle: "隐藏数量（+N）", target: nil, action: nil)
    private let order = NSPopUpButton()
    private let menuWindow = NSPopUpButton()
    private let menuStyle = NSPopUpButton()
    private let memory = NSButton(checkboxWithTitle: "内存压力", target: nil, action: nil)
    private let thresholds = (0..<3).map { _ in NSTextField() }
    private let notice = NSTextField(wrappingLabelWithString: "")

    init(settings: Settings, rows: [HostRow] = [], discover: @escaping () -> [String] = { SSHHosts.discover() },
         login: LoginItem = .system, onApply: @escaping (Settings) -> Void) {
        current = settings
        samples = rows
        self.login = login
        self.discover = discover
        self.onApply = onApply
        selection = SSHHosts.unique(settings.hosts)
        retainedHosts = selection
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 536, height: 516),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "HostLoad 设置"
        window.contentMinSize = NSSize(width: 514, height: 490)
        window.isReleasedWhenClosed = false
        window.center()
        local.state = settings.localEnabled ? .on : .off
        interval.stringValue = String(settings.interval)
        timeout.stringValue = String(settings.timeout)
        agent.stringValue = settings.agent
        memory.state = settings.showMemory ? .on : .off
        hostLimit.stringValue = String(settings.menuHostLimit)
        overflow.state = settings.showOverflow ? .on : .off
        order.addItems(withTitles: MenuOrder.allCases.map(\.title))
        order.selectItem(at: settings.menuOrder.rawValue)
        order.toolTip = "优先显示最新采样有内存压力的主机；也可纳入负载达到「高」的主机。同级保持原顺序。"
        for (field, value) in zip(thresholds, settings.thresholds) { field.stringValue = String(value) }
        menuWindow.addItems(withTitles: ["1 分钟", "5 分钟", "15 分钟"])
        menuWindow.selectItem(at: settings.menuWindow)
        menuStyle.addItems(withTitles: ["横向", "横向紧凑", "仅图标", "纵向紧凑"])
        menuStyle.selectItem(at: settings.menuStyle)
        menuStyle.target = self
        menuStyle.action = #selector(updateDisplayControls)
        updateDisplayControls()
        buildWindow()
        reloadHosts()
        rebuildLists()
        readLoginStatus()
        NotificationCenter.default.addObserver(self, selector: #selector(readLoginStatus), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stopProbe), name: NSWindow.willCloseNotification, object: window)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func readLoginStatus() {
        let status = login.status()
        loginToggle.state = status == .enabled ? .on : .off
        loginApproval.isHidden = status != .requiresApproval
    }
    private func changeLogin(_ enabled: Bool) {
        defer { readLoginStatus() }
        do {
            if enabled && login.status() == .requiresApproval {
                login.openSettings()
                return
            }
            try login.set(enabled)
            if login.status() == .requiresApproval { login.openSettings() }
        } catch {
            if login.status() == .requiresApproval {
                login.openSettings()
                return
            }
            guard let window, window.isVisible else { return }
            let alert = NSAlert()
            alert.messageText = "无法更改开机启动"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "好的")
            alert.addButton(withTitle: "打开登录项")
            alert.beginSheetModal(for: window) { [weak self] result in
                if result == .alertSecondButtonReturn { self?.login.openSettings() }
            }
        }
    }
    @objc private func changeLaunch() { changeLogin(loginToggle.state == .on) }
    @objc private func showApproval() { login.openSettings() }

    private func buildWindow() {
        guard let root = window?.contentView else { return }
        navigation.segmentStyle = .rounded
        navigation.target = self
        navigation.action = #selector(selectCategory)
        navigation.selectedSegment = 0
        for i in 0..<4 { navigation.setWidth(84, forSegment: i) }
        tabs.tabViewType = .noTabsNoBorder
        tabs.drawsBackground = false
        addTab("菜单栏", view: displayPage())
        addTab("主机", view: hostsPage())
        addTab("采样", view: samplingPage())
        addTab("SSH", view: sshPage())
        tabs.delegate = self
        let done = NSButton(title: "完成", target: self, action: #selector(finish))
        done.keyEquivalent = "\r"
        notice.font = .systemFont(ofSize: 11.5)
        notice.maximumNumberOfLines = 2
        for v in [navigation, tabs, notice, done] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            navigation.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            navigation.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor), tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: navigation.bottomAnchor), tabs.bottomAnchor.constraint(equalTo: done.topAnchor, constant: -10),
            done.widthAnchor.constraint(equalToConstant: 92), done.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            notice.centerYAnchor.constraint(equalTo: done.centerYAnchor), notice.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            notice.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -12)
        ])
        for control in [local, memory, overflow, order, menuStyle, menuWindow, hostLimit, interval, timeout, agent] as [NSControl] + thresholds {
            control.target = self
            control.action = #selector(changed)
            (control as? NSTextField)?.delegate = self
        }
        loginToggle.target = self
        loginToggle.action = #selector(changeLaunch)
        loginApproval.target = self
        loginApproval.action = #selector(showApproval)
        loginApproval.isBordered = false
        loginApproval.contentTintColor = .controlAccentColor
        tabs.selectTabViewItem(at: 0)
    }

    @objc private func selectCategory() { tabs.selectTabViewItem(at: navigation.selectedSegment) }
    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        if let item = tabViewItem { navigation.selectedSegment = tabView.indexOfTabViewItem(item) }
    }

    private func addTab(_ title: String, view: NSView) {
        let tab = NSTabViewItem(identifier: title)
        tab.label = title
        tab.view = view
        tabs.addTabViewItem(tab)
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 9
        return stack
    }

    private func page(_ views: [NSView], fillsHeight: Bool = false) -> NSView {
        let base = NSView()
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        base.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: base.topAnchor, constant: 19),
            stack.leadingAnchor.constraint(equalTo: base.leadingAnchor, constant: 21),
            stack.trailingAnchor.constraint(equalTo: base.trailingAnchor, constant: -21),
            fillsHeight ? stack.bottomAnchor.constraint(equalTo: base.bottomAnchor, constant: -5)
                        : stack.bottomAnchor.constraint(lessThanOrEqualTo: base.bottomAnchor, constant: -4)
        ])
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return base
    }

    private func help(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = InstrumentStyle.secondary
        return label
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        return label
    }

    private func group(_ rows: [NSView]) -> NSView {
        let surface = Surface(.controlBackgroundColor, radius: 10)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let line = Surface(InstrumentStyle.line)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 13), stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -13), stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 10), stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -10)])
        return surface
    }

    private func settingsRow(_ title: String, control: NSControl, suffix: String? = nil) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        control.setAccessibilityLabel(title)
        var pieces: [NSView] = [label, NSView(), control]
        if let suffix { pieces.append(NSTextField(labelWithString: suffix)) }
        return row(pieces)
    }

    private func numberRow(_ title: String, _ field: NSTextField, unit: String, range: ClosedRange<Int>) -> NSView {
        field.widthAnchor.constraint(equalToConstant: 62).isActive = true
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        field.toolTip = "\(range.lowerBound)–\(range.upperBound) \(unit)"
        return settingsRow(title, control: field, suffix: unit)
    }

    private func hostsPage() -> NSView {
        search.placeholderString = "搜索远程主机"
        search.setAccessibilityLabel("搜索远程主机")
        search.delegate = self
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let reload = NSButton(title: "重新读取配置", target: self, action: #selector(reloadHosts))
        let column = NSTableColumn(identifier: .init("host"))
        column.title = "远程主机"
        column.minWidth = 200
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .controlBackgroundColor
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("要监控的远程主机")
        let scroll = OverlayScroll()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        manual.identifier = .init("manualHost")
        manual.placeholderString = "主机别名、IP 地址或 user@host"
        manual.setAccessibilityLabel("手动添加远程主机")
        manual.setContentHuggingPriority(.defaultLow, for: .horizontal)
        manual.target = self
        manual.action = #selector(addHost)
        let add = NSButton(title: "添加并勾选", target: self, action: #selector(addHost))
        hostStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hostStatus.textColor = .secondaryLabelColor
        return page([heading("监控主机"), row([local, NSView()]), row([search, reload]), scroll, hostStatus, row([manual, add])], fillsHeight: true)
    }

    private func displayPage() -> NSView {
        hostLimit.widthAnchor.constraint(equalToConstant: 46).isActive = true
        hostLimit.alignment = .right
        hostLimit.setAccessibilityLabel("最多显示主机")
        order.setAccessibilityLabel("主机顺序")
        preview.imageScaling = .scaleProportionallyDown
        preview.setContentHuggingPriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.heightAnchor.constraint(equalToConstant: 25).isActive = true
        let column = NSTableColumn(identifier: .init("rank"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        ranks.addTableColumn(column)
        ranks.headerView = nil
        ranks.rowHeight = 41
        ranks.backgroundColor = .clear
        ranks.intercellSpacing = .zero
        ranks.style = .plain
        ranks.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        ranks.autoresizingMask = [.width]
        ranks.dataSource = self
        ranks.delegate = self
        ranks.registerForDraggedTypes([pasteType])
        ranks.setDraggingSourceOperationMask(.move, forLocal: true)
        ranks.setAccessibilityLabel("主机顺序与显示名称")
        let scroll = OverlayScroll()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = ranks
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        return page([
            row([headingForField("显示样式"), menuStyle, menuWindow, preview]),
            row([memory, overflow, NSView(), loginApproval, loginToggle]),
            row([headingForField("最多显示"), hostLimit, headingForField("台"), NSView(), order]),
            row([heading("显示顺序"), NSView(), help("拖动排序，右侧可填写简称")]), scroll
        ], fillsHeight: true)
    }

    private func samplingPage() -> NSView {
        interval.identifier = .init("interval")
        var levels: [NSView] = []
        for (i, title) in ["偏高", "高", "很高"].enumerated() {
            let field = thresholds[i]
            field.widthAnchor.constraint(equalToConstant: 49).isActive = true
            field.alignment = .right
            field.setAccessibilityLabel("\(title)负载阈值")
            let caption = NSTextField(labelWithString: "●  " + title)
            caption.textColor = InstrumentStyle.levels[i + 1]
            caption.font = .systemFont(ofSize: 12, weight: .semibold)
            levels.append(row([caption, field]))
        }
        let levelRow = row(levels)
        levelRow.distribution = .equalSpacing
        let levelTitle = NSTextField(labelWithString: "负载颜色阈值")
        levelTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        return page([
            heading("采样"), group([numberRow("采样间隔", interval, unit: "秒", range: Settings.intervalRange),
                                numberRow("连接与采样超时", timeout, unit: "秒", range: Settings.timeoutRange)]),
            help("采样间隔可设为 3–3600 秒，超时可设为 1–300 秒。"),
            levelTitle, group([levelRow]), help("阈值按平均负载 ÷ 逻辑核心数计算。三个阈值须依次递增。")
        ])
    }

    private func sshPage() -> NSView {
        agent.placeholderString = "自动查找 SSH_AUTH_SOCK"
        agent.setAccessibilityLabel("SSH 代理套接字路径")
        destinations.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        destinations.target = self
        destinations.action = #selector(stopProbe)
        test.target = self
        test.action = #selector(testConnection)
        outcome.font = .systemFont(ofSize: 12)
        outcome.maximumNumberOfLines = 4
        return page([heading("SSH 连接"), group([headingForField("认证代理套接字"), agent]),
                     help("留空自动查找 SSH Agent。自定义路径需以 / 或 ~/ 开头。"),
                     row([destinations, NSView(), test]), outcome])
    }

    @objc private func stopProbe() {
        let previous = probe
        probe = nil
        previous?.close()
        outcome.stringValue = ""
        test.isEnabled = !selection.isEmpty
    }

    @objc private func testConnection() {
        guard applyChanges(), let host = destinations.titleOfSelectedItem, current.hosts.contains(host), probe == nil else { return }
        let client = Collector()
        probe = client
        test.isEnabled = false
        outcome.stringValue = "连接中…"
        client.sample(host: host, timeout: current.timeout, agent: current.agent) { [weak self, weak client] result in
            guard let self, let client, self.probe === client else { return }
            self.stopProbe()
            switch result {
            case .success(let reading): self.outcome.stringValue = "连接成功  ·  \(reading.platform == "Darwin" ? "macOS" : reading.platform)  ·  \(reading.cores) 核"
            case .failure(let error): self.outcome.stringValue = error.localizedDescription
            }
        }
    }

    private func headingForField(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        return label
    }

    @objc private func updateDisplayControls() {
        let hasText = menuStyle.indexOfSelectedItem != 2
        overflow.isEnabled = hasText
        memory.isEnabled = hasText
        menuWindow.isEnabled = hasText
    }

    @objc private func reloadHosts() {
        discovered = discover()
        retainedHosts = SSHHosts.unique(retainedHosts + selection)
        filterHosts()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === search { filterHosts() }
    }

    private func filterHosts() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = SSHHosts.unique(discovered + retainedHosts)
        filteredHosts = all.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        table.reloadData()
        if filteredHosts.isEmpty {
            hostStatus.stringValue = query.isEmpty ? "未发现远程主机，可在下方手动添加。" : "没有匹配的主机。已勾选 \(selection.count) 台远程主机。"
        } else {
            hostStatus.stringValue = "已选择 \(selection.count) 台远程主机  ·  SSH 配置中共 \(discovered.count) 台"
        }
    }

    func updatePreview(_ rows: [HostRow]) {
        samples = rows
        paintMenu()
    }

    private func paintMenu() {
        let live = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
        let rows = current.orderedIDs.map { id -> HostRow in
            var row = live[id] ?? HostRow(id: id, title: "", reading: nil, error: nil)
            row.title = current.label(id)
            return row
        }
        let now = Date()
        let sorted = StatusSummary.ordered(rows, settings: current, now: now)
        let menu = StatusSummary(orderedRows: sorted, settings: current, now: now)
        preview.image = menu.image() ?? InstrumentStyle.icon("waveform.path.ecg", size: 15)
        preview.setAccessibilityLabel(menu.accessibility)
    }

    private func rebuildLists() {
        ranks.reloadData()
        paintMenu()
        let previous = destinations.titleOfSelectedItem
        destinations.removeAllItems()
        destinations.addItems(withTitles: selection)
        if let previous, selection.contains(previous) { destinations.selectItem(withTitle: previous) }
        destinations.isEnabled = !selection.isEmpty
        stopProbe()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === ranks ? current.orderedIDs.count : filteredHosts.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { tableView === ranks }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === ranks, current.orderedIDs.indices.contains(row) else { return nil }
        let p = NSPasteboardItem()
        p.setString(current.orderedIDs[row], forType: pasteType)
        return p
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard tableView === ranks, info.draggingSource as? NSTableView === ranks else { return [] }
        ranks.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard tableView === ranks, info.draggingSource as? NSTableView === ranks,
              let id = info.draggingPasteboard.string(forType: pasteType), current.orderedIDs.contains(id) else { return false }
        reorder(id, before: row)
        return true
    }

    private func reorder(_ id: String, before position: Int) {
        current.move(id, before: position)
        onApply(current)
        ranks.reloadData()
        paintMenu()
    }

    @objc private func rename(_ field: NSTextField) {
        guard let id = field.identifier?.rawValue, current.orderedIDs.contains(id) else { return }
        let label = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.stringValue = label
        guard (current.names[id] ?? "") != label else { return }
        current.names[id] = label.isEmpty ? nil : label
        onApply(current)
        paintMenu()
    }

    private func rankRow(_ index: Int) -> NSView {
        let ids = current.orderedIDs, id = ids[index]
        let holder = NSTableCellView()
        let grip = NSImageView(image: InstrumentStyle.icon("line.3.horizontal", size: 11) ?? NSImage())
        grip.contentTintColor = .tertiaryLabelColor
        let title = NSTextField(labelWithString: id == "local" ? "本机" : String(id.dropFirst(4)))
        title.lineBreakMode = .byTruncatingMiddle
        title.toolTip = title.stringValue
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let field = NSTextField(string: current.names[id] ?? "")
        field.identifier = .init(id)
        field.placeholderString = "显示简称"
        field.setAccessibilityLabel(title.stringValue + " 显示简称")
        field.target = self
        field.action = #selector(rename(_:))
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 127).isActive = true
        func arrow(_ up: Bool) -> NSButton {
            let b = TapButton(.zero, icon: up ? "chevron.up" : "chevron.down", help: up ? "上移" : "下移", size: 11) { [weak self] in
                guard let self, let i = self.current.orderedIDs.firstIndex(of: id) else { return }
                self.reorder(id, before: up ? i-1 : i+2)
            }
            b.isEnabled = up ? index > 0 : index+1 < ids.count
            b.widthAnchor.constraint(equalToConstant: 23).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return b
        }
        let stack = row([grip, title, NSView(), field, arrow(true), arrow(false)])
        stack.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(stack)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -5), stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: stack.leadingAnchor), line.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: holder.bottomAnchor)])
        return holder
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === ranks { return rankRow(row) }
        let host = filteredHosts[row]
        let id = NSUserInterfaceItemIdentifier("hostCheckbox")
        let button = tableView.makeView(withIdentifier: id, owner: self) as? NSButton
            ?? NSButton(checkboxWithTitle: host, target: self, action: #selector(toggleHost(_:)))
        button.identifier = id
        button.title = host
        button.state = selection.contains { SSHHosts.key($0) == SSHHosts.key(host) } ? .on : .off
        return button
    }

    @objc private func toggleHost(_ button: NSButton) {
        let key = SSHHosts.key(button.title)
        if button.state == .on {
            if !selection.contains(where: { SSHHosts.key($0) == key }) { selection.append(button.title) }
        } else {
            selection.removeAll { SSHHosts.key($0) == key }
        }
        filterHosts()
        changed()
    }

    @objc private func addHost() {
        let host = manual.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SSHHosts.isValid(host) else {
            showIssue("请输入有效的主机别名、IP 地址或 user@host。", on: .hosts, field: manual)
            return
        }
        selection = SSHHosts.unique(selection + [host])
        retainedHosts = SSHHosts.unique(retainedHosts + [host])
        manual.stringValue = ""
        search.stringValue = ""
        notice.stringValue = ""
        notice.textColor = .secondaryLabelColor
        filterHosts()
        changed()
    }

    private var focusingError = false
    private func showIssue(_ message: String, on page: Page, field: NSTextField) {
        guard !focusingError else { return }
        focusingError = true
        defer { focusingError = false }
        tabs.selectTabViewItem(at: page.rawValue)
        notice.stringValue = message
        notice.textColor = .systemRed
        window?.makeFirstResponder(field)
        field.selectText(nil)
        NSAccessibility.post(element: notice, notification: .valueChanged)
    }

    private func integer(_ field: NSTextField, range: ClosedRange<Int>, name: String, unit: String, page: Page) -> Int? {
        guard let number = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), range.contains(number) else {
            showIssue("\(name)须为 \(range.lowerBound)–\(range.upperBound) \(unit)的整数。", on: page, field: field)
            return nil
        }
        return number
    }

    @objc private func changed() {
        updateDisplayControls()
        _ = applyChanges()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard !focusingError, let field = notification.object as? NSTextField, field !== search else { return }
        if field.action == #selector(rename(_:)) { rename(field) }
        else if field !== manual { changed() }
    }

    @objc private func finish() {
        if !manual.stringValue.isEmpty {
            showIssue("请先点“添加并勾选”确认主机，或清空输入框。", on: .hosts, field: manual)
            return
        }
        if applyChanges() { close() }
    }

    private func applyChanges() -> Bool {
        guard let interval = integer(interval, range: Settings.intervalRange, name: "采样间隔", unit: "秒", page: .sampling),
              let timeout = integer(timeout, range: Settings.timeoutRange, name: "超时时间", unit: "秒", page: .sampling) else { return false }
        guard let count = Int(hostLimit.stringValue.trimmingCharacters(in: .whitespaces)), count > 0 else {
            showIssue("显示台数须为大于零的整数。", on: .display, field: hostLimit)
            return false
        }
        var levels: [Double] = []
        for field in thresholds {
            guard let value = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), value.isFinite, value > (levels.last ?? 0) else {
                showIssue("颜色阈值须为三个依次递增的正数。", on: .sampling, field: field)
                return false
            }
            levels.append(value)
        }
        let path = agent.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Settings.validAgent(path) else {
            showIssue("请输入以 / 或 ~/ 开头的套接字路径，或留空自动查找。", on: .ssh, field: agent)
            return false
        }
        var result = Settings(hosts: selection, localEnabled: local.state == .on, interval: interval, timeout: timeout,
                              thresholds: levels, showMemory: memory.state == .on,
                              menuWindow: menuWindow.indexOfSelectedItem, agent: (path as NSString).expandingTildeInPath,
                              menuStyle: menuStyle.indexOfSelectedItem, menuHostLimit: count,
                              showOverflow: overflow.state == .on, menuOrder: MenuOrder(rawValue: order.indexOfSelectedItem) ?? .fixed)
        notice.stringValue = ""
        result.names = current.names
        result.ranking = current.ranking
        if result != current {
            let rebuild = result.hosts != current.hosts || result.localEnabled != current.localEnabled
            if result.agent != current.agent || result.timeout != current.timeout { stopProbe() }
            current = result
            onApply(result)
            if rebuild { rebuildLists() } else { paintMenu() }
        }
        return true
    }
}