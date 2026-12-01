import AppKit
import Foundation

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
        Host mini mason * !excluded *.corp test? # example
          HostName ignored.example
        Include = "parts/*.conf" missing.conf
        Host MINI after
        Host no\\such alias#unfinished
        Include "with space.conf"
        """)
        try fixture("with space.conf", "Host quoted-file\n")
        try fixture("parts/a.conf", "host=a b\ninclude nested\n")
        try fixture("parts/b.conf", "Host c\n")
        try fixture("nested", "Include config\nHost nested user@server fd00::1 bad;name\n")
        let discovered = SSHHosts.discover(in: directory)
        let expected = ["mini", "mason", "a", "b", "nested", "user@server", "fd00::1", "c", "after", "quoted-file"]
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
        var settings = Settings.load(from: store, discovered: ["unselected", "mason", "MINI"])
        precondition(settings.hosts == ["MINI", "mason"])
        precondition(settings.localEnabled && settings.interval == 15 && settings.thresholds == [0.7, 1, 1.5])
        precondition(Settings.load(from: store, discovered: ["other"]).hosts.isEmpty)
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
        precondition(Settings.load(from: store, discovered: ["mini"]) == settings)
        settings.hosts = []
        settings.localEnabled = false
        settings.save(to: store)
        precondition(Settings.load(from: store, discovered: ["mini"]) == settings)
        let partial = Data(#"{"hosts":["A","a","-o","b"],"thresholds":[2,1,0],"interval":1,"menuWindow":80,"historyMinutes":30}"#.utf8)
        let decoded = try JSONDecoder().decode(Settings.self, from: partial)
        precondition(decoded.hosts == ["A", "b"] && decoded.thresholds == [0.7, 1, 1.5])
        precondition(decoded.interval == 15 && decoded.menuWindow == 0 && decoded.menuHostLimit == 4 && decoded.menuOrder == .fixed && decoded.showOverflow)
        print("Settings defaults, persistence, empty selection and migration passed")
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
        let controller = SettingsWindow(settings: settings) { applied.append($0) }
        let window = controller.window!
        precondition(!window.isVisible)
        let content = window.contentView!
        let tabs = content.subviews.compactMap { $0 as? NSTabView }.first!
        precondition(tabs.tabViewItems.map(\.label) == ["主机", "采样", "显示", "SSH"])
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
        let all = views(content) + tabs.tabViewItems.compactMap(\.view).flatMap(views)
        func field(_ name: String) -> NSTextField { all.first { $0.identifier?.rawValue == name } as! NSTextField }
        func button(_ title: String) -> NSButton { all.compactMap { $0 as? NSButton }.first { $0.title == title }! }
        func click(_ button: NSButton) { _ = application.sendAction(button.action!, to: button.target, from: button) }
        for size in [window.contentMinSize, NSSize(width: 820, height: 615)] {
            window.setContentSize(size)
            tabs.selectTabViewItem(at: 0)
            content.layoutSubtreeIfNeeded()
            let scroll = all.compactMap { $0 as? NSScrollView }.first!
            precondition(scroll.bounds.height >= 80 && scroll.bounds.width >= 300)
            precondition(field("manualHost").bounds.width >= 150)
        }
        let remoteList = all.compactMap { $0 as? NSTableView }.first!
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
        let overflow = button("显示隐藏主机数（+N）")
        let order = all.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "主机顺序" }!
        precondition(limit.integerValue == 10 && overflow.state == .off && order.indexOfSelectedItem == MenuOrder.pressureFirst.rawValue)
        for invalid in ["0", "-4", "1.5"] {
            limit.stringValue = invalid
            click(button("应用并关闭"))
            precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "显示")
        }
        limit.stringValue = "7"
        overflow.state = .on
        order.selectItem(at: MenuOrder.memoryFirst.rawValue)
        precondition(!all.compactMap { $0 as? NSTextField }.contains { $0.accessibilityLabel() == "趋势图时长" })
        field("interval").stringValue = "2"
        click(button("应用并关闭"))
        precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "采样")
        field("interval").stringValue = "93"
        field("manualHost").stringValue = "tester@dev-box"
        click(button("应用并关闭"))
        guard applied.isEmpty else {
            print("Unconfirmed manual entry was submitted")
            exit(1)
        }
        click(button("添加并勾选"))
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
        labelledField("高负载阈值").stringValue = "0.6"
        click(button("应用并关闭"))
        precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "显示")
        labelledField("高负载阈值").stringValue = "1.1"
        labelledField("SSH 代理套接字路径").stringValue = "relative/path"
        click(button("应用并关闭"))
        precondition(applied.isEmpty && tabs.selectedTabViewItem?.label == "SSH")
        labelledField("SSH 代理套接字路径").stringValue = ""
        click(button("应用并关闭"))
        precondition(applied.count == 1 && applied[0].interval == 93 && applied[0].hosts == ["tester@dev-box"])
        precondition(applied[0].agent.isEmpty && applied[0].thresholds == [0.7, 1.1, 1.5])
        precondition(applied[0].menuHostLimit == 7 && applied[0].showOverflow && applied[0].menuOrder == .memoryFirst)
        click(button("取消"))
        precondition(applied.count == 1 && !window.isVisible)
        print("Offscreen settings controls, input validation, Apply and Cancel passed")
    }
}