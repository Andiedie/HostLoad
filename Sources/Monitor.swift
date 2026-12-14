import Foundation
import OSLog

private let sampleLog = Logger(subsystem: "fun.ssoo.HostLoad", category: "sampling")

private enum Target: Hashable {
    case local
    case ssh(String)

    var host: String? {
        if case let .ssh(name) = self { return name }
        return nil
    }
    var id: String { host.map { "ssh:\($0)" } ?? "local" }
    var title: String { host ?? "本机" }
}

private struct HostState {
    var reading: Reading?
    var hasContinuousSample = false
    var previousLoads: [Double]?
    var error: String?
    var failures = 0
    var retryAfter = Date.distantPast
}

/// All mutations occur on the main queue. Only selected targets own sampler resources.
final class Monitor {
    private let collector = Collector()
    private var settings: Settings
    private var targets: [Target] = []
    private var states: [Target: HostState] = [:]
    private var queued: [Target] = []
    private var pending: [Target: UUID] = [:]
    private var timer: DispatchSourceTimer?
    private var updateWork: DispatchWorkItem?
    private var suspended = true
    var onChange: (([HostRow], Settings) -> Void)?

    init(settings: Settings) {
        self.settings = settings
        setTargets()
    }

    private func setTargets() {
        let selected: [Target] = (settings.localEnabled ? [.local] : []) + settings.hosts.map(Target.ssh)
        let removed = Set(targets).subtracting(selected)
        targets = selected
        queued.removeAll { removed.contains($0) }
        for target in removed {
            pending.removeValue(forKey: target)
            states.removeValue(forKey: target)
            collector.cancel(host: target.host)
        }
        for target in selected where states[target] == nil { states[target] = HostState() }
    }

    func apply(_ updated: Settings) {
        let previous = settings
        settings = updated
        setTargets()
        let resetSSH = updated.agent != previous.agent || updated.timeout != previous.timeout
        if resetSSH {
            queued.removeAll()
            for target in targets where target.host != nil {
                pending.removeValue(forKey: target)
                collector.cancel(host: target.host)
            }
        }
        for target in targets where previous.interval != updated.interval || (resetSSH && target.host != nil) {
            markGap(target)
        }
        if !suspended {
            if updated.interval != previous.interval || timer == nil || targets.isEmpty { schedule() }
            if previous.hosts != updated.hosts || previous.localEnabled != updated.localEnabled || previous.agent != updated.agent || previous.timeout != updated.timeout || previous.interval != updated.interval {
                refresh(force: true)
            }
        }
        publish()
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        schedule()
        refresh(force: true)
        publish()
    }

    func suspend() {
        suspended = true
        timer?.cancel()
        timer = nil
        queued.removeAll()
        pending.removeAll()
        updateWork?.cancel()
        updateWork = nil
        for target in targets { markGap(target) }
        collector.close()
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard !targets.isEmpty, !suspended else { return }
        let seconds = max(3, settings.interval)
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + .seconds(seconds), repeating: .seconds(seconds), leeway: .milliseconds(min(seconds * 100, 2000)))
        source.setEventHandler { [weak self] in self?.refresh() }
        timer = source
        source.resume()
    }

    func refresh(force: Bool = false, id: String? = nil) {
        guard !suspended else { return }
        let now = Date()
        for target in targets where (id == nil || target.id == id) && pending[target] == nil && !queued.contains(target) {
            if force || (states[target]?.retryAfter ?? .distantPast) <= now { queued.append(target) }
        }
        drain()
    }

    private func drain() {
        while !suspended, pending.count < 4, !queued.isEmpty {
            let target = queued.removeFirst()
            let token = UUID()
            pending[target] = token
            collector.sample(host: target.host, timeout: settings.timeout, agent: settings.agent) { [weak self] result in
                guard let self, self.pending[target] == token else { return }
                self.pending.removeValue(forKey: target)
                self.record(result, for: target)
                self.notifySoon()
                self.drain()
            }
        }
    }

    private func record(_ result: Result<Reading, Error>, for target: Target) {
        let now = Date()
        switch result {
        case .success(var reading):
            let old = states[target]?.reading
            if old == nil || states[target]?.error != nil {
                sampleLog.notice("Sampling ready: \(target.host == nil ? "local" : "ssh", privacy: .public) \(reading.platform, privacy: .public) · \(target.title, privacy: .private)")
            }
            if let old, reading.date.timeIntervalSince(old.date) > Double(settings.interval) * 2.5 {
                markGap(target)
            }
            if states[target]?.hasContinuousSample != true || old.map({ reading.date <= $0.date }) == true {
                reading.swapOutBytesPerSecond = nil
            }
            if let old, states[target]?.hasContinuousSample == true,
               old.platform == reading.platform, old.cores == reading.cores, old.wakeIdentifier == reading.wakeIdentifier,
               reading.date > old.date, reading.date.timeIntervalSince(old.date) <= Double(settings.interval) * 1.5 {
                states[target]?.previousLoads = old.loads
            } else {
                states[target]?.previousLoads = nil
            }
            states[target]?.hasContinuousSample = true
            states[target]?.reading = reading
            states[target]?.error = nil
            states[target]?.failures = 0
            states[target]?.retryAfter = .distantPast
        case let .failure(error):
            if states[target]?.error != error.localizedDescription {
                sampleLog.notice("Sampling unavailable: \(target.title, privacy: .private) · \(error.localizedDescription, privacy: .private)")
            }
            markGap(target)
            let failures = min((states[target]?.failures ?? 0) + 1, 8)
            states[target]?.failures = failures
            let delay = min(300, settings.interval * (1 << (failures - 1)))
            states[target]?.retryAfter = now.addingTimeInterval(Double(delay))
            states[target]?.error = error.localizedDescription
        }
    }

    private func markGap(_ target: Target) {
        states[target]?.hasContinuousSample = false
        states[target]?.previousLoads = nil
        states[target]?.reading?.swapOutBytesPerSecond = nil
    }

    private func notifySoon() {
        guard updateWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.updateWork = nil; self?.publish() }
        updateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }

    func publish() {
        let rows = targets.map { target in
            let state = states[target] ?? HostState()
            return HostRow(id: target.id, title: target.title, reading: state.reading, error: state.error, previousLoads: state.previousLoads)
        }
        onChange?(rows, settings)
    }
}