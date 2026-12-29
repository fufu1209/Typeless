import SwiftUI
import AppKit
import ApplicationServices
import Combine
import Security
import Darwin
import TypelessSwitchboardCore

extension SwitchboardStore {
    /// 全自动注册换号（带历史记录的外层入口）。
    ///
    /// v2.8.0：实现挪到 `performOneClickAutomaticReplacement`。这一层只记历史 ——
    /// 注意**热备注册不记**：它不切换当前使用号，记进去会把「换号次数」灌水。
    func runOneClickAutomaticReplacement(
        apiKey: String,
        domain: String,
        expiryTime: Int,
        from currentID: UUID?,
        preserveCurrentAccount: Bool = false,
        interactive: Bool = false
    ) async -> UUID? {
        // v3.0.0：自动注册跨进程互斥。GUI 与守护可能同时想补热备，
        // 没有锁就会各建一个 MoeMail 地址、各跑一遍 Playwright。
        guard let registrationLock = QuotaCheckLock.acquire(name: "registration") else {
            statusMessage = "另一进程正在进行自动注册，本轮跳过"
            return nil
        }
        defer { registrationLock.release() }

        let started = Date()
        let result = await performOneClickAutomaticReplacement(
            apiKey: apiKey,
            domain: domain,
            expiryTime: expiryTime,
            from: currentID,
            preserveCurrentAccount: preserveCurrentAccount,
            interactive: interactive
        )
        if !preserveCurrentAccount {
            let switched = result != nil && result != currentID
            recordSwitchHistory(
                trigger: .registration,
                fromID: currentID,
                toID: switched ? result : nil,
                succeeded: switched,
                startedAt: started
            )

            // v2.8.2：注册失败不能把用户留在「未登录」。
            //
            // 2026-11-19 实测：注册链路在 resetDevice 之后失败，`user-data.json`
            // 被清掉、注册又没成功 —— 桌面端直接变登录页，用户以为工具把账号弄丢了。
            // 这里做兜底：只要原账号还有可注入的会话，就把它写回去并重启（不重置设备）。
            if !switched,
               let currentID,
               let index = accountIndex(id: currentID),
               let payload = state.accounts[index].rawUserDataPayload,
               !payload.isEmpty,
               !isDesktopSessionPresent() {
                let email = state.accounts[index].email
                autoRotateMonitorStatus = "自动注册未完成，正在恢复原账号「\(email)」的登录态…"
                let restored = await reinjectSessionPayload(
                    payload,
                    activateTypeless: true,
                    resetDeviceIdentity: false,
                    egressProxyServer: egressProxyServer(for: state.accounts[index])
                )
                statusMessage = restored
                    ? "自动注册未完成，已恢复原账号登录态（\(email)）"
                    : "自动注册未完成，恢复原账号登录态也失败；请手动登录 \(email)"
                appendDaemonLog(
                    remaining: liveRemainingCharacters,
                    email: email,
                    reason: restored ? "注册失败后已恢复原账号会话" : "注册失败且恢复会话失败：\(lastSilentSwitchFailureReason)",
                    resultID: currentID
                )
            }
        }
        return result
    }

