import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0 会员相关组件（总览页 + 会员页共用）

/// 把「还剩多久到期 / 多久算一个试用」转成人话。
enum TrialFormat {
    static func remainingText(until date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "已到期" }
        let days = Int(seconds) / 86_400
        let hours = (Int(seconds) % 86_400) / 3600
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        let minutes = (Int(seconds) % 3600) / 60
        return hours > 0 ? "\(hours) 小时 \(minutes) 分" : "\(max(minutes, 1)) 分钟"
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

/// 大号会员状态卡：当前会员号 / 试用倒计时 / 本周额度 / 一键换号。
struct MemberHeroCard: View {
    @EnvironmentObject private var store: SwitchboardStore
    @Binding var selectedAccountID: UUID?
    var compact: Bool = false

    private var account: Account? { store.currentAccount }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: isTrial ? "crown.fill" : "person.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(isTrial ? "PRO 会员号" : (account == nil ? "未登录" : "免费号"))
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.2)
                Spacer()
                if let account, isTrial, let end = account.trialEndsAt {
                    Text("\(TrialFormat.clock(end)) 到期")
                        .font(.system(size: 11))
                        .opacity(0.8)
                }
            }
            .foregroundStyle(.white.opacity(0.92))

            if let account {
                Text(account.email)
                    .font(.system(size: compact ? 18 : 22, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isTrial, let end = account.trialEndsAt {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(TrialFormat.remainingText(until: end))
                            .font(.system(size: compact ? 26 : 34, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("后到期，自动换下一个会员号")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                } else {
                    Text("免费档 · 每周 2,000 字 — 有会员号时会自动切过去")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }

                // 本周额度
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("本周剩余")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        let remaining = store.liveRemainingCharacters ?? account.remainingCharacters
                        let limit = account.effectiveMonthlyLimit
                        Text("\(remaining) / \(limit)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.22))
                            Capsule()
                                .fill(.white)
                                .frame(width: max(0, min(CGFloat(Double(store.liveRemainingCharacters ?? account.remainingCharacters) / Double(max(account.effectiveMonthlyLimit, 1))), 1)) * geo.size.width)
                        }
                    }
                    .frame(height: 6)
                }

                // v4.1.0：当前账号的独立出口（每号固定节点 / 本地端口 / 实测 IP）。
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                    if let node = account.egressNode {
                        Text("浏览器出口：\(node)\(account.egressIPSample.map { " · IP \($0)" } ?? "")")
                    } else {
                        Text("浏览器出口：未分配（到「独立出口」页启动）")
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
            } else {
                Text("Typeless 当前未登录")
                    .font(.system(size: compact ? 18 : 22, weight: .bold))
                    .foregroundStyle(.white)
                Text("点「修复登录」把可用账号会话写回去")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 8) {
                if isTrial {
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
                        Label("立即换会员号", systemImage: "bolt.horizontal.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white)
                            .foregroundStyle(.purple)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSwitchBusy)
                } else {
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
                        Label("切到会员号", systemImage: "crown.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white)
                            .foregroundStyle(.indigo)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSwitchBusy)
                }

                Button {
                    NotificationCenter.default.post(name: .switchboardJumpToMembership, object: nil)
                } label: {
                    Label("会员详情", systemImage: "arrow.up.right")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.18))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(compact ? 16 : 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: isTrial ? [Color(red: 0.36, green: 0.25, blue: 0.86), Color(red: 0.58, green: 0.30, blue: 0.88)] : [Color(nsColor: .darkGray), Color(nsColor: .gray)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: (isTrial ? Color.purple : Color.black).opacity(0.18), radius: 14, x: 0, y: 6)
    }

    private var isTrial: Bool { account?.isProTrialActive ?? false }
}
