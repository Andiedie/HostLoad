import AppKit
import Darwin
import Foundation

enum MenuOrder: Int, Codable, CaseIterable {
    case fixed, memoryFirst, pressureFirst

    var title: String {
        switch self {
        case .fixed: return "固定顺序"
        case .memoryFirst: return "内存压力优先"
        case .pressureFirst: return "内存压力或高负载优先"
        }
    }
}

struct Settings: Codable, Equatable {
    var hosts: [String] = []
    var localEnabled = true
    var interval = 15
    var timeout = 8
    var thresholds = [0.7, 1.0, 1.5]
    var showMemory = true
    var menuWindow = 0
    var agent = ""
    var menuStyle = 0
    var menuHostLimit = 4
    var showOverflow = true
    var menuOrder = MenuOrder.fixed

    fileprivate static let intervalRange = 3...3600
    fileprivate static let timeoutRange = 1...300
    private static let storageKey = "HostLoad.settings.v1"

    static func load() -> Settings { load(from: .standard, discovered: SSHHosts.discover()) }

    static func load(from store: UserDefaults, discovered: @autoclosure () -> [String]) -> Settings {
        if let data = store.data(forKey: storageKey) {
            return (try? JSONDecoder().decode(Settings.self, from: data)) ?? Settings()
        }
        let names = discovered()
        var settings = Settings()
        settings.hosts = ["mini", "mason"].compactMap { preferred in
            names.first { $0.caseInsensitiveCompare(preferred) == .orderedSame }
        }
        return settings
    }

    func save() { save(to: .standard) }

    func save(to store: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.storageKey) }
    }

    fileprivate static func validThresholds(_ values: [Double]) -> Bool {
        values.count == 3 && values.allSatisfy { $0.isFinite && $0 > 0 } && values[0] < values[1] && values[1] < values[2]
    }

    fileprivate static func validAgent(_ path: String) -> Bool {
        path.isEmpty || ((path.hasPrefix("/") || path.hasPrefix("~/")) && path.rangeOfCharacter(from: .controlCharacters) == nil)
    }
}

extension Settings {
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hosts = SSHHosts.unique((try? values.decode([String].self, forKey: .hosts)) ?? [])
        localEnabled = (try? values.decode(Bool.self, forKey: .localEnabled)) ?? localEnabled
        showMemory = (try? values.decode(Bool.self, forKey: .showMemory)) ?? showMemory
        func integer(_ key: CodingKeys, in range: ClosedRange<Int>, fallback: Int) -> Int {
            guard let value = try? values.decode(Int.self, forKey: key), range.contains(value) else { return fallback }
            return value
        }
        interval = integer(.interval, in: Self.intervalRange, fallback: interval)
        timeout = integer(.timeout, in: Self.timeoutRange, fallback: timeout)
        menuWindow = integer(.menuWindow, in: 0...2, fallback: menuWindow)
        menuStyle = integer(.menuStyle, in: 0...2, fallback: menuStyle)
        menuHostLimit = integer(.menuHostLimit, in: 1...Int.max, fallback: menuHostLimit)
        showOverflow = (try? values.decode(Bool.self, forKey: .showOverflow)) ?? showOverflow
        menuOrder = (try? values.decode(MenuOrder.self, forKey: .menuOrder)) ?? menuOrder
        if let custom = try? values.decode([Double].self, forKey: .thresholds), Self.validThresholds(custom) { thresholds = custom }
        if let path = try? values.decode(String.self, forKey: .agent), Self.validAgent(path) { agent = path }
    }
}

enum SSHHosts {
    private static let nameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    static func isValid(_ value: String) -> Bool {
        let parts = value.components(separatedBy: "@")
        guard parts.count <= 2, let host = parts.last, !host.isEmpty, !host.hasPrefix("-") else { return false }
        if parts.count == 2 {
            let user = parts[0]
            guard !user.isEmpty, !user.hasPrefix("-"),
                  user.unicodeScalars.allSatisfy(nameCharacters.union(CharacterSet(charactersIn: "+")).contains) else { return false }
        }
        if host.contains(":") {
            let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            let components = literal.components(separatedBy: "%")
            guard components.count <= 2, !components[0].utf8.contains(0) else { return false }
            if components.count == 2 {
                guard !components[1].isEmpty, components[1].unicodeScalars.allSatisfy(nameCharacters.contains) else { return false }
            }
            var address = in6_addr()
            return inet_pton(AF_INET6, components[0], &address) == 1
        }
        return host.unicodeScalars.allSatisfy(nameCharacters.contains)
    }

    // SSH compares host aliases case-insensitively. Remote account names retain their case.
    fileprivate static func key(_ destination: String) -> String {
        guard let separator = destination.firstIndex(of: "@") else { return destination.lowercased() }
        return String(destination[...separator]) + destination[destination.index(after: separator)...].lowercased()
    }

