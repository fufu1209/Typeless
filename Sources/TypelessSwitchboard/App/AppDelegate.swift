import SwiftUI
import AppKit
import ApplicationServices
import Combine
import Security
import Darwin
import TypelessSwitchboardCore

@MainActor
final class SwitchboardAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private weak var store: SwitchboardStore?
    private var statusItem: NSStatusItem?
    private var statusCancellable: AnyCancellable?
    private var mainWindow: NSWindow?
    private var didInstallWakeObserver = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 允许关主窗后进程仍在，靠菜单栏保活。
        NSApp.setActivationPolicy(.regular)
        installWakeObserverIfNeeded()
        // v4.0.0：窗口 frame 可能落在屏幕外（实测见过 {19033, 1280}），启动后兜底拉回。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.ensureMainWindowsOnScreen()
        }
    }

    /// v4.0.0：窗口完全落在所有屏幕之外 / 小到不可用时，拉回主屏并居中。
    private func ensureMainWindowsOnScreen() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        for window in NSApp.windows where window.canBecomeMain {
            let frame = window.frame
            let visibleSomewhere = screens.contains { $0.visibleFrame.intersects(frame) }
            let tooSmall = frame.width < 400 || frame.height < 300
            guard !visibleSomewhere || tooSmall else { continue }
            let screen = NSScreen.main ?? screens[0]
            let visible = screen.visibleFrame
            let size = NSSize(
                width: min(max(frame.width, 1280), visible.width),
                height: min(max(frame.height, 820), visible.height)
            )
            window.setFrame(
                NSRect(
                    x: visible.midX - size.width / 2,
                    y: visible.midY - size.height / 2,
                    width: size.width,
                    height: size.height
                ),
                display: true
            )
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 默认不退出；用户可在设置里关掉 keepRunningInBackground。
        !(store?.state.settings.keepRunningInBackground ?? true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // 从后台/其他 App 切回来时刷一次菜单栏；守护本身不依赖前台。
        refreshStatusItemTitle()
    }

    func bind(store: SwitchboardStore) {
        guard self.store == nil else { return }
        self.store = store
        installStatusItemIfNeeded()
        installWakeObserverIfNeeded()

        // v2.5.5：把设置里的周期时区灌进全局时钟。必须在看门狗之前，
        // 否则看门狗会先按系统时区算出错误的休眠时长。
        store.applyQuotaCycleTimeZone()
        // v2.5.5：顺手裁一次守护日志（实测堆到过 24MB，launchd 那两个本进程管不着写入）。
        store.rotateQuotaGuardLogsIfNeeded()
        // v2.5.4：启动即复活 + 周界看门狗。与「无感守护」开关解耦，
        // 关掉守护、或整个周末没开 App，周一打开也能立刻把额度恢复回来。
        store.startQuotaCycleWatchdogIfNeeded()
        // v2.5.6：Typeless 没在跑时静默自愈引导标记；在跑则只标记状态，由横幅提示用户点一下。
        // 现在走统一入口（内部会自己判断能不能写），这里只负责在没写成时补一次状态刷新。
        Task { @MainActor in
            if await !store.autoHealDesktopOnboardingIfSafe() {
                store.refreshDesktopOnboardingState()
            }
        }
        // v2.5.5：常驻巡检。覆盖「App 连开好几天，期间 Typeless 升级把引导标记重置了」。
        store.startOnboardingGuardIfNeeded()
        // v2.8.0：GUI 常驻时旁听 Typeless 自己的额度刷新（零额外请求）。
        store.startLiveQuotaWatcherIfNeeded()

        // v4.1.0：每号独立出口（IP 隔离）—— 启动时确保出口层 ready 并给活跃账号分配节点。
        Task { @MainActor in
            if await store.ensureEgressProxyRunning() {
                _ = store.assignEgressNodesToActiveAccounts()
            }
        }

        // v2.8.1：启动后先直读一次。
        //
        // 没有这一步时，「无感守护」关着、Typeless 也没刷新过额度的机器上，
        // 菜单栏会一直显示「需直读」——明明链路是通的，看起来却像坏了。
        // 读一次只要 0.2–0.8 秒，且不写任何会话。
        Task { @MainActor in
            if let snapshot = await store.readQuotaViaCDPBridge() {
                store.applyQuotaSnapshotToMatchingAccount(snapshot)
                self.refreshStatusItemTitle()
            }
        }
        statusCancellable = store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshStatusItemTitle()
            }
        // 启动后稍等再刷一次标题；守护循环由 store.init 负责启动。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshStatusItemTitle()
        }
        // 再过几秒若还没读到剩余字数，主动踢一轮（避免用户以为「监控坏了」）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, let store = self.store else { return }
            if store.state.settings.isAutoRotateEnabled, store.liveRemainingCharacters == nil {
                store.resumeRotateMonitorAfterWakeOrManualKick()
            }
            self.refreshStatusItemTitle()
        }
    }

    private func installWakeObserverIfNeeded() {
        guard !didInstallWakeObserver else { return }
        didInstallWakeObserver = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleSystemDidWake() {
        ensureMainWindowsOnScreen()
        store?.resumeRotateMonitorAfterWakeOrManualKick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.refreshStatusItemTitle()
        }
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "switch.2",
                accessibilityDescription: "Typeless Switchboard"
            )
            button.imagePosition = .imageLeading
            button.title = "守护"
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "打开主窗口", action: #selector(showMainWindow), keyEquivalent: "o"))
        menu.addItem(NSMenuItem(title: "立即巡检额度", action: #selector(runCheckNow), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "立即直读额度（CDP）", action: #selector(readQuotaNow), keyEquivalent: "d"))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
        refreshStatusItemTitle()
    }

    private func refreshStatusItemTitle() {
        guard let store, let button = statusItem?.button else { return }
        let threshold = SmartSwitchPolicy.normalizeThreshold(store.state.settings.autoRotateRemainingThreshold)
        if store.isRunningAutomaticReplacement || store.isRunningSmartSwitch {
            button.title = "换号中"
            button.toolTip = store.autoRotateMonitorStatus
            return
        }
        if let remaining = store.liveRemainingCharacters {
            // 菜单栏：本周剩余字数；数字不新鲜加「?」；低于阈值加「↓」。
            let low = remaining < threshold
            if store.lastQuotaSyncFresh {
                button.title = low ? "↓\(remaining)" : "\(remaining)"
            } else {
                button.title = low ? "?↓\(remaining)" : "?\(remaining)"
            }
            button.toolTip = [
                store.liveAccountEmail.isEmpty ? nil : "当前：\(store.liveAccountEmail)",
                store.weeklyQuotaSummaryLine,
                store.lastQuotaSource.map { "额度来源：\($0.displayName)" },
                store.lastQuotaSyncFresh
                    ? "换号阈值 \(threshold)（仅本周剩余 < 阈值才自动换）"
                    : "本周额度可能陈旧：本轮不自动换号",
                store.autoRotateMonitorStatus,
                store.lastAutoRotateDecisionReason.isEmpty ? nil : store.lastAutoRotateDecisionReason
            ].compactMap { $0 }.joined(separator: "\n")
        } else if store.state.settings.isAutoRotateEnabled || QuotaGuardLaunchAgent.isInstalled {
            // v2.7.5：官方额度 API 被墙后，菜单栏唯一的活数据来源是「读屏取额度」。
            // 若读屏也没取到（未授屏录 / Typeless 窗口不可见 / 解析失败），给出可操作提示，
            // 避免用户误以为「悬浮窗坏了 / 没了」——它还在，只是缺数据源。
            if !store.lastQuotaSyncFresh, store.lastScreenQuotaParsed == nil {
                // v2.8.0：首选链路是 CDP 直读；它失败时才轮到读屏。
                button.title = store.isCDPQuotaEnabled ? "需直读" : "需屏录"
                button.toolTip = [
                    store.isCDPQuotaEnabled
                        ? "官方额度接口被 JA3 指纹墙挡死；CDP 直读也没连上（Typeless 不是带 --remote-debugging-port=\(store.cdpQuotaPort) 启动的）。"
                        : "官方额度接口被 JA3 指纹墙挡死，且额度直读已关闭。",
                    store.isCDPQuotaEnabled
                        ? "① 打开「额度守护」页点「带端口重启 Typeless」；② 或授权屏幕录制作为兜底。"
                        : "① 在「额度守护」页打开「额度直读（CDP）」；② 或授权屏幕录制作为兜底。",
                    store.lastCDPQuotaFailure.isEmpty ? nil : "最近一次直读失败：\(store.lastCDPQuotaFailure)",
                    store.lastScreenQuotaRawText.isEmpty
                        ? nil : "最近一次读屏原始文本：\(store.lastScreenQuotaRawText)",
                    "取到数据后，菜单栏将显示实时剩余（低于阈值 \(threshold) 时带 ↓）。"
                ].compactMap { $0 }.joined(separator: "\n")
            } else {
                button.title = store.lastQuotaSyncFresh ? "监控" : "?"
                button.toolTip = [
                    "本周额度守护已开，等待读到官方本周剩余字数",
                    store.weeklyQuotaSummaryLine,
                    "换号阈值：本周剩余 < \(threshold) 且数字新鲜才自动换号",
                    store.autoRotateMonitorStatus
                ].joined(separator: "\n")
            }
        } else {
            button.title = "关闭"
            button.toolTip = "本周额度守护未开启（可安装开机轻量插件）"
        }
    }

    @objc private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            ensureMainWindowsOnScreen()
            window.makeKeyAndOrderFront(nil)
        } else {
            // 若窗口已被关，发通知让系统重建（SwiftUI WindowGroup 会在 activate 时恢复）。
            for window in NSApp.windows {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// v2.8.0：菜单栏直接读一次额度（不触发换号、不走全量巡检）。
    ///
    /// 场景：用户刚点了「带端口重启 Typeless」，想马上确认直读通了 —— 不必等下一轮巡检。
    @objc private func readQuotaNow() {
        guard let store else { return }
        Task { @MainActor in
            if let snapshot = await store.readQuotaViaCDPBridge() {
                store.applyQuotaSnapshotToMatchingAccount(snapshot)
                store.statusMessage = "直读成功：\(snapshot.summary)"
            } else {
                store.statusMessage = "直读失败：\(store.lastCDPQuotaFailure)"
            }
            refreshStatusItemTitle()
        }
    }

    @objc private func runCheckNow() {
        guard let store else { return }
        store.resumeRotateMonitorAfterWakeOrManualKick()
        Task {
            // resume 里已可能触发检查；再刷一次标题保证菜单栏更新。
            try? await Task.sleep(nanoseconds: 500_000_000)
            refreshStatusItemTitle()
        }
    }

    @objc private func quitApp() {
        store?.stopRotateMonitor()
        store?.stopQuotaCycleWatchdog()
        store?.stopOnboardingGuard()
        NSApp.terminate(nil)
    }
}

/// v4.0.0 根容器：侧边栏 + 6 页（见 `UI/RootView.swift`）。