    private func performOneClickAutomaticReplacement(
        apiKey: String,
        domain: String,
        expiryTime: Int,
        from currentID: UUID?,
        preserveCurrentAccount: Bool = false,
        interactive: Bool = false
    ) async -> UUID? {
        guard !isRunningAutomaticReplacement else {
            statusMessage = "全自动换号正在运行中"
            return nil
        }

        isRunningAutomaticReplacement = true
        defer { isRunningAutomaticReplacement = false }

        var log: [String] = [
            preserveCurrentAccount ? "开始热备注册（不切换当前使用号）" : "开始全自动一键换号"
        ]
        let previousAccount = currentID
            .flatMap { id in accountIndex(id: id).map { state.accounts[$0] } }
        var previousAccountEmailForResult = previousAccount?.email

        // 热备/后台：interactive=false，绝不弹辅助功能授权窗、不反复打开系统设置。
        guard preflightMacPermissionsBeforeAutomaticReplacement(
            log: &log,
            interactive: interactive && !preserveCurrentAccount
        ) else {
            state.lastAutomationResult = RegistrationAutomationResult(
                previousAccountID: previousAccount?.id,
                previousAccountEmail: previousAccount?.email,
                accountID: nil,
                accountEmail: "",
                username: "",
                status: .failed,
                verificationCode: nil,
                scriptPath: nil,
                passwordStoredInKeychain: false,
                log: log
            )
            save()
            return currentID
        }

        statusMessage = "正在准备 Node/npm/Playwright 自动化运行环境..."
        let runtime = await prepareAutomationRuntime()
        guard runtime.success else {
            log.append(runtime.message)
            state.lastAutomationResult = RegistrationAutomationResult(
                previousAccountID: previousAccount?.id,
                previousAccountEmail: previousAccount?.email,
                accountEmail: "",
                username: "",
                status: .failed,
                verificationCode: nil,
                scriptPath: nil,
                passwordStoredInKeychain: false,
                log: log
            )
            save()
            statusMessage = "自动化运行环境未准备好，未创建新账号：\(runtime.message)"
            return nil
        }
        log.append(runtime.message)

        if preserveCurrentAccount {
            // 热备：只在独立 Playwright profile 里注册，绝不碰当前桌面/Chrome 登录态。
            log.append("热备模式：跳过桌面/Chrome 清理与 handoff，避免打断当前使用")
        } else {
            // v2.9.0：清理桌面环境前，先把**当前真实会话**抓一份存进账号。
            //
            // 这一步以前缺失：注册会删掉 user-data.json，失败时只能拿账号里
            // 上次同步的旧 payload 去恢复。先抓一次，恢复的就是用户刚才在用的那份会话。
            _ = await syncActiveAppSessionAndQuotaNode(localOnly: true)

            let staleChromePromptLog = await resolvePendingChromeTypelessAppPromptBeforeAutomaticReplacement()
            log.append(contentsOf: staleChromePromptLog)
            let staleChromeTabsLog = await closePersonalChromeTypelessTabsBeforeReplacement()
            log.append(contentsOf: staleChromeTabsLog)
            let desktopPreparationLog = await prepareLocalTypelessDesktopEnvironmentForAutomaticReplacement()
            log.append(contentsOf: desktopPreparationLog)
            let browserSessionPreparationLog = await prepareRetainedTypelessBrowserSessionsForAutomaticReplacement()
            log.append(contentsOf: browserSessionPreparationLog)
            let chromePreparationLog = await preparePersonalChromeTypelessWebSessionForAutomaticReplacement()
            log.append(contentsOf: chromePreparationLog)
        }
        statusMessage = preserveCurrentAccount
            ? "正在后台注册热备账号…"
            : "正在创建新的 MoeMail 邮箱和 Typeless 注册资料..."

        // v4.1.0：注册前确保独立出口层就绪，新账号在浏览器注册阶段就走它自己的独立节点。
        if await ensureEgressProxyRunning() {
            log.append("独立出口层就绪：\(egressPortEntries().count) 个节点")
        } else {
            log.append("独立出口层未就绪（\(egressStatusMessage)）；本次注册未走每号独立出口")
        }

        guard let newID = await createMoeMailRegistrationCandidate(
            apiKey: apiKey,
            domain: domain,
            expiryTime: expiryTime,
            copyPasswordToClipboard: false
        ), let index = accountIndex(id: newID) else {
            log.append("创建新候选账号失败；一键自动流程不会兜底打开邮箱页或切到旧账号")
            state.lastAutomationResult = RegistrationAutomationResult(
                previousAccountID: previousAccount?.id,
                previousAccountEmail: previousAccount?.email,
                accountID: nil,
                accountEmail: "",
                username: "",
                status: .failed,
                verificationCode: nil,
                scriptPath: nil,
                passwordStoredInKeychain: false,
                log: log
            )
            save()
            statusMessage = "创建新 MoeMail 邮箱失败，未打开邮箱页，旧账号未改变"
            return currentID
        }

        // v4.1.0：给新账号分配独立出口节点（浏览器注册 + 桌面端都走它）。
        if let egressNode = assignEgressNodeIfNeeded(accountID: newID) {
            log.append("已绑定独立出口节点：\(egressNode)")
        } else {
            log.append("暂无独立出口节点可分配（节点表为空或未安装 mihomo）")
        }

        var account = state.accounts[index]
        // v2.6.8：无界面进程只读边车。正常注册流程里密码是刚才本进程刚保存的，
        // 命中进程缓存不碰钥匙串；缓存未命中时（如换机恢复的旧账号）GUI 走钥匙串
        // （可弹授权），守护/CLI 读边车，读不到就明确失败，绝不挂死。
        let password = resolveAccountPasswordForCurrentMode(accountID: account.id)
        guard !password.isEmpty else {
            log.append(runMode == .gui
                ? "Keychain 中没有读取到账户密码"
                : "边车密源中没有这个账号的密码（旧账号请打开一次 App 同步密钥），无法继续自动化")
            state.lastAutomationResult = RegistrationAutomationResult(
                previousAccountID: previousAccount?.id,
                previousAccountEmail: previousAccount?.email,
                accountID: account.id,
                accountEmail: account.email,
                username: account.typelessUsername ?? account.name,
                status: .failed,
                verificationCode: nil,
                scriptPath: nil,
                passwordStoredInKeychain: false,
                log: log
            )
            save()
            return nil
        }

        log.append("新邮箱已创建：\(account.email)")
        log.append("强密码已保存到 Keychain")

        let verificationCodeFileURL = makeVerificationCodeBridgeFileURL(account: account)
        let automationResultFileURL = makeAutomationResultBridgeFileURL(account: account)
        try? FileManager.default.removeItem(at: verificationCodeFileURL)
        try? FileManager.default.removeItem(at: automationResultFileURL)

        let firstScriptURL = writeRegistrationAutomationScript(
            account: account,
            password: password,
            verificationCode: nil,
            verificationCodeFileURL: verificationCodeFileURL,
            automationResultFileURL: automationResultFileURL
        )
        var automationTask: Task<(success: Bool, message: String), Never>?
        if let firstScriptURL {
            log.append("已生成注册自动化脚本：\(firstScriptURL.path)")
            log.append("网页登录态将保留在固定浏览器目录：\(makeBrowserProfileDirectoryURL(account: account).path)")
            statusMessage = "正在尝试自动打开并填写 Typeless 注册页..."
            automationTask = Task { await runPlaywrightScript(firstScriptURL, password: password) }
            log.append("Playwright 脚本已启动并等待验证码文件：\(verificationCodeFileURL.path)")
        } else {
            log.append("注册自动化脚本生成失败")
        }

        log.append("注册阶段后台运行：不自动弹出邮箱页或注册页")

        statusMessage = "正在轮询 MoeMail 验证码..."
        let verificationCode = await pollVerificationCode(
            for: account,
            apiKey: apiKey,
            attempts: RegistrationAutomationTiming.moeMailPollingAttempts,
            delaySeconds: RegistrationAutomationTiming.moeMailPollingDelaySeconds
        )
        if let verificationCode {
            log.append("已提取验证码：\(verificationCode)")
            copyToClipboard(verificationCode)
            writeVerificationCode(verificationCode, to: verificationCodeFileURL)
            log.append("已写入验证码桥接文件，浏览器脚本会继续提交")
        } else {
            log.append("暂未从 MoeMail 邮件中提取到验证码，已打开邮箱并保留账号资料")
            writeVerificationCode("NO_CODE", to: verificationCodeFileURL)
            copyToClipboard(account.email)
        }

        if let automationTask {
            let runResult = await automationTask.value
            log.append(runResult.message)
        }
        let browserResult = readAutomationResult(from: automationResultFileURL)
        if let browserResult {
            log.append("浏览器结果：\(browserResult.summary)")
            if previousAccountEmailForResult?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
               let detected = browserResult.detectedPreviousAccountEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !detected.isEmpty {
                previousAccountEmailForResult = detected
                log.append("自动检测到旧账号：\(detected)")
            }
            if browserResult.isLikelyRegistrationComplete {
                log.append("浏览器结果判定：注册大概率完成")
            } else {
                log.append("浏览器结果判定：仍可能停留在注册/验证/错误页面，需要兜底确认")
            }
        } else {
            log.append("未读取到浏览器结果文件，保留脚本和账号资料供兜底")
        }

        let automationComplete = RegistrationAutomationCompletionPolicy.isComplete(
            verificationCode: verificationCode,
            browserResult: browserResult
        )

        if automationComplete,
           !preserveCurrentAccount,
           let currentIndex = accountIndex(id: currentID),
           state.accounts[currentIndex].id != account.id {
            state.accounts[currentIndex].status = .exhausted
            state.accounts[currentIndex].usedCharacters = state.accounts[currentIndex].monthlyLimit
            state.accounts[currentIndex].notes = "已由全自动一键换号替换为：\(account.email)"
        }

        if let refreshedIndex = accountIndex(id: account.id) {
            state.accounts[refreshedIndex].passwordHint = "强密码已保存到 macOS Keychain"
            if automationComplete {
                state.accounts[refreshedIndex].reviewState = .approved
                state.accounts[refreshedIndex].reviewedAt = Date()
                state.accounts[refreshedIndex].status = .available
                state.accounts[refreshedIndex].usedCharacters = 0
                // v3.0.0：新注册账号 = 3 天 Pro 试用（23333 字/周）。
                // 这不能等切过去用 CDP 同步才知道 —— 热备号在切之前就要被策略认出来。
                state.accounts[refreshedIndex].proTrialEndsAt = Date().addingTimeInterval(
                    TimeInterval(QuotaTier.proTrialDurationDays) * QuotaTier.secondsPerDay
                )
                state.accounts[refreshedIndex].monthlyLimit = QuotaTier.proTrialWeeklyLimit
                state.accounts[refreshedIndex].notes = preserveCurrentAccount
                    ? "热备账号：已注册完成，等待无感静默切换"
                    : "自动换号已提取验证码，浏览器结果判定注册完成，可用于切换"
            } else {
                state.accounts[refreshedIndex].reviewState = .pending
                state.accounts[refreshedIndex].reviewedAt = nil
                state.accounts[refreshedIndex].status = .paused
                state.accounts[refreshedIndex].notes = verificationCode == nil
                    ? "自动换号已创建账号资料；验证码暂未提取，等待兜底确认"
                    : "自动换号已提取验证码并尝试提交；浏览器结果未证明注册完成，等待兜底确认"
            }
            account = state.accounts[refreshedIndex]
        }

        let browserProfileURL = makeBrowserProfileDirectoryURL(account: account)
        if automationComplete {
            // 优先从浏览器 profile 抽出 token，写成可静默注入的桌面会话 payload。
            if let tokenInfo = extractTypelessTokenInfo(
                fromBrowserProfile: browserProfileURL.path,
                expectedEmail: account.email
            ),
               let desktopPayload = SmartSwitchPolicy.desktopUserDataPayload(fromBrowserTokenInfo: tokenInfo),
               let refreshedIndex = accountIndex(id: account.id) {
                state.accounts[refreshedIndex].rawUserDataPayload = desktopPayload
                account = state.accounts[refreshedIndex]
                log.append("已从浏览器 profile 固化静默会话缓存，可供下次无感换号秒切")
            }

            if !preserveCurrentAccount {
                log.append(contentsOf: await syncPersonalChromeTypelessWebSession(
                    account: account,
                    profileDirectoryPath: browserProfileURL.path
                ))
                log.append(await handoffRetainedTypelessProfileToDesktopOnce(
                    profileDirectoryPath: browserProfileURL.path,
                    expectedEmail: account.email
                ))
                log.append("新账号浏览器会话已保留：\(browserProfileURL.path)；未自动打开额外浏览器，需要排查时再点“打开新账号会话”")
                log.append(contentsOf: await completeTypelessDesktopOnboardingIfPresent(
                    expectedEmail: account.email,
                    timeoutSeconds: 120
                ))
            } else {
                log.append("热备模式：已保留浏览器 profile，未切换当前桌面/Chrome 使用号")
            }
        }

        if !preserveCurrentAccount {
            copyToClipboard(automationComplete ? account.email : (verificationCode ?? account.email))
            for index in state.settings.checklist.indices {
                state.settings.checklist[index].isDone = false
            }
        }

        let status: RegistrationAutomationStatus = automationComplete ? .completed : .needsAttention
        state.lastAutomationResult = RegistrationAutomationResult(
            previousAccountID: previousAccount?.id,
            previousAccountEmail: previousAccountEmailForResult,
            accountID: account.id,
            accountEmail: account.email,
            username: account.typelessUsername ?? account.name,
            status: status,
            verificationCode: verificationCode,
            scriptPath: firstScriptURL?.path,
            verificationCodeFilePath: verificationCodeFileURL.path,
            browserResultFilePath: automationResultFileURL.path,
            browserProfileDirectoryPath: browserProfileURL.path,
            passwordStoredInKeychain: true,
            log: log
        )
        save()
        if automationComplete, !preserveCurrentAccount {
            // 先用本地解密快速确认桌面已切到新号并固化会话缓存，避免每轮验证都请求官方额度 API。
            var matchedNewAccount = false
            for attempt in 0..<SmartSwitchPolicy.sessionCaptureRetryAttempts {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: SmartSwitchPolicy.sessionCaptureRetryDelaySeconds * 1_000_000_000)
                }
                if let synced = await syncActiveAppSessionAndQuota(localOnly: true),
                   let syncedIndex = accountIndex(id: synced) {
                    let email = state.accounts[syncedIndex].email.lowercased()
                    if email == account.email.lowercased() {
                        matchedNewAccount = true
                        break
                    }
                    if state.accounts[syncedIndex].rawUserDataPayload != nil,
                       let accountIndex = accountIndex(id: account.id),
                       state.accounts[accountIndex].rawUserDataPayload == nil {
                        // 桌面已是新号但邮箱匹配慢时，仍把 payload 留在账号上。
                        matchedNewAccount = true
                        break
                    }
                }
            }
            if matchedNewAccount {
                // 桌面会话已确认：补一次完整同步刷新本周额度数字。
                if let synced = await syncActiveAppSessionAndQuota(),
                   let syncedIndex = accountIndex(id: synced),
                   state.accounts[syncedIndex].email.lowercased() == account.email.lowercased() {
                    liveAccountEmail = state.accounts[syncedIndex].email
                    liveRemainingCharacters = state.accounts[syncedIndex].remainingCharacters
                    lastKnownRemainingForInterval = liveRemainingCharacters
                }
            }
        }
        if preserveCurrentAccount {
            statusMessage = automationComplete
                ? "热备账号已就绪：\(account.email)"
                : "热备注册未完成，等待下次补齐：\(account.email)"
            return automationComplete ? account.id : nil
        }
        statusMessage = automationComplete
            ? "全自动换号已完成，已同步 Google Chrome / Typeless 桌面端并复制新邮箱：\(account.email)"
            : "自动换号已推进到兜底确认阶段；旧账号未标记用完：\(account.email)"
        return automationComplete ? account.id : currentID
    }

    /// 解析启动参数：GUI / 单次 daemon 巡检 / CLI 批量换号。
    static func resolveRunMode(from arguments: [String] = CommandLine.arguments) -> SwitchboardRunMode {
        if arguments.contains("--daemon-check") || arguments.contains("--quota-guard-once") {
            return .daemonOnce
        }
        if arguments.contains("--auto-switch-count") {
            return .cliAutoSwitch
        }
        return .gui
    }

    /// 守护看门狗时长（秒）。正常巡检 1-2 秒；最慢的一次全自动注册实测 735 秒
    /// （Playwright 全流程）。20 分钟 = 最慢合法巡检的 1.6 倍，留足余量又不至于
    /// 让卡死的 job 占用太久。到点强制 exit，launchd 下一轮自然重启。
    /// v2.8.2：从 1200 秒收到 300 秒。
    /// 守护已不再做自动注册（注册是这次 20 分钟挂起的元凶），一次「读额度 + 必要时静默换号」
    /// 正常在 3 分钟内完成；超过 5 分钟基本可以判定卡死，尽早重启比拖 20 分钟好。
    static let daemonWatchdogSeconds: TimeInterval = 300

    /// LaunchAgent / 定时任务入口：同步额度 → 低额度自动换号 → 可选补热备 → 退出。
    /// 不启动 GUI、不常驻循环。
    func runDaemonQuotaGuardOnceIfRequested() async -> Bool {
        let arguments = CommandLine.arguments
        guard arguments.contains("--daemon-check") || arguments.contains("--quota-guard-once") else {
            return false
        }

        let startedAt = Date()
        print("TypelessSwitchboard daemon: quota guard check starting")
        autoRotateMonitorStatus = "daemon：正在单次巡检额度…"

        // v2.6.8 看门狗：守护是 launchd 单次进程，任何一步挂住都会让这个 job
        // 永远占着位、后续轮次再也不跑（2026-10-22 起实测卡死在读钥匙串，
        // 停摆三天无人察觉 —— 界面无异常，只有 daemon 日志不再增长）。
        // 正常巡检 1-2 秒，最慢的一次全自动注册 735 秒（Playwright 全流程）；
        // 20 分钟硬上限到点直接记日志并 exit，launchd 下一轮自然重启。
        // 主线程可能卡在 C 调用里（Mach 消息、Security 框架），所以看门狗
        // 绝不依赖 MainActor：detached Task + 直接写文件。
        armDaemonWatchdog(seconds: SwitchboardStore.daemonWatchdogSeconds)

        // v4.1.0：守护路径也确保独立出口层在运行（mihomo 不在时启动；已有节点表沿用）。
        _ = await ensureEgressProxyRunning()
        _ = assignEgressNodesToActiveAccounts()

        // 单次巡检：忽略 GUI 的 isAutoRotateEnabled 开关（Agent 本身就是用户选择的守护方式）。
        // 但仍尊重阈值、热备、池空自动注册配置。
        let previousAutoRotate = state.settings.isAutoRotateEnabled
        let previousCreate = state.settings.autoCreateWhenPoolEmpty
        state.settings.isAutoRotateEnabled = true
        // 无 API Key 时 performAutoRotateCheck 仍可做静默池切换，但无法全自动注册。
        //
        // v2.6.8：守护**只读边车文件，绝不碰钥匙串**。ad-hoc 签名每次重签都让
        // 钥匙串 ACL 失效，无界面进程弹不出授权框，SecItemCopyMatching 会永久
        // 挂在 SecurityServer 的 mach_msg 上 —— 这就是 10-22 以来守护全灭的原因。
        let apiKey = DaemonSecretStore.readAPIKey()
        if apiKey.isEmpty {
            print("TypelessSwitchboard daemon: warning — 边车中没有 MoeMail API Key（请打开一次 App 同步密钥）；本轮仅静默切换，不自动注册")
        }

        let resultID = await performAutoRotateCheck(apiKey: apiKey.isEmpty ? nil : apiKey)
        // 额度充足且本周数字新鲜时才补热备（v2.6.9：尊重注册退避）。
        if lastQuotaSyncFresh, !apiKey.isEmpty, state.settings.autoCreateWhenPoolEmpty {
            await ensureHotSpareIfNeeded(
                apiKey: apiKey,
                domain: state.settings.domains.first ?? "",
                respectCooldown: true
            )
        }

        // v2.6.2：**守护不再改写 launchd 任务**。
        //
        // 这里原来会按「近阈值加速」把 plist 的 StartInterval 压到 20 秒，再
        // bootout + bootstrap 让改动生效。但守护自己就运行在这个 job 里 ——
        // bootout 把 job 连同调用者一起停掉，随后的 bootstrap 永远执行不到，
        // 结果是 plist 还在、launchd 里空无一物，守护静默失效 24 小时无人察觉
        // （2026-09-29 16:05 → 09-30 16:38 实测）。
        //
        // 现在巡检间隔固定为用户配置值（默认 1 分钟），由 GUI 在
        // refreshLaunchAgentStatus() 里校正；App 内循环监控仍按
        // nextCheckDelaySeconds 自行加速，不受影响。顺带把守护对官方额度接口的
        // 调用量从「近阈值时 3 倍」降回 1 倍，对账号更安全。
        if QuotaGuardLaunchAgent.isInstalled, !QuotaGuardLaunchAgent.isLoaded {
            print("TypelessSwitchboard daemon: warning — LaunchAgent 已安装但未在 launchd 中运行")
        }

        state.settings.isAutoRotateEnabled = previousAutoRotate
        state.settings.autoCreateWhenPoolEmpty = previousCreate
        save()

        let elapsed = Date().timeIntervalSince(startedAt)
        let remainingText = liveRemainingCharacters.map(String.init) ?? "unknown"
        let usedText = lastQuotaUsedCharacters.map(String.init) ?? "-"
        let limitText = lastQuotaMonthlyLimit.map(String.init) ?? "-"
        print(
            "TypelessSwitchboard daemon: done weekly used=\(usedText)/\(limitText) remaining=\(remainingText) " +
            "fresh=\(lastQuotaSyncFresh) email=\(liveAccountEmail.ifEmpty("-")) " +
            "resultID=\(resultID?.uuidString ?? "nil") reason=\(lastAutoRotateDecisionReason.ifEmpty(autoRotateMonitorStatus)) " +
            "elapsed=\(String(format: "%.1f", elapsed))s"
        )
        appendDaemonLog(
            remaining: liveRemainingCharacters,
            email: liveAccountEmail,
            reason: "\(weeklyQuotaSummaryLine) | \(lastAutoRotateDecisionReason.ifEmpty(autoRotateMonitorStatus))",
            resultID: resultID
        )
        return true
    }

    func runCommandLineAutomaticReplacementIfRequested() async -> Bool {
        let arguments = CommandLine.arguments
        guard let countIndex = arguments.firstIndex(of: "--auto-switch-count") else {
            return false
        }

        let requestedCount = arguments.indices.contains(countIndex + 1)
            ? (Int(arguments[countIndex + 1]) ?? 1)
            : 1
        // v2.6.9：上限 5 → 100。旧上限是「批量测试别玩太大」的保守值，但账号池扩容
        // （用户要求 50 个左右，承载高压测试）需要一次跑几十个；真正的安全阀是
        // 「任一轮未完成就整体停」+ 用户显式传入的数量，不是这个硬帽。
        let count = min(max(requestedCount, 1), 100)
        let domain = commandLineValue(for: "--auto-switch-domain", in: arguments)
            .ifEmpty(state.settings.domains.first ?? "example.com")
        // v2.6.9：热备模式。默认 false（保持「批量换号测试」原语义：每轮切到新号）；
        // 账号池扩容传 --auto-switch-preserve-current，只往池子里加号、不碰用户桌面登录态。
        let preserveCurrent = arguments.contains("--auto-switch-preserve-current")
        // v2.6.9：轮次间隔（秒）。默认 30。连续注册会对 MoeMail / Typeless 形成
        // 注册速率压力，也给每轮的 Playwright 留出干净的退出时间。
        let delaySeconds = max(0, Int(commandLineValue(for: "--auto-switch-delay-seconds", in: arguments)) ?? 30)
        let apiKey = resolveAPIKeyForCurrentMode()
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fputs("TypelessSwitchboard CLI: MoeMail API Key missing（边车/钥匙串里都没有）\n", stderr)
            return true
        }

        print("TypelessSwitchboard CLI: starting \(count) automatic replacement run(s), domain=\(domain), preserveCurrent=\(preserveCurrent), delay=\(delaySeconds)s")
        for runIndex in 1...count {
            if runIndex > 1, delaySeconds > 0 {
                print("TypelessSwitchboard CLI: waiting \(delaySeconds)s before run \(runIndex)/\(count)")
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            }
            let fromID = preserveCurrent ? nil : lastCompletedAutomationAccountID()
            let startedAt = Date()
            let resultID = await runOneClickAutomaticReplacement(
                apiKey: apiKey,
                domain: domain,
                expiryTime: 0,
                from: fromID,
                preserveCurrentAccount: preserveCurrent
            )
            let elapsed = Date().timeIntervalSince(startedAt)
            let result = state.lastAutomationResult
            print("TypelessSwitchboard CLI: run \(runIndex)/\(count) resultID=\(resultID?.uuidString ?? "nil") status=\(result?.status.rawValue ?? "none") account=\(result?.accountEmail ?? "") elapsed=\(String(format: "%.1f", elapsed))s")
            if result?.status != .completed {
                print("TypelessSwitchboard CLI: stopping because run \(runIndex) did not complete")
                break
            }
        }
        save()
        return true
    }

    func commandLineValue(for flag: String, in arguments: [String]) -> String {
        guard let index = arguments.firstIndex(of: flag),
              arguments.indices.contains(index + 1) else {
            return ""
        }
        return arguments[index + 1]
    }

    func appendDaemonLog(remaining: Int?, email: String, reason: String, resultID: UUID?) {
        let dir = fileURL.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
        let logURL = dir.appendingPathComponent("quota-guard-daemon.log")

        // v2.9.0：同一条状态 5 分钟内只记一次。
        //
        // 实测日志里 462 条「无法读取登录态」、几十条完全相同的「暂停换号」——
        // 一条/分钟的复读会把真正的转折点淹掉。这里用一个小签名文件做跨进程去重：
        // email + reason 相同且 5 分钟内出现过，就跳过写盘（UI 状态照常更新）。
        let signatureURL = dir.appendingPathComponent(".last-daemon-log-signature.json")
        struct Signature: Codable {
            var at: Date
            var email: String
            var reason: String
        }
        if let data = try? Data(contentsOf: signatureURL),
           let previous = try? JSONDecoder().decode(Signature.self, from: data),
           previous.email == email,
           previous.reason == reason,
           Date().timeIntervalSince(previous.at) < 300 {
            return
        }
        if let data = try? JSONEncoder().encode(Signature(at: Date(), email: email, reason: reason)) {
            try? data.write(to: signatureURL, options: .atomic)
        }

        let stamp = ISO8601DateFormatter().string(from: Date())
        LogFileRotator.append(
            line: "[\(stamp)] remaining=\(remaining.map(String.init) ?? "-") email=\(email.ifEmpty("-")) result=\(resultID?.uuidString ?? "-") \(reason)",
            to: logURL
        )
    }

    // MARK: - 无界面进程的密源与看门狗（v2.6.8）

    /// API Key 解析：先边车后钥匙串（两种模式都一样）。
    ///
    /// 为什么 GUI 也边车优先：边车里就是同一个值（GUI 保存/读取成功时都会镜像），
    /// 读它没有授权面、没有弹框、不会把主线程冻在 mach_msg 上。只有边车为空
    /// （首跑装 Key 之前，或边车被手工删了）才走钥匙串 —— 那种情况下条目要么
    /// 不存在（秒返回空串），要么由用户主动操作时承担一次授权。
    func resolveAPIKeyForCurrentMode() -> String {
        let sidecar = DaemonSecretStore.readAPIKey()
        if !sidecar.isEmpty { return sidecar }
        switch runMode {
        case .gui:
            return KeychainStore.readAPIKey()
        case .daemonOnce, .cliAutoSwitch:
            return ""
        }
    }

    /// 账号密码解析：同上。GUI 读钥匙串成功后会自动镜像进边车。
    func resolveAccountPasswordForCurrentMode(accountID: UUID) -> String {
        switch runMode {
        case .gui:
            return KeychainStore.readAccountPassword(accountID: accountID)
        case .daemonOnce, .cliAutoSwitch:
            return DaemonSecretStore.readAccountPassword(accountID: accountID)
        }
    }

    // MARK: - 自动注册退避（v2.6.9）

    /// 自治路径（额度巡检里的补热备 / 降级注册）调用全自动注册前的冷却剩余秒数；0 = 可以立即尝试。
    ///
    /// 为什么需要：注册失败后旧逻辑没有任何退避，守护**每分钟重试一次**全自动注册 ——
    /// 每轮新建一个 MoeMail 地址、跑一遍 Playwright，一天就是 1440 个废地址 +
    /// 1440 次浏览器会话。用户明确要求过「别过度占用资源」。
    /// 算法在 Core（`SmartSwitchPolicy.registrationCooldownSeconds`），可被测试直接覆盖。
    func autoRegistrationCooldownRemainingSeconds(now: Date = Date()) -> TimeInterval {
        SmartSwitchPolicy.registrationCooldownSeconds(
            consecutiveFailures: state.autoRegistrationConsecutiveFailures ?? 0,
            lastAttemptAt: state.lastAutoRegistrationAttemptAt,
            now: now
        )
    }

    var isAutoRegistrationCoolingDown: Bool {
        autoRegistrationCooldownRemainingSeconds() > 0
    }

    /// 冷却中的状态文案（含剩余分钟数），供 UI / 日志用。
    var autoRegistrationCooldownStatus: String {
        SmartSwitchPolicy.registrationCooldownStatus(
            consecutiveFailures: state.autoRegistrationConsecutiveFailures ?? 0,
            lastAttemptAt: state.lastAutoRegistrationAttemptAt
        )
    }

    /// 记录一次自动注册尝试的结果：成功归零，失败累加（推进退避）。
    func noteAutoRegistrationAttempt(success: Bool, now: Date = Date()) {
        state.lastAutoRegistrationAttemptAt = now
        state.autoRegistrationConsecutiveFailures = success
            ? 0
            : (state.autoRegistrationConsecutiveFailures ?? 0) + 1
        save()
    }

    /// 启动守护看门狗：到点未退出就记日志并 `exit`，绝不让 launchd job 卡死。
    ///
    /// 历史教训：守护卡在 `SecItemCopyMatching`（钥匙串 ACL 失效 + 后台弹不出
    /// 授权框）三天，launchd 里 job 一直显示 running，额度守护静默停摆。
    /// 看门狗是兜底中的兜底 —— 真正的修复是守护不碰钥匙串（`DaemonSecretStore`）。
    ///
    /// 实现约束：主线程可能卡在 Mach 消息里，MainActor 不可用 ⇒ 看门狗必须跑在
    /// detached task 里，且**只捕获 Sendable 值**（日志 URL），绝不碰 Store。
    func armDaemonWatchdog(seconds: TimeInterval) {
        guard runMode == .daemonOnce else { return }
        let logURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("Logs/quota-guard-daemon.log")
        let startedStamp = ISO8601DateFormatter().string(from: Date())
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            let stamp = ISO8601DateFormatter().string(from: Date())
            LogFileRotator.append(
                line: "[\(stamp)] remaining=- email=- result=- ⚠️ 守护看门狗触发：巡检开始于 \(startedStamp)，超过 \(Int(seconds)) 秒未结束，强制退出等 launchd 下一轮重启",
                to: logURL
            )
            fputs("TypelessSwitchboard daemon: watchdog fired after \(Int(seconds))s, forcing exit\n", stderr)
            exit(70)
        }
    }

    /// v2.5.5：守护日志的轮转。launchd 的 stdout / stderr 由 launchd 自己持有 fd，
    /// 本进程管不着写入，但可以在 App 启动时顺手裁一次 —— 实测这两个文件曾堆到 15MB。
    func rotateQuotaGuardLogsIfNeeded() {
        let dir = fileURL.deletingLastPathComponent().appendingPathComponent("Logs", isDirectory: true)
        for name in ["quota-guard-daemon.log", "quota-guard-launchd.out.log", "quota-guard-launchd.err.log"] {
            LogFileRotator.rotateIfNeeded(dir.appendingPathComponent(name))
        }
    }
}