    fileprivate static func unique(_ destinations: [String]) -> [String] {
        var seen = Set<String>()
        return destinations.filter { isValid($0) && seen.insert(key($0)).inserted }
    }

    static func discover() -> [String] {
        discover(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh"))
    }

    static func discover(in directory: URL) -> [String] {
        var aliases = [String]()
        var shallowestVisit = [String: Int]()

        func readConfig(_ file: URL, depth: Int) {
            let path = file.standardizedFileURL.resolvingSymlinksInPath().path
            guard depth <= 16, depth < (shallowestVisit[path] ?? Int.max) else { return }
            shallowestVisit[path] = depth
            guard (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                let start = line.drop(while: \.isWhitespace)
                let keyword = start.prefix { !$0.isWhitespace && $0 != "=" }.lowercased()
                guard keyword == "host" || keyword == "include" else { continue }
                var rest = start.dropFirst(keyword.count).drop(while: \.isWhitespace)
                if rest.first == "=" { rest = rest.dropFirst() }
                let arguments = words(rest)
                if keyword == "host" {
                    aliases.append(contentsOf: arguments)
                } else {
                    for pattern in arguments {
                        let expanded = (pattern as NSString).expandingTildeInPath
                        let absolute = expanded.hasPrefix("/") ? expanded : directory.appendingPathComponent(expanded).path
                        for match in matching(absolute) { readConfig(URL(fileURLWithPath: match), depth: depth + 1) }
                    }
                }
            }
        }
        readConfig(directory.appendingPathComponent("config"), depth: 0)
        return unique(aliases)
    }

    private static func matching(_ pattern: String) -> [String] {
        var matches = glob_t()
        defer { globfree(&matches) }
        guard glob(pattern, 0, nil, &matches) == 0, let paths = matches.gl_pathv else { return [] }
        return (0..<Int(matches.gl_pathc)).compactMap { paths[$0].map { String(cString: $0) } }
    }

    private static func words(_ text: Substring) -> [String] {
        var result = [String]()
        var word = ""
        var started = false
        var escaped = false
        var quote: Character?
        for character in text {
            if escaped {
                if !character.isWhitespace && character != "\\" && character != "\"" && character != "'" {
                    word.append("\\")
                }
                word.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                started = true
            } else if let current = quote {
                if character == current { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == "#" && !started {
                break
            } else if character.isWhitespace {
                if started { result.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        guard quote == nil, !escaped else { return [] }
        if started { result.append(word) }
        return result.filter { !$0.isEmpty }
    }
}

private final class PreferenceCategoryButton: NSButton {
    let symbolName: String
    init(title: String, symbol: String, index: Int, target: AnyObject, action: Selector) {
        symbolName = symbol
        super.init(frame: .zero)
        self.title = title; self.target = target; self.action = action; self.tag = index
        isBordered = false
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel(title)
        heightAnchor.constraint(equalToConstant: 34).isActive = true
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let chosen = state == .on
        if chosen || isHighlighted {
            (chosen ? InstrumentStyle.accentWash : InstrumentStyle.inset).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        let color = chosen ? InstrumentStyle.accent : NSColor.secondaryLabelColor
        let image = InstrumentStyle.icon(symbolName, size: 15)?.withSymbolConfiguration(.init(hierarchicalColor: color))
        if let image {
            let size = image.size
            image.draw(in: NSRect(x: 20 - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
        }
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: chosen ? .semibold : .medium), .foregroundColor: chosen ? InstrumentStyle.accent : NSColor.labelColor])
        text.draw(at: NSPoint(x: 37, y: floor(bounds.midY - text.size().height / 2)))
    }
}

final class SettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTabViewDelegate {
    private enum Page: Int { case hosts, sampling, display, ssh }

    private let onApply: (Settings) -> Void
    private var selection: [String]
    private var discovered: [String] = []
    private var retainedHosts: [String]
    private var filteredHosts: [String] = []
    private let tabs = NSTabView()
    private var categories = [PreferenceCategoryButton]()
    private var preferredHostHeight: CGFloat = 495
    private let local = NSButton(checkboxWithTitle: "监控本机", target: nil, action: nil)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let manual = NSTextField()
    private let hostStatus = NSTextField(labelWithString: "")
    private let interval = NSTextField()
    private let timeout = NSTextField()
    private let agent = NSTextField()
    private let hostLimit = NSTextField()
    private let overflow = NSButton(checkboxWithTitle: "显示隐藏主机数（+N）", target: nil, action: nil)
    private let order = NSPopUpButton()
    private let menuWindow = NSPopUpButton()
    private let menuStyle = NSPopUpButton()
    private let memory = NSButton(checkboxWithTitle: "在菜单栏显示内存压力", target: nil, action: nil)
    private let thresholds = (0..<3).map { _ in NSTextField() }
    private let notice = NSTextField(wrappingLabelWithString: "")

    init(settings: Settings, onApply: @escaping (Settings) -> Void) {
        self.onApply = onApply
        selection = SSHHosts.unique(settings.hosts)
        retainedHosts = selection
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 495),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "HostLoad 设置"
        window.contentMinSize = NSSize(width: 660, height: 465)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("HostLoad.SettingsWindow")
        if !window.setFrameUsingName("HostLoad.SettingsWindow") { window.center() }
        preferredHostHeight = max(465, window.contentView?.frame.height ?? 495)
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
        menuStyle.addItems(withTitles: ["主机名与负载数值", "紧凑", "仅图标"])
        menuStyle.selectItem(at: settings.menuStyle)
        menuStyle.target = self
        menuStyle.action = #selector(updateDisplayControls)
        updateDisplayControls()
        buildWindow()
        reloadHosts()
    }

    required init?(coder: NSCoder) { nil }

    private func buildWindow() {
        guard let root = window?.contentView else { return }
        let rail = Surface(InstrumentStyle.canvas)
        let area = Surface(InstrumentStyle.card)
        let brand = NSTextField(labelWithString: "HostLoad")
        brand.font = .systemFont(ofSize: 16, weight: .bold)
        let mark = HostLoadMark()
        mark.widthAnchor.constraint(equalToConstant: 26).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let brandRow = row([mark, brand])
        let names = ["主机", "采样", "显示", "SSH"]
        let symbols = ["desktopcomputer", "waveform.path.ecg", "menubar.rectangle", "terminal"]
        categories = names.enumerated().map { i, name in PreferenceCategoryButton(title: name, symbol: symbols[i], index: i, target: self, action: #selector(selectCategory(_:))) }
        let navigation = NSStackView(views: categories)
        navigation.orientation = .vertical
        navigation.alignment = .leading
        navigation.spacing = 3
        for button in categories { button.widthAnchor.constraint(equalTo: navigation.widthAnchor).isActive = true }
        tabs.tabViewType = .noTabsNoBorder
        tabs.drawsBackground = false
        addTab("主机", view: hostsPage())
        addTab("采样", view: samplingPage())
        addTab("显示", view: displayPage())
        addTab("SSH", view: sshPage())
        tabs.delegate = self
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelChanges))
        cancel.keyEquivalent = "\u{1b}"
        let apply = NSButton(title: "应用并关闭", target: self, action: #selector(applyChanges))
        apply.keyEquivalent = "\r"
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        notice.textColor = .secondaryLabelColor
        notice.maximumNumberOfLines = 2
        let buttons = row([cancel, apply])
        for view in [area, rail, brandRow, navigation, tabs, notice, buttons] as [NSView] {
            root.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: root.leadingAnchor), rail.topAnchor.constraint(equalTo: root.topAnchor), rail.bottomAnchor.constraint(equalTo: root.bottomAnchor), rail.widthAnchor.constraint(equalToConstant: 142),
            area.leadingAnchor.constraint(equalTo: rail.trailingAnchor), area.trailingAnchor.constraint(equalTo: root.trailingAnchor), area.topAnchor.constraint(equalTo: root.topAnchor), area.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            brandRow.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 14), brandRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            navigation.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 9), navigation.trailingAnchor.constraint(equalTo: rail.trailingAnchor, constant: -9), navigation.topAnchor.constraint(equalTo: brandRow.bottomAnchor, constant: 24),
            tabs.leadingAnchor.constraint(equalTo: area.leadingAnchor), tabs.trailingAnchor.constraint(equalTo: area.trailingAnchor), tabs.topAnchor.constraint(equalTo: area.topAnchor), tabs.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -7),
            buttons.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -22), buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -13),
            notice.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 22), notice.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8), notice.centerYAnchor.constraint(equalTo: buttons.centerYAnchor)
        ])
        tabs.selectTabViewItem(at: 0)
        updateNavigation(0)
    }

    @objc private func selectCategory(_ sender: NSButton) { tabs.selectTabViewItem(at: sender.tag) }

    func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        if tabView.selectedTabViewItem?.label == "主机", let size = window?.contentView?.frame.size {
            preferredHostHeight = max(465, size.height)
        }
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        if let tabViewItem { updateNavigation(tabView.indexOfTabViewItem(tabViewItem)) }
    }

    private func updateNavigation(_ index: Int) {
        guard categories.indices.contains(index), let window else { return }
        for button in categories {
            button.state = index == button.tag ? .on : .off
            button.setAccessibilityValue(index == button.tag ? "已选择" : "")
            button.needsDisplay = true
        }
        let minHeight: CGFloat = [465, 240, 510, 335][index]
        window.contentMinSize = NSSize(width: 660, height: minHeight)
        let height = index == 0 ? preferredHostHeight : minHeight
        let old = window.frame
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(660, window.contentRect(forFrameRect: old).width), height: height))
        frame.origin = NSPoint(x: old.minX, y: old.maxY - frame.height)
        if abs(old.height - frame.height) > 0.5 { window.setFrame(frame, display: true) }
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
        label.font = .systemFont(ofSize: 22, weight: .bold)
        return label
    }

    private func group(_ rows: [NSView]) -> NSView {
        let surface = Surface(InstrumentStyle.inset, radius: 10)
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
        table.backgroundColor = InstrumentStyle.card
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("要监控的远程主机")
        let scroll = NSScrollView()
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
        return page([heading("监控主机"), group([row([local, NSView()])]), row([search, reload]), scroll, hostStatus, row([manual, add])], fillsHeight: true)
    }

    private func samplingPage() -> NSView {
        interval.identifier = .init("interval")
        return page([
            heading("采样"),
            group([numberRow("采样间隔", interval, unit: "秒", range: Settings.intervalRange)]),
            help("可设为 3–3600 秒。所有已勾选的主机按此间隔采样。")
        ])
    }

    private func displayPage() -> NSView {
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
        hostLimit.widthAnchor.constraint(equalToConstant: 62).isActive = true
        hostLimit.alignment = .right
        hostLimit.toolTip = "输入大于零的整数。其余主机仍在面板中显示。"
        return page([
            heading("菜单栏显示"),
            group([settingsRow("显示样式", control: menuStyle), settingsRow("平均负载周期", control: menuWindow),
                   settingsRow("最多显示主机", control: hostLimit, suffix: "台"), settingsRow("主机顺序", control: order),
                   row([memory, NSView()]), row([overflow, NSView()])]),
            levelTitle, group([levelRow]),
            help("阈值按平均负载 ÷ 逻辑核心数计算。三个阈值须依次递增。")
        ])
    }

    private func sshPage() -> NSView {
        agent.placeholderString = "自动查找 SSH_AUTH_SOCK"
        agent.setAccessibilityLabel("SSH 代理套接字路径")
        return page([
            heading("SSH 连接"), group([numberRow("连接与采样超时", timeout, unit: "秒", range: Settings.timeoutRange)]),
            group([headingForField("认证代理套接字"), agent]),
            help("留空自动查找 SSH Agent。手动填写时，使用以 / 或 ~/ 开头的套接字路径。")
        ])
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
        discovered = SSHHosts.discover()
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

    func numberOfRows(in tableView: NSTableView) -> Int { filteredHosts.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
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
    }

    private func showIssue(_ message: String, on page: Page, field: NSTextField) {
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

    @objc private func applyChanges() {
        if !manual.stringValue.isEmpty {
            showIssue("请先点“添加并勾选”确认主机，或清空输入框。", on: .hosts, field: manual)
            return
        }
        guard let interval = integer(interval, range: Settings.intervalRange, name: "采样间隔", unit: "秒", page: .sampling),
              let timeout = integer(timeout, range: Settings.timeoutRange, name: "超时时间", unit: "秒", page: .ssh) else { return }
        guard let count = Int(hostLimit.stringValue.trimmingCharacters(in: .whitespaces)), count > 0 else {
            showIssue("显示台数须为大于零的整数。", on: .display, field: hostLimit)
            return
        }
        var levels: [Double] = []
        for field in thresholds {
            guard let value = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), value.isFinite, value > (levels.last ?? 0) else {
                showIssue("颜色阈值须为三个依次递增的正数。", on: .display, field: field)
                return
            }
            levels.append(value)
        }
        let path = agent.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Settings.validAgent(path) else {
            showIssue("请输入以 / 或 ~/ 开头的套接字路径，或留空自动查找。", on: .ssh, field: agent)
            return
        }
        let result = Settings(hosts: selection, localEnabled: local.state == .on, interval: interval, timeout: timeout,
                              thresholds: levels, showMemory: memory.state == .on,
                              menuWindow: menuWindow.indexOfSelectedItem, agent: (path as NSString).expandingTildeInPath,
                              menuStyle: menuStyle.indexOfSelectedItem, menuHostLimit: count,
                              showOverflow: overflow.state == .on, menuOrder: MenuOrder(rawValue: order.indexOfSelectedItem) ?? .fixed)
        onApply(result)
        close()
    }

    @objc private func cancelChanges() { close() }
}