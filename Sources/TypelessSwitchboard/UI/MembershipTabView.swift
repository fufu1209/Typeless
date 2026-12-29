import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0 会员：只放 3 天 Pro 试用号
//
// 会员是会员：
//   * 当前正在用的会员号（倒计时 / 剩余额度 / 一键换）；
//   * 会员备用号（下一个接班的号，随时可切）；
//   * 已过期会员（试用结束 → 已转入号池当免费号，不再占会员位）。

struct MembershipTabView: View {
    @EnvironmentObject private var store: SwitchboardStore
    @Binding var selectedAccountID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TabHeading(
                    title: "会员",
                    subtitle: "新注册账号 = 3 天 Pro 试用（23333 字/周）。到期前自动换新，过期后落入号池当免费号。",
                    symbolName: SwitchboardTab.membership.symbolName
                )

                MemberHeroCard(selectedAccountID: $selectedAccountID)

                HStack(alignment: .top, spacing: 14) {
                    spareMembersCard
                    rotationRulesCard
                        .frame(width: 320)
                }

                expiredMembersCard

                if !store.isDesktopSessionPresent() {
                    SettingsCard(title: "登录态异常", symbolName: "exclamationmark.triangle") {
                        NoteLine(text: "Typeless 当前没有登录态。点下面按钮恢复一个可用账号的会话。", color: .orange)
                        Button {
                            Task {
                                let message = await store.repairDesktopLogin()
                                store.statusMessage = message
                            }
                        } label: {
                            Label("修复登录", systemImage: "wrench.and.screwdriver")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1120, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: 会员备用号

    private var spareMembersCard: some View {
        SettingsCard(title: "会员备用号", symbolName: "crown.fill") {
            let spares = store.spareMemberAccounts
            if spares.isEmpty {
                NoteLine(
                    text: "目前没有可作为接班人的会员号。当前会员到期前 6 小时（或额度将尽时）会自动注册一个。",
                    lineLimit: 3
                )
            } else {
                ForEach(spares) { account in
                    HStack(spacing: 10) {
                        Image(systemName: "crown.fill")
                            .font(.caption)
                            .foregroundStyle(.purple)
                            .frame(width: 26, height: 26)
                            .background(Color.purple.opacity(0.12))
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.email)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let end = account.trialEndsAt {
                                Text("Pro 试用剩 \(TrialFormat.remainingText(until: end)) · \(TrialFormat.clock(end)) 到期 · 剩余 \(account.remainingCharacters)/\(account.effectiveMonthlyLimit)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button("切到此号") {
                            Task {
                                let success = await store.switchActiveAccountSilently(
                                    to: account.id,
                                    markPreviousExhausted: store.currentAccount?.id,
                                    activateTypeless: true,
                                    trigger: .manual
                                )
                                if success { selectedAccountID = account.id }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .controlSize(.small)
                        .disabled(store.isSwitchBusy)
                    }
                    .padding(.vertical, 4)
                    if account.id != spares.last?.id { Divider() }
                }
            }

            if store.isRunningAutomaticReplacement {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(store.statusMessage.isEmpty ? "正在后台注册会员备用号…" : store.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    // v4.1.0：注册会员号 = 后台静默热备 —— 不退出/不重启 Typeless、
                    // 不切当前桌面/Chrome 账号，也不切换当前使用号。注册完成后再由
                    // 「立即换会员号」或自动轮换切过去。
                    Task {
                        _ = await store.runOneClickAutomaticReplacement(
                            apiKey: KeychainStore.readAPIKeyPreferringSidecar(),
                            domain: store.state.settings.domains.first ?? "",
                            expiryTime: 0,
                            from: selectedAccountID,
                            preserveCurrentAccount: true,
                            interactive: false
                        )
                    }
                } label: {
                    Label(
                        store.isRunningAutomaticReplacement ? "后台注册中…" : "注册会员备用号（无感）",
                        systemImage: "plus.circle.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isSwitchBusy)
                .help("后台静默注册新的 3 天 Pro 试用号，不退出/不重启 Typeless，也不切换当前账号；完成后出现在上方备用号列表")

                Button {
                    Task { await store.runQuotaGuardOnceFromUI() }
                } label: {
                    Label("同步额度", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isSwitchBusy)
            }
        }
    }

    // MARK: 轮换规则（说人话版）

    private var rotationRulesCard: some View {
        SettingsCard(title: "轮换规则", symbolName: "arrow.triangle.2.circlepath") {
            ruleRow(1, "用会员号", "3 天 Pro 试用 = 注册起 72 小时，23333 字/周")
            ruleRow(2, "到期换新", "到期前 2 小时自动切到到期最晚的新会员号；本周剩余 ≤ 阈值（默认 200 字）也会提前换")
            ruleRow(3, "旧号留用", "试用结束自动回落 2000 字/周，留在号池里继续轮换（不删除）")
            Divider()
            NoteLine(
                text: "当前会员到期前 6 小时会自动在后台注册新的会员备用号（不重启 Typeless、不切当前账号）；如果额度先用完，也会立刻补一个会员备用号并切换。",
                lineLimit: 4
            )
        }
    }

    private func ruleRow(_ index: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.purple)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 已过期会员 → 号池

    private var expiredMembersCard: some View {
        SettingsCard(title: "已过期会员（已转入号池）", symbolName: "clock.badge.checkmark") {
            let expired = store.expiredMemberAccounts
            if expired.isEmpty {
                NoteLine(text: "还没有过期的会员号。", lineLimit: 2)
            } else {
                HStack(spacing: 8) {
                    StatusBadge(text: "\(expired.count) 个", color: .secondary)
                    Text("按免费档（2000 字/周）留在号池里继续轮换")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看号池") {
                        NotificationCenter.default.post(name: .switchboardJumpToPool, object: nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }
}
