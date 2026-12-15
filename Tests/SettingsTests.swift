import AppKit
import Foundation
import ServiceManagement

@main
struct SettingsTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("parts"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func fixture(_ name: String, _ contents: String) throws {
            try contents.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try fixture("config", """
        Host node build * !excluded *.corp test? # example
          HostName ignored.example
        Include = "parts/*.conf" missing.conf
        Host NODE after
        Host no\\such alias#unfinished
        Include "with space.conf"
        """)
        try fixture("with space.conf", "Host quoted-file\n")
        try fixture("parts/a.conf", "host=a b\ninclude nested\n")
        try fixture("parts/b.conf", "Host c\n")
        try fixture("nested", "Include config\nHost nested user@server fd00::1 bad;name\n")
        let discovered = SSHHosts.discover(in: directory)
        let expected = ["node", "build", "a", "b", "nested", "user@server", "fd00::1", "c", "after", "quoted-file"]
        guard discovered == expected else { print("Unexpected aliases: \(discovered)"); exit(1) }
        for host in ["lab", "jane.doe@my-host", "fd00::a", "me@[fe80::1%en0]", "::1", "test_alias"] {
            precondition(SSHHosts.isValid(host), "Rejected \(host)")
        }
        for host in ["", "-F", "a b", "a\nb", "ssh://server", "a@-o", "a@b@c", "$HOME", "a;b", "a/other", "host:22", "*", "!no", "[abc]", "[::1]:22", "::1%", "-x@server"] {
            precondition(!SSHHosts.isValid(host), "Accepted \(host)")
        }
        print("SSH alias discovery and destination validation passed")

        let suite = "HostLoad.settings-tests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        var settings = Settings.load(from: store)
        guard settings.hosts.isEmpty else { print("FAIL first launch must be local only"); exit(1) }
        precondition(settings.localEnabled && settings.interval == 15 && settings.thresholds == [0.7, 1, 1.5])
        settings.hosts = ["kept", "User@box", "user@box"]
        settings.interval = 37
        settings.showMemory = true
        settings.agent = "/tmp/agent socket"
        settings.menuWindow = 2
        settings.menuStyle = 1
        settings.menuHostLimit = 10
        settings.menuOrder = .pressureFirst
        settings.showOverflow = false
        settings.save(to: store)
        precondition(Settings.load(from: store) == settings)
        settings.hosts = []
        settings.localEnabled = false
        settings.save(to: store)
        precondition(Settings.load(from: store) == settings)
        var model = try JSONDecoder().decode(Settings.self, from: Data(#"{"hosts":["a","b"],"menuStyle":0,"menuHostLimit":7,"names":{"ssh:b":"Web"},"ranking":["ssh:b","local","ssh:b","ssh:gone"]}"#.utf8))
        precondition(model.menuStyle == 0 && model.menuHostLimit == 7 && model.names["ssh:b"] == "Web")
        precondition(model.orderedIDs == ["ssh:b", "local", "ssh:a"])
        model.move("local", before: 0)
        precondition(model.orderedIDs == ["local", "ssh:b", "ssh:a"] && model.hosts == ["a", "b"])
        model.move("local", before: 3)
        precondition(model.orderedIDs == ["ssh:b", "ssh:a", "local"])
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(model))
        precondition(model == again)
        let partial = Data(#"{"hosts":["A","a","-o","b"],"thresholds":[2,1,0],"interval":1,"menuWindow":80,"historyMinutes":30}"#.utf8)
        let decoded = try JSONDecoder().decode(Settings.self, from: partial)
        precondition(decoded.hosts == ["A", "b"] && decoded.thresholds == [0.7, 1, 1.5])
        precondition(decoded.interval == 15 && decoded.menuWindow == 0 && decoded.menuHostLimit == 4 && decoded.menuOrder == .fixed && decoded.showOverflow)
        print("Settings defaults, persistence, empty selection and migration passed")
        let key = "HostLoad.panelOrder.v1"
        for (legacy, menu, expected) in [("menu", HostOrder.pressureFirst, HostOrder.pressureFirst),
                                         ("menu", .memoryFirst, .memoryFirst), ("menu", .fixed, .fixed),
                                         ("memory", .fixed, .memoryFirst), ("name", .fixed, .name),
                                         ("load1", .fixed, .load1), ("load5", .fixed, .load5), ("load15", .fixed, .load15),
                                         ("perCore1", .fixed, .perCore1), ("perCore5", .fixed, .perCore5),
                                         ("perCore15", .fixed, .perCore15), ("fixed", .pressureFirst, .fixed)] {
            var prefs = settings
            prefs.menuOrder = menu
            prefs.save(to: store)
            store.set(legacy, forKey: key)
            let loaded = Settings.loadForApp(from: store)
            guard store.object(forKey: key) as? Int == expected.rawValue && loaded == prefs else {
                print("FAIL legacy overview order \(legacy) must resolve at upgrade, before opening the panel")
                exit(1)
            }
            prefs.menuOrder = .name
            prefs.save(to: store)
            _ = Settings.loadForApp(from: store)
            precondition(store.object(forKey: key) as? Int == expected.rawValue)
        }
        print("PASS old overview choices migrated once and remain independent")
        if CommandLine.arguments.contains("--real-discovery") {
            let aliases = SSHHosts.discover()
            precondition(aliases.allSatisfy(SSHHosts.isValid))
            print("Read user SSH configuration: \(aliases.count) concrete aliases")
        }
        if CommandLine.arguments.contains("--offscreen") { try testWindow(settings) }
    }

    @MainActor
    static func testWindow(_ settings: Settings) throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        var applied: [Settings] = []
        var loginState: SMAppService.Status = .notRegistered
        var opens = 0
        let login = LoginItem(status: { loginState }, set: { loginState = $0 ? .enabled : .notRegistered }, openSettings: { opens += 1 })
        let controller = SettingsWindow(settings: settings, discover: { [] }, login: login) { applied.append($0) }
        let window = controller.window!
        precondition(!window.isVisible)
        let content = window.contentView!
        let tabs = content.subviews.compactMap { $0 as? NSTabView }.first!
        precondition(tabs.tabViewItems.map(\.label) == ["菜单栏", "主机", "采样", "SSH"])
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        let all = views(content) + tabs.tabViewItems.compactMap(\.view).flatMap(views)
        func field(_ name: String) -> NSTextField { all.first { $0.identifier?.rawValue == name } as! NSTextField }
        func button(_ title: String) -> NSButton { all.compactMap { $0 as? NSButton }.first { $0.title == title }! }
        func click(_ button: NSButton) { _ = application.sendAction(button.action!, to: button.target, from: button) }
        let launch = button("开机启动")
        launch.state = .on
        click(launch)
        precondition(launch.state == .on && loginState == .enabled && applied.isEmpty)
        loginState = .requiresApproval
        click(launch)
        precondition(opens == 1 && launch.state == .off)
        precondition(button("测试连接").isEnabled == false)
        for size in [window.contentMinSize, NSSize(width: 820, height: 615)] {
            window.setContentSize(size)
            tabs.selectTabViewItem(at: 1)
            content.layoutSubtreeIfNeeded()
            let scroll = views(tabs.tabViewItems[1].view!).compactMap { $0 as? NSScrollView }.first!
            precondition(scroll.bounds.height >= 80 && scroll.bounds.width >= 300)
            precondition(field("manualHost").bounds.width >= 150)
        }
        let remoteList = views(tabs.tabViewItems[1].view!).compactMap { $0 as? NSTableView }.first!
        let search = all.compactMap { $0 as? NSSearchField }.first!
        func searchFor(_ text: String) {
            search.stringValue = text
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        }
        func checkbox(at index: Int) -> NSButton {
            controller.tableView(remoteList, viewFor: remoteList.tableColumns.first, row: index) as! NSButton
        }
        func labelledField(_ title: String) -> NSTextField {
            all.compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == title }!
        }
        precondition(all.compactMap { $0 as? NSTextField }.contains { $0.accessibilityLabel() == "最多显示主机" }, "Menu host limit must be user editable")
        let limit = labelledField("最多显示主机")
        let overflow = button("隐藏数量（+N）")
        let order = all.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "主机顺序" }!
        let suite = "HostLoad.sort-controls.\(UUID().uuidString)"
        let overviewStore = UserDefaults(suiteName: suite)!
        defer { overviewStore.removePersistentDomain(forName: suite) }
        let panel = DashboardPanel(onSettings: {}, onRefresh: {}, store: overviewStore)
        panel.update(rows: [], settings: settings, now: Date())
        let overview = panel.view.subviews.compactMap { $0 as? NSPopUpButton }.first!
        guard order.itemTitles == overview.itemTitles, !order.itemTitles.contains("跟随菜单栏"),
              order.itemTitles.contains("内存压力或高负载优先"), order.itemTitles.contains("15 分钟每核负载 ↓") else {
            print("FAIL menu bar and overview must offer identical concrete sort rules")
            exit(1)
        }
        precondition(limit.integerValue == 10 && overflow.state == .off && order.titleOfSelectedItem == "内存压力或高负载优先")
        guard order.toolTip?.contains("15 分钟") == true, order.toolTip?.contains("每核负载") == true else {
            print("FAIL explain the active high-load period in place")
            exit(1)
        }
        tabs.selectTabViewItem(at: 0)
        content.layoutSubtreeIfNeeded()
        precondition(order.cell!.cellSize.width <= order.frame.width)
        for rule in HostOrder.allCases {
            order.selectItem(withTitle: rule.title)
            click(order)
            precondition(applied.last?.menuOrder == rule)
            precondition(overview.titleOfSelectedItem == "固定顺序")
        }
        order.selectItem(withTitle: "内存压力或高负载优先")
        click(order)
        applied.removeAll()
        for invalid in ["0", "-4", "1.5"] {
            limit.stringValue = invalid
            click(button("完成"))
            precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "菜单栏")
        }
        limit.stringValue = "7"
        overflow.state = .on
        order.selectItem(withTitle: "内存压力优先")
        precondition(!all.compactMap { $0 as? NSTextField }.contains { $0.accessibilityLabel() == "趋势图时长" })
        field("interval").stringValue = "2"
        click(button("完成"))
        precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "采样")
        field("interval").stringValue = "93"
        field("manualHost").stringValue = "tester@dev-box"
        click(button("完成"))
        guard applied.allSatisfy({ $0.hosts.isEmpty }) && tabs.selectedTabViewItem?.label == "主机" else {
            print("Unconfirmed manual entry was submitted")
            exit(1)
        }
        click(button("添加并勾选"))
        precondition(applied.filter({ !$0.hosts.isEmpty }).count == 1 && applied.last?.hosts == ["tester@dev-box"] && button("测试连接").isEnabled)
        let names = views(tabs.tabViewItems[0].view!).compactMap { $0 as? NSTableView }.first!
        let row = controller.tableView(names, viewFor: names.tableColumns.first, row: 0)!
        let nick = views(row).compactMap { $0 as? NSTextField }.first { $0.isEditable }!
        nick.stringValue = "Builder"
        _ = application.sendAction(nick.action!, to: nick.target, from: nick)
        precondition(applied.last?.names["ssh:tester@dev-box"] == "Builder")
        searchFor("tester@dev-box")
        click(button("重新读取配置"))
        precondition(remoteList.numberOfRows == 1 && checkbox(at: 0).state == .on)
        let toggle = checkbox(at: 0)
        toggle.state = .off
        click(toggle)
        precondition(checkbox(at: 0).state == .off)
        toggle.state = .on
        click(toggle)
        searchFor("no matching alias can have spaces")
        precondition(remoteList.numberOfRows == 0)
        let previous = applied.count
        labelledField("高负载阈值").stringValue = "0.6"
        click(button("完成"))
        precondition(applied.count == previous && tabs.selectedTabViewItem?.label == "采样")
        labelledField("高负载阈值").stringValue = "1.1"
        labelledField("SSH 代理套接字路径").stringValue = "relative/path"
        click(button("完成"))
        precondition(applied.count == previous && tabs.selectedTabViewItem?.label == "SSH")
        labelledField("SSH 代理套接字路径").stringValue = ""
        click(button("完成"))
        let final = applied.last!
        precondition(applied.count == previous + 1 && final.interval == 93 && final.hosts == ["tester@dev-box"])
        precondition(final.agent.isEmpty && final.thresholds == [0.7, 1.1, 1.5])
        precondition(final.menuHostLimit == 7 && final.showOverflow && final.menuOrder == .memoryFirst)
        precondition(!window.isVisible)
        print("PASS settings validation, login item approval, nicknames and live changes")
    }
}