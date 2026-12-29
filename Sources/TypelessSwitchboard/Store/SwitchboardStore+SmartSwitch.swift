import SwiftUI
import AppKit
import ApplicationServices
import Combine
import Security
import Darwin
import TypelessSwitchboardCore

extension SwitchboardStore {



    func reviveExpiredAccountsIfNeeded(now: Date = Date()) -> [String] {
        let mode = QuotaCycleMode.calendarWeek
        // 与 UI 倒计时、看门狗排程共用同一个日历，避免「倒计时归零但不复活」。
        let calendar = QuotaCycleClock.shared.calendar
        var revivedEmails: [String] = []
        let now = now
        for index in state.accounts.indices {
            let account = state.accounts[index]
            // v2.5.3：桥接收敛到 Account.quotaSnapshot，避免与 UI 的周期口径分叉。
            let snapshot = account.quotaSnapshot
            guard QuotaCycleEngine.shouldRevive(account: snapshot, now: now, mode: mode, calendar: calendar) else { continue }
            state.accounts[index].status = .available
            state.accounts[index].usedCharacters = 0
            // v3.0.0：试用已到期但本地还留着 23333 上限的，复活时按免费档 2000 算。
            if let trialEnd = state.accounts[index].trialEndsAt,
               trialEnd <= now,
               state.accounts[index].monthlyLimit == QuotaTier.proTrialWeeklyLimit {
                state.accounts[index].monthlyLimit = QuotaCycleEngine.defaultWeeklyLimit
            }
            state.accounts[index].lastResetAt = now
            let displayEmail = account.email.ifEmpty(account.name)
            revivedEmails.append(displayEmail)
        }
        if !revivedEmails.isEmpty {
            save()
        }
        return revivedEmails
    }

    // MARK: - 周期时区（v2.5.5）

    /// 把设置里的时区灌进全局周期时钟。
    ///
    /// Typeless 的额度按「周一 00:00」刷新，这个 00:00 相对哪个时区决定了复活时刻。
    /// 系统时区与本人实际所在时区不一致时会整体偏移，所以允许用户显式指定。
    /// 设置一改就立刻生效，不必重启 App。
    func applyQuotaCycleTimeZone() {
        QuotaCycleClock.shared.setTimeZone(state.settings.quotaCycleTimeZone)
    }

    /// 改周期时区并落盘。UI 的唯一入口，避免有人改了设置却忘了同步时钟。
    ///
    /// 三条必须一起做，少一条就会出现「UI 变了但实际没变」：
    /// 1. 灌进全局时钟（倒计时 / 复活判定的口径）；
    /// 2. 重启看门狗（它睡的是上一轮算好的旧时长）；
    /// 3. 落盘。
    /// 全程不需要重启 App。
    func setQuotaCycleTimeZoneIdentifier(_ identifier: String) {
        state.settings.quotaCycleTimeZoneIdentifier = identifier
        applyQuotaCycleTimeZone()
        restartQuotaCycleWatchdogIfRunning()
        save()
    }

    // MARK: - v2.5.4 周额度周期看门狗

    /// 独立于「无感守护」开关的周额度复活看门狗。
    ///
    /// 为什么必须独立：`reviveExpiredAccountsIfNeeded` 原来只挂在
    /// `syncActiveAppSessionAndQuota` 里，而同步依赖 node 脚本和 Typeless 登录态，
    /// 且巡检循环受 `isAutoRotateEnabled` 控制。关掉守护、或整个周末没开 App，
    /// 周一 00:00 之后的复活就不会发生，账号被白白闲置一整周。
    ///
    /// 看门狗做两件事：
    /// 1. 启动立刻复活一次（覆盖「周末没开 App」）；
    /// 2. 睡到下一个周一 00:00 再复活，然后重新排程（覆盖「App 一直开着跨过周界」）。
    ///
    /// 休眠**上限 1 小时**而不是一路睡到周一，原因见 `watchdogMaxSleepSeconds`：
    /// 睡太久的话，中途任何让「周一 00:00」发生变化的事件（改时区、跨时区出差、
    /// 夏令时切换、系统时钟被 NTP 校正）都要等到下一轮才生效，而下一轮可能是一周后。
    func startQuotaCycleWatchdogIfNeeded() {
        guard quotaCycleWatchdogTask == nil else { return }
        quotaCycleWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }

