import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0 根容器：侧边栏 + 6 页
//
// 旧版把「会员号」和「免费号」混在同一个账号池 tab 里，用户第一眼看不出
// 「我现在用的到底是不是会员号」。新版按语义拆开：
//   总览（一眼看状态）/ 会员（3 天 Pro 试用号）/ 号池（免费号 + 过期会员）
//   + 额度守护 / 注册与邮箱 / 自检排障。

extension Notification.Name {
    static let switchboardJumpToDiagnostics = Notification.Name("local.typeless.switchboard.jumpToDiagnostics")
    static let switchboardJumpToMembership = Notification.Name("local.typeless.switchboard.jumpToMembership")
    static let switchboardJumpToPool = Notification.Name("local.typeless.switchboard.jumpToPool")
}

struct RootView: View {
    @EnvironmentObject private var store: SwitchboardStore

    @State private var selection: SwitchboardTab = RootView.initialTab()
    @State private var selectedAccountID: UUID?

    /// 启动页可由 `defaults write local.typeless.switchboard switchboard.startTab membership`
    /// 指定（仅用于截图 / 自动化验证，默认总览）。
    private static func initialTab() -> SwitchboardTab {
        guard let raw = UserDefaults.standard.string(forKey: "switchboard.startTab"),
              let tab = SwitchboardTab(rawValue: raw) else { return .overview }
        return tab
    }
    @State private var apiKey = KeychainStore.readAPIKeyPreferringSidecar()
    @State private var commandLineAutomationStarted = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            Divider()

