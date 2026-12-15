import AppKit
import Darwin
import ServiceManagement
import Foundation

// Persisted values 0, 1 and 2 come from the original menu bar preferences.
enum HostOrder: Int, Codable, CaseIterable {
    case fixed = 0, name = 3, memoryFirst = 1, pressureFirst = 2
    case load1 = 4, load5 = 5, load15 = 6, perCore1 = 7, perCore5 = 8, perCore15 = 9

    var title: String {
        switch self {
        case .fixed: return "固定顺序"
        case .name: return "主机名称"
        case .memoryFirst: return "内存压力优先"
        case .pressureFirst: return "内存压力或高负载优先"
        case .load1: return "1 分钟负载 ↓"
        case .load5: return "5 分钟负载 ↓"
        case .load15: return "15 分钟负载 ↓"
        case .perCore1: return "1 分钟每核负载 ↓"
        case .perCore5: return "5 分钟每核负载 ↓"
        case .perCore15: return "15 分钟每核负载 ↓"
        }
    }

    func help(window: Int) -> String {
        switch self {
        case .fixed: return "按「设置 → 菜单栏」中手动排列的顺序显示。"
        case .name: return "按主机的显示名称排序。填了简称的主机按简称排。"
        case .memoryFirst: return "内存严重不足的主机排最前，其次是内存吃紧的主机。同级按固定顺序排列。"
        case .pressureFirst:
            let minutes = [1, 5, 15][(0...2).contains(window) ? window : 0]
            return "内存吃紧或最近 \(minutes) 分钟的每核负载达到「高」时优先显示。按两者中较高的告警等级排列，同级按固定顺序排列。"
        case .load1, .load5, .load15:
            return "按所选周期的平均负载从高到低排列。没有有效读数的主机排在最后。"
        case .perCore1, .perCore5, .perCore15:
            return "用所选周期的平均负载除以逻辑核心数，从高到低排列。没有有效读数的主机排在最后。"
        }
    }
}

extension NSPopUpButton {
    func configureHostOrder(_ selection: HostOrder) {
        for option in HostOrder.allCases {
            if option == .memoryFirst || option == .load1 || option == .perCore1 { menu?.addItem(.separator()) }
            addItem(withTitle: option.title)
            lastItem?.representedObject = option
        }
        selectItem(withTitle: selection.title)
    }

    var selectedHostOrder: HostOrder { selectedItem?.representedObject as? HostOrder ?? .fixed }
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
    var menuStyle = 3
    var menuHostLimit = 3
    var showOverflow = true
    var menuOrder = HostOrder.fixed

    var names: [String: String] = [:]
    var ranking: [String] = []

    // The connection destination and the display name are independent.
    var orderedIDs: [String] {
        let selected = (localEnabled ? ["local"] : []) + hosts.map { "ssh:" + $0 }
        var remaining = Set(selected)
        return (ranking + selected).filter { remaining.remove($0) != nil }
    }

    func label(_ id: String) -> String {
        if let label = names[id], !label.isEmpty { return label }
        return id == "local" ? "本机" : String(id.dropFirst(4))
    }

    mutating func move(_ id: String, before position: Int) {
        var ids = orderedIDs
        guard let from = ids.firstIndex(of: id), (0...ids.count).contains(position) else { return }
        ids.remove(at: from)
        ids.insert(id, at: position > from ? position - 1 : position)
        ranking = ids
    }

    static let intervalRange = 3...3600
    static let timeoutRange = 1...300
    private static let storageKey = "HostLoad.settings.v1"

    static let panelOrderKey = "HostLoad.panelOrder.v1"

    // Resolve the retired link once, before the user can edit the menu bar order.
    static func loadForApp(from store: UserDefaults = .standard) -> Settings {
        let settings = load(from: store)
        if let legacy = store.object(forKey: panelOrderKey) as? String {
            let options: [String: HostOrder] = [
                "menu": settings.menuOrder, "fixed": .fixed, "name": .name, "memory": .memoryFirst,
                "load1": .load1, "load5": .load5, "load15": .load15,
                "perCore1": .perCore1, "perCore5": .perCore5, "perCore15": .perCore15
            ]
            if let order = options[legacy] { store.set(order.rawValue, forKey: panelOrderKey) }
        }
        return settings
    }

    static func load() -> Settings { load(from: .standard) }

    static func load(from store: UserDefaults) -> Settings {
        if let data = store.data(forKey: storageKey) {
            return (try? JSONDecoder().decode(Settings.self, from: data)) ?? Settings()
        }
        return Settings()
    }

    func save() { save(to: .standard) }

    func save(to store: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.storageKey) }
    }

    static func validThresholds(_ values: [Double]) -> Bool {
        values.count == 3 && values.allSatisfy { $0.isFinite && $0 > 0 } && values[0] < values[1] && values[1] < values[2]
    }

    static func validAgent(_ path: String) -> Bool {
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
        menuStyle = integer(.menuStyle, in: 0...3, fallback: 0)
        menuHostLimit = integer(.menuHostLimit, in: 1...Int.max, fallback: 4)
        names = (try? values.decode([String: String].self, forKey: .names)) ?? [:]
        ranking = (try? values.decode([String].self, forKey: .ranking)) ?? []
        showOverflow = (try? values.decode(Bool.self, forKey: .showOverflow)) ?? showOverflow
        menuOrder = (try? values.decode(HostOrder.self, forKey: .menuOrder)) ?? menuOrder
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
    static func key(_ destination: String) -> String {
        guard let separator = destination.firstIndex(of: "@") else { return destination.lowercased() }
        return String(destination[...separator]) + destination[destination.index(after: separator)...].lowercased()
    }

    static func unique(_ destinations: [String]) -> [String] {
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
