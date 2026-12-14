import Foundation

// Isolated deterministic test doubles for the scheduler's asynchronous boundary.
struct Reading {
    let date: Date
    let platform = "Darwin"
    var loads: [Double] = [1, 2, 3]
    let wakeIdentifier: String? = nil
    let cores = 10
    let pressure: Int? = 2
    let psi: Double? = nil
    var swapOutBytesPerSecond: Double? = nil
}
struct HostRow { var id: String; var title: String; var reading: Reading?; var error: String?; var previousLoads: [Double]? = nil }
struct Settings {
    var localEnabled = false
    var hosts = ["h1", "h2", "h3", "h4", "h5", "h6"]
    var interval = 15
    var timeout = 5
    var agent = ""
}
final class Collector {
    struct Request { let host: String; let finish: (Result<Reading, Error>) -> Void }
    static var requests: [Request] = []
    static var cancelled: [String] = []
    static var closes = 0
    func sample(host: String?, timeout: Int, agent: String, completion: @escaping (Result<Reading, Error>) -> Void) {
        Self.requests.append(Request(host: host ?? "本机", finish: completion))
    }
    func cancel(host: String?) { Self.cancelled.append(host ?? "本机") }
    func close() { Self.closes += 1 }
}
@main enum MonitorTests {
    static func swapOutGaps() {
        var settings = Settings()
        settings.hosts = ["h1"]
        let monitor = Monitor(settings: settings)
        var row: HostRow?
        monitor.onChange = { rows, _ in row = rows.first }
        let start = Date()
        func finish(at offset: TimeInterval, expected: Double?) {
            let reading = Reading(date: start.addingTimeInterval(offset), swapOutBytesPerSecond: 8192)
            Collector.requests.last!.finish(.success(reading))
            monitor.publish()
            precondition(row?.reading?.swapOutBytesPerSecond == expected, "Unexpected rate at \(offset)")
            precondition(row?.previousLoads == (expected == nil ? nil : [1, 2, 3]), "Load comparison requires adjacent samples at \(offset)")
        }
        monitor.resume()
        finish(at: 0, expected: nil)
        monitor.refresh(); finish(at: 15, expected: 8192)
        monitor.refresh(); finish(at: 180, expected: nil)
        monitor.refresh(); finish(at: 195, expected: 8192)
        monitor.refresh(); finish(at: 190, expected: nil)
        settings.interval = 30; monitor.apply(settings)
        finish(at: 196, expected: nil)
        monitor.refresh(); finish(at: 226, expected: 8192)
        monitor.refresh(); Collector.requests.last!.finish(.failure(NSError(domain: "fixture", code: 1)))
        monitor.publish(); precondition(row?.reading != nil && row?.reading?.swapOutBytesPerSecond == nil)
        monitor.refresh(force: true); finish(at: 227, expected: nil)
        settings.agent = "/changed"; monitor.apply(settings); finish(at: 228, expected: nil)
        monitor.suspend(); monitor.resume(); finish(at: 229, expected: nil)
        monitor.refresh(); finish(at: 259, expected: 8192)
        monitor.suspend()
    }

    static func main() {
        var settings = Settings()
        let monitor = Monitor(settings: settings)
        var latest: [HostRow] = []
        monitor.onChange = { rows, _ in latest = rows }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
        let ok = Result<Reading, Error>.success(Reading(date: Date()))
        monitor.resume()
        precondition(Collector.requests.map(\.host) == ["h1", "h2", "h3", "h4"])
        monitor.refresh(force: true)
        precondition(Collector.requests.count == 4)
        Collector.requests[0].finish(ok)
        precondition(Collector.requests.last!.host == "h5")
        // Removing h2 while a request is in flight, then reselecting it, must ignore its old response.
        settings.hosts = ["h2"]
        monitor.apply(settings)
        let old = Collector.requests[1]
        settings.hosts = []; monitor.apply(settings)
        settings.hosts = ["h2"]; monitor.apply(settings)
        precondition(Collector.cancelled.contains("h2"))
        let current = Collector.requests.last!
        old.finish(ok); flush()
        precondition(latest.count == 1 && latest[0].reading == nil)
        current.finish(ok); flush()
        precondition(latest[0].reading?.pressure == 2 && latest[0].previousLoads == nil)
        monitor.refresh(force: true)
        Collector.requests.last!.finish(.failure(NSError(domain: "fixture", code: 1))); flush()
        precondition(latest[0].error != nil && latest[0].reading != nil && latest[0].previousLoads == nil)
        let count = Collector.requests.count
        monitor.refresh(); precondition(Collector.requests.count == count)
        monitor.refresh(force: true); precondition(Collector.requests.count == count + 1)
        monitor.suspend(); Collector.requests.last!.finish(ok); flush()
        precondition(Collector.closes == 1 && latest[0].error != nil)
        monitor.resume(); precondition(Collector.requests.count == count + 2)
        Collector.requests.last!.finish(ok); flush()
        precondition(latest[0].error == nil && latest[0].reading?.pressure == 2 && latest[0].previousLoads == nil)
        monitor.suspend()
        swapOutGaps()
        var pair = Settings()
        pair.hosts = ["alpha", "bravo"]
        let single = Monitor(settings: pair)
        single.resume()
        Collector.requests.suffix(2).forEach { $0.finish(ok) }
        let before = Collector.requests.count
        single.refresh(force: true, id: "ssh:bravo")
        single.refresh(force: true, id: "ssh:bravo")
        single.refresh(force: true, id: "ssh:removed")
        precondition(Collector.requests.count == before + 1 && Collector.requests.last?.host == "bravo")
        single.suspend()
        print("PASS concurrency limit, deduplication, deselection/reselection race, sample gap, retry, suspend/resume")
    }
}