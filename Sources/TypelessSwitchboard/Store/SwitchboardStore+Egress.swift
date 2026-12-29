import Foundation
import Darwin
import TypelessSwitchboardCore

// MARK: - v4.1.0 每号独立出口（IP 隔离）
//
// 目标：每个正在使用的账号固定走一个独立出口节点，避免多账号共用同一出口 IP。
//
// 实现方式：
//   * 从本机 FlClash 的只读配置里取出节点（proxies），生成本项目专用的 mihomo 配置：
//     - 独立进程、独立目录（Application Support/TypelessSwitchboard/Egress），不碰 FlClash；
//     - 每个节点一个本地 mixed 端口（127.0.0.1:18200+i），全部绑定物理网卡（绕开 FlClash TUN）；
//     - 外部控制器只监听 127.0.0.1:19190，供就绪探测。
//   * 账号字段 `egressNode` 记录它绑定的节点；浏览器注册（Playwright）与桌面端（--proxy-server）
//     都通过该节点的本地端口出网，所以同一账号始终同一个出口 IP，不同账号不同节点。
//   * 节点来自用户已配置的订阅；不写死任何节点/凭据（凭据只在用户的 FlClash 配置里）。

struct EgressPortEntry: Codable, Equatable, Sendable {
    let node: String
    let port: Int
}

/// 进程级句柄：持有 mihomo Process，避免被提前释放。
enum EgressRuntimeRegistry {
    nonisolated(unsafe) static var process: Process?
    nonisolated(unsafe) static var managedPID: Int32 = -1
    nonisolated(unsafe) static var running = false
}

extension SwitchboardStore {
    static let egressPortBase = 18200
    static let egressControllerPort = 19190

    var egressDirectoryURL: URL {
        dataFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("Egress", isDirectory: true)
    }

    var egressConfigURL: URL { egressDirectoryURL.appendingPathComponent("config.yaml") }
    var egressPortsURL: URL { egressDirectoryURL.appendingPathComponent("ports.json") }
    var egressPIDURL: URL { egressDirectoryURL.appendingPathComponent("mihomo.pid") }
    var egressLogURL: URL { egressDirectoryURL.appendingPathComponent("mihomo.log") }
    var egressSubscriptionCacheURL: URL { egressDirectoryURL.appendingPathComponent("subscription.yaml") }
    var egressSubscriptionMetaURL: URL { egressDirectoryURL.appendingPathComponent("subscription-meta.json") }
    var egressHealthURL: URL { egressDirectoryURL.appendingPathComponent("health.json") }

    /// FlClash 的配置只读引用；可用环境变量覆盖（测试/迁移用）。
    func egressSourceConfigURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["TYPELESS_EGRESS_SOURCE"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.follow.clash/config.yaml")
    }

    func mihomoExecutablePath() -> String? {
        if let override = ProcessInfo.processInfo.environment["TYPELESS_MIHOMO_BIN"],
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let candidates = ["/opt/homebrew/bin/mihomo", "/usr/local/bin/mihomo", "/usr/bin/mihomo"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: 配置解析

    private static func stripYAMLQuotes(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value.removeFirst(); value.removeLast()
        } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            value.removeFirst(); value.removeLast()
        }
        return value
    }

