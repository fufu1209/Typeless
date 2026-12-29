import SwiftUI
import AppKit
import ApplicationServices
import Combine
import Security
import Darwin
import TypelessSwitchboardCore

extension SwitchboardStore {
    func startRotateMonitor(kickImmediately: Bool = false) {
        if rotateMonitorTask != nil {
            if kickImmediately {
                // 已在跑：额外触发一轮，不拆掉现有循环。
                Task { [weak self] in
                    _ = await self?.performAutoRotateCheck()
                }
            }
            return
        }
        let threshold = SmartSwitchPolicy.normalizeThreshold(state.settings.autoRotateRemainingThreshold)
        autoRotateMonitorStatus = kickImmediately
            ? "无感守护运行中：立即巡检…"
            : "无感守护运行中：约 \(SmartSwitchPolicy.defaultStartupDelaySeconds) 秒后首次读额度（阈值 \(threshold)）"
        rotateMonitorTask = Task { [weak self] in
            if !kickImmediately {
                do {
                    try await Task.sleep(nanoseconds: SmartSwitchPolicy.defaultStartupDelaySeconds * 1_000_000_000)
                } catch {
                    return
                }
            }

            while !Task.isCancelled {
                guard let self = self else { break }
                if self.state.settings.isAutoRotateEnabled {
                    _ = await self.performAutoRotateCheck()
                } else {
                    break
                }

                let delay = SmartSwitchPolicy.nextCheckDelaySeconds(
                    remaining: self.lastKnownRemainingForInterval,
                    threshold: self.state.settings.autoRotateRemainingThreshold,
                    intervalMinutes: self.state.settings.autoRotateCheckIntervalMinutes
                )
                do {
                    try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                } catch {
                    break
                }
            }
            await MainActor.run {
                self?.autoRotateMonitorStatus = self?.state.settings.isAutoRotateEnabled == true
                    ? "无感守护已暂停（可点菜单「立即巡检额度」恢复）"
                    : "无感守护已关闭"
            }
        }
    }

    func stopRotateMonitor() {
        rotateMonitorTask?.cancel()
        rotateMonitorTask = nil
        if !state.settings.isAutoRotateEnabled {
            autoRotateMonitorStatus = "无感守护已关闭"
        }
    }

    /// 休眠唤醒 / 用户点菜单时调用：确保守护循环在跑，并立刻同步一轮额度。
    func resumeRotateMonitorAfterWakeOrManualKick() {
        guard state.settings.isAutoRotateEnabled else {
            autoRotateMonitorStatus = "无感守护已关闭"
            return
        }
        if rotateMonitorTask == nil {
            startRotateMonitor(kickImmediately: true)
        } else {
            Task { [weak self] in
                _ = await self?.performAutoRotateCheck()
            }
        }
    }

    /// 用户主入口：点一下即可。优先池内静默切换，没有可注入会话时再全自动注册。

