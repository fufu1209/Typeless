import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0：界面分层（会员 / 号池）的只读查询
//
// 界面不再直接 `state.accounts.filter {...}` 到处写口径 —— 会员与号池怎么分，
// 只在这里定义一次，总览 / 会员 / 号池三个页面共用。

extension SwitchboardStore {

    /// 当前 Typeless 正在用的账号（按 liveAccountEmail 匹配）。
    var currentAccount: Account? {
        let email = liveAccountEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !email.isEmpty else { return nil }
        return state.accounts.first { $0.email.lowercased() == email }
    }

    /// 仍在 3 天 Pro 试用期内的账号（会员页用）。
    var memberAccounts: [Account] {
        state.accounts
            .filter { $0.isProTrialActive }
            .sorted { ($0.trialEndsAt ?? .distantPast) > ($1.trialEndsAt ?? .distantPast) }
    }

    /// 可用的会员备用号：与策略同一口径 —— 仍在试用期、能静默注入、未暂停、还有额度，
    /// 并且「足够新鲜」：比当前号晚 1 小时以上到期（没有当前试用号时要求剩余 > 2 小时）。
    /// 否则会出现「列表说有备用号、健康检查却说暂无新鲜备用号」的自相矛盾。
    var spareMemberAccounts: [Account] {
        let now = Date()
        let current = currentAccount
        let currentEnd = current?.trialEndsAt.flatMap { $0 > now ? $0 : nil }
        return memberAccounts.filter { account in
            guard account.id != current?.id,
                  account.isUsable,
                  account.isSilentlySwitchable,
                  account.remainingCharacters > 0,
                  let end = account.trialEndsAt, end > now else { return false }
            if let currentEnd {
                return end > currentEnd.addingTimeInterval(SmartSwitchPolicy.trialSpareFreshMarginSeconds)
            }
            return end > now.addingTimeInterval(7200)
        }
    }

    /// 号池 = 免费档账号（从未试用 / 试用已过期）。过期会员自动落在这里继续轮换。
    var poolAccounts: [Account] {
        state.accounts.filter { !$0.isProTrialActive }
    }

    /// 已过期的会员号（曾经试用过，现在按 2000 字/周留在号池）。
    var expiredMemberAccounts: [Account] {
        state.accounts.filter { account in
            guard let end = account.trialEndsAt else { return false }
            return end <= Date()
        }
    }

    /// 号池里「可用且能静默切换」的数量。
    var usablePoolAccountCount: Int {
        poolAccounts.filter { $0.isUsable && $0.isSilentlySwitchable && $0.remainingCharacters > 0 }.count
    }

    /// 号池可用号的剩余字数总和（只算能静默切过去的）。
    var usablePoolRemaining: Int {
        poolAccounts
            .filter { $0.isUsable && $0.isSilentlySwitchable }
            .reduce(0) { $0 + $1.remainingCharacters }
    }
}
