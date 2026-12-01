// swiftc -swift-version 5 Sources/Collector.swift Tests/CollectorTests.swift -o "$TMPDIR/collector-tests"
// Run without arguments for local tests, or pass Darwin and Linux SSH aliases plus an explicit agent socket.
import Darwin
import Foundation

private struct Check: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Check(message) }
}

private func run(_ path: String, _ args: [String], directory: URL? = nil) throws -> (Int32, String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.currentDirectoryURL = directory
    p.standardOutput = pipe
    try p.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: output, as: UTF8.self))
}

private func sshChildren() throws -> Set<Int32> {
    let (status, text) = try run("/usr/bin/pgrep", ["-P", String(getpid()), "-x", "ssh"])
    try require(status == 0 || status == 1, "pgrep failed")
    return Set(text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) })
}

private func until(_ predicate: () throws -> Bool, limit: TimeInterval) throws {
    let end = ProcessInfo.processInfo.systemUptime + limit
    while try !predicate() {
        try require(ProcessInfo.processInfo.systemUptime < end, "Test deadline exceeded")
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
}

private func sample(_ collector: Collector, _ host: String?, _ socket: String = "", timeout: Int = 8,
                    afterStart: (() -> Void)? = nil) throws -> (Result<Reading, Error>, Double) {
    var result: Result<Reading, Error>?
    let start = ProcessInfo.processInfo.systemUptime
    collector.sample(host: host, timeout: timeout, agent: socket) {
        precondition(Thread.isMainThread && result == nil, "Duplicate callback or wrong queue")
        result = $0
    }
    afterStart?()
    try until({ result != nil }, limit: Double(timeout) + 3)
    return (result!, ProcessInfo.processInfo.systemUptime - start)
}

private func expectError(_ result: Result<Reading, Error>, contains: String? = nil) throws {
    guard case let .failure(error) = result else { throw Check("Expected an error") }
    if let contains { try require(error.localizedDescription.contains(contains), "Unexpected error \(error)") }
}

private func linuxFixtures() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("hostload-tests-" + UUID().uuidString)
    try fm.createDirectory(at: directory.appendingPathComponent("pressure"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    let program = "uname() { printf 'Linux\\n'; }\ngetconf() { printf '6\\n'; }\n" +
        hostLoadRemoteProgram.replacingOccurrences(of: "/proc/", with: "./") + "\ncapture\n"
    let load = directory.appendingPathComponent("loadavg")
    try "2.0 0.50 1.25 1/20 123\n".write(to: load, atomically: true, encoding: .utf8)
    func read() throws -> Reading {
        let (status, text) = try run("/bin/sh", ["-c", program], directory: directory)
        try require(status == 0, "Fixture shell failed")
        return try parseRemoteReading(text.trimmingCharacters(in: .newlines))
    }
    let meminfo = directory.appendingPathComponent("meminfo")
    try "MemTotal: 8192 kB\nMemFree: 27 kB\nMemAvailable: 1025 kB\n".write(to: meminfo, atomically: true, encoding: .utf8)
    let first = try read()
    try require(first.availableBytes == 1_049_600 && first.totalBytes == 8_388_608, "Missing MemAvailable/MemTotal bytes without PSI")
    try require(first.platform == "Linux" && first.cores == 6 && first.loads == [2, 0.5, 1.25] && first.psi == nil, "Missing PSI hid load average")
    let pressure = directory.appendingPathComponent("pressure/memory")
    try "full avg60=4.00\nsome avg300=3.33 avg10=1.11 avg60=2.22 total=1000\n".write(to: pressure, atomically: true, encoding: .utf8)
    try require(try read().psi == 2.22, "Wrong PSI field")
    try "MemAvailable: 0 kB\nMemTotal: 18446744073709551615 kB\n".write(to: meminfo, atomically: true, encoding: .utf8)
    let zero = try read()
    try require(zero.availableBytes == 0 && zero.totalBytes == nil, "Zero available or overflowing total was mishandled")
    try "MemFree: 256 kB\nMemAvailable: 3 MB\nMemTotal: 256 kB\n".write(to: meminfo, atomically: true, encoding: .utf8)
    let badUnit = try read()
    try require(badUnit.availableBytes == nil && badUnit.totalBytes == 262_144, "Wrong meminfo units or MemFree substitution")
    try fm.removeItem(at: meminfo)
    let absent = try read()
    try require(absent.psi == 2.22 && absent.availableBytes == nil && absent.totalBytes == nil, "Missing meminfo affected PSI")
    let legacy = try parseRemoteReading("HL1\tLinux\t2\t1\t2\t3\t-\t-\t4.5")
    try require(legacy.psi == 4.5 && legacy.availableBytes == nil && legacy.totalBytes == nil, "Legacy frame lost compatibility")
    try "some avg10=0.1 avg300=0.2\n".write(to: pressure, atomically: true, encoding: .utf8)
    try require(try read().psi == nil, "Missing avg60 was not nil")
    try "garbage 2.00 3.00\n".write(to: load, atomically: true, encoding: .utf8)
    try expectError(Result { try read() })
    print("Linux fixtures passed for meminfo units, missing metrics, PSI, invalid load and legacy frames")
}

private func darwinFixtures() throws {
    func capture(_ lines: String, pageSize: Int, wakeSecond: Int = 0) throws -> Reading {
        let program = """
        uname() { printf 'Darwin\\n'; }
        sysctl() {
            printf '8\\n{ 1.0 2.0 3.0 }\\n2\\n'
            case "$*" in *kern.waketime*) printf '{ sec = \(wakeSecond), usec = 1 } date\\n' ;; esac
        }
        vm_stat() { printf '%s\\n' 'Mach Virtual Memory Statistics: (page size of \(pageSize) bytes)' '\(lines)'; }
        \(hostLoadRemoteProgram)
        capture
        """
        let (status, text) = try run("/bin/sh", ["-c", program])
        try require(status == 0, "Darwin fixture shell failed")
        return try parseRemoteReading(text.trimmingCharacters(in: .newlines))
    }
    for size in [4096, 16384] {
        let reading = try capture("Pages occupied by compressor: 8.\nPageouts: 351.\nSwapouts: 17.", pageSize: size)
        try require(reading.swapOutBytes == UInt64(17 * size), "Wrong Darwin swap-out counter or page size")
        try require(reading.compressedBytes == UInt64(8 * size), "Compressor bytes changed")
        try require(reading.availableBytes == nil && reading.totalBytes == nil, "Linux metrics on Darwin")
    }
    let absent = try capture("Pageouts: 112.", pageSize: 4096)
    try require(absent.swapOutBytes == nil && absent.loads == [1, 2, 3], "Missing swapouts hid loads or used pageouts")
    let zero = try capture("Swapouts: 0.", pageSize: 16384)
    try require(zero.swapOutBytes == 0 && zero.compressedBytes == nil, "Zero swapouts depended on compressor stats")
    let tooLarge = try capture("Swapouts: 18446744073709551615.", pageSize: 16384)
    try require(tooLarge.swapOutBytes == nil, "Overflow in cumulative swap-out bytes")
    var tracker = SwapOutTracker()
    func sampleRate(_ pages: Int, wake: Int, at time: TimeInterval) throws -> Double? {
        let snapshot = try capture("Swapouts: \(pages).", pageSize: 4096, wakeSecond: wake)
        return try tracker.record(.success(snapshot), at: time).get().swapOutBytesPerSecond
    }
    try require(try sampleRate(8, wake: 20, at: 1) == nil, "First sample has a rate")
    try require(try sampleRate(9, wake: 20, at: 2) == 4096, "Missed continuous remote swapouts")
    try require(try sampleRate(13, wake: 30, at: 3) == nil, "Remote sleep with surviving SSH produced a rate")
    try require(try sampleRate(15, wake: 30, at: 4) == 8192, "Post-wake sample did not reestablish the baseline")
    print("Darwin swap-out fixtures passed for 4 KiB and 16 KiB kernel pages and remote wake")
}

private func show(_ label: String, _ reading: Reading, _ elapsed: Double) {
    func metric<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "-" }
    print(label, reading.platform, "cores=\(reading.cores) loads=\(reading.loads)",
          "pressure=\(metric(reading.pressure)) compressed=\(metric(reading.compressedBytes)) psi=\(metric(reading.psi))",
          "swapOut_B/s=\(metric(reading.swapOutBytesPerSecond)) available_B=\(metric(reading.availableBytes)) total_B=\(metric(reading.totalBytes))",
          "elapsed_ms=\(String(format: "%.2f", elapsed * 1000))")
}

private func swapOutRates() throws {
    var tracker = SwapOutTracker()
    func rate(_ bytes: UInt64?, at time: TimeInterval) throws -> Double? {
        let reading = Reading(date: Date(), platform: "Darwin", cores: 2, loads: [1, 2, 3], pressure: nil,
                              compressedBytes: nil, psi: nil, swapOutBytes: bytes)
        return try tracker.record(.success(reading), at: time).get().swapOutBytesPerSecond
    }
    let large = UInt64.max - 8192
    try require(try rate(large, at: 1) == nil, "First sample has a swap-out rate")
    try require(try rate(large + 4096, at: 1.5) == 8192, "Lost byte-delta precision or elapsed seconds")
    try require(try rate(large + 4096, at: 2) == 0, "An unchanged counter should report zero")
    try require(try rate(7, at: 3) == nil, "Counter reset produced a rate")
    try require(try rate(9, at: 4) == 2, "Reset did not establish a fresh baseline")
    try require(try rate(11, at: 4) == nil, "Zero elapsed time produced a rate")
    try require(try rate(12, at: 3) == nil, "Backwards time produced a rate")
    try require(try rate(nil, at: 5) == nil, "Missing swap counter produced a rate")
    try require(try rate(24, at: 6) == nil, "Missing counter did not break continuity")
    _ = tracker.record(.failure(Check("fixture")), at: 7)
    try require(try rate(27, at: 8) == nil, "A failed sample did not break continuity")
}

private func remoteTests(_ c: Collector, darwin: String, linux: String, socket: String) throws {
    var pids = [String: Int32]()
    for (host, platform) in [(darwin, "Darwin"), (linux, "Linux")] {
        let before = try sshChildren()
        let (result, elapsed) = try sample(c, host, socket)
        let reading = try result.get()
        try require(reading.platform == platform && reading.cores > 0 && reading.loads.count == 3, "Unexpected remote reading")
        try require(reading.swapOutBytesPerSecond == nil, "First SSH sample has a rate")
        if platform == "Darwin" {
            try require(reading.pressure != nil && reading.compressedBytes != nil && reading.swapOutBytes != nil, "Missing Darwin metrics")
            try require(reading.wakeIdentifier != nil, "Missing remote kernel wake time")
        } else {
            guard let available = reading.availableBytes, let total = reading.totalBytes else { throw Check("Missing Linux memory fields") }
            try require(total > 0 && available <= total, "Invalid live Linux memory size")
        }
        let after = try sshChildren(), added = after.subtracting(before)
        try require(added.count == 1, "Expected exactly one new SSH child")
        pids[host] = added.first
        show("\(host) explicit agent, PID \(added.first!)", reading, elapsed)
        var times = [Double]()
        for index in 0..<8 {
            let (next, dt) = try sample(c, host, socket)
            let warm = try next.get()
            if platform == "Darwin" {
                try require(warm.swapOutBytesPerSecond.map { $0.isFinite && $0 >= 0 } == true, "Missing warm Darwin rate")
            } else { try require(warm.swapOutBytesPerSecond == nil, "Darwin rate on Linux") }
            if index == 0 { show("\(host) warm", warm, dt) }
            times.append(dt)
            try require(try sshChildren() == after, "SSH was not reused")
        }
        print("\(host) 8 warm samples, same PID, mean_ms=\(String(format: "%.2f", times.reduce(0, +) / Double(times.count) * 1000))")
    }
    guard let macPID = pids[darwin], let linuxPID = pids[linux] else { throw Check("Missing SSH PID") }
    try require(kill(macPID, SIGSTOP) == 0, "Could not pause owned SSH child")
    let (timedOut, dt) = try sample(c, darwin, socket, timeout: 1)
    try expectError(timedOut, contains: "超时")
    try require(dt >= 0.9 && dt < 2.5, "Timeout outside expected window")
    try until({ try sshChildren() == [linuxPID] }, limit: 2)
    print("Established command timeout_ms=\(String(format: "%.2f", dt * 1000)); other host PID preserved")
    try require(kill(linuxPID, SIGSTOP) == 0, "Could not pause second owned SSH child")
    var busy: Result<Reading, Error>?, reselected: Result<Reading, Error>?
    let (cancelled, cancelTime) = try sample(c, linux, socket, afterStart: {
        c.sample(host: linux, timeout: 8, agent: socket) { busy = $0 }
        c.cancel(host: linux)
        c.sample(host: linux, timeout: 8, agent: socket) { reselected = $0 }
    })
    try expectError(cancelled, contains: "取消")
    try until({ busy != nil && reselected != nil }, limit: 10)
    try expectError(busy!, contains: "正在进行")
    _ = try reselected!.get()
    let newPIDs = try sshChildren()
    try require(newPIDs.count == 1 && !newPIDs.contains(linuxPID), "Reselection left the previous child alive")
    c.cancel(host: linux)
    try until({ try sshChildren().isEmpty }, limit: 2)
    print("In-flight cancel_ms=\(String(format: "%.2f", cancelTime * 1000)); immediate reselection passed; SSH child reaped")
    for host in [darwin, linux] {
        let (again, elapsed) = try sample(c, host)
        let reading = try again.get()
        try require(reading.swapOutBytesPerSecond == nil, "Reconnect inherited a rate")
        show("\(host) reselected, auto agent", reading, elapsed)
    }
    c.close()
    try until({ try sshChildren().isEmpty }, limit: 2)
    let (resumed, _) = try sample(c, darwin, socket)
    try require(try resumed.get().swapOutBytesPerSecond == nil, "Resume inherited a rate")
    c.close()
    try until({ try sshChildren().isEmpty }, limit: 2)
    print("close, resume and final SSH cleanup passed")
}

@main
private struct CollectorTests {
    static func main() throws {
        try linuxFixtures()
        try darwinFixtures()
        try swapOutRates()
        let c = Collector()
        defer { c.close() }
        let (first, dt) = try sample(c, nil)
        let local = try first.get()
        try require(local.wakeIdentifier != nil, "Missing native kernel wake time")
        try require(local.swapOutBytesPerSecond == nil, "First native sample has a rate")
        try require(local.swapOutBytes != nil && local.availableBytes == nil && local.totalBytes == nil, "Bad native memory metrics")
        try require(local.platform == "Darwin" && local.cores > 0 && local.loads.count == 3 && local.compressedBytes != nil && local.pressure != nil, "Bad native reading")
        show("local", local, dt)
        var localTimes = [Double]()
        for _ in 0..<100 {
            let (result, elapsed) = try sample(c, nil)
            try require(try result.get().swapOutBytesPerSecond.map { $0.isFinite && $0 >= 0 } == true, "Missing warm native rate")
            localTimes.append(elapsed)
        }
        print("100 native samples, median_ms=\(String(format: "%.3f", localTimes.sorted()[50] * 1000))")
        try expectError(try sample(c, nil, afterStart: { c.cancel(host: nil) }).0, contains: "取消")
        let (afterCancel, _) = try sample(c, nil)
        try require(try afterCancel.get().swapOutBytesPerSecond == nil, "Native cancel inherited a rate")
        try expectError(try sample(c, "-oProxyCommand=bad").0, contains: "无效")
        let (badHost, failureTime) = try sample(c, "hostload-test.invalid", timeout: 3)
        try expectError(badHost)
        print("Invalid DNS returned failure_ms=\(String(format: "%.2f", failureTime * 1000))")
        try until({ try sshChildren().isEmpty }, limit: 2)
        if CommandLine.arguments.count == 4 {
            try remoteTests(c, darwin: CommandLine.arguments[1], linux: CommandLine.arguments[2], socket: CommandLine.arguments[3])
        } else { try require(CommandLine.arguments.count == 1, "Usage: collector-tests [darwin-alias linux-alias agent-socket]") }
        print("Collector tests passed")
    }
}