    func performAutoRotateCheck(apiKey: String? = nil) async -> UUID? {
        guard !isAutoRotateCheckInFlight else {
            autoRotateMonitorStatus = "巡检进行中（跳过重叠触发）"
            return nil
        }
        guard !isRunningAutomaticReplacement, !isRunningSmartSwitch else {
            autoRotateMonitorStatus = "换号进行中，本轮巡检跳过"
            return nil
        }

        // v2.8.2：GUI 与守护是两个进程，各自内存里的 lastForcedRotationAt 不同步。
        // 实测出现过 1 分钟内连续两次降级轮换（14:44/14:45、10:08/10:09），
        // 后一次把前一次刚注入的会话又换掉 —— 用户看到的就是反复登录 / 新手引导。
        // 用文件锁把「巡检 + 换号」串行化。
        guard let checkLock = QuotaCheckLock.acquire() else {
            autoRotateMonitorStatus = "另一进程正在巡检/换号，本轮跳过"
            return nil
        }
        defer { checkLock.release() }

        isAutoRotateCheckInFlight = true
        defer { isAutoRotateCheckInFlight = false }

        lastAutoRotateCheckAt = Date()
        autoRotateMonitorStatus = "正在同步额度…"

        // v2.6.8：apiKey 为 nil 时按运行模式解析。边车优先（两种模式都一样，
        // 边车就是同一个值的镜像，读它没有授权面）；只有边车为空时 GUI 才走
        // 钥匙串（首跑装 Key 之前条目不存在，秒返回空串，不会卡）。
        let key = (apiKey ?? resolveAPIKeyForCurrentMode()).trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = state.settings.domains.first ?? ""
        // v2.8.2：守护（launchd 单次进程）不再做自动注册。
        //
        // 实测教训（2026-11-19）：一次巡检在注册链路上挂了 20 分钟，看门狗才把它杀掉；
        // 而且注册失败会把桌面会话清空（user-data.json 消失），用户直接看到登录页。
        // 注册是「有人在电脑前才能兜底」的交互型操作，放回 GUI 或手动触发。
        let allowCreate = state.settings.autoCreateWhenPoolEmpty && !key.isEmpty && runMode != .daemonOnce

        // v2.8.2：额度已经陈旧、直读端口又没开时，先**修桥**（带端口重启 Typeless）再同步。
        // 这一步取代了旧的「盲轮换」：换号并不能让额度重新可读，只会反复登录。
        if isCDPQuotaEnabled, isQuotaDataStaleBeyondDegradeThreshold, await shouldRepairQuotaBridge() {
            autoRotateMonitorStatus = "额度直连端口未开启，正在带端口重启 Typeless 以恢复直读…"
            lastAutoRotateDecisionReason = "自动修复：带端口重启 Typeless（10 分钟内最多一次）"
            appendDaemonLog(
                remaining: nil,
                email: liveAccountEmail,
                reason: "自动修复额度直连：带端口重启 Typeless",
                resultID: nil
            )
            _ = await restartTypelessWithQuotaDebugPort()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let syncedID = await syncActiveAppSessionAndQuota()
        if lastSyncHitDeviceUserLimit {
            lastAutoRotateDecisionReason = "检测到设备登录用户数超限，跳过静默切换并全自动重置设备身份"
            guard allowCreate else {
                autoRotateMonitorStatus = runMode == .daemonOnce
                    ? "巡检完成：设备用户数超限（守护模式不做自动注册，请打开 App 处理）"
                    : "巡检完成：设备用户数超限，但未允许自动创建新号"
                statusMessage = runMode == .daemonOnce
                    ? "设备登录用户数已超限；守护不自动注册，请打开 App 手动换号/注册"
                    : "设备登录用户数已超限；请配置 MoeMail API Key 并开启「池空时自动注册新号」"
                return nil
            }
            if isRunningAutomaticReplacement || isRunningSmartSwitch {
                autoRotateMonitorStatus = "巡检完成：设备超限但其它换号进行中"
                return nil
            }
            // v2.6.9：设备超限的重置+注册同样受退避约束 —— 这条路径失败时
            // （MoeMail 不可用、注册被拒）旧逻辑会每分钟重烧一次地址。
            if isAutoRegistrationCoolingDown {
                let hint = autoRegistrationCooldownStatus
                autoRotateMonitorStatus = "巡检完成：设备超限待重置 · \(hint)"
                return nil
            }
            autoRotateMonitorStatus = "设备用户数超限，自动重置设备并注册中…"
            isRunningSmartSwitch = true
            defer { isRunningSmartSwitch = false }
            let newID = await runOneClickAutomaticReplacement(
                apiKey: key,
                domain: domain,
                expiryTime: 0,
                from: syncedID
            )
            noteAutoRegistrationAttempt(success: newID != nil)
            autoRotateMonitorStatus = newID != nil ? "守护中：已因设备超限完成重置换号" : "巡检完成：设备超限后的自动注册失败"
            return newID
        }

        guard let currentID = syncedID else {
            lastAutoRotateDecisionReason = "无法读取官方 App 登录态，本轮巡检跳过"
            autoRotateMonitorStatus = "巡检完成：未读到登录态（请保持 Typeless 已登录）"
            return nil
        }
        guard let currentIndex = accountIndex(id: currentID) else {
            autoRotateMonitorStatus = "巡检完成：账号未入库"
            return nil
        }

        liveAccountEmail = state.accounts[currentIndex].email

        // 本周额度 API 未成功时的处置。
        //
        // v2.6.7 起区分「偶发失败」与「持续失效」，不再一律跳过换号决策：
        //
        //   偶发失败（数据还不太陈旧）→ 继续保守跳过。一两次网络抖动就换号，
        //     等于用陈旧数字做决策，正是 v2.6.0 要避免的。
        //
        //   持续失效（距上次成功同步 ≥ 10 分钟）→ 降级用**本地缓存估算**继续决策。
        //     旧逻辑在这里 `return`，而 API 一旦长期不可用，自动换号就永久停摆：
        //     本机实测 2026-10-14 起 Typeless 服务端对 /user/usage_stats 上线
        //     JA3/TLS 指纹白名单（HTTP 418 / ja3_tls_code），到 10-24 已停摆 11 天、
        //     3182 条「跳过换号决策」，用户额度用完只能手动点「智能换号」。
        //
        //     判据用**时间**而非失败次数：守护是 launchd 拉起的单次进程
        //     （--daemon-check 跑完就退），内存计数每次重启归零，永远攒不到阈值；
        //     而 lastQuotaSyncAt 是持久化字段，天然跨进程累积。
        //
        // ⚠️ 降级口径必须保守：本地 remaining 是上次成功同步的快照，此后的真实
        //    消耗没有记录 ⇒ 会**高估**剩余。所以阈值按 quotaDegradedThresholdMultiplier
        //    放大，宁可早换，不可该换不换。
        var degradedEstimate = false
        if !lastQuotaSyncFresh {
            // v2.8.0：CDP 直读已经在 `syncActiveAppSessionAndQuota` 里试过一次了。
            // 这一步读屏是**第二条**兜底（Typeless 没带调试端口启动时才用得上）。
            //
            // 顺序调整（v2.8.0）：先试读屏，再喊「客户端被拒」。
            // v2.7.5 的顺序是反的 —— 一旦服务端返回 20006，读屏永远不会被尝试，
            // 而读屏本来是不依赖网络的，白白废掉一条链路。
            if let screenRemaining = await readTypelessOnScreenQuota() {
                // remainingCharacters 是只读计算属性（max(monthlyLimit - usedCharacters, 0)），
                // 要注入读屏得到的活剩余，只能改写 usedCharacters，保持 monthlyLimit 不变。
                let acct = state.accounts[currentIndex]
                state.accounts[currentIndex].usedCharacters = max(acct.monthlyLimit - screenRemaining, 0)
                liveRemainingCharacters = screenRemaining
                lastQuotaSource = .screenOCR
                lastAutoRotateDecisionReason = "额度取 Typeless 界面（直读不可用·读屏兜底），剩余 \(screenRemaining)"
            } else if lastSyncHitClientNotSupported {
                // 客户端指纹被拒是「本地无解、必须升级 App」的状态，与网络问题分开报，
                // 不能靠降级掩盖 —— 降级只会让用户以为还在自动保护中。
                lastAutoRotateDecisionReason = "Typeless 已拒绝本客户端（客户端指纹过期），自动换号停摆：请升级 Typeless Switchboard"
                autoRotateMonitorStatus = "⚠️ 自动换号已停摆：Typeless 拒绝本客户端指纹，需要新版本 App 适配"
                return currentID
            } else if isCDPQuotaEnabled {
                // v2.8.2：直读开着却读不到，且修桥也没成功 —— **不盲换号**。
                //
                // 旧行为是「降级用缓存估算 + 90 分钟强制轮换」。2026-11-18/19 实测后果：
                // 换号 → 注入的会话无效 → Typeless 变成未登录 → 触发自动注册 →
                // 注册失败 → 桌面会话被清空 → 用户只看到「一直让我登录」。
                // 额度未知时保留当前账号，才是安全动作。
                isQuotaAPIDegraded = false
                quotaDegradedReason = ""
                let portReason = lastCDPQuotaFailure.isEmpty ? "直读不可用" : lastCDPQuotaFailure
                lastAutoRotateDecisionReason = "额度未知（\(portReason)）；已暂停自动换号，保留当前账号"
                autoRotateMonitorStatus = "巡检完成：额度未知，已暂停自动换号（点「额度守护 → 自检直读」查看原因）"
                appendDaemonLog(
                    remaining: nil,
                    email: liveAccountEmail,
                    reason: "额度未知，暂停自动换号：\(portReason)",
                    resultID: currentID
                )
                return currentID
            } else if isQuotaDataStaleBeyondDegradeThreshold {
                degradedEstimate = true
                isQuotaAPIDegraded = true
                let staleMinutes = lastQuotaSyncAt.map { Int(Date().timeIntervalSince($0) / 60) } ?? -1
                lastQuotaSource = .cached
                quotaDegradedReason = "已 \(staleMinutes) 分钟没有拿到新鲜额度（直读/接口/读屏都失败），降级用本地缓存估算驱动换号（阈值已放大）"
                lastAutoRotateDecisionReason = quotaDegradedReason
            } else {
                lastAutoRotateDecisionReason = "本周额度 API 未刷新成功，跳过换号决策（避免陈旧数字）"
                autoRotateMonitorStatus = "巡检完成：\(weeklyQuotaSummaryLine)；本轮不换号"
                return currentID
            }
        }

        let remaining = state.accounts[currentIndex].remainingCharacters
        lastKnownRemainingForInterval = remaining
        liveRemainingCharacters = remaining

        let baseThreshold = SmartSwitchPolicy.normalizeThreshold(state.settings.autoRotateRemainingThreshold)
        let threshold = degradedEstimate
            ? max(baseThreshold * SwitchboardStore.quotaDegradedThresholdMultiplier, baseThreshold)
            : baseThreshold
        let candidates = smartSwitchCandidates(excluding: currentID)

        // v2.7.1：降级模式（额度 API 长期不可用，现在是常态）下，冻结的 remaining 永远 ≥ 阈值，
        // 常规 decide 必走 .none。改为：池内有新鲜备用号且冷却已过，则强制轮换过去，
        // 让用户不卡在已耗尽号上（与手动「智能换号」等价）。
        var decision: SmartSwitchDecision
        if degradedEstimate, let forced = makeForcedRotationDecision(candidates: candidates) {
            decision = forced
            lastAutoRotateDecisionReason = forced.reason
        } else {
            decision = SmartSwitchPolicy.decide(
                currentRemaining: remaining,
                threshold: threshold,
                forceSwitch: false,
                candidates: candidates,
                allowFullAutomaticReplacement: allowCreate,
                currentTrialEndsAt: state.accounts[currentIndex].trialEndsAt,
                now: Date()
            )
        }
        lastAutoRotateDecisionReason = decision.reason

        var resultID: UUID? = currentID

        switch decision.path {
        case .none:
            // 额度 ≥ 阈值：只监控、不换号；同时后台补热备，保证真到阈值时能秒切。
            autoRotateMonitorStatus = SmartSwitchPolicy.monitorIdleStatus(remaining: remaining, threshold: threshold)
                + " · \(weeklyQuotaSummaryLine)"
                + (degradedEstimate ? " · ⚠️ 估算模式（官方额度 API 不可用，阈值为正常 \(SwitchboardStore.quotaDegradedThresholdMultiplier) 倍）" : "")
            if allowCreate {
                // v2.9.0：热备注册挪到后台任务。
                // 以前在巡检里 await：注册一旦卡住（实测 20 分钟），
                // 巡检不返回、跨进程锁不释放、守护每分钟都在门外等 —— 额度也跟着陈旧。
                scheduleHotSpareRegistration(apiKey: key, domain: domain)
            }

        case .silentPoolSwitch:
            guard let targetID = decision.targetAccountID else {
                autoRotateMonitorStatus = "巡检完成：决策缺少目标账号"
                break
            }
            if isRunningAutomaticReplacement || isRunningSmartSwitch {
                autoRotateMonitorStatus = "巡检完成：其它换号进行中，跳过静默切换"
                break
            }
            autoRotateMonitorStatus = "剩余 \(remaining) < \(threshold)，正在静默换号（含设备身份轮换）…"
            let success = await switchActiveAccountSilently(
                to: targetID,
                markPreviousExhausted: currentID,
                activateTypeless: false,
                trigger: degradedEstimate ? .degradedForced : .automatic
            )
            if success {
                statusMessage = "无感换号完成 → \(decision.targetEmail ?? "")"
                autoRotateMonitorStatus = "守护中：已静默切换并轮换设备身份，继续监测"
                resultID = targetID
                if allowCreate {
                    scheduleHotSpareRegistration(apiKey: key, domain: domain)
                }
            } else if allowCreate {
                // v2.6.9：注册退避。失败后不立刻重试，否则守护每分钟烧一个
                // MoeMail 地址 + 一轮 Playwright（用户明确要求别过度占资源）。
                if isAutoRegistrationCoolingDown {
                    let hint = autoRegistrationCooldownStatus
                    statusMessage = "静默切换失败（\(lastSilentSwitchFailureReason.ifEmpty("未知原因"))）；\(hint)"
                    autoRotateMonitorStatus = "巡检完成：静默切换失败 · \(hint)"
                    break
                }
                autoRotateMonitorStatus = SmartSwitchPolicy.isDeviceUserLimitError(lastSilentSwitchFailureReason)
                    ? "静默命中设备限制，自动注册中…"
                    : "静默失败，自动注册中…"
                isRunningSmartSwitch = true
                defer { isRunningSmartSwitch = false }
                let newID = await runOneClickAutomaticReplacement(
                    apiKey: key,
                    domain: domain,
                    expiryTime: 0,
                    from: currentID
                )
                noteAutoRegistrationAttempt(success: newID != nil)
                autoRotateMonitorStatus = newID != nil ? "守护中：已注册并切换" : "巡检完成：自动注册失败"
                resultID = newID ?? currentID
            } else {
                statusMessage = "自动静默换号失败：\(lastSilentSwitchFailureReason.ifEmpty("未知原因"))；请配置 MoeMail API Key 或手动补号"
                autoRotateMonitorStatus = "巡检完成：静默切换失败"
            }

        case .fullAutomaticReplacement:
            // v2.6.9：同上，注册退避。
            if isAutoRegistrationCoolingDown {
                let hint = autoRegistrationCooldownStatus
                autoRotateMonitorStatus = "巡检完成：待自动注册 · \(hint)"
                break
            }
            autoRotateMonitorStatus = "剩余 \(remaining) < \(threshold) 且无备用会话，自动注册中…"
            isRunningSmartSwitch = true
            defer { isRunningSmartSwitch = false }
            let newID = await runOneClickAutomaticReplacement(
                apiKey: key,
                domain: domain,
                expiryTime: 0,
                from: currentID
            )
            noteAutoRegistrationAttempt(success: newID != nil)
            autoRotateMonitorStatus = (newID != nil && newID != currentID)
                ? "守护中：已注册并切换"
                : "巡检完成：自动注册未完成"
            resultID = newID ?? currentID
            if allowCreate, newID != nil {
                scheduleHotSpareRegistration(apiKey: key, domain: domain)
            }
        }

        return resultID
    }

    /// v3.0.1：给 UI / `--health` 用的试用轮换摘要（只读）。
    ///
    /// 把用户最关心的两行说清楚：「当前用的是不是会员号、几点到期」、
    /// 「下一个会员备用号备好了没有」。
    func trialRotationSummaryLines(currentEmail: String? = nil) -> [String] {
        let now = Date()
        let accounts = state.accounts
        let email = (currentEmail ?? liveAccountEmail).trimmingCharacters(in: .whitespacesAndNewlines)
        let current = email.isEmpty
            ? nil
            : accounts.first { $0.email.lowercased() == email.lowercased() }
        let currentTrialEnd = current?.trialEndsAt.flatMap { $0 > now ? $0 : nil }

        var lines: [String] = []
        if let current {
            if let end = currentTrialEnd {
                let hours = max(1, Int(ceil(end.timeIntervalSince(now) / 3600)))
                lines.append("当前会员号：\(current.email) · Pro 试用剩 \(hours) 小时（\(Self.shortDate(end)) 到期）")
            } else {
                lines.append("当前：\(current.email) · 免费档（2000 字/周，有会员号时会自动切）")
            }
        } else {
            lines.append("当前账号未知")
        }

        // 与补热备的判定保持一致：试用到期切换要求备用号比当前晚 1 小时以上到期；
        // 免费档/按量切换只要有 2 小时以上试用期即可。
        let spares = accounts.filter { account in
            guard account.id != current?.id,
                  account.isUsable,
                  account.isSilentlySwitchable,
                  account.remainingCharacters > 0,
                  let end = account.trialEndsAt, end > now else { return false }
            if let currentTrialEnd {
                return end > currentTrialEnd.addingTimeInterval(SmartSwitchPolicy.trialSpareFreshMarginSeconds)
            }
            return end > now.addingTimeInterval(7200)
        }.sorted {
            ($0.trialEndsAt ?? .distantPast) > ($1.trialEndsAt ?? .distantPast)
        }
        if let spare = spares.first, let end = spare.trialEndsAt {
            let hours = max(1, Int(ceil(end.timeIntervalSince(now) / 3600)))
            lines.append("会员备用号：\(spare.email) · 剩余 \(hours) 小时（\(Self.shortDate(end)) 到期）")
        } else if let currentTrialEnd {
            lines.append("会员备用号：暂无新鲜备用号（当前试用到期前 6 小时自动注册）")
        } else {
            lines.append("会员备用号：暂无（额度用尽或临近到期时自动注册）")
        }
        return lines
    }

    nonisolated static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    /// 把补热备丢到后台（v2.9.0）。
    ///
    /// 巡检只需要「读额度 + 决定是否换号」，注册是分钟级的慢操作。
    /// 放在巡检里会把整个检查拖长、占着跨进程锁，还会让守护一直跳过。
    func scheduleHotSpareRegistration(apiKey: String, domain: String) {
        guard runMode == .gui, state.settings.autoCreateWhenPoolEmpty else { return }
        Task { [weak self] in
            await self?.ensureHotSpareIfNeeded(apiKey: apiKey, domain: domain, respectCooldown: true)
        }
    }

    /// 后台补齐热备：额度充足时静默注册 1 个可注入会话的备用号，不切换当前使用号。
    ///
    /// - Parameter respectCooldown: 自治路径（额度巡检）传 true —— 注册失败后退避中
    ///   就跳过，不重复烧 MoeMail 地址；用户主动发起的路径传 false，立即执行。
    func ensureHotSpareIfNeeded(
        apiKey: String,
        domain: String,
        respectCooldown: Bool = false
    ) async {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !isRunningAutomaticReplacement else { return }
        if respectCooldown, isAutoRegistrationCoolingDown { return }

        let target = SmartSwitchPolicy.normalizeHotSpareTarget(state.settings.hotSpareTargetCount)
        guard target > 0 else { return }

        let activeID = liveAccountEmail.isEmpty
            ? nil
            : state.accounts.first { $0.email.lowercased() == liveAccountEmail.lowercased() }?.id
        let candidates = smartSwitchCandidates(excluding: activeID)

        // v3.0.0：热备的核心目标变成「当前试用快到期时，备好 1 个仍在 3 天 Pro 试用期的
        // 可注入备用号」。用户的使用模型：新号有 3 天 Pro（23333 字/周）→ 到期前切到下一个
        // 新试用号；过期后的号（2000 字/周）留在池里继续轮换。
        //
        // 时机很重要：不能刚换到新试用号就立刻再注册一个 —— 两个号的 3 天试用会几乎同时到期，
        // 备用号等于白建。所以只在「当前试用剩余 <= 6 小时」或「当前不是试用号」时才补。
        let now = Date()
        let currentAccount = activeID.flatMap { accountIndex(id: $0) }.map { state.accounts[$0] }
        let currentTrialEnd = currentAccount?.trialEndsAt
        let threshold = SmartSwitchPolicy.normalizeThreshold(state.settings.autoRotateRemainingThreshold)
        let currentRemaining = liveRemainingCharacters ?? currentAccount?.remainingCharacters ?? Int.max
        let quotaLow = currentRemaining <= threshold
        let currentTrialActive = (currentTrialEnd ?? .distantPast) > now
        let currentTrialRemaining = currentTrialActive
            ? (currentTrialEnd ?? now).timeIntervalSince(now)
            : 0

        // 什么时候需要补会员备用号：
        //   * 当前不是试用号（免费档，赶紧备一个会员号）；
        //   * 当前额度快用完（不管试用还剩几天 —— 按量换号）；
        //   * 当前试用快到期（剩余 6 小时内）。
        let needsProvisionWindow = !currentTrialActive
            || quotaLow
            || currentTrialRemaining <= SmartSwitchPolicy.trialProvisionLeadSeconds
        guard needsProvisionWindow else { return }

        // 已经有一个「随时能顶上的会员号」就不用再注册：
        //   - 按量/免费档切换：只要还有 2 小时以上试用期即可；
        //   - 试用到期切换：必须比当前号晚 1 小时以上到期（避免切过去马上也到期）。
        let eligibleTrialSpares = candidates.filter { candidate in
            guard candidate.isTrialActive(now: now),
                  candidate.hasSilentSessionPayload,
                  let end = candidate.trialEndsAt else { return false }
            if quotaLow || !currentTrialActive {
                return end > now.addingTimeInterval(7200)
            }
            guard let currentTrialEnd else { return end > now.addingTimeInterval(7200) }
            return end > currentTrialEnd.addingTimeInterval(SmartSwitchPolicy.trialSpareFreshMarginSeconds)
        }
        guard eligibleTrialSpares.count < target else { return }

        autoRotateMonitorStatus = "守护中：补齐 3 天试用热备账号…"
        // 热备只走 Playwright 独立 profile，不碰桌面登录态。
        let spareID = await runOneClickAutomaticReplacement(
            apiKey: apiKey,
            domain: domain,
            expiryTime: 0,
            from: nil,
            preserveCurrentAccount: true
        )
        noteAutoRegistrationAttempt(success: spareID != nil)
        if let spareID, let index = accountIndex(id: spareID) {
            let hasPayload = !(state.accounts[index].rawUserDataPayload?.isEmpty ?? true)
            autoRotateMonitorStatus = hasPayload
                ? "守护中：热备已就绪（\(state.accounts[index].email)）"
                : "守护中：热备已注册但会话缓存未固化（下次可再同步）"
        } else {
            autoRotateMonitorStatus = "守护中：热备补齐未完成（下次巡检再试）"
        }
    }

    func runSmartSwitch(
        apiKey: String,
        domain: String,
        expiryTime: Int,
        from currentID: UUID?,
        forceSwitch: Bool = true
    ) async -> UUID? {
        guard !isRunningSmartSwitch, !isRunningAutomaticReplacement else {
            statusMessage = "换号正在进行中，请稍候"
            return currentID
        }

        isRunningSmartSwitch = true
        defer { isRunningSmartSwitch = false }

        statusMessage = forceSwitch ? "正在智能换号…" : "正在根据额度自动换号…"
        let syncedID = await syncActiveAppSessionAndQuota()
        // 设备用户数超限：静默池切换只会复用旧 deviceId，直接走全自动 resetDevice。
        if lastSyncHitDeviceUserLimit {
            lastAutoRotateDecisionReason = "检测到设备登录用户数超限，跳过静默切换并全自动重置设备身份"
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusMessage = "设备登录用户数已超限，且未配置 MoeMail API Key，无法自动注册新号。请配置后重试，或手动全自动换号。"
                return currentID
            }
            statusMessage = "设备登录用户数已超限，正在重置设备身份并全自动注册换号…"
            return await runOneClickAutomaticReplacement(
                apiKey: apiKey,
                domain: domain,
                expiryTime: expiryTime,
                from: syncedID ?? currentID,
                interactive: forceSwitch
            )
        }

        let resolvedCurrentID = syncedID ?? currentID
        let currentRemaining: Int? = {
            guard let id = resolvedCurrentID, let index = accountIndex(id: id) else { return nil }
            return state.accounts[index].remainingCharacters
        }()
        if let currentRemaining {
            lastKnownRemainingForInterval = currentRemaining
            liveRemainingCharacters = currentRemaining
        }

        let candidates = smartSwitchCandidates(excluding: resolvedCurrentID)
        let decision = SmartSwitchPolicy.decide(
            currentRemaining: currentRemaining,
            threshold: state.settings.autoRotateRemainingThreshold,
            forceSwitch: forceSwitch,
            candidates: candidates,
            allowFullAutomaticReplacement: !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
        lastAutoRotateDecisionReason = decision.reason

        switch decision.path {
        case .none:
            statusMessage = decision.reason
            return resolvedCurrentID

        case .silentPoolSwitch:
            guard let targetID = decision.targetAccountID else {
                statusMessage = "智能换号决策异常：缺少目标账号"
                return resolvedCurrentID
            }
            if isRunningAutomaticReplacement {
                statusMessage = "全自动换号进行中，智能换号已跳过"
                return resolvedCurrentID
            }
            statusMessage = decision.reason
            let success = await switchActiveAccountSilently(
                to: targetID,
                markPreviousExhausted: resolvedCurrentID,
                activateTypeless: forceSwitch
            )
            if success {
                statusMessage = "已静默切换到「\(decision.targetEmail ?? "")」（已轮换设备身份）"
                // 换走当前号后补热备，用户无感。
                Task { await self.ensureHotSpareIfNeeded(apiKey: apiKey, domain: domain) }
                return targetID
            }
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusMessage = "静默切换失败：\(lastSilentSwitchFailureReason.ifEmpty("未知原因"))；且未配置 MoeMail API Key，无法自动注册新号"
                return resolvedCurrentID
            }
            let limitHint = SmartSwitchPolicy.isDeviceUserLimitError(lastSilentSwitchFailureReason)
                || lastSyncHitDeviceUserLimit
            statusMessage = limitHint
                ? "静默切换命中设备用户数限制，正在降级为全自动重置设备并注册换号…"
                : "静默切换失败，正在降级为全自动注册换号…"
            return await runOneClickAutomaticReplacement(
                apiKey: apiKey,
                domain: domain,
                expiryTime: expiryTime,
                from: resolvedCurrentID,
                interactive: forceSwitch
            )

        case .fullAutomaticReplacement:
            statusMessage = decision.reason
            return await runOneClickAutomaticReplacement(
                apiKey: apiKey,
                domain: domain,
                expiryTime: expiryTime,
                from: resolvedCurrentID,
                interactive: forceSwitch
            )
        }
    }

