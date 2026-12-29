import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.1.0 独立出口：每号固定节点 + 独立本地端口（IP 隔离）
//
// 这一页只回答两件事：
//   1. 出口层是否在运行、有多少个独立出口节点；
//   2. 每个账号绑定了哪个出口节点、最近一次实测的出口 IP 是多少。

struct EgressTabView: View {
    @EnvironmentObject private var store: SwitchboardStore
    @State private var isWorking = false
    @State private var testingAccountID: UUID?
    @State private var subscriptionText = ""
    @State private var subscriptionInitialized = false

    private var entries: [EgressPortEntry] { store.egressPortEntries() }
    private var assignedCount: Int { store.state.accounts.filter { $0.egressNode != nil }.count }
    private var current: Account? { store.currentAccount }

    private var trackedAccounts: [Account] {
        let list = store.state.accounts.filter { $0.egressNode != nil || $0.isProTrialActive }
        return list.sorted { lhs, rhs in
            if lhs.id == current?.id { return true }
            if rhs.id == current?.id { return false }
            if lhs.isProTrialActive != rhs.isProTrialActive { return lhs.isProTrialActive }
            return lhs.email < rhs.email
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TabHeading(
                    title: "独立出口",
                    subtitle: "每个账号固定一个独立出口节点与本地端口：浏览器注册 / 浏览器会话按账号走独立 IP；桌面端 Typeless 受其内置代理设置影响（见下方说明）。",
                    symbolName: SwitchboardTab.egress.symbolName
                )

                HStack(alignment: .top, spacing: 14) {
                    statusCard
                    currentCard.frame(width: 340)
                }

                subscriptionCard
                assignmentsCard
                rulesCard
            }
            .padding(20)
            .frame(maxWidth: 1120, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear {
            if !subscriptionInitialized {
                subscriptionText = store.state.settings.egressSubscriptionURL
                subscriptionInitialized = true
            }
        }
    }

    // MARK: 代理订阅（v4.2.0）

    private var subscriptionCard: some View {
        SettingsCard(
            title: "代理订阅（节点来源）",
            symbolName: "link",
            footnote: "在下面粘贴 Clash 订阅链接并点「保存并更新订阅」。会自动拉取节点；在线失败时优先用 FlClash 本地订阅缓存，仍失败则退回 FlClash 当前配置。更新后会做节点延迟测速，并把健康节点随机分配给活跃账号（每号不重复）。"
        ) {
            TextField("https://…/api/v1/client/subscribe?token=…（留空则使用 FlClash 当前配置）", text: $subscriptionText)
                .textFieldStyle(.roundedBorder)
                .disabled(isWorking)

            HStack(spacing: 8) {
                Button {
                    run {
                        subscriptionInitialized = true
                        _ = await store.applyEgressSubscription(url: subscriptionText)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isWorking { ProgressView().controlSize(.small) }
                        Label("保存并更新订阅", systemImage: "arrow.down.circle.fill")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(isWorking)

                Button {
                    subscriptionText = ""
                    subscriptionInitialized = true
                    run { _ = await store.applyEgressSubscription(url: "") }
                } label: {
                    Label("清空（改用 FlClash 配置）", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isWorking)
            }

            let summary = store.egressSubscriptionSummary()
            let record = store.egressHealthRecord()
            let healthyCount = record.delays.values.filter { $0 > 0 }.count
            InfoLine(label: "当前节点来源", value: summary.source, color: .secondary)
            if let updated = summary.updatedAt {
                InfoLine(label: "最近更新", value: Self.formatDate(updated), color: .secondary)
            }
            if let errorText = summary.error, !errorText.isEmpty {
                NoteLine(text: errorText, color: .orange, lineLimit: 2)
            }
            if !record.delays.isEmpty {
                let stamp = record.checkedAt.map { Self.formatDate($0) } ?? "—"
                InfoLine(label: "健康节点", value: "\(healthyCount) / \(store.egressPortEntries().count) · 测速于 \(stamp)", color: healthyCount > 0 ? .green : .orange)
            }
        }
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    // MARK: 出口层状态

    private var statusCard: some View {
        SettingsCard(title: "出口层", symbolName: "lock.shield.fill", footnote: nil) {
            let alive = store.egressProcessAlive()
            HStack(spacing: 8) {
                Circle()
                    .fill(alive ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(alive ? "mihomo 出口层运行中" : "出口层未运行")
                    .font(.callout.weight(.semibold))
                Spacer()
                StatusBadge(text: "节点 \(entries.count)", color: .indigo)
                StatusBadge(text: "已绑定 \(assignedCount)/\(store.state.accounts.count)", color: .teal)
            }

            if !store.egressStatusMessage.isEmpty {
                NoteLine(text: store.egressStatusMessage, color: .secondary, lineLimit: 2)
            }

            if entries.isEmpty {
                NoteLine(
                    text: "还没有读到代理节点。请确认 mihomo 已安装（brew install mihomo），且 FlClash 配置存在。",
                    color: .orange,
                    lineLimit: 3
                )
            }

            HStack(spacing: 8) {
                Button {
                    run { await store.ensureEgressProxyRunning(force: true); _ = store.assignEgressNodesToActiveAccounts() }
                } label: {
                    Label("启动 / 重建出口层", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(isWorking)

                Button {
                    run { _ = store.assignEgressNodesToActiveAccounts() }
                } label: {
                    Label("给活跃账号分配节点", systemImage: "person.badge.shield.checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isWorking || entries.isEmpty)
            }

            Divider()

            let hasSubCache = !store.state.settings.egressSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && FileManager.default.fileExists(atPath: store.egressSubscriptionCacheURL.path)
            InfoLine(label: "节点配置文件", value: hasSubCache ? store.egressSubscriptionCacheURL.path : store.egressSourceConfigURL().path, color: .secondary)
            InfoLine(label: "出口进程", value: store.mihomoExecutablePath() ?? "未找到 mihomo", color: .secondary)
            InfoLine(label: "端口范围", value: entries.isEmpty ? "—" : "127.0.0.1:\(entries.first?.port ?? 0)–\(entries.last?.port ?? 0)", color: .secondary)
        }
    }

    // MARK: 当前账号出口

    private var currentCard: some View {
        SettingsCard(title: "当前账号出口", symbolName: "crown.fill") {
            if let current {
                InfoLine(label: "邮箱", value: current.email, color: .primary)
                InfoLine(label: "出口节点", value: current.egressNode ?? "未分配", color: current.egressNode == nil ? .orange : .primary)
                if let entry = store.egressEntry(forNode: current.egressNode) {
                    InfoLine(label: "本地端口", value: "127.0.0.1:\(entry.port)（socks5 / http 混合）", color: .secondary)
                }
                InfoLine(label: "实测出口 IP", value: current.egressIPSample ?? "未检测", color: current.egressIPSample == nil ? .secondary : .green)
            } else {
                NoteLine(text: "当前没有检测到正在使用的 Typeless 账号。", lineLimit: 2)
            }

            Button {
                guard let id = current?.id else { return }
                run {
                    _ = await store.ensureEgressProxyRunning()
                    let ip = await store.testEgressIP(accountID: id)
                    store.statusMessage = "出口 IP 检测：\(ip)"
                }
            } label: {
                HStack(spacing: 6) {
                    if isWorking { ProgressView().controlSize(.small) }
                    Label("检测当前账号出口 IP", systemImage: "globe")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isWorking || current == nil)

            NoteLine(text: "浏览器注册/会话走该端口；切号或重启 Typeless 时也会带上 --proxy-server。实测 Typeless 2.18.0 会在会话层覆盖该开关，桌面端实际出口仍跟随 FlClash 的全局节点（当前已知限制）。", lineLimit: 4)
        }
    }

    // MARK: 账号绑定列表

    private var assignmentsCard: some View {
        SettingsCard(
            title: "账号 ↔ 出口节点",
            symbolName: "list.bullet.rectangle",
            footnote: "每个账号固定一个节点（独立出口 IP）；节点不足时优先保障当前号、3 天 Pro 试用号和可静默切换的可用号。检测按钮会通过该账号的出口端口实测公网 IP。"
        ) {
            if trackedAccounts.isEmpty {
                NoteLine(text: "暂无已绑定账号。点上面的「启动 / 重建出口层」或「给活跃账号分配节点」。", lineLimit: 2)
            } else {
                ForEach(trackedAccounts) { account in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if account.isProTrialActive {
                                    StatusBadge(text: "Pro 试用", color: .purple)
                                }
                                if account.id == current?.id {
                                    StatusBadge(text: "当前", color: .green)
                                }
                                Text(account.email)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            HStack(spacing: 6) {
                                Text("出口：\(account.egressNode ?? "未分配")")
                                    .font(.caption2)
                                    .foregroundStyle(account.egressNode == nil ? Color.orange : Color.secondary)
                                Text("· \(store.egressProxyServer(for: account) ?? "无代理端口")")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text("· IP \(account.egressIPSample ?? "未检测")")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            testingAccountID = account.id
                            Task {
                                _ = await store.ensureEgressProxyRunning()
                                _ = await store.testEgressIP(accountID: account.id)
                                testingAccountID = nil
                            }
                        } label: {
                            if testingAccountID == account.id {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("检测 IP")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(testingAccountID != nil)
                    }
                    .padding(.vertical, 3)
                    if account.id != trackedAccounts.last?.id { Divider() }
                }
            }
        }
    }

    // MARK: 说明

    private var rulesCard: some View {
        SettingsCard(title: "隔离规则", symbolName: "info.circle") {
            NoteLine(text: "1. 一个账号只绑定一个出口节点；注册 / 打开账号浏览器会话都用同一个端口，同一账号始终同一浏览器出口 IP。", color: .primary, lineLimit: 2)
            NoteLine(text: "2. 注册浏览器（Playwright）通过 proxy 走绑定端口（已实测生效）。Typeless 桌面端启动时附带 --proxy-server=socks5://127.0.0.1:<端口>，但实测 2.18.0 会覆盖该开关 —— 桌面端出口仍由 FlClash 全局节点决定。", color: .orange, lineLimit: 3)
            NoteLine(text: "3. 出口层是本工具自己的 mihomo 进程（独立目录、绑定物理网卡），只读复用 FlClash 的节点配置，不修改 FlClash 的任何设置。", color: .primary, lineLimit: 3)
            NoteLine(text: "4. 账号绑定的节点会用「检测 IP」写回最近实测值；若某个节点失效，可在上方重建出口层后重测，或重新分配节点。", color: .primary, lineLimit: 2)
        }
    }

    private func run(_ operation: @escaping () async -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            await operation()
            isWorking = false
        }
    }
}
