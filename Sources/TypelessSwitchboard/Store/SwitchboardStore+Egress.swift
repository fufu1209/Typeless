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
            guard trimmed.hasPrefix("name:") else { continue }
            let name = Self.stripYAMLQuotes(String(trimmed.dropFirst("name:".count)))
            guard !name.isEmpty else { continue }
            if name.contains("剩余流量") || name.contains("套餐到期") { continue }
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

    // MARK: 启动 / 重建出口层

    func egressProcessAlive() -> Bool {
        if EgressRuntimeRegistry.running, EgressRuntimeRegistry.managedPID > 0 {
            return kill(EgressRuntimeRegistry.managedPID, 0) == 0
        }
        guard let text = try? String(contentsOf: egressPIDURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return false }
        return kill(pid, 0) == 0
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
        let sourceURL = egressSourceConfigURL()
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

        if !force, !configChanged, egressProcessAlive(), await egressControllerReachable() {
            EgressRuntimeRegistry.running = true
            egressStatusMessage = "出口层运行中 · \(entries.count) 个节点"
            return true
        }

        // 停止旧进程（配置变了 / 强制重建 / 上次超时）
        let oldPID = EgressRuntimeRegistry.managedPID > 0
            ? EgressRuntimeRegistry.managedPID
            : (Int32((try? String(contentsOf: egressPIDURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1)
        if oldPID > 0, kill(oldPID, 0) == 0 {
            kill(oldPID, SIGTERM)
            try? await Task.sleep(nanoseconds: 300_000_000)
            if kill(oldPID, 0) == 0 { kill(oldPID, SIGKILL) }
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
        let entries = egressPortEntries()
        guard !entries.isEmpty, let index = accountIndex(id: accountID) else { return nil }
        if let existing = state.accounts[index].egressNode,
           entries.contains(where: { $0.node == existing }) {
            return existing
        }
        let others = state.accounts.filter { $0.id != accountID }
        let used = Set(others.compactMap { $0.egressNode })
        var picked: EgressPortEntry? = entries.first { !used.contains($0.node) }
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
                picked = entries.first { $0.node == node }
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
        let entries = egressPortEntries()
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
}
