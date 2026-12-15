import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings = Settings.loadForApp()
    private lazy var monitor = Monitor(settings: settings)
    private var dashboard: Dashboard?
    private var latest: [HostRow] = []
    private var preferences: SettingsWindow?
    private var settingsCloseObserver: NSObjectProtocol?
    private var powerObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let dashboard = Dashboard(onSettings: { [weak self] in self?.showSettings() },
                                  onRefresh: { [weak self] in self?.monitor.refresh(force: true) },
                                  onQuit: { NSApp.terminate(nil) })
        dashboard.onHost = { [weak self] id in self?.monitor.refresh(force: true, id: id) }
        self.dashboard = dashboard
        monitor.onChange = { [weak self] rows, settings in
            self?.latest = rows
            self?.dashboard?.update(rows: rows, settings: settings)
            self?.preferences?.updatePreview(rows)
        }
        let notifications = NSWorkspace.shared.notificationCenter
        powerObservers.append(notifications.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.monitor.suspend() })
        powerObservers.append(notifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.monitor.resume() })
        monitor.resume()
        if CommandLine.arguments.contains("--settings") { showSettings() }
    }

    @objc private func showSettings() {
        if NSApp.mainMenu == nil { installMainMenu() }
        if preferences?.window?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            preferences?.window?.makeKeyAndOrderFront(nil)
            return
        }
        preferences = SettingsWindow(settings: settings, rows: latest) { [weak self] newSettings in
            guard let self else { return }
            self.settings = newSettings
            newSettings.save()
            self.monitor.apply(newSettings)
        }
        if let old = settingsCloseObserver { NotificationCenter.default.removeObserver(old) }
        if let window = preferences?.window {
            settingsCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                guard let self else { return }
                if let token = self.settingsCloseObserver { NotificationCenter.default.removeObserver(token) }
                self.settingsCloseObserver = nil
                self.preferences = nil
            }
        }
        preferences?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        preferences?.window?.makeKeyAndOrderFront(nil)
    }

    private func installMainMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "HostLoad")
        appMenu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "退出 HostLoad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        bar.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        for (title, action, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editItem.submenu = editMenu
        bar.addItem(editItem)
        NSApp.mainMenu = bar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { dashboard?.showPanel() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in powerObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        monitor.suspend()
    }
}

// Also supports a one-off reading without starting the menu bar or its refresh timer.
private func snapshot() -> Int32 {
    let settings = Settings.load()
    let hosts: [String?] = (settings.localEnabled ? [nil] : []) + settings.hosts.map { Optional($0) }
    guard !hosts.isEmpty else { print("未选择主机"); return 0 }
    let collector = Collector()
    var resultLines = Array(repeating: "", count: hosts.count)
    var next = 0
    var active = 0
    var finished = 0
    var failed = false
    func sampleNext() {
        while next < hosts.count, active < 4 {
            let index = next
            next += 1
            active += 1
            let host = hosts[index]
            collector.sample(host: host, timeout: settings.timeout, agent: settings.agent) { result in
                let name = host ?? "本机"
                switch result {
                case let .success(r):
                    let values = r.loads.map { String(format: "%.2f", $0) }.joined(separator: "\t")
                    let memory: String
                    if r.platform == "Darwin" {
                        let level = r.pressure.flatMap { [1: "正常", 2: "警告", 4: "严重"][$0] } ?? "未知"
                        memory = level + " · " + r.compressorDescription
                    } else {
                        let pressure = r.psi.map { String(format: "PSI %.2f%% (60s)", $0) } ?? "PSI 不可用"
                        memory = pressure + " · " + r.capacityDescription
                    }
                    resultLines[index] = "\(name)\t\(values)\t\(memory)"
                case let .failure(error):
                    failed = true
                    resultLines[index] = "\(name)\t—\t—\t—\t\(error.localizedDescription)"
                }
                active -= 1
                finished += 1
                sampleNext()
            }
        }
    }
    sampleNext()
    while finished < hosts.count { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    collector.close()
    print((["主机\t1m\t5m\t15m\t内存压力"] + resultLines).joined(separator: "\n"))
    return failed ? 1 : 0
}

if CommandLine.arguments.contains("--snapshot") { exit(snapshot()) }
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate
application.run()