                await MainActor.run { _ = self.performWeeklyRevivalIfNeeded(reason: "周期看门狗") }

                // 睡到下一个周一 00:00，但上限 1 小时 —— 见 watchdogSleepSeconds 的说明。
                let sleepSeconds = QuotaCycleEngine.watchdogSleepSeconds(
                    now: Date(),
                    mode: .calendarWeek,
                    calendar: QuotaCycleClock.shared.calendar
                )
                do {
                    try await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
                } catch {
                    break
                }
            }
        }
    }

    func stopQuotaCycleWatchdog() {
        quotaCycleWatchdogTask?.cancel()
        quotaCycleWatchdogTask = nil
    }

    /// 改了周期口径（目前只有时区）之后重新排程。
    ///
    /// 看门狗的休眠时长是**上一轮算好的**，改时区后不重排，它会继续睡到
    /// 旧时区的周一 00:00 —— 从 +0700 切到 +0800 就是整整晚一小时。
    /// 重启后循环体第一件事就是按新日历复活一次，等于立刻生效。
    func restartQuotaCycleWatchdogIfRunning() {
        guard quotaCycleWatchdogTask != nil else { return }
        stopQuotaCycleWatchdog()
        startQuotaCycleWatchdogIfNeeded()
    }

    /// 复活并把结果同步到 UI 状态。所有入口（启动 / 看门狗 / 同步 / 手动）都走这里，
    /// 保证「复活了哪些号」只有一种记录方式，不会出现 UI 与日志说法不一致。
    @discardableResult
    func performWeeklyRevivalIfNeeded(reason: String) -> [String] {
        let revived = reviveExpiredAccountsIfNeeded()
        guard !revived.isEmpty else { return [] }
        lastWeeklyRevivalAt = Date()
        lastWeeklyRevivalEmails = revived
        statusMessage = "本周额度已刷新，自动复活 \(revived.count) 个账号（\(reason)）：\(revived.joined(separator: "、"))"
        return revived
    }

    /// v2.1.0 接线：候选池生成前先复活已过期账号，再走原 SmartSwitchPolicy 决策。
    /// 这样 `smartSwitchCandidates` 会自然把复活号纳入静默池，无需改 decide() 内部逻辑。
    func smartSwitchCandidatesAfterRevival(excluding currentID: UUID?) -> [SmartSwitchCandidate] {
        _ = performWeeklyRevivalIfNeeded(reason: "换号决策")
        return smartSwitchCandidates(excluding: currentID)
    }

    /// 静默换号（带历史记录的外层入口）。
    ///
    /// v2.8.0：真正的实现挪到 `performSilentSwitch`，这一层只负责
    /// 「计时 + 记一条换号历史」—— 这样历史不会因为某个早退分支被漏记。
    func switchActiveAccountSilently(
        to accountID: UUID,
        markPreviousExhausted previousID: UUID? = nil,
        activateTypeless: Bool = false,
        trigger: SwitchTrigger = .manual
    ) async -> Bool {
        let started = Date()
        let succeeded = await performSilentSwitch(
            to: accountID,
            markPreviousExhausted: previousID,
            activateTypeless: activateTypeless
        )
        recordSwitchHistory(
            trigger: trigger,
            fromID: previousID,
            toID: accountID,
            succeeded: succeeded,
            startedAt: started
        )
        return succeeded
    }

    private func performSilentSwitch(
        to accountID: UUID,
        markPreviousExhausted previousID: UUID? = nil,
        activateTypeless: Bool = false
    ) async -> Bool {
        lastSilentSwitchFailureReason = ""
        lastSyncHitDeviceUserLimit = false

        guard let index = accountIndex(id: accountID) else {
            lastSilentSwitchFailureReason = "目标账号不存在"
            return false
        }
        // v4.1.0：切号前确保独立出口层就绪，并给目标账号分配/绑定独立节点。
        _ = await ensureEgressProxyRunning()
        _ = assignEgressNodeIfNeeded(accountID: accountID)
        let targetAccount = state.accounts[index]
        let targetEgressProxy = egressProxyServer(for: targetAccount)
        guard let payload = targetAccount.rawUserDataPayload, !payload.isEmpty else {
            lastSilentSwitchFailureReason = "目标账号缺少可注入的桌面会话缓存"
            return false
        }

        // 静默换号也必须轮换设备身份，否则同一 deviceId 会不断挂新 user，最终触发服务端设备用户数上限。
        let injectOK = await reinjectSessionPayload(
            payload,
            activateTypeless: activateTypeless,
            resetDeviceIdentity: true,
            egressProxyServer: targetEgressProxy
        )
        guard injectOK else {
            if lastSilentSwitchFailureReason.isEmpty {
                lastSilentSwitchFailureReason = "写入桌面会话或重置设备身份失败"
            }
            return false
        }

        // v2.6.0：注入后**轮询**等待桌面端真正读入新会话，而不是死等一个固定秒数。
        //
        // 旧实现是「在 reinjectSessionPayload 里死等 2 秒 + 8 轮 × 2 秒校验」= 最多 18 秒。
        // 而 Typeless 是 Electron 应用，冷启动到读盘完成实测约 120 秒 —— 18 秒必然等不到，
        // 于是静默换号在冷启动场景下 100% 误判失败（会话其实已经写好了）。
        // 现在改成：只要本地能解出目标账号就立刻返回（热启动实测 5～10 秒），
        // 冷启动才吃满 `silentInjectSettleSeconds` 的上限。
        statusMessage = "已写入「\(targetAccount.email)」的会话，等待桌面端读入…"
        let settleDeadline = Date().addingTimeInterval(
            TimeInterval(SmartSwitchPolicy.silentInjectSettleSeconds)
        )
        var verified = false
        var pollRound = 0
        while Date() < settleDeadline {
            pollRound += 1
            let nap = pollRound == 1
                ? SmartSwitchPolicy.silentInjectMinSettleSeconds
                : SmartSwitchPolicy.silentInjectPollIntervalSeconds
            try? await Task.sleep(nanoseconds: nap * 1_000_000_000)

            if lastSyncHitDeviceUserLimit {
                lastSilentSwitchFailureReason = "设备登录用户数已超限，静默会话不可用"
                return false
            }
            // 判据是「本地解密出的当前桌面账号」，这正是「App 是否已读入新会话」的直接证据，
            // 比看文件 mtime 更硬 —— App 也可能只把文件重写成登出空壳。
            // 验证只需要本地解密，无需每次请求官方额度 API。
            if let synced = await syncActiveAppSessionAndQuota(localOnly: true),
               let syncedIndex = accountIndex(id: synced),
               state.accounts[syncedIndex].email.lowercased() == targetAccount.email.lowercased() {
                liveAccountEmail = state.accounts[syncedIndex].email
                liveRemainingCharacters = state.accounts[syncedIndex].remainingCharacters
                lastKnownRemainingForInterval = liveRemainingCharacters
                verified = true
                break
            }
        }
        if !verified && lastSyncHitDeviceUserLimit {
            lastSilentSwitchFailureReason = syncStatusMessage.ifEmpty("设备登录用户数已超限，静默会话不可用")
            return false
        }

        guard verified else {
            if lastSilentSwitchFailureReason.isEmpty {
                lastSilentSwitchFailureReason = lastSyncHitDeviceUserLimit
                    ? "设备登录用户数已超限，静默会话不可用"
                    : "静默注入后未能确认目标账号「\(targetAccount.email)」已生效"
            }
            return false
        }

        // 本地校验已确认切到目标号：补一次完整同步刷新本周额度数字（失败不影响已确认结果）。
        _ = await syncActiveAppSessionAndQuota()

        if let previousID,
           let previousIndex = accountIndex(id: previousID),
           previousID != accountID {
            // v3.0.0：只有真的用完了才标 exhausted。
            // 从免费档提前切到试用号、或试用到期前切走时，旧号可能还有额度 ——
            // 别把它的 used 直接写成 limit（那等于白烧掉这一周的剩余额度）。
            let previousRemaining = state.accounts[previousIndex].remainingCharacters
            if previousRemaining <= 0 {
                state.accounts[previousIndex].status = .exhausted
                state.accounts[previousIndex].usedCharacters = state.accounts[previousIndex].monthlyLimit
            }
            state.accounts[previousIndex].notes = "已由无感换号切换到：\(targetAccount.email.ifEmpty(targetAccount.name))"
        }

        for idx in state.settings.checklist.indices {
            state.settings.checklist[idx].isDone = false
        }

        // v2.5.3 兜底：若拉起后桌面端仍被判为新用户（例如 Typeless 启动时重写了 storage），
        // 这里不打断用户（不退出重启），只把文件补写成最终态，保证下次启动不会再弹引导。
        if typelessDesktopIsNewUser() {
            let backfill = writeTypelessDesktopOnboardingFiles(
                storageURL: typelessStorageURL(),
                onboardingURL: typelessOnboardingURL(),
                expectedEmail: nil
            )
            appendOnboardingPatchLog("无感换号后补写引导标记：\(backfill.joined(separator: "；"))")
        }

        liveAccountEmail = targetAccount.email
        if liveRemainingCharacters == nil {
            liveRemainingCharacters = targetAccount.remainingCharacters
        }
        save()
        return true
    }

    /// 退出 Typeless →（可选）重置设备身份 → 写入加密会话 → 后台重开（默认不抢前台）。
    /// - Parameter resetDeviceIdentity: 静默换号应传 true，避免同一 deviceId 挂过多账号触发服务端限制。
    func reinjectSessionPayload(
        _ payload: String,
        activateTypeless: Bool,
        resetDeviceIdentity: Bool = true,
        egressProxyServer: String? = nil
    ) async -> Bool {
        _ = await terminateInstalledTypelessApp()

        if resetDeviceIdentity {
            let backupRoot = automationDirectoryURL()
                .appendingPathComponent("DesktopSessionBackups", isDirectory: true)
                .appendingPathComponent("silent-\(Self.safeTimestamp())", isDirectory: true)
            let resetLog = resetTypelessDeviceIdentityForAutomaticReplacement(backupRoot: backupRoot)
            // 设备重置会删掉 user-data.json；紧接着用目标会话 payload 重新写入。
            if resetLog.contains(where: { $0.contains("失败") && !$0.contains("未发现") }) {
                lastSilentSwitchFailureReason = resetLog.first { $0.contains("失败") } ?? "设备身份重置失败"
                // 仍继续尝试写入会话，但保留失败原因供上层降级。
            }
        }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = appSupport.appendingPathComponent("TypelessSwitchboard", isDirectory: true)
        let scriptURL = folder.appendingPathComponent("write-active-session.js")

        let result = await Task.detached(priority: .userInitiated) {
            return SwitchboardStore.runProcess(
                arguments: ["node", scriptURL.path, "--stdin"],
                environment: SwitchboardStore.automationEnvironment(),
                currentDirectory: folder,
                timeoutSeconds: 10,
                standardInput: Data(payload.utf8)
            )
        }.value

        guard result.status == 0 else {
            lastSilentSwitchFailureReason = "写入桌面会话失败：\(result.output.ifEmpty("退出码 \(result.status)"))"
            return false
        }

        // 确保 Typeless 数据目录存在，避免设备缓存被清后 Electron 冷启动路径异常。
        for directory in typelessDesktopSessionDataDirectories() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        // v2.5.3：无感换号的关键一步。
        // 会话缓存刚写入时 userData.is_new_user=true，若直接拉起 Typeless，
        // 它冷启动读盘就会判定为新用户并弹出新手引导 —— 这就是「换号后又要走新手引导」的根因。
        // 这里在**拉起之前**把引导完成标记写死，Typeless 第一次读盘即是非新用户，全程无感。
        let patchLog = writeTypelessDesktopOnboardingFiles(
            storageURL: typelessStorageURL(),
            onboardingURL: typelessOnboardingURL(),
            expectedEmail: nil
        )
        if patchLog.contains(where: { $0.contains("失败") }) {
            appendOnboardingPatchLog("无感换号写引导标记异常：\(patchLog.joined(separator: "；"))")
        }

        launchTypelessInBackground(
            activate: activateTypeless,
            quotaDebugPort: state.settings.isCDPQuotaEnabled ? cdpQuotaPort : nil,
            egressProxyServer: egressProxyServer
        )
        // 这里**不再**死等固定秒数：等待逻辑交给调用方轮询「本地会话是否已解出目标账号」。
        // 理由见 `SmartSwitchPolicy.silentInjectSettleSeconds` 的注释。
        return true
    }

    /// 拉起 Typeless。
    ///
    /// v2.8.0：`quotaDebugPort` 非 nil 时带上 `--remote-debugging-port`，
    /// 这样守护下一次巡检就能用 CDP 直接问渲染进程要真实额度（见 `TypelessQuotaBridge`）。
    /// 传 nil 表示「这一次不要调试端口」（用于需要在干净环境下复现问题的场景）。
    func launchTypelessInBackground(
        activate: Bool,
        quotaDebugPort: Int? = nil,
        egressProxyServer: String? = nil
    ) {
        guard let path = typelessAppPath() else {
            if activate { openInstalledTypelessApp() }
            return
        }
        // v2.9.0：改用 `/usr/bin/open` 拉起，而不是 `NSWorkspace.openApplication`。
        //
        // 实测（2026-11-19）：在无界面 CLI（`--repair-login`）里 NSWorkspace 的异步
        // open 请求会被静默丢掉 —— 会话写好了、返回 true，但 Typeless 根本没起来，
        // 端口自然也等不到。`/usr/bin/open` 是同一个 LaunchServices 入口，
        // 但它是同步提交的独立进程，不依赖调用方的 AppKit run loop。
        var arguments = ["-a", path]
        if !activate {
            // `-g`：不要在后台把 Typeless 抢到前台（静默换号时用）。
            arguments.insert("-g", at: 0)
        }
        // v4.1.0：每号独立出口 —— Electron/Chromium 的 --proxy-server 让桌面端也走
        // 账号绑定的本地出口端口（socks5://127.0.0.1:182xx → 固定节点）。
        var electronArguments: [String] = []
        if let quotaDebugPort {
            electronArguments.append("--remote-debugging-port=\(TypelessQuotaBridge.normalizePort(quotaDebugPort))")
        }
        let proxy = (egressProxyServer ?? egressProxyServerForCurrentAccount())?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !proxy.isEmpty {
            electronArguments.append("--proxy-server=\(proxy)")
        }
        if !electronArguments.isEmpty {
            arguments += ["--args"] + electronArguments
        }
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launcher.arguments = arguments
        // v2.9.0：必须清掉 ELECTRON_RUN_AS_NODE。
        //
        // `open` 会把调用方的环境一起交给新 App；一旦父进程（终端 / IDE / Agent）
        // 带着 `ELECTRON_RUN_AS_NODE=1`，Typeless 会退化成 node 解释器，
        // `--remote-debugging-port` 被当成非法选项，进程直接退出 —— 表现为「点了没反应」。
        var launcherEnvironment = ProcessInfo.processInfo.environment
        launcherEnvironment.removeValue(forKey: "ELECTRON_RUN_AS_NODE")
        launcher.environment = launcherEnvironment
        do {
            try launcher.run()
        } catch {
            statusMessage = "拉起 Typeless 失败：\(error.localizedDescription)"
        }
    }
}