    /// 从配置文本中取出 proxies 块并解析出可用节点名（过滤流量/到期提示条目）。
    func parseEgressProxyConfig(_ text: String) -> (block: String, nodes: [String])? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0 == "proxies:" }) else { return nil }
        var end = lines.count
        for index in (start + 1)..<lines.count {
            let line = lines[index]
            if !line.isEmpty, !line.hasPrefix(" "), !line.hasPrefix("#"), !line.hasPrefix("-") {
                end = index
                break
            }
        }
        guard end > start + 1 else { return nil }
        let blockLines = Array(lines[start..<end])
        var nodes: [String] = []
        for line in blockLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var rawName: String?
            if trimmed.hasPrefix("name:") {
                // block style:   name: "日本-优化"
                rawName = String(trimmed.dropFirst("name:".count))
            } else if trimmed.hasPrefix("- {") || trimmed.hasPrefix("-{") {
                // flow style（在线订阅常见）：  - { name: 日本-优化, type: vmess, ... }
                if let range = trimmed.range(of: "name:") {
                    let rest = trimmed[range.upperBound...]
                    let end = rest.firstIndex(where: { $0 == "," || $0 == "}" }) ?? rest.endIndex
                    rawName = String(rest[..<end])
                }
            }
            guard let raw = rawName else { continue }
            let name = Self.stripYAMLQuotes(raw)
            guard !name.isEmpty else { continue }
            if name.contains("剩余流量") || name.contains("套餐到期") || name.contains("过滤掉") { continue }
            nodes.append(name)
        }
        return (blockLines.joined(separator: "\n"), nodes)
    }

    func egressDefaultRouteInterface() -> String {
        let result = SwitchboardStore.runProcess(
            arguments: ["route", "-n", "get", "default"],
            environment: ProcessInfo.processInfo.environment,
            timeoutSeconds: 5
        )
        for line in result.output.components(separatedBy: "\n") {
            if let range = line.range(of: "interface:") {
                let iface = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !iface.isEmpty { return iface }
            }
        }
        return "en0"
    }

    func buildEgressConfig(proxyBlock: String, nodes: [String], interface: String) -> String {
        var lines: [String] = [
            "mixed-port: 0",
            "port: 0",
            "socks-port: 0",
            "allow-lan: false",
            "mode: rule",
            "log-level: warning",
            "ipv6: false",
            "interface-name: \"\(interface)\"",
            "external-controller: 127.0.0.1:\(Self.egressControllerPort)",
            "secret: \"\"",
            "dns:",
            "  enable: true",
            "  listen: 127.0.0.1:1059",
            "  ipv6: false",
            "  enhanced-mode: redir-host",
            "  nameserver:",
            "    - 223.5.5.5",
            "    - 119.29.29.29",
            proxyBlock,
            "rules:",
            "  - MATCH,DIRECT",
            "listeners:"
        ]
        for (index, node) in nodes.enumerated() {
            lines.append("  - name: egress-\(index)")
            lines.append("    type: mixed")
            lines.append("    port: \(Self.egressPortBase + index)")
            lines.append("    listen: 127.0.0.1")
            let safeName = node.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            lines.append("    proxy: \"\(safeName)\"")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func egressPortEntries() -> [EgressPortEntry] {
        guard let data = try? Data(contentsOf: egressPortsURL),
              let entries = try? JSONDecoder().decode([EgressPortEntry].self, from: data) else {
            return []
        }
        return entries
    }

    func egressEntry(forNode node: String?) -> EgressPortEntry? {
        guard let node else { return nil }
        return egressPortEntries().first { $0.node == node }
    }

    /// 账号专属出口代理 URL（socks5://127.0.0.1:<port>）。没有分配节点时返回 nil。
    func egressProxyServer(for account: Account) -> String? {
        guard let entry = egressEntry(forNode: account.egressNode) else { return nil }
        return "socks5://127.0.0.1:\(entry.port)"
    }

    func egressProxyServer(forAccountID id: UUID?) -> String? {
        guard let index = accountIndex(id: id) else { return nil }
        return egressProxyServer(for: state.accounts[index])
    }

    func egressProxyServerForCurrentAccount() -> String? {
        egressProxyServer(forAccountID: currentAccount?.id)
    }

    // MARK: 订阅拉取（v4.2.0）

    struct EgressSubscriptionMeta: Codable {
        /// v4.3.0：缓存归属的订阅 URL；换订阅/清空时不能误用旧缓存。
        var url: String?
        var lastAttemptAt: Date?
        var lastSuccessAt: Date?
        var lastError: String?
        var source: String?
        var nodeCount: Int?
    }

    struct EgressHealthRecord: Codable {
        var checkedAt: Date?
        var delays: [String: Int]
    }

    func egressSubscriptionMeta() -> EgressSubscriptionMeta {
        guard let data = try? Data(contentsOf: egressSubscriptionMetaURL) else {
            return EgressSubscriptionMeta()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(EgressSubscriptionMeta.self, from: data)) ?? EgressSubscriptionMeta()
    }

    /// 在线拉取订阅（curl -k -L，UA 用 Clash）；成功后写入本地缓存 subscription.yaml。
    func downloadEgressSubscription(url: String, timeoutSeconds: TimeInterval = 20) async -> String? {
        let result = await Task.detached(priority: .utility) {
            SwitchboardStore.runProcess(
                arguments: ["/usr/bin/curl", "-skL", "-m", "\(Int(timeoutSeconds))", "-A", "Clash/1.0", url],
                environment: ProcessInfo.processInfo.environment,
                timeoutSeconds: timeoutSeconds + 5
            )
        }.value
        guard result.status == 0, let parsed = parseEgressProxyConfig(result.output), !parsed.nodes.isEmpty else {
            return nil
        }
        return result.output
    }

    /// 在 FlClash 的数据库里找到同一订阅 URL 对应的本地 profile 缓存文件（订阅服务器不可达时的兜底）。
    func findMatchingFlClashProfileCache(for url: String) -> URL? {
        let dbURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.follow.clash/database.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        // sqlite3 不一定在 /usr/bin：优先 homebrew 路径，其次 PATH 上的 sqlite3。
        let sqliteCandidate = ["/opt/homebrew/bin/sqlite3", "/usr/local/bin/sqlite3", "/usr/bin/sqlite3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "sqlite3"
        let result = SwitchboardStore.runProcess(
            arguments: [sqliteCandidate, dbURL.path, "select id || '|' || url from profiles;"],
            environment: ProcessInfo.processInfo.environment,
            timeoutSeconds: 5
        )
        let target = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetToken = Self.subscriptionToken(in: target)
        for line in result.output.components(separatedBy: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let profileURL = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let exactMatch = profileURL == target
            let tokenMatch = targetToken != nil && Self.subscriptionToken(in: profileURL) == targetToken
            guard exactMatch || tokenMatch, id.allSatisfy({ $0.isNumber }), !id.isEmpty else { continue }
            let profile = dbURL.deletingLastPathComponent()
                .appendingPathComponent("profiles/\(id).yaml")
            if FileManager.default.fileExists(atPath: profile.path) { return profile }
        }
        return nil
    }

    static func subscriptionToken(in url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        return components.queryItems?.first(where: { $0.name.lowercased() == "token" })?.value
    }

    /// 在 FlClash 的数据库里找「同一个 token」的订阅 URL（用户给的是旧域名/IP 时，
    /// FlClash 里往往保存了能用的新域名地址）。
    func findFlClashProfileURL(matchingToken token: String) -> String? {
        let dbURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.follow.clash/database.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        let sqliteCandidate = ["/opt/homebrew/bin/sqlite3", "/usr/local/bin/sqlite3", "/usr/bin/sqlite3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "sqlite3"
        let result = SwitchboardStore.runProcess(
            arguments: [sqliteCandidate, dbURL.path, "select url from profiles;"],
            environment: ProcessInfo.processInfo.environment,
            timeoutSeconds: 5
        )
        for line in result.output.components(separatedBy: "\n") {
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty, Self.subscriptionToken(in: candidate) == token else { continue }
            return candidate
        }
        return nil
    }

    /// 确保订阅缓存可用：force 时强制在线拉取；否则 30 分钟内不重复拉。
    /// 在线失败时优先保留已有缓存；没有缓存再退回 FlClash 当前配置（只读）。
    @discardableResult
    func refreshEgressSubscription(force: Bool = false) async -> Bool {
        let url = state.settings.egressSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return false }
        var meta = egressSubscriptionMeta()
        if meta.url != url {
            // 订阅换了：旧缓存必须作废，避免在线失败时悄悄使用上一个订阅的节点。
            try? FileManager.default.removeItem(at: egressSubscriptionCacheURL)
            meta = EgressSubscriptionMeta(url: url, lastAttemptAt: nil, lastSuccessAt: nil, lastError: nil, source: nil, nodeCount: nil)
        }
        if !force, let last = meta.lastAttemptAt, Date().timeIntervalSince(last) < 1800,
           FileManager.default.fileExists(atPath: egressSubscriptionCacheURL.path) {
            return true
        }
        meta.lastAttemptAt = Date()
        do {
            try FileManager.default.createDirectory(at: egressDirectoryURL, withIntermediateDirectories: true)
        } catch {
            meta.lastError = "无法创建出口目录：\(error.localizedDescription)"
            saveEgressSubscriptionMeta(meta)
            return false
        }
        var onlineText = await downloadEgressSubscription(url: url)
        var usedAlternateHost = false
        if onlineText == nil,
           let token = Self.subscriptionToken(in: url),
           let alternate = findFlClashProfileURL(matchingToken: token),
           alternate != url {
            // 用户给的是旧域名/IP：自动改用 FlClash 里同 token 的当前订阅地址再试。
            onlineText = await downloadEgressSubscription(url: alternate)
            usedAlternateHost = onlineText != nil
        }
        if let text = onlineText {
            if (try? text.write(to: egressSubscriptionCacheURL, atomically: true, encoding: .utf8)) != nil {
                meta.lastSuccessAt = Date()
                meta.lastError = nil
                meta.source = usedAlternateHost ? "在线订阅（自动改用 FlClash 同步域名）" : "在线订阅"
                meta.nodeCount = parseEgressProxyConfig(text)?.nodes.count ?? 0
                saveEgressSubscriptionMeta(meta)
                return true
            }
        }
        // 在线失败：尝试用 FlClash 同 URL 的本地缓存（不经过 FlClash 进程）
        if let cached = findMatchingFlClashProfileCache(for: url),
           let text = try? String(contentsOf: cached, encoding: .utf8),
           let parsed = parseEgressProxyConfig(text), !parsed.nodes.isEmpty {
            try? text.write(to: egressSubscriptionCacheURL, atomically: true, encoding: .utf8)
            meta.lastSuccessAt = Date()
            meta.lastError = "在线拉取失败，已用 FlClash 本地订阅缓存"
            meta.source = "FlClash 本地订阅缓存"
            meta.nodeCount = parsed.nodes.count
            saveEgressSubscriptionMeta(meta)
            return true
        }
        meta.lastError = "在线订阅不可达，且未找到本地缓存；改用 FlClash 当前配置"
        meta.source = "FlClash 当前配置"
        saveEgressSubscriptionMeta(meta)
        return FileManager.default.fileExists(atPath: egressSubscriptionCacheURL.path)
    }

    func saveEgressSubscriptionMeta(_ meta: EgressSubscriptionMeta) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(meta) {
            try? data.write(to: egressSubscriptionMetaURL, options: .atomic)
        }
    }

    func egressSubscriptionSummary() -> (source: String, updatedAt: Date?, error: String?, nodeCount: Int) {
        let url = state.settings.egressSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty { return ("FlClash 当前配置", nil, nil, egressPortEntries().count) }
        let meta = egressSubscriptionMeta()
        guard meta.url == url else {
            return ("尚未更新订阅（仍在使用 FlClash 当前配置）", nil, nil, egressPortEntries().count)
        }
        return (meta.source ?? "订阅", meta.lastSuccessAt ?? meta.lastAttemptAt, meta.lastError, meta.nodeCount ?? egressPortEntries().count)
    }

    // MARK: 健康检查 & 随机选节点

    func egressHealthRecord() -> EgressHealthRecord {
        guard let data = try? Data(contentsOf: egressHealthURL) else {
            return EgressHealthRecord(checkedAt: nil, delays: [:])
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(EgressHealthRecord.self, from: data)) ?? EgressHealthRecord(checkedAt: nil, delays: [:])
    }

    /// 用 mihomo 控制器对每个节点做延迟测试（测通 = 节点可用），结果写入 health.json。
    @discardableResult
    func refreshEgressNodeHealth(force: Bool = false) async -> Int {
        guard await egressControllerReachable() else { return 0 }
        var record = egressHealthRecord()
        if !force, let checked = record.checkedAt, Date().timeIntervalSince(checked) < 1800,
           !record.delays.isEmpty {
            return record.delays.values.filter { $0 > 0 }.count
        }
        let nodes = egressPortEntries().map { $0.node }
        guard !nodes.isEmpty else { return 0 }
        let delayBase = "http://127.0.0.1:\(Self.egressControllerPort)/proxies/"
        let delaySuffix = "/delay?timeout=3000&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204"
        var delays: [String: Int] = [:]
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        for chunkStart in stride(from: 0, to: nodes.count, by: 8) {
            let chunk = Array(nodes[chunkStart..<min(chunkStart + 8, nodes.count)])
            await withTaskGroup(of: (String, Int).self) { group in
                for node in chunk {
                    group.addTask {
                        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                        let encoded = node.addingPercentEncoding(withAllowedCharacters: allowed) ?? node
                        guard let url = URL(string: delayBase + encoded + delaySuffix) else { return (node, 0) }
                        do {
                            let (data, response) = try await session.data(from: url)
                            guard (response as? HTTPURLResponse)?.statusCode == 200,
                                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                  let delay = json["delay"] as? Int else { return (node, 0) }
                            return (node, delay)
                        } catch {
                            return (node, 0)
                        }
                    }
                }
                for await pair in group { delays[pair.0] = pair.1 }
            }
        }
        record.delays = delays
        record.checkedAt = Date()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(record) {
            try? data.write(to: egressHealthURL, options: .atomic)
        }
        return delays.values.filter { $0 > 0 }.count
    }

    /// 可用节点集合（有健康数据时只取测通的；没有健康数据时退回全部）。
    func egressCandidateEntries() -> [EgressPortEntry] {
        let all = egressPortEntries()
        let record = egressHealthRecord()
        guard !record.delays.isEmpty else { return all }
        let healthy = all.filter { (record.delays[$0.node] ?? 0) > 0 }
        return healthy.isEmpty ? all : healthy
    }

    // MARK: 启动 / 重建出口层

    func egressProcessAlive() -> Bool {
        if EgressRuntimeRegistry.running, EgressRuntimeRegistry.managedPID > 0,
           kill(EgressRuntimeRegistry.managedPID, 0) == 0 {
            return true
        }
        if let text = try? String(contentsOf: egressPIDURL, encoding: .utf8),
           let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           pid > 0, kill(pid, 0) == 0 {
            return true
        }
        return false
    }

    /// 当前所有以本项目 Egress 配置启动的 mihomo 进程（用于单实例清理 / 去重）。
    func egressRunningPIDs() -> [Int32] {
        let pattern = "mihomo -d \(egressDirectoryURL.path) -f \(egressConfigURL.path)"
        let result = SwitchboardStore.runProcess(
            arguments: ["/usr/bin/pgrep", "-f", pattern],
            environment: ProcessInfo.processInfo.environment,
            timeoutSeconds: 3
        )
        return result.output
            .split(whereSeparator: { $0 == "\n" || $0 == " " })
            .compactMap { Int32($0) }
    }

    private func egressControllerReachable() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(Self.egressControllerPort)/version") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.8
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.8
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// 确保独立出口层（mihomo）正在运行，并在需要时按当前 FlClash 配置重建。
    @discardableResult
    func ensureEgressProxyRunning(force: Bool = false) async -> Bool {
        guard let mihomo = mihomoExecutablePath() else {
            egressStatusMessage = "未找到 mihomo（brew install mihomo）"
            return false
        }
        let subURL = state.settings.egressSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subURL.isEmpty {
            await refreshEgressSubscription(force: force)
        }
        let subMeta = egressSubscriptionMeta()
        let useCache = !subURL.isEmpty
            && subMeta.url == subURL
            && FileManager.default.fileExists(atPath: egressSubscriptionCacheURL.path)
        let sourceURL = useCache ? egressSubscriptionCacheURL : egressSourceConfigURL()
        guard let text = try? String(contentsOf: sourceURL, encoding: .utf8),
              let parsed = parseEgressProxyConfig(text) else {
            egressStatusMessage = "未读到代理节点配置：\(sourceURL.path)"
            return false
        }
        guard !parsed.nodes.isEmpty else {
            egressStatusMessage = "代理配置里没有可用节点"
            return false
        }
        let interface = egressDefaultRouteInterface()
        let configText = buildEgressConfig(proxyBlock: parsed.block, nodes: parsed.nodes, interface: interface)
        let entries = parsed.nodes.enumerated().map { EgressPortEntry(node: $1, port: Self.egressPortBase + $0) }

        do {
            try FileManager.default.createDirectory(at: egressDirectoryURL, withIntermediateDirectories: true)
        } catch {
            egressStatusMessage = "创建出口目录失败：\(error.localizedDescription)"
            return false
        }
        let configChanged = (try? String(contentsOf: egressConfigURL, encoding: .utf8)) != configText
        if configChanged || force {
            do {
                try configText.write(to: egressConfigURL, atomically: true, encoding: .utf8)
                try JSONEncoder().encode(entries).write(to: egressPortsURL, options: .atomic)
            } catch {
                egressStatusMessage = "写入出口配置失败：\(error.localizedDescription)"
                return false
            }
        } else if !FileManager.default.fileExists(atPath: egressPortsURL.path) {
            try? JSONEncoder().encode(entries).write(to: egressPortsURL, options: .atomic)
        }

        // v4.2.1：跨进程互斥 + 单实例。
        // 之前 GUI / 守护 / CLI 并发调用 ensure 时会各自起一个 mihomo（实测同时 3 个，
        // 后面的实例端口全被占用却仍存活）。现在：同一时刻只允许一个启动者；已有健康实例
        // 则复用并把多余实例杀掉；始终只有一个 mihomo 在跑。
        guard let egressLock = QuotaCheckLock.acquire(name: "egress") else {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if await egressControllerReachable(), egressProcessAlive() {
                    egressStatusMessage = "出口层运行中 · \(entries.count) 个节点"
                    return true
                }
            }
            egressStatusMessage = "另一个进程正在启动出口层"
            return egressProcessAlive()
        }
        defer { egressLock.release() }

        let existingPIDs = egressRunningPIDs()
        if !force, !configChanged, let firstPID = existingPIDs.first, await egressControllerReachable() {
            for extra in existingPIDs.dropFirst() { kill(extra, SIGTERM) }
            EgressRuntimeRegistry.running = true
            EgressRuntimeRegistry.managedPID = firstPID
            try? "\(firstPID)".write(to: egressPIDURL, atomically: true, encoding: .utf8)
            egressStatusMessage = "出口层运行中 · \(entries.count) 个节点"
            _ = await refreshEgressNodeHealth(force: false)
            return true
        }

        // 停止全部旧实例（配置变了 / 强制重建 / 上次异常退出）
        var pidsToStop = existingPIDs
        let managedPID = EgressRuntimeRegistry.managedPID
        if managedPID > 0, kill(managedPID, 0) == 0, !pidsToStop.contains(managedPID) {
            pidsToStop.append(managedPID)
        }
        for pid in pidsToStop { kill(pid, SIGTERM) }
        if !pidsToStop.isEmpty {
            try? await Task.sleep(nanoseconds: 400_000_000)
            for pid in pidsToStop where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }

        if !FileManager.default.fileExists(atPath: egressLogURL.path) {
            FileManager.default.createFile(atPath: egressLogURL.path, contents: nil)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: mihomo)
        process.arguments = ["-d", egressDirectoryURL.path, "-f", egressConfigURL.path]
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "ELECTRON_RUN_AS_NODE")
        process.environment = env
        if let handle = try? FileHandle(forWritingTo: egressLogURL) {
            handle.seekToEndOfFile()
            process.standardOutput = handle
            process.standardError = handle
        }
        do {
            try process.run()
        } catch {
            egressStatusMessage = "启动 mihomo 失败：\(error.localizedDescription)"
            return false
        }
        EgressRuntimeRegistry.process = process
        EgressRuntimeRegistry.managedPID = process.processIdentifier
        EgressRuntimeRegistry.running = true
        try? "\(process.processIdentifier)".write(to: egressPIDURL, atomically: true, encoding: .utf8)

        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if await egressControllerReachable() {
                egressStatusMessage = "出口层已启动 · \(entries.count) 个独立节点"
                _ = await refreshEgressNodeHealth(force: true)
                return true
            }
        }
        egressStatusMessage = "mihomo 启动超时，请查看日志：\(egressLogURL.path)"
        return false
    }

    // MARK: 分配节点

    /// 给账号分配一个与其他账号不重复的出口节点；节点用尽时回收最低优先级账号的节点。
    @discardableResult
    func assignEgressNodeIfNeeded(accountID: UUID) -> String? {
        let allEntries = egressPortEntries()
        // v4.2.0：优先从「健康且未被占用」的节点里随机挑一个。
        let candidates = egressCandidateEntries()
        guard !allEntries.isEmpty, !candidates.isEmpty, let index = accountIndex(id: accountID) else { return nil }
        if let existing = state.accounts[index].egressNode,
           candidates.contains(where: { $0.node == existing }) {
            return existing
        }
        let others = state.accounts.filter { $0.id != accountID }
        let used = Set(others.compactMap { $0.egressNode })
        var picked: EgressPortEntry? = candidates.filter { !used.contains($0.node) }.shuffled().first
        if picked == nil {
            // 节点用尽：回收一个最不重要的账号（用尽号 > 暂停 > 免费号 > 试用号）。
            func importance(_ account: Account) -> (Int, Int, Int) {
                let statusRank: Int = {
                    switch account.status {
                    case .exhausted: return 0
                    case .paused: return 1
                    case .nearlySpent, .available: return account.isProTrialActive ? 3 : 2
                    }
                }()
                return (statusRank, account.remainingCharacters, account.isProTrialActive ? 1 : 0)
            }
            if let victim = others.filter({ $0.egressNode != nil }).sorted(by: { importance($0) < importance($1) }).first,
               let victimIndex = accountIndex(id: victim.id) {
                let node = state.accounts[victimIndex].egressNode
                state.accounts[victimIndex].egressNode = nil
                picked = allEntries.first { $0.node == node }
            }
        }
        guard let picked else { return nil }
        state.accounts[index].egressNode = picked.node
        save()
        return picked.node
    }

    /// 优先给当前账号、试用会员号、然后可静默切换的可用号分配独立节点；节点用完即停。
    @discardableResult
    func assignEgressNodesToActiveAccounts() -> Int {
        let entries = egressCandidateEntries()
        guard !entries.isEmpty else { return 0 }
        let currentID = currentAccount?.id
        let ordered = state.accounts.sorted { lhs, rhs in
            if lhs.id == currentID || rhs.id == currentID { return lhs.id == currentID }
            if lhs.isProTrialActive != rhs.isProTrialActive { return lhs.isProTrialActive }
            return lhs.remainingCharacters > rhs.remainingCharacters
        }
        var assigned = 0
        for account in ordered {
            guard assigned < entries.count else { break }
            guard account.egressNode == nil || !entries.contains(where: { $0.node == account.egressNode }) else { continue }
            guard account.isProTrialActive || (account.isUsable && account.isSilentlySwitchable && account.remainingCharacters > 0) else { continue }
            if assignEgressNodeIfNeeded(accountID: account.id) != nil { assigned += 1 }
        }
        return assigned
    }

    // MARK: 检测出口 IP

    /// 通过账号绑定的出口端口实测出口 IP，并写回账号记录。
    func testEgressIP(accountID: UUID) async -> String {
        guard await ensureEgressProxyRunning() else {
            return "出口层未就绪：\(egressStatusMessage)"
        }
        _ = assignEgressNodeIfNeeded(accountID: accountID)
        guard let index = accountIndex(id: accountID),
              let entry = egressEntry(forNode: state.accounts[index].egressNode) else {
            return "未分配出口节点（节点已全部占用）"
        }
        let port = entry.port
        let endpoints = ["https://api.ipify.org", "https://ifconfig.me/ip", "https://ipinfo.io/ip"]
        for endpoint in endpoints {
            let result = await Task.detached(priority: .utility) {
                SwitchboardStore.runProcess(
                    arguments: ["/usr/bin/curl", "-s", "-m", "15", "-x", "http://127.0.0.1:\(port)", endpoint],
                    environment: ProcessInfo.processInfo.environment,
                    timeoutSeconds: 20
                )
            }.value
            let ip = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let isIP = ip.range(of: #"^[0-9a-fA-F:.]{6,45}$"#, options: .regularExpression) != nil
            if result.status == 0, isIP {
                if let idx = accountIndex(id: accountID) {
                    state.accounts[idx].egressIPSample = ip
                    save()
                }
                return ip
            }
        }
        return "出口 IP 检测失败（节点：\(entry.node)）"
    }

    // MARK: 应用订阅（UI 入口）

    /// 保存订阅链接并立即生效：拉取/缓存 → 重建出口层 → 健康检查 → 给活跃账号随机重分配健康节点。
    @discardableResult
    func applyEgressSubscription(url rawURL: String) async -> Bool {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url != state.settings.egressSubscriptionURL else {
            // 同一个链接也允许强制刷新重建
            _ = await refreshEgressSubscription(force: true)
            let ok = await ensureEgressProxyRunning(force: true)
            if ok {
                resignActiveEgressNodes()
                _ = assignEgressNodesToActiveAccounts()
            }
            return ok
        }
        state.settings.egressSubscriptionURL = url
        save()
        // 换订阅：旧的节点绑定全部失效，活跃账号重新随机分配
        resignActiveEgressNodes()
        if url.isEmpty {
            let ok = await ensureEgressProxyRunning(force: true)
            if ok {
                _ = assignEgressNodesToActiveAccounts()
                egressStatusMessage = "已改用 FlClash 当前配置 · \(egressPortEntries().count) 个节点"
            }
            return ok
        }
        _ = await refreshEgressSubscription(force: true)
        let ok = await ensureEgressProxyRunning(force: true)
        if ok {
            _ = await refreshEgressNodeHealth(force: true)
            _ = assignEgressNodesToActiveAccounts()
            let summary = egressSubscriptionSummary()
            let healthy = egressHealthRecord().delays.values.filter { $0 > 0 }.count
            egressStatusMessage = "\(summary.source) · \(egressPortEntries().count) 个节点（健康 \(healthy)）"
        }
        return ok
    }

    /// 清空活跃账号的节点绑定（下一次分配会随机选健康节点）。
    func resignActiveEgressNodes() {
        for index in state.accounts.indices {
            let account = state.accounts[index]
            if account.id == currentAccount?.id || account.isProTrialActive
                || (account.isUsable && account.isSilentlySwitchable && account.remainingCharacters > 0) {
                state.accounts[index].egressNode = nil
                state.accounts[index].egressIPSample = nil
            }
        }
        save()
    }
}
