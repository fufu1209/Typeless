import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0 总览：一眼回答「现在用的什么号 / 还剩多少 / 号池怎么样」

struct OverviewTabView: View {
    @EnvironmentObject private var store: SwitchboardStore
    @Binding var selectedAccountID: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TabHeading(
                    title: "总览",
                    subtitle: "会员是会员，号池是号池 —— 这一页只回答现在什么状态、下一步做什么。",
                    symbolName: SwitchboardTab.overview.symbolName
                )

                HStack(alignment: .top, spacing: 14) {
                    MemberHeroCard(selectedAccountID: $selectedAccountID)
                    quickActions
                        .frame(width: 230)
                }

                statsRow

                HStack(alignment: .top, spacing: 14) {
                    poolSnapshot
                    recentSwitches
                }
            }
            .padding(20)
            .frame(maxWidth: 1120, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: 快捷操作

    private var quickActions: some View {
        SettingsCard(title: "快捷操作", symbolName: "bolt.fill") {
            Button {
                Task { await store.runQuotaGuardOnceFromUI() }
            } label: {
                Label("立即巡检一次", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .controlSize(.regular)
            .disabled(store.isSwitchBusy)

            Button {
                store.openInstalledTypelessApp()
            } label: {
                Label("打开 Typeless", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            if !store.isDesktopSessionPresent() {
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

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.purple)
                Text("每 3 天一个会员号")
                    .font(.caption.weight(.semibold))
            }
            NoteLine(
                text: "到期前 2 小时自动切到新的会员号；过期号落入号池当免费号继续轮换。",
                lineLimit: 3
            )
        }
    }

    // MARK: 统计

    private var statsRow: some View {
        HStack(spacing: 12) {
            StatCard(
                title: "会员备用号",
                value: "\(store.spareMemberAccounts.count)",
                subtitle: "准备好接班的 Pro 试用号",
                symbolName: "crown.fill",
                tint: .purple
            )
            StatCard(
                title: "号池可用",
                value: "\(store.usablePoolAccountCount)",
                subtitle: "免费档可静默切换",
                symbolName: "person.3.fill",
                tint: .indigo
            )
            StatCard(
                title: "号池剩余字数",
                value: format(store.usablePoolRemaining),
                subtitle: "只统计能切过去的号",
                symbolName: "textformat.size",
                tint: .teal
            )
            StatCard(
                title: "待确认",
                value: "\(store.pendingReviewAccountIDs().count)",
                subtitle: "注册未证明完成的候选",
                symbolName: "checkmark.seal.fill",
                tint: .orange
            )
        }
    }

    // MARK: 号池速览

    private var poolSnapshot: some View {
        SettingsCard(title: "号池速览（免费号）", symbolName: "person.3.fill") {
            let pool = store.poolAccounts
            let usable = pool.filter { $0.isUsable && $0.isSilentlySwitchable && $0.remainingCharacters > 0 }
            let exhausted = pool.filter { $0.status == .exhausted || $0.remainingCharacters == 0 }
            let pending = pool.filter { $0.effectiveReviewState == .pending }
            let paused = pool.filter { $0.status == .paused }

            HStack(spacing: 8) {
                StatusBadge(text: "可用 \(usable.count)", color: .green)
                StatusBadge(text: "用尽 \(exhausted.count)", color: .red)
                StatusBadge(text: "待确认 \(pending.count)", color: .orange)
                StatusBadge(text: "暂停 \(paused.count)", color: .secondary)
                Spacer()
            }

            if usable.isEmpty {
                NoteLine(text: "号池里暂时没有「带会话、可用、还有额度」的免费号。", lineLimit: 2)
            } else {
                ForEach(usable.prefix(5)) { account in
                    Button {
                        selectedAccountID = account.id
                        NotificationCenter.default.post(name: .switchboardJumpToPool, object: nil)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.email)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("剩余 \(account.remainingCharacters) / \(account.effectiveMonthlyLimit)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            QuotaBar(
                                progress: account.usageRatio == 0 ? 1 : (1 - account.usageRatio),
                                tint: .teal,
                                height: 5
                            )
                            .frame(width: 90)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            Button {
                NotificationCenter.default.post(name: .switchboardJumpToPool, object: nil)
            } label: {
                Label("进入号池管理全部 \(pool.count) 个免费号", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: 最近换号

    private var recentSwitches: some View {
        SettingsCard(title: "最近换号", symbolName: "clock.arrow.circlepath") {
            let entries = Array(store.switchHistoryEntries.prefix(6))
            if entries.isEmpty {
                NoteLine(text: "还没有换号记录。", lineLimit: 2)
            } else {
                ForEach(entries) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(entry.succeeded ? .green : .red)
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.toEmail ?? entry.fromEmail ?? "—")
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(entry.trigger.displayName) · \(TrialFormat.clock(entry.at))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(format: "%.1fs", entry.durationSeconds))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func format(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}