    /// 降级模式下「额度 API 长期不可用」时的强制轮换决策。
    ///
    /// 背景：Typeless 给 `/user/usage_stats` 上了 JA3/TLS 指纹白名单，Node 等外部客户端的握手
    /// 一律被拒（HTTP 418 / ja3_tls_code）；2026-11 起还叠加了客户端签名（code 20006）。
    ///
    /// **v2.8.0 更正**：当时认定「二进制启动器拒绝 --remote-debugging-port，所以外部读额度彻底
    /// 走不通」是误判（终端里带了 `ELECTRON_RUN_AS_NODE=1`）。现在 CDP 直读能把额度读出来，
    /// 这条强制轮换只在「直读 + 接口 + 读屏」全部失败时才会被触发 —— 它是最后的保险，
    /// 不是日常路径。
    ///
    /// 老逻辑在降级分支里仍用「最后一次成功同步的冻结 remaining」做决策，冻结值不会递减 ⇒
    /// 永远 ≥ 阈值 ⇒ 永不换号，用户额度用完只能手动点「智能换号」。
    ///
    /// 这里改为：池内有「可静默注入会话」的新鲜号、且距上次强制轮换算起已超冷却，就轮换过去
    /// （与手动「智能换号」等价），保证用户**永远不会卡在已耗尽的号上**。冷却避免守护每分钟烧一轮。
    static let quotaDegradedForceRotationCooldownMinutes = 90.0

