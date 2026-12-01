import Darwin
import Foundation

struct Reading {
    let date: Date
    let platform: String
    let cores: Int
    let loads: [Double]
    /// The kernel reports normal (1), warning (2), or critical (4).
    let pressure: Int?
    let compressedBytes: UInt64?
    /// Linux memory PSI, `some` avg60, in percent.
    let psi: Double?
    /// Darwin swap-out bytes per elapsed second between consecutive valid samples.
    var swapOutBytesPerSecond: Double? = nil
    /// Linux /proc/meminfo MemAvailable and MemTotal, converted from KiB.
    var availableBytes: UInt64? = nil
    var totalBytes: UInt64? = nil
    /// Cumulative Darwin VM swapouts in bytes. Kept as an integer for exact deltas.
    var swapOutBytes: UInt64? = nil
    /// The numeric kern.waketime value distinguishes sleep within a live session.
    var wakeIdentifier: String? = nil
}

struct SwapOutTracker {
    private var previous: (bytes: UInt64, uptime: TimeInterval, wake: String?)?

    mutating func record(_ result: Result<Reading, Error>, at uptime: TimeInterval) -> Result<Reading, Error> {
        guard case .success(var reading) = result, let bytes = reading.swapOutBytes else {
            previous = nil
            return result
        }
        if let previous, reading.wakeIdentifier == previous.wake, bytes >= previous.bytes, uptime > previous.uptime {
            reading.swapOutBytesPerSecond = Double(bytes - previous.bytes) / (uptime - previous.uptime)
        }
        previous = (bytes, uptime, reading.wakeIdentifier)
        return .success(reading)
    }
}

private struct SamplingError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    static let cancelled = SamplingError("采样已取消")
    static let timeout = SamplingError("采样超时")
    static let busy = SamplingError("已有采样正在进行")
}

private func pressureLevel(_ raw: Int?) -> Int? {
    guard let raw, [1, 2, 4].contains(raw) else { return nil }
    return raw
}

private func byteCount(_ count: UInt64?, unit: UInt64?) -> UInt64? {
    guard let count, let unit, unit > 0, count <= UInt64.max / unit else { return nil }
    return count * unit
}

private func localReading() throws -> Reading {
    var loads = [Double](repeating: 0, count: 3)
    guard getloadavg(&loads, 3) == 3 else { throw SamplingError("无法读取本机负载") }
    var pressure: Int32 = 0
    var length = MemoryLayout.size(ofValue: pressure)
    let hasPressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &length, nil, 0) == 0
    var wake = timeval()
    length = MemoryLayout.size(ofValue: wake)
    let hasWake = sysctlbyname("kern.waketime", &wake, &length, nil, 0) == 0
    var stats = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let status = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    let pageSize = status == KERN_SUCCESS ? UInt64(vm_kernel_page_size) : nil
    return Reading(date: Date(), platform: "Darwin", cores: ProcessInfo.processInfo.activeProcessorCount,
                   loads: loads, pressure: hasPressure ? pressureLevel(Int(pressure)) : nil,
                   compressedBytes: byteCount(UInt64(stats.compressor_page_count), unit: pageSize),
                   psi: nil, swapOutBytes: byteCount(stats.swapouts, unit: pageSize),
                   wakeIdentifier: hasWake ? "\(wake.tv_sec).\(wake.tv_usec)" : nil)
}

