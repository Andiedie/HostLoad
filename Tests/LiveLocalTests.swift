import AppKit

/// Use actual local kernel metrics without reading stored settings or contacting remote hosts.
@main struct LiveLocalTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let settings = Settings()
        let monitor = Monitor(settings: settings)
        let panel = DashboardPanel(onSettings: {}, onRefresh: {})
        var successful = 0
        monitor.onChange = { rows, prefs in
            precondition(rows.count == 1 && rows[0].id == "local" && rows[0].error == nil)
            guard let r = rows[0].reading else { return }
            successful += 1
            panel.update(rows: rows, settings: prefs, now: Date())
            if successful == 1 { panel.toggle("local") }
            let scroll = panel.view.subviews.compactMap { $0 as? NSScrollView }.first!
            let table = scroll.documentView as! NSTableView
            let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true)!
            let strings = cell.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            let detail = strings.first { $0.hasPrefix("压缩") }!
            precondition(detail.contains("GiB") && (successful == 1) == detail.hasSuffix("换出 —"))
            precondition((successful == 1) == (r.swapOutBytesPerSecond == nil))
            precondition(strings.contains { $0.hasPrefix("每核负载") })
            if successful == 1 { monitor.refresh(force: true, id: "local") }
        }
        monitor.resume()
        let deadline = Date().addingTimeInterval(12)
        while successful < 2 && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
        monitor.suspend()
        precondition(successful == 2)
        print("PASS local collector → scheduler → expanded host, initial and subsequent swap rate")
    }
}