    func makeForcedRotationDecision(candidates: [SmartSwitchCandidate]) -> SmartSwitchDecision? {
        let eligible = candidates.filter { $0.hasSilentSessionPayload }
        guard !eligible.isEmpty else { return nil }
        let cooldown = Self.quotaDegradedForceRotationCooldownMinutes * 60
        if let last = state.lastForcedRotationAt, Date().timeIntervalSince(last) < cooldown {
            return nil
        }
        let best = eligible.max(by: { $0.remainingCharacters < $1.remainingCharacters })
        state.lastForcedRotationAt = Date()
        return SmartSwitchDecision(
            path: .silentPoolSwitch,
            targetAccountID: best?.id,
            targetEmail: best?.email,
            reason: "额度 API 长期不可用（Typeless 已封锁所有外部客户端）：轮换到池内新鲜号「\(best?.email ?? "")」（冷却 \(Int(Self.quotaDegradedForceRotationCooldownMinutes)) 分钟后再次轮换）"
        )
    }

    func smartSwitchCandidates(excluding currentID: UUID?) -> [SmartSwitchCandidate] {
        let now = Date()
        return state.accounts.compactMap { account in
            guard account.id != currentID else { return nil }
            guard account.isUsable, account.remainingCharacters > 0 else { return nil }
            // 仍在试用期的号带 trialEndsAt，策略会优先选它；过期试用号留在池里按免费号轮换。
            let trialEnd = account.trialEndsAt.flatMap { $0 > now ? $0 : nil }
            return SmartSwitchCandidate(
                id: account.id,
                email: account.email.ifEmpty(account.name),
                remainingCharacters: account.remainingCharacters,
                hasSilentSessionPayload: account.isSilentlySwitchable,
                trialEndsAt: trialEnd
            )
        }
    }

}


/// 跨进程巡检锁（`flock`）。
///
/// GUI 常驻与 LaunchAgent 守护会同时跑 `performAutoRotateCheck`，而
/// `lastForcedRotationAt` 只存在于各自的 `state` 副本里 —— 两个进程可以在同一分钟
/// 各做一次「强制轮换」。文件锁让「巡检 + 换号 + 注册」同一时刻只允许一个进程执行，
/// 简单、跨进程、进程退出自动释放（不会留 stale lock）。
final class QuotaCheckLock {
    private let fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    static func acquire(name: String = "quota-check") -> QuotaCheckLock? {
        let path = NSTemporaryDirectory() + "typeless-switchboard.\(name).lock"
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            // 连文件都开不了：放行，不要让锁本身把守护卡死。
            return QuotaCheckLock(fd: -1)
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return QuotaCheckLock(fd: fd)
    }

    func release() {
        guard fd >= 0 else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }
}