            VStack(spacing: 0) {
                GlobalStatusBar(selectedAccountID: $selectedAccountID)
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .fontDesign(.rounded)
        .onAppear {
            if selectedAccountID == nil {
                selectedAccountID = store.currentAccount?.id ?? store.poolAccounts.first?.id ?? store.state.accounts.first?.id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchboardJumpToDiagnostics)) { _ in
            selection = .diagnostics
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchboardJumpToMembership)) { _ in
            selection = .membership
        }
        .onReceive(NotificationCenter.default.publisher(for: .switchboardJumpToPool)) { _ in
            selection = .pool
        }
        .task {
            guard !commandLineAutomationStarted else { return }
            commandLineAutomationStarted = true
            if await store.runCommandLineAutomaticReplacementIfRequested() {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    // MARK: 侧边栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 品牌区
            HStack(spacing: 10) {
                Image(systemName: "switch.2")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(
                        LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Typeless")
                        .font(.system(size: 14, weight: .bold))
                    Text("Switchboard")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 14)

            sectionLabel("工作台")
            VStack(spacing: 2) {
                ForEach([SwitchboardTab.overview, .membership, .pool, .egress]) { tab in
                    SidebarItem(tab: tab, isSelected: selection == tab) { selection = tab }
                }
            }
            .padding(.horizontal, 8)

            sectionLabel("运行与设置")
            VStack(spacing: 2) {
                ForEach([SwitchboardTab.quotaGuard, .registration, .diagnostics]) { tab in
                    SidebarItem(tab: tab, isSelected: selection == tab) { selection = tab }
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            // 底部：运行状态（v4.3.0：以「守护是否真的在跑」为准，不再让用户以为没开）
            VStack(alignment: .leading, spacing: 6) {
                let agentLoaded = QuotaGuardLaunchAgent.isLoaded
                let inAppLoop = store.state.settings.isAutoRotateEnabled
                HStack(spacing: 6) {
                    Circle()
                        .fill((agentLoaded || inAppLoop) ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(agentLoaded
                         ? "额度守护运行中（每分钟）"
                         : (inAppLoop ? "额度守护运行中（App 内）" : "额度守护未开启"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text(agentLoaded
                         ? (inAppLoop ? "App 内循环也开着" : "App 内循环由开机守护接管")
                         : "建议到「额度守护」页安装开机守护")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text("v\(AppVersion.short) · build \(AppVersion.build)")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 190)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
            .textCase(.uppercase)
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 5)
    }

    // MARK: 内容区

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .overview:
            OverviewTabView(selectedAccountID: $selectedAccountID)
        case .membership:
            MembershipTabView(selectedAccountID: $selectedAccountID)
        case .pool:
            PoolTabView(selectedAccountID: $selectedAccountID)
        case .egress:
            EgressTabView()
        case .quotaGuard:
            QuotaGuardTabView()
        case .registration:
            RegistrationTabView(apiKey: $apiKey, selectedAccountID: $selectedAccountID)
        case .diagnostics:
            DiagnosticsTabView()
        }
    }
}

// MARK: - 顶部常驻状态带

private struct GlobalStatusBar: View {
    @EnvironmentObject private var store: SwitchboardStore
    @Binding var selectedAccountID: UUID?

    private var current: Account? { store.currentAccount }

    private var remaining: Int? {
        store.liveRemainingCharacters ?? current?.remainingCharacters
    }

    private var limit: Int? {
        store.lastQuotaMonthlyLimit ?? current?.effectiveMonthlyLimit
    }

    var body: some View {
        HStack(spacing: 14) {
            // 当前账号身份：会员 vs 免费
            Button {
                NotificationCenter.default.post(name: .switchboardJumpToMembership, object: nil)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: (current?.isProTrialActive ?? false) ? "crown.fill" : "person.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle((current?.isProTrialActive ?? false) ? Color.white : Color.secondary)
                        .frame(width: 26, height: 26)
                        .background((current?.isProTrialActive ?? false) ? Color.purple : Color.primary.opacity(0.08))
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(current?.isProTrialActive == true ? "Pro 会员号" : "免费号")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle((current?.isProTrialActive ?? false) ? Color.purple : Color.secondary)
                        Text(current?.email ?? "未登录")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 180, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("当前 Typeless 登录账号；点击查看会员页")

            Divider().frame(height: 26)

            // 额度
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("本周剩余")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(remaining.map { "\($0)" } ?? "—")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(remainingColor)
                    if let limit, limit > 0 {
                        Text("/ \(limit)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    if let source = store.lastQuotaSource, store.lastQuotaSyncFresh {
                        Text(source.displayName)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                if let remaining, let limit, limit > 0 {
                    QuotaBar(
                        progress: Double(remaining) / Double(limit),
                        tint: remainingColor,
                        height: 4
                    )
                    .frame(width: 150)
                }
            }

            Spacer(minLength: 8)

            if store.desktopOnboardingNeedsPatch {
                Button {
                    Task { _ = await store.skipTypelessDesktopOnboardingNow() }
                } label: {
                    Label("跳过引导", systemImage: "forward.end.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.purple)
                }
                .buttonStyle(.plain)
                .help("Typeless 新手引导未完成，点此跳过（会重启 Typeless）")
            }

            if store.diagnostics.contains(where: { $0.level == .error }) {
                Button {
                    NotificationCenter.default.post(name: .switchboardJumpToDiagnostics, object: nil)
                } label: {
                    Label("自检", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .help("部分功能受限，点此运行一键自检")
            }

            if store.isSyncingSession {
                ProgressView().controlSize(.small)
            }

            Button {
                Task { await store.runQuotaGuardOnceFromUI() }
            } label: {
                Label("立即巡检", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isSwitchBusy)

            Button {
                Task {
                    selectedAccountID = await store.runSmartSwitch(
                        apiKey: KeychainStore.readAPIKeyPreferringSidecar(),
                        domain: store.state.settings.domains.first ?? "",
                        expiryTime: 0,
                        from: selectedAccountID,
                        forceSwitch: true
                    )
                }
            } label: {
                Label(store.isSwitchBusy ? "换号中…" : "换会员号", systemImage: "bolt.horizontal.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.purple)
            .disabled(store.isSwitchBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var remainingColor: Color {
        guard let remaining else { return .secondary }
        let threshold = SmartSwitchPolicy.normalizeThreshold(store.state.settings.autoRotateRemainingThreshold)
        if remaining <= 0 { return .red }
        if remaining < threshold { return .orange }
        return .green
    }
}