// The remote login shell only executes /bin/sh. This fixed program and its subsequent
// capture commands travel over stdin. No host, path, or setting enters the program.
let hostLoadRemoteProgram = #"""
PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
export PATH LC_ALL
set -f
os=$(uname -s)
capture() {
    pressure=- bytes=- psi=- available=- total=- swapPages=- pageSize=- wake=-
    case "$os" in
        Darwin)
            # cores, { load1 load5 load15 }, pressure, { sec = N, usec = N } date
            set -- $(sysctl -n hw.logicalcpu vm.loadavg kern.memorystatus_vm_pressure_level kern.waketime 2>/dev/null)
            cores=$1 one=$3 five=$4 fifteen=$5 pressure=$7
            while [ "$#" -ge 6 ]; do
                if [ "$1" = sec ] && [ "$4" = usec ]; then wake="${3%,}.$6"; break; fi
                shift
            done
            set -- $(vm_stat 2>/dev/null | awk '
                NR == 1 { for (i=1; i<NF; i++) if ($i=="of") size=$(i+1) }
                /^Pages occupied by compressor:/ { pages=$NF; sub(/\.$/, "", pages) }
                /^Swapouts:/ { swap=$NF; sub(/\.$/, "", swap) }
                END {
                    bytes="-"
                    if (size ~ /^[0-9]+$/ && size > 0 && pages ~ /^[0-9]+$/) bytes=sprintf("%.0f", size * pages)
                    print bytes, (swap ~ /^[0-9]+$/ ? swap : "-"), (size ~ /^[0-9]+$/ ? size : "-")
                }
            ')
            bytes=$1 swapPages=$2 pageSize=$3
            ;;
        Linux)
            cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || cores=$(nproc 2>/dev/null) ||
                cores=$(awk '/^processor[[:space:]]*:/ { count++ } END { print count+0 }' /proc/cpuinfo 2>/dev/null)
            IFS=' ' read -r one five fifteen rest < /proc/loadavg || one=
            if [ -r /proc/meminfo ]; then
                while read -r key value unit; do
                    [ "$unit" = kB ] || continue
                    case "$key" in
                        MemAvailable:) available=$value ;;
                        MemTotal:) total=$value ;;
                    esac
                    [ "$available" != - ] && [ "$total" != - ] && break
                done 2>/dev/null < /proc/meminfo
            fi
            if [ -r /proc/pressure/memory ]; then
                while read -r kind fields; do
                    [ "$kind" = some ] || continue
                    for field in $fields; do
                        case "$field" in avg60=*) psi=${field#avg60=}; break ;; esac
                    done
                    break
                done 2>/dev/null < /proc/pressure/memory
            fi
            ;;
        *) printf 'HL1\tERROR\tUnsupported operating system\n'; return ;;
    esac
    printf 'HL1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$os" "$cores" "$one" "$five" "$fifteen" "${pressure:--}" "${bytes:--}" "${psi:--}" "$available" "$total" "${swapPages:--}" "${pageSize:--}" "$wake"
}
"""#

func parseRemoteReading(_ line: String) throws -> Reading {
    let fields = line.components(separatedBy: "\t")
    guard [9, 14].contains(fields.count), fields[0] == "HL1", ["Darwin", "Linux"].contains(fields[1]),
          let cores = Int(fields[2]), cores > 0 else { throw SamplingError("远程系统或采样格式不受支持") }
    let loads = fields[3...5].compactMap(Double.init)
    guard loads.count == 3, loads.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw SamplingError("无法读取远程负载") }
    let psi = Double(fields[8]).flatMap { (0...100).contains($0) ? $0 : nil }
    let mac = fields[1] == "Darwin"
    func counter(at index: Int) -> UInt64? {
        fields.indices.contains(index) ? UInt64(fields[index]) : nil
    }
    return Reading(date: Date(), platform: fields[1], cores: cores, loads: loads,
                   pressure: mac ? pressureLevel(Int(fields[6])) : nil,
                   compressedBytes: mac ? UInt64(fields[7]) : nil, psi: mac ? nil : psi,
                   availableBytes: mac ? nil : byteCount(counter(at: 9), unit: 1024),
                   totalBytes: mac ? nil : byteCount(counter(at: 10), unit: 1024),
                   swapOutBytes: mac ? byteCount(counter(at: 11), unit: counter(at: 12)) : nil,
                   wakeIdentifier: mac && fields.count == 14 && fields[13] != "-" ? fields[13] : nil)
}

// A socketpair allows SO_NOSIGPIPE on this writer alone. A disappearing SSH client
// cannot deliver SIGPIPE to the menu app, and a full socket cannot stall its deadline.
private final class SSHConnection {
    let process = Process()
    private var input: FileHandle?
    private var output: DispatchSourceRead?
    private var partial = Data()
    private(set) var diagnostic = ""
    private(set) var publicKeyDenied = false
    var onFrame: ((String) -> Void)?
    var onExit: (() -> Void)?

    func start(host: String, socket: String?, timeout: Int, queue: DispatchQueue) throws {
        var fds = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        input = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        var yes: Int32 = 1
        guard setsockopt(fds[1], SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0,
              fcntl(fds[1], F_SETFD, FD_CLOEXEC) == 0 else { throw SamplingError("无法初始化 SSH 输入流") }
        let pipe = Pipe()
        let out = pipe.fileHandleForReading
        guard fcntl(out.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw SamplingError("无法初始化 SSH 输出流") }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var args = ["-T", "-oBatchMode=yes", "-oLogLevel=ERROR", "-oStrictHostKeyChecking=yes", "-oUpdateHostKeys=no", "-oAddKeysToAgent=no",
                    "-oForwardAgent=no", "-oForwardX11=no", "-oClearAllForwardings=yes", "-oPermitLocalCommand=no",
                    "-oControlMaster=no", "-oControlPath=none", "-oControlPersist=no", "-oRemoteCommand=none",
                    "-oSessionType=default", "-oForkAfterAuthentication=no", "-oStdinNull=no", "-oConnectionAttempts=1", "-oTunnel=no",
                    "-oConnectTimeout=\(timeout)"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        if let socket {
            env["SSH_AUTH_SOCK"] = socket
            args.append("-oIdentityAgent=SSH_AUTH_SOCK")
        }
        process.arguments = args + ["--", host, "exec /bin/sh"]
        process.environment = env
        process.standardInput = reader
        process.standardOutput = pipe.fileHandleForWriting
        process.standardError = pipe.fileHandleForWriting
        let source = DispatchSource.makeReadSource(fileDescriptor: out.fileDescriptor, queue: queue)
        output = source
        source.setEventHandler { [weak self] in _ = self?.readChunk(out) }
        source.setCancelHandler { try? out.close() }
        // EOF and process exit can arrive in either order. Read pending diagnostics
        // before deciding whether a public-key failure warrants the agent fallback.
        process.terminationHandler = { [weak self] _ in
            queue.async { [weak self] in
                guard let self, self.onExit != nil else { return }
                for _ in 0..<16 {
                    if self.output == nil || !self.readChunk(out) { break }
                }
                self.onExit?()
            }
        }
        source.resume()
        defer { try? reader.close(); try? pipe.fileHandleForWriting.close() }
        try process.run()
        try send(hostLoadRemoteProgram + "\ncapture\n")
    }

    func send(_ command: String) throws {
        guard let input else { throw SamplingError("SSH 连接已关闭") }
        let data = Data(command.utf8)
        let sent = data.withUnsafeBytes { Darwin.send(input.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        guard sent == data.count else { throw SamplingError("SSH 连接写入失败") }
    }

    private func readChunk(_ handle: FileHandle) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
        guard n > 0 else {
            if n == 0 || (errno != EINTR && errno != EAGAIN) {
                if !partial.isEmpty { consume(partial); partial.removeAll() }
                output?.cancel()
                output = nil
            }
            return false
        }
        partial.append(contentsOf: buffer.prefix(n))
        while let end = partial.firstIndex(of: 10) {
            let line = partial[..<end]
            partial.removeSubrange(...end)
            consume(line)
        }
        if partial.count > 8192 { partial = Data(partial.suffix(4096)) }
        return true
    }

    private func consume(_ data: Data) {
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        if line.hasPrefix("HL1\t") { onFrame?(line); return }
        guard !line.isEmpty else { return }
        diagnostic = String(line.suffix(512)).components(separatedBy: .controlCharacters).joined(separator: " ")
        if (line.contains("Permission denied (") && line.contains("publickey")) || line.contains("Too many authentication failures") {
            publicKeyDenied = true
        }
    }

    func stop() {
        onExit = nil
        onFrame = nil
        output?.cancel()
        output = nil
        try? input?.close()
        input = nil
        if process.isRunning {
            let pid = process.processIdentifier
            // Foundation launches a separate process group on macOS. Include SSH's
            // ProxyCommand child only when this exact SSH process leads the group.
            if pid > 0 { _ = kill(getpgid(pid) == pid ? -pid : pid, SIGKILL) }
        }
    }

    deinit { stop() }
}

private typealias Reply = (Result<Reading, Error>) -> Void

private final class RemoteHost {
    let agent: String
    var swapOut = SwapOutTracker()
    var connection: SSHConnection?
    var reply: Reply?
    var timer: DispatchSourceTimer?
    var deadline = DispatchTime.now()
    var fallbackSockets = [String]()
    init(agent: String) { self.agent = agent }
}

/// Call from the main thread. Completion runs once on the main queue, including on cancellation.
/// close() releases all sessions and allows subsequent sampling after the monitor resumes.
final class Collector {
    private let queue = DispatchQueue(label: "HostLoad.Collector", qos: .utility)
    private var hosts = [String: RemoteHost]() // confined to queue
    private var localID: UUID?                 // confined to the main thread
    private var localReply: Reply?
    private var localSwapOut = SwapOutTracker()

    func sample(host: String?, timeout: Int, agent: String, completion: @escaping (Result<Reading, Error>) -> Void) {
        let seconds = min(max(1, timeout), Int(Int32.max))
        let deadline = DispatchTime.now() + .seconds(seconds)
        guard let host else {
            guard localID == nil else { deliver(.failure(SamplingError.busy), to: completion); return }
            let id = UUID()
            localID = id
            localReply = completion
            queue.async {
                let result = Result { try localReading() }
                let uptime = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async {
                    guard self.localID == id else { return }
                    self.localID = nil
                    self.localReply = nil
                    let checked = DispatchTime.now() > deadline ? .failure(SamplingError.timeout) : result
                    completion(self.localSwapOut.record(checked, at: uptime))
                }
            }
            return
        }
        // Keep even direct callers' destinations out of option and shell syntax.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.@+:%[]")
        guard !host.isEmpty, !host.hasPrefix("-"), host.unicodeScalars.allSatisfy(allowed.contains) else {
            deliver(.failure(SamplingError("SSH 主机名无效")), to: completion); return
        }
        queue.async { [self] in
            if let old = self.hosts[host], old.agent != agent { self.remove(host, error: SamplingError.cancelled) }
            let state = self.hosts[host] ?? RemoteHost(agent: agent)
            guard state.reply == nil else { self.deliver(.failure(SamplingError.busy), to: completion); return }
            self.hosts[host] = state
            state.reply = completion
            state.deadline = deadline
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.setEventHandler { [weak self, weak state] in
                guard let self, let state, state.reply != nil, self.hosts[host] === state, state.deadline == deadline else { return }
                self.remove(host, error: SamplingError.timeout)
            }
            timer.schedule(deadline: deadline)
            state.timer = timer
            timer.resume()
            if let connection = state.connection {
                do { try connection.send("capture\n") } catch { self.remove(host, error: error) }
            } else {
                state.fallbackSockets = agent.isEmpty ? self.bitwardenSockets() : []
                let socket = agent.isEmpty ? nil : (agent as NSString).expandingTildeInPath
                if let socket, (!socket.hasPrefix("/") || socket.utf8.contains(0)) {
                    self.remove(host, error: SamplingError("SSH agent 需要绝对 socket 路径")); return
                }
                self.connect(host, state: state, socket: socket, seconds: seconds)
            }
        }
    }

    private func connect(_ host: String, state: RemoteHost, socket: String?, seconds: Int) {
        guard DispatchTime.now() < state.deadline else { remove(host, error: SamplingError.timeout); return }
        let connection = SSHConnection()
        state.connection = connection
        connection.onFrame = { [weak self, weak state] line in
            guard let self, let state, state.reply != nil else { return }
            guard DispatchTime.now() < state.deadline else { self.remove(host, error: SamplingError.timeout); return }
            state.fallbackSockets.removeAll()
            self.finish(state, result: Result { try parseRemoteReading(line) })
        }
        connection.onExit = { [weak self, weak connection, weak state] in
            guard let self, let connection, let state else { return }
            let retry = state.reply != nil && connection.process.terminationStatus == 255 && connection.publicKeyDenied
            var message = connection.diagnostic.isEmpty ? "SSH 连接已关闭" : connection.diagnostic
            if message.contains("No route to host") {
                message = "无到主机的路由。请检查网络；局域网主机还需在系统设置 → 隐私与安全性 → 本地网络中允许 HostLoad。"
            }
            connection.stop()
            state.connection = nil
            if retry, !state.fallbackSockets.isEmpty {
                let next = state.fallbackSockets.removeFirst()
                self.connect(host, state: state, socket: next, seconds: seconds)
            } else { self.remove(host, error: SamplingError(message)) }
        }
        do { try connection.start(host: host, socket: socket, timeout: seconds, queue: queue) }
        catch { remove(host, error: error) }
    }

    private func bitwardenSockets() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock", ".bitwarden-ssh-agent.sock"]
            .map { home.appendingPathComponent($0).path }
            .filter { path in
                var info = stat()
                return stat(path, &info) == 0 && info.st_uid == getuid() && (info.st_mode & S_IFMT) == S_IFSOCK
            }
    }

    private func deliver(_ result: Result<Reading, Error>, to reply: @escaping Reply) {
        DispatchQueue.main.async { reply(result) }
    }

    private func finish(_ state: RemoteHost, result: Result<Reading, Error>) {
        state.timer?.cancel()
        state.timer = nil
        if let reply = state.reply {
            state.reply = nil
            deliver(state.swapOut.record(result, at: ProcessInfo.processInfo.systemUptime), to: reply)
        }
    }

    private func remove(_ host: String, error: Error) {
        guard let state = hosts.removeValue(forKey: host) else { return }
        state.connection?.stop()
        finish(state, result: .failure(error))
    }

    func cancel(host: String?) {
        guard let host else {
            localID = nil
            localSwapOut = SwapOutTracker()
            if let reply = localReply { localReply = nil; deliver(.failure(SamplingError.cancelled), to: reply) }
            return
        }
        queue.async { self.remove(host, error: SamplingError.cancelled) }
    }

    func close() {
        cancel(host: nil)
        queue.sync { for host in Array(hosts.keys) { remove(host, error: SamplingError.cancelled) } }
    }
}
