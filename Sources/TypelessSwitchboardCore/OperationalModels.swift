import Foundation
import CryptoKit

public struct OperationalImportedAccount: Codable, Equatable, Sendable {
    public var name: String
    public var email: String
    public var domain: String
    public var role: String
    public var typelessUsername: String?
    public var notes: String

    public init(name: String, email: String, domain: String, role: String, typelessUsername: String?, notes: String) {
        self.name = name
        self.email = email
        self.domain = domain
        self.role = role
        self.typelessUsername = typelessUsername
        self.notes = notes
    }
}

public struct TokenSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var accountEmail: String
    public var accessTokenFingerprint: String?
    public var refreshTokenFingerprint: String?
    public var discoveredKeys: [String]
    public var importedAt: Date

    public init(
        id: UUID = UUID(),
        accountEmail: String,
        accessTokenFingerprint: String?,
        refreshTokenFingerprint: String?,
        discoveredKeys: [String],
        importedAt: Date = Date()
    ) {
        self.id = id
        self.accountEmail = accountEmail
        self.accessTokenFingerprint = accessTokenFingerprint
        self.refreshTokenFingerprint = refreshTokenFingerprint
        self.discoveredKeys = discoveredKeys
        self.importedAt = importedAt
    }
}

public struct ToolkitImportResult: Codable, Equatable, Sendable {
    public var account: OperationalImportedAccount
    public var tokenSummary: TokenSummary?

    public init(account: OperationalImportedAccount, tokenSummary: TokenSummary?) {
        self.account = account
        self.tokenSummary = tokenSummary
    }
}

public enum ToolkitAccountImporter {
    public static func importableAccount(from raw: [String: Any], existingDomains: [String]) -> ToolkitImportResult {
        let email = string(raw, keys: ["email", "mail", "address"])
        let nickname = string(raw, keys: ["nickname", "name", "display_name"])
            .ifEmpty(email.components(separatedBy: "@").first ?? "toolkit 账号")
        let userID = string(raw, keys: ["user_id", "uid", "id"])
        let role = string(raw, keys: ["role"]).ifEmpty("free")
        let domain = (email.contains("@") ? (email.components(separatedBy: "@").last ?? "") : "")
            .ifEmpty(existingDomains.first ?? "")

        let accessToken = string(raw, keys: ["token", "access_token", "accessToken", "auth_token"])
        let refreshToken = string(raw, keys: ["refresh_token", "refreshToken"])
        let discovered = [
            accessToken.isEmpty ? nil : "token",
            refreshToken.isEmpty ? nil : "refresh_token"
        ].compactMap { $0 }

        let account = OperationalImportedAccount(
            name: nickname,
            email: email,
            domain: domain,
            role: role,
            typelessUsername: userID.nilIfEmpty,
            notes: discovered.isEmpty
                ? "从 typeless-toolkit 导入；未发现 token 字段，等待兜底确认"
                : "从 typeless-toolkit 导入；已记录 token 指纹，未保存明文 token"
        )

        let summary: TokenSummary? = discovered.isEmpty ? nil : TokenSummary(
            accountEmail: email,
            accessTokenFingerprint: accessToken.nilIfEmpty.map(fingerprint),
            refreshTokenFingerprint: refreshToken.nilIfEmpty.map(fingerprint),
            discoveredKeys: discovered
        )

        return ToolkitImportResult(account: account, tokenSummary: summary)
    }

    private static func string(_ dictionary: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let value = dictionary[key] as? String {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let number = dictionary[key] as? NSNumber {
                return number.stringValue
            }
        }
        return ""
    }

    private static func fingerprint(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "sha256:\(String(hex.prefix(16)))"
    }
}

public struct SnapshotFile: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var byteCount: Int64
    public var modifiedAt: Date

    public init(path: String, byteCount: Int64, modifiedAt: Date) {
        self.path = path
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
    }
}

public struct LoginSnapshotManifest: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var sourcePath: String
    public var createdAt: Date
    public var files: [SnapshotFile]
    public var includesSensitiveContents: Bool
    public var summary: String

    public init(
        id: UUID = UUID(),
        sourcePath: String,
        createdAt: Date = Date(),
        files: [SnapshotFile],
        includesSensitiveContents: Bool,
        summary: String
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.createdAt = createdAt
        self.files = files
        self.includesSensitiveContents = includesSensitiveContents
        self.summary = summary
    }

    public static func make(sourcePath: String, files: [SnapshotFile], includeSensitiveContents: Bool) -> LoginSnapshotManifest {
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.byteCount }
        let summary = "登录态快照：\(includeSensitiveContents ? "包含文件内容" : "仅保存清单")；文件 \(files.count) 个；合计 \(totalBytes) bytes；来源 \(sourcePath)"
        return LoginSnapshotManifest(
            sourcePath: sourcePath,
            files: files.sorted { $0.path < $1.path },
            includesSensitiveContents: includeSensitiveContents,
            summary: summary
        )
    }

    public var markdown: String {
        var lines = [
            "# Typeless 登录态快照清单",
            "",
            "来源：\(sourcePath)",
            "生成时间：\(createdAt)",
            "模式：\(includesSensitiveContents ? "包含文件内容" : "仅保存清单，不含 Cookie / token / LocalStorage 明文")",
            "文件数量：\(files.count)",
            ""
        ]
        lines += files.map { "- \($0.path) — \($0.byteCount) bytes — \($0.modifiedAt)" }
        return lines.joined(separator: "\n")
    }
}

public struct DeviceInfoReport: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var capturedAt: Date
    public var markdown: String

    public init(id: UUID = UUID(), capturedAt: Date = Date(), markdown: String) {
        self.id = id
        self.capturedAt = capturedAt
        self.markdown = markdown
    }

    public static func make(
        hostName: String,
        osVersion: String,
        modelIdentifier: String,
        appPath: String,
        loginDataPath: String,
        cachePath: String
    ) -> DeviceInfoReport {
        let markdown = [
            "# Typeless 设备信息报告",
            "",
            "主机名：\(hostName)",
            "系统版本：\(osVersion)",
            "设备型号：\(modelIdentifier)",
            "Typeless App：\(appPath)",
            "登录态目录：\(loginDataPath)",
            "缓存目录：\(cachePath)",
            "",
            "用途：用于本机排障、备份核验和手动交接。"
        ].joined(separator: "\n")
        return DeviceInfoReport(markdown: markdown)
    }
}

public struct RegistrationCandidate: Codable, Equatable, Sendable {
    public var displayName: String
    public var username: String
    public var email: String
    public var domain: String
    public var passwordHint: String

    public init(displayName: String, username: String, email: String, domain: String, passwordHint: String) {
        self.displayName = displayName
        self.username = username
        self.email = email
        self.domain = domain
        self.passwordHint = passwordHint
    }
}

public struct RegistrationPreparationPlan: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var email: String
    public var username: String
    public var registrationURL: String
    public var steps: [String]
    public var createdAt: Date

    public init(id: UUID = UUID(), email: String, username: String, registrationURL: String, steps: [String], createdAt: Date = Date()) {
        self.id = id
        self.email = email
        self.username = username
        self.registrationURL = registrationURL
        self.steps = steps
        self.createdAt = createdAt
    }

    public static func make(candidate: RegistrationCandidate, typelessURL: String) -> RegistrationPreparationPlan {
        RegistrationPreparationPlan(
            email: candidate.email,
            username: candidate.username,
            registrationURL: typelessURL,
            steps: [
                "复制邮箱并打开注册页",
                "填写用户名、邮箱和 Keychain 中的强密码",
                "工具自动轮询邮箱验证码并尝试提交",
                "页面结构变化时保留验证码和资料供手动兜底",
                "浏览器结果证明完成后进入已确认可用池"
            ]
        )
    }

    public var markdown: String {
        var lines = [
            "# Typeless 注册准备包",
            "",
            "邮箱：\(email)",
            "用户名：\(username)",
            "注册入口：\(registrationURL)",
            "生成时间：\(createdAt)",
            "",
            "## 步骤"
        ]
        lines += steps.enumerated().map { index, step in "\(index + 1). \(step)" }
        return lines.joined(separator: "\n")
    }
}

public enum RegistrationAutomationStatus: String, Codable, Equatable, Sendable {
    case idle
    case running
    case waitingForCode
    case codeFound
    case completed
    case needsAttention
    case failed

    public var title: String {
        switch self {
        case .idle: "未开始"
        case .running: "自动化运行中"
        case .waitingForCode: "等待验证码"
        case .codeFound: "已提取验证码"
        case .completed: "已完成"
        case .needsAttention: "待兜底确认"
        case .failed: "失败"
        }
    }
}

public enum VerificationCodeExtractor {
    public static func extract(from text: String) -> String? {
        let lower = text.lowercased()
        let hasCodeContext = [
            "verification", "verify", "code", "signing in", "login", "typeless",
            "验证码", "校验码", "动态码", "确认码", "登录", "注册"
        ].contains { lower.contains($0.lowercased()) }
        guard hasCodeContext else { return nil }

        let patterns = [
            #"(?i)(?:code|verification|verify|验证码|校验码|动态码|确认码)[^\d]{0,20}(\d(?:[\s-]?\d){3,7})"#,
            #"(?i)(\d(?:[\s-]?\d){3,7})[^\d]{0,20}(?:code|verification|验证码|校验码|动态码|确认码)"#,
            #"(?i)(?:use|输入|填写|使用)[^\d]{0,20}(\d(?:[\s-]?\d){3,7})"#
        ]

        for pattern in patterns {
            if let match = firstCapture(pattern: pattern, in: text) {
                return match
            }
        }
        return nil
    }

    public static func extract(from fields: [String]) -> String? {
        extract(from: fields.joined(separator: "\n"))
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return normalizeCode(String(text[captureRange]))
    }

    private static func normalizeCode(_ value: String) -> String? {
        let digits = value.filter(\.isNumber)
        guard (4...8).contains(digits.count) else { return nil }
        return String(digits)
    }
}

public enum RegistrationAutomationTiming {
    public static let verificationBridgeWaitSeconds: Int = 90
    public static let moeMailPollingDelayScheduleSeconds: [UInt64] = [
        1, 1, 2, 2,
        3, 3,
        5, 5, 5,
        8, 8, 8,
        10, 10, 10, 10, 10
    ]
    public static let moeMailPollingAttempts: Int = moeMailPollingDelayScheduleSeconds.count + 1
    public static let moeMailPollingDelaySeconds: UInt64 = 5

    public static var moeMailPollingWindowSeconds: Int {
        moeMailPollingDelayScheduleSeconds.reduce(0) { $0 + Int($1) }
    }

    public static func moeMailPollingDelaySeconds(afterAttempt attempt: Int) -> UInt64? {
        guard attempt > 0, attempt <= moeMailPollingDelayScheduleSeconds.count else {
            return nil
        }
        return moeMailPollingDelayScheduleSeconds[attempt - 1]
    }
}

public struct MacPermissionChecklistItem: Codable, Equatable, Sendable {
    public var title: String
    public var detail: String
    public var settingsPaneIdentifier: String?
    public var isRequiredForOneClickSwitch: Bool

    public init(
        title: String,
        detail: String,
        settingsPaneIdentifier: String?,
        isRequiredForOneClickSwitch: Bool
    ) {
        self.title = title
        self.detail = detail
        self.settingsPaneIdentifier = settingsPaneIdentifier
        self.isRequiredForOneClickSwitch = isRequiredForOneClickSwitch
    }

    public var settingsURLString: String? {
        guard let settingsPaneIdentifier else { return nil }
        return "x-apple.systempreferences:com.apple.preference.security?\(settingsPaneIdentifier)"
    }
}

public enum MacPermissionChecklist {
    public static let recommendedItems: [MacPermissionChecklistItem] = [
        MacPermissionChecklistItem(
            title: "辅助功能 Accessibility",
            detail: "允许 TypelessSwitchboard 控制 Google Chrome、System Events 和 Typeless.app，才能自动点弹窗、退出旧账号并完成桌面端交接。",
            settingsPaneIdentifier: "Privacy_Accessibility",
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "自动化 Automation / Apple Events",
            detail: "允许 TypelessSwitchboard 控制 Google Chrome、System Events、Typeless.app；首次运行 macOS 会弹出授权。",
            settingsPaneIdentifier: "Privacy_Automation",
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "Google Chrome 外部协议",
            detail: "Chrome 出现“要打开 Typeless.app 吗？”时勾选“始终允许 www.typeless.com 在关联的应用中打开此类链接”，后续一键换号会更快。",
            settingsPaneIdentifier: nil,
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "麦克风 Microphone",
            detail: "给 Typeless.app 打开麦克风权限，保证新账号切入后可直接录音/转写。",
            settingsPaneIdentifier: "Privacy_Microphone",
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "输入监听 Input Monitoring",
            detail: "给 Typeless.app 打开输入监听权限，保证全局快捷键、Fn 键和后台唤起可用。",
            settingsPaneIdentifier: "Privacy_ListenEvent",
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "屏幕录制 Screen Recording",
            detail: "给 Typeless.app 打开屏幕录制权限，保证浮窗、上下文识别和引导步骤不被权限卡住。",
            settingsPaneIdentifier: "Privacy_ScreenCapture",
            isRequiredForOneClickSwitch: true
        ),
        MacPermissionChecklistItem(
            title: "屏幕录制（本 App 读屏取额度）",
            detail: "给 **TypelessSwitchboard** 自身打开屏幕录制权限：官方额度接口被 Cloudflare 挡死后，App 靠截图 + OCR 读取 Typeless 窗口上显示的活额度，才能实现「剩余 < 200 精准切换」。未授权则只能退回每 90 分钟盲轮。",
            settingsPaneIdentifier: "Privacy_ScreenCapture",
            isRequiredForOneClickSwitch: false
        ),
        MacPermissionChecklistItem(
            title: "通知 Notifications",
            detail: "给 Typeless.app 打开通知权限，方便接收登录、转写和后台状态提醒。",
            settingsPaneIdentifier: "Privacy_Notifications",
            isRequiredForOneClickSwitch: false
        ),
        MacPermissionChecklistItem(
            title: "钥匙串 Keychain",
            detail: "允许 TypelessSwitchboard 读取 MoeMail API Key 并保存新账号强密码；密钥不会写进项目文件。",
            settingsPaneIdentifier: nil,
            isRequiredForOneClickSwitch: true
        )
    ]

    public static var markdown: String {
        var lines = [
            "# Typeless 一键换号 macOS 权限清单",
            "",
            "需要打开的权限："
        ]
        for item in recommendedItems {
            let required = item.isRequiredForOneClickSwitch ? "必开" : "建议"
            if let settingsURLString = item.settingsURLString {
                lines.append("- 【\(required)】\(item.title)：\(item.detail)（系统设置：\(settingsURLString)）")
            } else {
                lines.append("- 【\(required)】\(item.title)：\(item.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

public struct BrowserRegistrationAutomationInput: Codable, Equatable, Sendable {
    public var registrationURL: String
    public var email: String
    public var username: String
    public var password: String
    public var verificationCode: String?
    public var verificationCodeFilePath: String?
    public var automationResultFilePath: String?
    public var browserProfileDirectoryPath: String?
    public var clearBrowserProfileBeforeRun: Bool
    public var passwordEnvironmentVariable: String?
    public var headless: Bool
    /// v4.1.0：该账号专属的出口代理（如 socks5://127.0.0.1:18206），用于每号独立 IP 隔离。
    public var proxyServer: String?

    public init(
        registrationURL: String,
        email: String,
        username: String,
        password: String,
        verificationCode: String? = nil,
        verificationCodeFilePath: String? = nil,
        automationResultFilePath: String? = nil,
        browserProfileDirectoryPath: String? = nil,
        clearBrowserProfileBeforeRun: Bool = false,
        passwordEnvironmentVariable: String? = nil,
        headless: Bool = false,
        proxyServer: String? = nil
    ) {
        self.registrationURL = registrationURL
        self.email = email
        self.username = username
        self.password = password
        self.verificationCode = verificationCode
        self.verificationCodeFilePath = verificationCodeFilePath
        self.automationResultFilePath = automationResultFilePath
        self.browserProfileDirectoryPath = browserProfileDirectoryPath
        self.clearBrowserProfileBeforeRun = clearBrowserProfileBeforeRun
        self.passwordEnvironmentVariable = passwordEnvironmentVariable
        self.headless = headless
        self.proxyServer = proxyServer
    }
}

public struct BrowserSessionAutomationInput: Codable, Equatable, Sendable {
    public var targetURL: String
    public var browserProfileDirectoryPath: String
    public var headless: Bool
    /// v4.1.0：该账号专属的出口代理。
    public var proxyServer: String?

    public init(targetURL: String, browserProfileDirectoryPath: String, headless: Bool = false, proxyServer: String? = nil) {
        self.targetURL = targetURL
        self.browserProfileDirectoryPath = browserProfileDirectoryPath
        self.headless = headless
        self.proxyServer = proxyServer
    }
}

public enum BrowserAutomationScriptBuilder {
    public static func makeOpenSessionScript(input: BrowserSessionAutomationInput) -> String {
        let targetURL = jsString(input.targetURL)
        let browserProfileDirectoryPath = jsString(input.browserProfileDirectoryPath)
        let headless = input.headless ? "true" : "false"

        return """
        const { chromium } = require('playwright');
        const fs = require('fs');
        const { execFileSync } = require('child_process');

        const targetURL = \(targetURL);
        const browserProfileDirectoryPath = \(browserProfileDirectoryPath);
        const typelessProxyServer = \(jsString(input.proxyServer ?? ""));
        let typelessProtocolOpened = false;

        function typelessPlaywrightLaunchOptions(headless) {
          // v3.0.0：Playwright 自带 Chromium 的下载失败/被清理时，回落到系统安装的 Chrome。
          // 注册只需要一个浏览器引擎；系统 Chrome 的二进制永远在，不需要联网再下 150MB。
          const options = { headless: headless };
          if (typelessProxyServer) options.proxy = { server: typelessProxyServer };
          try {
            const bundled = chromium.executablePath();
            if (!bundled || !fs.existsSync(bundled)) options.channel = 'chrome';
          } catch (error) {
            options.channel = 'chrome';
          }
          return options;
        }

        function openExternalTypelessProtocolURL(url) {
          if (!url || !url.startsWith('typeless://')) return false;
          if (typelessProtocolOpened) return true;
          typelessProtocolOpened = true;
          try {
            execFileSync('/usr/bin/open', [url], { stdio: 'ignore' });
            console.log('Typeless desktop protocol handoff opened');
            return true;
          } catch (error) {
            console.error('Typeless desktop protocol handoff failed: ' + error.message);
            return false;
          }
        }

        (async () => {
          if (!browserProfileDirectoryPath || browserProfileDirectoryPath.length === 0) {
            throw new Error('Missing browser profile directory path');
          }
          fs.mkdirSync(browserProfileDirectoryPath, { recursive: true });
          const context = await chromium.launchPersistentContext(browserProfileDirectoryPath, typelessPlaywrightLaunchOptions(\(headless)));
          const page = context.pages()[0] || await context.newPage();
          page.on('request', request => {
            openExternalTypelessProtocolURL(request.url());
          });
          await page.goto(targetURL, { waitUntil: 'domcontentloaded' });
          async function openTypelessDesktopAppFromHandoff() {
            const candidates = [
              'button:has-text("Open the desktop app")',
              '[role="button"]:has-text("Open the desktop app")',
              'button:has-text("打开桌面应用")',
              '[role="button"]:has-text("打开桌面应用")'
            ];
            for (const selector of candidates) {
              const locator = page.locator(selector).first();
              try {
                if (await locator.isVisible({ timeout: 3000 })) {
                  await locator.click({ timeout: 3000 });
                  return selector;
                }
              } catch (error) {}
            }
            return null;
          }
          await page.waitForLoadState('domcontentloaded', { timeout: 10000 }).catch(() => {});
          await page.waitForTimeout(1000);
          await openTypelessDesktopAppFromHandoff();
          await page.waitForTimeout(3000);
          console.log('Typeless retained browser session opened at ' + targetURL);
          await context.waitForEvent('close');
        })().catch(error => {
          console.error(error);
          process.exit(1);
        });
        """
    }

    public static func makeRegistrationScript(input: BrowserRegistrationAutomationInput) -> String {
        let registrationURL = jsString(input.registrationURL)
        let email = jsString(input.email)
        let username = jsString(input.username)
        let password = jsString(input.passwordEnvironmentVariable == nil ? input.password : "")
        let passwordEnvironmentVariable = input.passwordEnvironmentVariable ?? ""
        let verificationCode = jsString(input.verificationCode ?? "")
        let verificationCodeFilePath = jsString(input.verificationCodeFilePath ?? "")
        let automationResultFilePath = jsString(input.automationResultFilePath ?? "")
        let browserProfileDirectoryPath = jsString(input.browserProfileDirectoryPath ?? "")
        let clearBrowserProfileBeforeRun = input.clearBrowserProfileBeforeRun ? "true" : "false"
        let headless = input.headless ? "true" : "false"
        let usesPersistentBrowserProfile = !(input.browserProfileDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let browserOpenScript = usesPersistentBrowserProfile
            ? """
          if (clearBrowserProfileBeforeRun && browserProfileDirectoryPath.length > 0) {
            fs.rmSync(browserProfileDirectoryPath, { recursive: true, force: true });
          }
          if (browserProfileDirectoryPath.length > 0) {
            fs.mkdirSync(browserProfileDirectoryPath, { recursive: true });
          }
          const context = await chromium.launchPersistentContext(browserProfileDirectoryPath, typelessPlaywrightLaunchOptions(\(headless)));
          const page = await context.newPage();
        """
            : """
          const browser = await chromium.launch(typelessPlaywrightLaunchOptions(\(headless)));
          const page = await browser.newPage();
        """
        let browserCloseScript = usesPersistentBrowserProfile
            ? "await context.close();"
            : "await browser.close();"

        return """
        const { chromium } = require('playwright');
        const fs = require('fs');

        const registrationURL = \(registrationURL);
        const email = \(email);
        const username = \(username);
        const password = \(passwordEnvironmentVariable.isEmpty ? password : "process.env.\(passwordEnvironmentVariable) || ''");
        const verificationCode = \(verificationCode);
        const verificationCodeFilePath = \(verificationCodeFilePath);
        const automationResultFilePath = \(automationResultFilePath);
        const browserProfileDirectoryPath = \(browserProfileDirectoryPath);
        const clearBrowserProfileBeforeRun = \(clearBrowserProfileBeforeRun);
        const typelessProxyServer = \(jsString(input.proxyServer ?? ""));
        let detectedPreviousAccountEmail = '';

        function typelessPlaywrightLaunchOptions(headless) {
          // v3.0.0：Playwright 自带 Chromium 的下载失败/被清理时，回落到系统安装的 Chrome。
          // 注册只需要一个浏览器引擎；系统 Chrome 的二进制永远在，不需要联网再下 150MB。
          const options = { headless: headless };
          // v4.1.0：每号独立出口 —— 该账号专属的本地代理端口（固定节点），注册流量不共享 IP。
          if (typelessProxyServer) options.proxy = { server: typelessProxyServer };
          try {
            const bundled = chromium.executablePath();
            if (!bundled || !fs.existsSync(bundled)) options.channel = 'chrome';
          } catch (error) {
            options.channel = 'chrome';
          }
          return options;
        }

        async function fillFirst(page, selectors, value) {
          for (const selector of selectors) {
            const locator = page.locator(selector);
            const count = await locator.count();
            for (let index = 0; index < count; index++) {
              const candidate = locator.nth(index);
              try {
                if (!(await candidate.isVisible({ timeout: 300 }))) continue;
                if (!(await candidate.isEditable({ timeout: 300 }))) continue;
                await candidate.fill(value, { timeout: 1500 });
                return selector;
              } catch (error) {}
            }
          }
          return null;
        }

        async function fillAll(page, selectors, value) {
          let filled = 0;
          for (const selector of selectors) {
            const locator = page.locator(selector);
            const count = await locator.count();
            for (let index = 0; index < count; index++) {
              try {
                await locator.nth(index).fill(value, { timeout: 1500 });
                filled += 1;
              } catch (error) {}
            }
          }
          return filled;
        }

        async function fillFirstByLabel(page, labels, value) {
          for (const label of labels) {
            const locator = page.getByLabel(label, { exact: false }).first();
            if (await locator.count()) {
              try {
                await locator.fill(value, { timeout: 1500 });
                return label;
              } catch (error) {}
            }
          }
          return null;
        }

        async function fillField(page, selectors, labels, value) {
          return (await fillFirst(page, selectors, value)) ||
            (await fillFirstByLabel(page, labels, value));
        }

        async function fillPasswordField(page, selectors, labels, value) {
          const filled = await fillAll(page, selectors, value);
          if (filled > 0) return filled;
          return await fillFirstByLabel(page, labels, value) ? 1 : 0;
        }

        async function fillVerificationCode(page, code) {
          const splitInputs = page.locator([
            'input[autocomplete="one-time-code"]',
            'input[inputmode="numeric"]',
            'input[maxlength="1"]',
            'input[name*="otp" i]',
            'input[name*="code" i]',
            'input[id*="otp" i]',
            'input[id*="code" i]',
            'input[data-testid*="otp" i]',
            'input[data-testid*="code" i]',
            'input[data-testid*="verification" i]',
            'input[data-cy*="otp" i]',
            'input[data-cy*="code" i]',
            'input[data-cy*="verification" i]',
            'input[aria-label*="digit" i]',
            'input[aria-label*="code" i]',
            'input[aria-label*="verification" i]',
            'input[aria-label*="验证码" i]'
          ].join(', '));
          const splitCount = await splitInputs.count();
          if (splitCount >= code.length) {
            let filledDigits = 0;
            for (let index = 0; index < code.length; index++) {
              try {
                await splitInputs.nth(index).fill(code[index], { timeout: 1500 });
                filledDigits += 1;
              } catch (error) {}
            }
            if (filledDigits === code.length) return 'split-code-inputs';
          }

          return await fillField(page, [
            'input[name="code"]',
            'input[name="otp"]',
            'input[name*="code" i]',
            'input[name*="verification" i]',
            'input[name*="otp" i]',
            'input[id*="code" i]',
            'input[id*="verification" i]',
            'input[id*="otp" i]',
            'input[data-testid*="code" i]',
            'input[data-testid*="verification" i]',
            'input[data-testid*="otp" i]',
            'input[data-testid*="pin" i]',
            'input[data-cy*="code" i]',
            'input[data-cy*="verification" i]',
            'input[data-cy*="otp" i]',
            'input[data-cy*="pin" i]',
            'input[autocomplete="one-time-code"]',
            'input[inputmode="numeric"]',
            'input[type="tel"]',
            'input[aria-label*="code" i]',
            'input[aria-label*="pin" i]',
            'input[aria-label*="security" i]',
            'input[aria-label*="verification" i]',
            'input[placeholder*="code" i]',
            'input[placeholder*="pin" i]',
            'input[placeholder*="security" i]',
            'input[placeholder*="verification" i]',
            'input[placeholder*="验证码" i]'
          ], [
            'Verification code',
            'Security code',
            'One-time code',
            'Code',
            'PIN',
            '验证码',
            '校验码',
            '动态码'
          ], code);
        }

        async function clickFirst(page, selectors) {
          for (const selector of selectors) {
            const locator = page.locator(selector);
            const count = await locator.count();
            for (let index = 0; index < count; index++) {
              const candidate = locator.nth(index);
              try {
                if (!(await candidate.isVisible({ timeout: 300 }))) continue;
                await candidate.click({ timeout: 1500 });
                return selector;
              } catch (error) {}
            }
          }
          return null;
        }

        async function dismissBlockingBanners(page) {
          return await clickFirst(page, [
            'button:has-text("Accept all")',
            'button:has-text("Accept")',
            'button:has-text("Agree")',
            'button:has-text("Allow all")',
            'button:has-text("Allow")',
            'button:has-text("Got it")',
            'button:has-text("OK")',
            'button:has-text("Close")',
            '[role="button"]:has-text("Accept all")',
            '[role="button"]:has-text("Accept")',
            '[role="button"]:has-text("Agree")',
            '[role="button"]:has-text("Allow all")',
            '[role="button"]:has-text("Allow")',
            '[role="button"]:has-text("Got it")',
            '[role="button"]:has-text("OK")',
            '[role="button"]:has-text("Close")',
            'button:has-text("接受全部")',
            'button:has-text("接受")',
            'button:has-text("同意")',
            'button:has-text("允许")',
            'button:has-text("知道了")',
            'button:has-text("关闭")',
            '[role="button"]:has-text("接受全部")',
            '[role="button"]:has-text("接受")',
            '[role="button"]:has-text("同意")',
            '[role="button"]:has-text("允许")',
            '[role="button"]:has-text("知道了")',
            '[role="button"]:has-text("关闭")'
          ]);
        }

        async function logoutIfSignedIn(page) {
          const logoutSelectors = [
            'button:has-text("登出")',
            'button:has-text("退出")',
            'button:has-text("注销")',
            'button:has-text("Log out")',
            'button:has-text("Logout")',
            'button:has-text("Sign out")',
            'a:has-text("登出")',
            'a:has-text("退出")',
            'a:has-text("注销")',
            'a:has-text("Log out")',
            'a:has-text("Logout")',
            'a:has-text("Sign out")',
            '[role="button"]:has-text("登出")',
            '[role="button"]:has-text("退出")',
            '[role="button"]:has-text("注销")',
            '[role="button"]:has-text("Log out")',
            '[role="button"]:has-text("Logout")',
            '[role="button"]:has-text("Sign out")',
            '[role="menuitem"]:has-text("登出")',
            '[role="menuitem"]:has-text("退出")',
            '[role="menuitem"]:has-text("注销")',
            '[role="menuitem"]:has-text("Log out")',
            '[role="menuitem"]:has-text("Logout")',
            '[role="menuitem"]:has-text("Sign out")'
          ];
          let clicked = await clickFirst(page, logoutSelectors);
          if (clicked) {
            await page.waitForLoadState('domcontentloaded', { timeout: 8000 }).catch(() => {});
            await page.waitForTimeout(800);
            return clicked;
          }

          const menuSelectors = [
            'button[aria-haspopup="menu"]',
            '[role="button"][aria-haspopup="menu"]',
            'button[aria-label*="account" i]',
            'button[aria-label*="user" i]',
            'button[aria-label*="profile" i]',
            '[role="button"][aria-label*="account" i]',
            '[role="button"][aria-label*="user" i]',
            '[role="button"][aria-label*="profile" i]',
            'button:has-text("账户")',
            'button:has-text("账号")'
          ];
          const openedMenu = await clickFirst(page, menuSelectors);
          if (!openedMenu) return null;
          await page.waitForTimeout(500);
          clicked = await clickFirst(page, logoutSelectors);
          if (clicked) {
            await page.waitForLoadState('domcontentloaded', { timeout: 8000 }).catch(() => {});
            await page.waitForTimeout(800);
          }
          return clicked;
        }

        async function detectVisibleEmail(page) {
          try {
            const text = await page.locator('body').innerText({ timeout: 1000 });
            const match = text.match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}/i);
            return match ? match[0] : '';
          } catch (error) {
            return '';
          }
        }

        async function hasRegistrationInputs(page) {
          const emailCount = await page.locator('input[name="email"], input[type="email"], input[autocomplete="email"], input[placeholder*="email" i], input[placeholder*="邮箱" i], input[data-testid*="email" i], input[data-testid*="mail" i], input[data-cy*="email" i], input[data-cy*="mail" i]').count();
          const passwordCount = await page.locator('input[name="password"], input[type="password"], input[autocomplete="new-password"], input[placeholder*="password" i], input[placeholder*="密码" i], input[data-testid*="password" i], input[data-testid*="passwd" i], input[data-cy*="password" i], input[data-cy*="passwd" i]').count();
          return emailCount > 0 && passwordCount > 0;
        }

        async function ensureRegistrationForm(page) {
          if (await hasRegistrationInputs(page)) return 'already-on-form';

          const entrySelectors = [
            'a:has-text("Sign up")',
            'a:has-text("Signup")',
            'a:has-text("Register")',
            'a:has-text("Create account")',
            'a:has-text("Get started")',
            'a:has-text("Start free")',
            'a:has-text("Try for free")',
            'a:has-text("注册")',
            'a:has-text("创建账号")',
            'a:has-text("开始使用")',
            'button[data-testid="typeless--auth--email-sign-in"]',
            '[role="button"][data-testid="typeless--auth--email-sign-in"]',
            'button:has-text("Sign up")',
            'button:has-text("Register")',
            'button:has-text("Create account")',
            'button:has-text("Continue with email")',
            'button:has-text("Get started")',
            'button:has-text("Start free")',
            'button:has-text("Try for free")',
            'button:has-text("注册")',
            'button:has-text("创建账号")',
            'button:has-text("开始使用")',
            '[role="button"]:has-text("Continue with email")',
            '[role="button"]:has-text("Sign up")',
            '[role="button"]:has-text("Register")',
            '[role="button"]:has-text("Create account")',
            '[role="button"]:has-text("Get started")',
            '[role="button"]:has-text("Start free")',
            '[role="button"]:has-text("Try for free")',
            '[role="button"]:has-text("注册")',
            '[role="button"]:has-text("创建账号")',
            '[role="button"]:has-text("开始使用")'
          ];

          for (const selector of entrySelectors) {
            const clicked = await clickFirst(page, [selector]);
            if (clicked) {
              await page.waitForLoadState('domcontentloaded', { timeout: 8000 }).catch(() => {});
              await page.waitForTimeout(1000);
              if (await hasRegistrationInputs(page)) return clicked;
            }
          }

          return 'registration-form-not-found';
        }

        async function requestVerificationCode(page) {
          const sendCodeSelectors = [
            'button:has-text("Send code")',
            'button:has-text("Get code")',
            'button:has-text("Email code")',
            'button:has-text("Verify email")',
            'button:has-text("Continue with email")',
            'button[data-testid*="send" i]',
            'button[data-testid*="code" i]',
            'button[data-testid*="verify" i]',
            'button[data-cy*="send" i]',
            'button[data-cy*="code" i]',
            'button[data-cy*="verify" i]',
            'a:has-text("Send code")',
            'a:has-text("Get code")',
            'a:has-text("Email code")',
            'a:has-text("Verify email")',
            'a:has-text("Continue with email")',
            'a[data-testid*="send" i]',
            'a[data-testid*="code" i]',
            'a[data-testid*="verify" i]',
            'a[data-cy*="send" i]',
            'a[data-cy*="code" i]',
            'a[data-cy*="verify" i]',
            'button:has-text("发送验证码")',
            'button:has-text("获取验证码")',
            'button:has-text("发送邮件")',
            'button:has-text("验证邮箱")',
            'a:has-text("发送验证码")',
            'a:has-text("获取验证码")',
            'a:has-text("发送邮件")',
            'a:has-text("验证邮箱")',
            'input[type="button"][value*="Send code" i]',
            'input[type="button"][value*="Get code" i]',
            'input[type="button"][value*="Email code" i]',
            'input[type="button"][value*="Verify email" i]',
            'input[type="submit"][value*="Send code" i]',
            'input[type="submit"][value*="Get code" i]',
            'input[type="submit"][value*="Email code" i]',
            'input[type="submit"][value*="Verify email" i]',
            'input[type="button"][value*="发送验证码" i]',
            'input[type="button"][value*="获取验证码" i]',
            'input[type="submit"][value*="发送验证码" i]',
            'input[type="submit"][value*="获取验证码" i]',
            '[role="button"]:has-text("Send code")',
            '[role="button"]:has-text("Get code")',
            '[role="button"]:has-text("Email code")',
            '[role="button"]:has-text("Verify email")',
            '[role="button"]:has-text("Continue with email")',
            '[role="button"][data-testid*="send" i]',
            '[role="button"][data-testid*="code" i]',
            '[role="button"][data-testid*="verify" i]',
            '[role="button"][data-cy*="send" i]',
            '[role="button"][data-cy*="code" i]',
            '[role="button"][data-cy*="verify" i]',
            '[role="button"]:has-text("发送验证码")',
            '[role="button"]:has-text("获取验证码")',
            '[role="button"]:has-text("发送邮件")',
            '[role="button"]:has-text("验证邮箱")'
          ];
          const sent = await clickFirst(page, sendCodeSelectors);
          if (sent) return sent;
          await advanceRegistrationStep(page);
          return await clickFirst(page, sendCodeSelectors);
        }

        async function advanceRegistrationStep(page) {
          const clicked = await clickFirst(page, [
            'button:has-text("Continue")',
            'button:has-text("Continue with email")',
            'button:has-text("Next")',
            'button:has-text("Verify email")',
            'button[data-testid*="continue" i]',
            'button[data-testid*="next" i]',
            'button[data-testid*="verify" i]',
            'button[data-cy*="continue" i]',
            'button[data-cy*="next" i]',
            'button[data-cy*="verify" i]',
            'button:has-text("继续")',
            'button:has-text("下一步")',
            'button:has-text("验证邮箱")',
            'input[type="button"][value*="Continue" i]',
            'input[type="button"][value*="Next" i]',
            'input[type="button"][value*="Verify email" i]',
            'input[type="submit"][value*="Continue" i]',
            'input[type="submit"][value*="Next" i]',
            'input[type="submit"][value*="Verify email" i]',
            'input[type="button"][value*="继续" i]',
            'input[type="button"][value*="下一步" i]',
            'input[type="submit"][value*="继续" i]',
            'input[type="submit"][value*="下一步" i]',
            '[role="button"]:has-text("Continue")',
            '[role="button"]:has-text("Continue with email")',
            '[role="button"]:has-text("Next")',
            '[role="button"]:has-text("Verify email")',
            '[role="button"][data-testid*="continue" i]',
            '[role="button"][data-testid*="next" i]',
            '[role="button"][data-testid*="verify" i]',
            '[role="button"][data-cy*="continue" i]',
            '[role="button"][data-cy*="next" i]',
            '[role="button"][data-cy*="verify" i]',
            '[role="button"]:has-text("继续")',
            '[role="button"]:has-text("下一步")',
            '[role="button"]:has-text("验证邮箱")'
          ]);
          if (clicked) {
            await page.waitForLoadState('domcontentloaded', { timeout: 5000 }).catch(() => {});
            await page.waitForTimeout(500);
          }
          return clicked;
        }

        async function acceptRequiredAgreements(page) {
          const selectors = [
            'input[type="checkbox"][required]',
            'input[type="checkbox"][name*="terms" i]',
            'input[type="checkbox"][id*="terms" i]',
            'input[type="checkbox"][name*="privacy" i]',
            'input[type="checkbox"][id*="privacy" i]',
            'label:has-text("I agree") input[type="checkbox"]',
            'label:has-text("Terms") input[type="checkbox"]',
            'label:has-text("Privacy") input[type="checkbox"]',
            'label:has-text("同意") input[type="checkbox"]',
            'label:has-text("条款") input[type="checkbox"]',
            'label:has-text("隐私") input[type="checkbox"]'
          ];
          let checked = 0;
          for (const selector of selectors) {
            const locator = page.locator(selector);
            const count = await locator.count();
            for (let index = 0; index < count; index++) {
              const checkbox = locator.nth(index);
              try {
                if (!(await checkbox.isChecked({ timeout: 500 }))) {
                  await checkbox.check({ timeout: 1500 });
                }
                checked += 1;
              } catch (error) {}
            }
          }
          const roleSelectors = [
            '[role="checkbox"][aria-checked="false"]:has-text("I agree")',
            '[role="checkbox"][aria-checked="false"]:has-text("Terms")',
            '[role="checkbox"][aria-checked="false"]:has-text("Privacy")',
            '[role="checkbox"][aria-checked="false"]:has-text("同意")',
            '[role="checkbox"][aria-checked="false"]:has-text("条款")',
            '[role="checkbox"][aria-checked="false"]:has-text("隐私")'
          ];
          for (const selector of roleSelectors) {
            const locator = page.locator(selector);
            const count = await locator.count();
            for (let index = 0; index < count; index++) {
              try {
                await locator.nth(index).click({ timeout: 1500 });
                checked += 1;
              } catch (error) {}
            }
          }
          return checked;
        }

        async function submitRegistration(page) {
          const clicked = await clickFirst(page, [
            'button[type="submit"]',
            'button:has-text("Create account")',
            'button:has-text("Sign up")',
            'button:has-text("Register")',
            'button:has-text("Submit")',
            'button:has-text("Verify")',
            'button:has-text("Continue")',
            'button[data-testid*="create" i]',
            'button[data-testid*="register" i]',
            'button[data-testid*="submit" i]',
            'button[data-testid*="verify" i]',
            'button[data-cy*="create" i]',
            'button[data-cy*="register" i]',
            'button[data-cy*="submit" i]',
            'button[data-cy*="verify" i]',
            'a:has-text("Create account")',
            'a:has-text("Sign up")',
            'a:has-text("Register")',
            'a:has-text("Submit")',
            'a:has-text("Verify")',
            'a:has-text("Continue")',
            'a[data-testid*="create" i]',
            'a[data-testid*="register" i]',
            'a[data-testid*="submit" i]',
            'a[data-testid*="verify" i]',
            'a[data-cy*="create" i]',
            'a[data-cy*="register" i]',
            'a[data-cy*="submit" i]',
            'a[data-cy*="verify" i]',
            'button:has-text("创建账号")',
            'button:has-text("注册")',
            'button:has-text("提交")',
            'button:has-text("验证")',
            'button:has-text("完成")',
            'a:has-text("创建账号")',
            'a:has-text("注册")',
            'a:has-text("提交")',
            'a:has-text("验证")',
            'a:has-text("完成")',
            'input[type="submit"]',
            'input[type="button"][value*="Create account" i]',
            'input[type="button"][value*="Sign up" i]',
            'input[type="button"][value*="Register" i]',
            'input[type="button"][value*="Submit" i]',
            'input[type="button"][value*="Verify" i]',
            'input[type="submit"][value*="Create account" i]',
            'input[type="submit"][value*="Sign up" i]',
            'input[type="submit"][value*="Register" i]',
            'input[type="submit"][value*="Submit" i]',
            'input[type="submit"][value*="Verify" i]',
            'input[type="button"][value*="创建账号" i]',
            'input[type="button"][value*="注册" i]',
            'input[type="button"][value*="提交" i]',
            'input[type="button"][value*="验证" i]',
            'input[type="submit"][value*="创建账号" i]',
            'input[type="submit"][value*="注册" i]',
            'input[type="submit"][value*="提交" i]',
            'input[type="submit"][value*="验证" i]',
            '[role="button"]:has-text("Create account")',
            '[role="button"]:has-text("Sign up")',
            '[role="button"]:has-text("Register")',
            '[role="button"]:has-text("Submit")',
            '[role="button"]:has-text("Verify")',
            '[role="button"]:has-text("Continue")',
            '[role="button"][data-testid*="create" i]',
            '[role="button"][data-testid*="register" i]',
            '[role="button"][data-testid*="submit" i]',
            '[role="button"][data-testid*="verify" i]',
            '[role="button"][data-cy*="create" i]',
            '[role="button"][data-cy*="register" i]',
            '[role="button"][data-cy*="submit" i]',
            '[role="button"][data-cy*="verify" i]',
            '[role="button"]:has-text("创建账号")',
            '[role="button"]:has-text("注册")',
            '[role="button"]:has-text("提交")',
            '[role="button"]:has-text("验证")',
            '[role="button"]:has-text("完成")'
          ]);
          if (clicked) return clicked;
          try {
            await page.keyboard.press('Enter');
            return 'keyboard-enter';
          } catch (error) {}
          return null;
        }

        async function writeAutomationResult(page, status, detail) {
          if (!automationResultFilePath || automationResultFilePath.length === 0) return;
          const payload = {
            status,
            detail,
            url: page.url(),
            title: await page.title().catch(() => ''),
            detectedPreviousAccountEmail,
            timestamp: new Date().toISOString()
          };
          // v2.8.0：失败时留证据。
          //
          // 以前「注册卡住了」只留一行 status/detail，排查全靠用户口述截图。
          // 现在把**整页截图 + DOM 快照 + 可见输入框清单 + 可见文本**一起落盘：
          // 页面改版、多语言、验证码框换结构，都能事后一眼看出卡在哪一步。
          if (status !== 'completed') {
            try {
              const path = require('path');
              const stamp = new Date().toISOString().replace(/[:.]/g, '-');
              const baseDir = path.dirname(automationResultFilePath);
              const screenshotPath = path.join(baseDir, 'failure-' + stamp + '.png');
              await page.screenshot({ path: screenshotPath, fullPage: true });
              payload.screenshotPath = screenshotPath;

              const domSnapshotPath = path.join(baseDir, 'failure-' + stamp + '.html');
              fs.writeFileSync(domSnapshotPath, await page.content());
              payload.domSnapshotPath = domSnapshotPath;

              payload.visibleText = await page.evaluate(() => {
                const text = document.body ? document.body.innerText : '';
                return String(text || '').replace(/\\s+/g, ' ').slice(0, 800);
              }).catch(() => '');
              payload.visibleInputs = await page.evaluate(() => Array.from(document.querySelectorAll('input')).map((input) => ({
                type: input.type || '',
                name: input.name || '',
                id: input.id || '',
                placeholder: input.placeholder || '',
                visible: !!(input.offsetWidth || input.offsetHeight)
              })).slice(0, 40)).catch(() => []);
            } catch (evidenceError) {
              payload.evidenceError = String((evidenceError && evidenceError.message) || evidenceError).slice(0, 200);
            }
          }
          fs.writeFileSync(automationResultFilePath, JSON.stringify(payload, null, 2));
        }

        async function waitForPostSubmitOutcome(page, timeoutMs = 45000) {
          await page.waitForLoadState('networkidle', { timeout: 10000 }).catch(() => {});
          await page.waitForFunction(() => {
            const urlHaystack = window.location.href.toLowerCase();
            const textHaystack = [
              document.title,
              document.body ? document.body.innerText : ''
            ].join(' ').toLowerCase();
            const fullHaystack = [urlHaystack, textHaystack].join(' ');
            const positiveURLMarkers = ['dashboard', 'workspace', 'app.typeless', 'login/app/success'];
            const positiveTextMarkers = [
              'dashboard', 'workspace', 'welcome', 'home',
              'success', 'completed', 'complete', 'logged in', 'signed in',
              'all set', 'account created', 'account is ready', 'ready to go',
              'log in as', 'open the desktop app',
              '控制台', '工作台', '首页', '成功', '已登录'
            ];
            const blockingNegativeMarkers = [
              'verification failed', 'error', 'failed', 'failure', 'invalid',
              'captcha', 'turnstile', '验证失败', '错误', '失败'
            ];
            const pendingMarkers = [
              'creating workspace', 'creating account', 'loading', 'please wait',
              'processing', 'provisioning', '创建中', '处理中', '请稍候'
            ];
            if (pendingMarkers.some(marker => textHaystack.includes(marker))) {
              return false;
            }
            return positiveURLMarkers.some(marker => urlHaystack.includes(marker)) ||
              positiveTextMarkers.some(marker => textHaystack.includes(marker)) ||
              blockingNegativeMarkers.some(marker => fullHaystack.includes(marker));
          }, null, { timeout: timeoutMs }).catch(() => {});
        }

        async function refreshTypelessLoginHandoff(page) {
          const current = page.url().toLowerCase();
          if (!current.includes('typeless.com/login') || current.includes('login/app/success')) return;
          await page.waitForTimeout(3000);
          await page.reload({ waitUntil: 'domcontentloaded', timeout: 15000 }).catch(() => {});
          await waitForPostSubmitOutcome(page, 15000);
        }

        async function waitForVerificationCodeFile(path, timeoutMs = \(RegistrationAutomationTiming.verificationBridgeWaitSeconds * 1000)) {
          if (!path || path.length === 0) return '';
          const start = Date.now();
          while (Date.now() - start < timeoutMs) {
            if (fs.existsSync(path)) {
              const modifiedAt = fs.statSync(path).mtimeMs;
              const value = fs.readFileSync(path, 'utf8').trim();
              if (/^\\d{4,8}$/.test(value)) return value;
              if (value === 'NO_CODE' && modifiedAt >= start) return '';
            }
            await new Promise(resolve => setTimeout(resolve, 1000));
          }
          return '';
        }

        (async () => {
        \(browserOpenScript)
          try {
          await page.goto(registrationURL, { waitUntil: 'domcontentloaded' });
          await dismissBlockingBanners(page);
          detectedPreviousAccountEmail = await detectVisibleEmail(page);
          await logoutIfSignedIn(page);
          await page.goto(registrationURL, { waitUntil: 'domcontentloaded' }).catch(() => {});
          await dismissBlockingBanners(page);
          await ensureRegistrationForm(page);
          await dismissBlockingBanners(page);

          await fillField(page, [
            'input[name="email"]',
            'input[name*="email" i]',
            'input[name*="mail" i]',
            'input[id*="email" i]',
            'input[id*="mail" i]',
            'input[data-testid*="email" i]',
            'input[data-testid*="mail" i]',
            'input[data-cy*="email" i]',
            'input[data-cy*="mail" i]',
            'input[type="email"]',
            'input[autocomplete="email"]',
            'input[aria-label*="email" i]',
            'input[aria-label*="mail" i]',
            'input[placeholder*="email" i]',
            'input[placeholder*="邮箱" i]'
          ], ['Email address', 'Email', 'Mail', '邮箱', '电子邮箱'], email);

          await advanceRegistrationStep(page);

          await fillField(page, [
            'input[name="username"]',
            'input[name="name"]',
            'input[name*="username" i]',
            'input[name*="user" i]',
            'input[id*="username" i]',
            'input[id*="user" i]',
            'input[id*="display-name" i]',
            'input[data-testid*="username" i]',
            'input[data-testid*="user" i]',
            'input[data-testid*="display-name" i]',
            'input[data-testid*="name" i]',
            'input[data-cy*="username" i]',
            'input[data-cy*="user" i]',
            'input[data-cy*="display-name" i]',
            'input[data-cy*="name" i]',
            'input[autocomplete="username"]',
            'input[aria-label*="username" i]',
            'input[aria-label*="user" i]',
            'input[aria-label*="display name" i]',
            'input[placeholder*="username" i]',
            'input[placeholder*="用户名" i]',
            'input[placeholder*="昵称" i]'
          ], ['Username', 'User name', 'Display name', 'Name', '用户名', '昵称'], username);

          await fillPasswordField(page, [
            'input[name="password"]',
            'input[name*="password" i]',
            'input[name*="confirm" i]',
            'input[name*="repeat" i]',
            'input[id*="password" i]',
            'input[id*="confirm" i]',
            'input[id*="repeat" i]',
            'input[data-testid*="password" i]',
            'input[data-testid*="passwd" i]',
            'input[data-testid*="confirm" i]',
            'input[data-testid*="repeat" i]',
            'input[data-cy*="password" i]',
            'input[data-cy*="passwd" i]',
            'input[data-cy*="confirm" i]',
            'input[data-cy*="repeat" i]',
            'input[type="password"]',
            'input[autocomplete="new-password"]',
            'input[aria-label*="password" i]',
            'input[aria-label*="confirm" i]',
            'input[aria-label*="repeat" i]',
            'input[placeholder*="confirm" i]',
            'input[placeholder*="repeat" i]',
            'input[placeholder*="password" i]',
            'input[placeholder*="密码" i]'
            ], ['New password', 'Password', 'Confirm password', 'Repeat password', '密码', '确认密码'], password);

          let resolvedVerificationCode = verificationCode;
          if (resolvedVerificationCode.length === 0 && verificationCodeFilePath.length > 0) {
            await dismissBlockingBanners(page);
            await requestVerificationCode(page);
            resolvedVerificationCode = await waitForVerificationCodeFile(verificationCodeFilePath);
          }

          if (resolvedVerificationCode.length > 0) {
            await fillVerificationCode(page, resolvedVerificationCode);
          }

          await acceptRequiredAgreements(page);
          await dismissBlockingBanners(page);

          await submitRegistration(page);

          await waitForPostSubmitOutcome(page);
          await refreshTypelessLoginHandoff(page);
          await writeAutomationResult(page, 'submitted', 'registration form submitted or attempted');
          console.log('Typeless registration automation attempted for ' + email);
          } finally {
            \(browserCloseScript)
          }
        })().catch(error => {
          console.error(error);
          process.exit(1);
        });
        """
    }

    private static func jsString(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value])
        let encoded = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(encoded.dropFirst().dropLast()).replacingOccurrences(of: "\\/", with: "/")
    }
}

public struct RegistrationAutomationResult: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var previousAccountID: UUID?
    public var previousAccountEmail: String?
    public var accountID: UUID?
    public var accountEmail: String
    public var username: String
    public var status: RegistrationAutomationStatus
    public var verificationCode: String?
    public var scriptPath: String?
    public var verificationCodeFilePath: String?
    public var browserResultFilePath: String?
    public var browserProfileDirectoryPath: String?
    public var passwordStoredInKeychain: Bool
    public var log: [String]
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        previousAccountID: UUID? = nil,
        previousAccountEmail: String? = nil,
        accountID: UUID? = nil,
        accountEmail: String,
        username: String,
        status: RegistrationAutomationStatus,
        verificationCode: String?,
        scriptPath: String?,
        verificationCodeFilePath: String? = nil,
        browserResultFilePath: String? = nil,
        browserProfileDirectoryPath: String? = nil,
        passwordStoredInKeychain: Bool,
        log: [String],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.previousAccountID = previousAccountID
        self.previousAccountEmail = previousAccountEmail
        self.accountID = accountID
        self.accountEmail = accountEmail
        self.username = username
        self.status = status
        self.verificationCode = verificationCode
        self.scriptPath = scriptPath
        self.verificationCodeFilePath = verificationCodeFilePath
        self.browserResultFilePath = browserResultFilePath
        self.browserProfileDirectoryPath = browserProfileDirectoryPath
        self.passwordStoredInKeychain = passwordStoredInKeychain
        self.log = log
        self.createdAt = createdAt
    }

    public var markdown: String {
        var lines = [
            "# Typeless 自动注册结果",
            "",
            "状态：\(status.title)",
            "旧账号 ID：\(previousAccountID?.uuidString ?? "未记录")",
            "旧账号邮箱：\(previousAccountEmail ?? "未记录")",
            "账号 ID：\(accountID?.uuidString ?? "未记录")",
            "邮箱：\(accountEmail)",
            "用户名：\(username)",
            "验证码：\(verificationCode ?? "未提取")",
            "密码：\(passwordStoredInKeychain ? "密码已保存到 Keychain" : "未保存")",
            "脚本：\(scriptPath ?? "未生成")",
            "验证码桥接：\(verificationCodeFilePath ?? "未生成")",
            "浏览器结果：\(browserResultFilePath ?? "未生成")",
            "浏览器登录态目录：\(browserProfileDirectoryPath ?? "未生成")",
            "时间：\(createdAt)",
            "",
            "## 日志"
        ]
        lines += log.map { "- \($0)" }
        return lines.joined(separator: "\n")
    }

    public var canRetry: Bool {
        accountID != nil &&
        !(scriptPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) &&
        passwordStoredInKeychain
    }

    public var canOpenBrowserSession: Bool {
        !(browserProfileDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

public struct BrowserAutomationResultPayload: Codable, Equatable, Sendable {
    public var status: String
    public var detail: String
    public var url: String
    public var title: String
    public var detectedPreviousAccountEmail: String?
    public var timestamp: String
    /// v2.8.0：失败时落盘的整页截图 / DOM 快照（脚本写入，老结果里没有 → nil）。
    public var screenshotPath: String?
    public var domSnapshotPath: String?
    public var evidenceError: String?

    public init(status: String, detail: String, url: String, title: String, detectedPreviousAccountEmail: String? = nil, timestamp: String, screenshotPath: String? = nil, domSnapshotPath: String? = nil, evidenceError: String? = nil) {
        self.status = status
        self.detail = detail
        self.url = url
        self.title = title
        self.detectedPreviousAccountEmail = detectedPreviousAccountEmail
        self.timestamp = timestamp
        self.screenshotPath = screenshotPath
        self.domSnapshotPath = domSnapshotPath
        self.evidenceError = evidenceError
    }

    public var summary: String {
        "\(status)；\(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "无标题" : title)；\(url)"
    }

    public var isLikelyRegistrationComplete: Bool {
        let haystack = [status, detail, url, title]
            .joined(separator: " ")
            .lowercased()

        let blockingNegativeMarkers = [
            "error", "failed", "failure", "invalid", "captcha", "turnstile",
            "verification failed", "验证失败", "错误", "失败"
        ]
        if blockingNegativeMarkers.contains(where: { haystack.contains($0) }) {
            return false
        }

        let positiveMarkers = [
            "dashboard", "workspace", "app.typeless", "welcome", "home",
            "success", "completed", "complete", "logged in", "signed in",
            "all set", "account created", "account is ready", "ready to go",
            "login/app/success", "log in as", "open the desktop app",
            "控制台", "工作台", "首页", "成功", "已登录"
        ]
        if positiveMarkers.contains(where: { haystack.contains($0) }) {
            return true
        }

        let pendingRegistrationMarkers = [
            "register", "signup", "sign-up", "create account", "verify", "verification",
            "注册", "创建账号", "验证码"
        ]
        if pendingRegistrationMarkers.contains(where: { haystack.contains($0) }) {
            return false
        }

        return false
    }
}

public enum RegistrationAutomationCompletionPolicy {
    public static func isComplete(
        verificationCode: String?,
        browserResult: BrowserAutomationResultPayload?
    ) -> Bool {
        browserResult?.isLikelyRegistrationComplete == true
    }
}

// MARK: - Smart switch / auto-rotate policy

/// 智能换号走哪条路径：池内静默注入，或全自动注册新号。
public enum SmartSwitchPath: String, Codable, Equatable, Sendable {
    case none
    case silentPoolSwitch
    case fullAutomaticReplacement
}

public struct SmartSwitchCandidate: Equatable, Sendable {
    public var id: UUID
    public var email: String
    public var remainingCharacters: Int
    public var hasSilentSessionPayload: Bool
    /// v3.0.0：仍在 Pro 试用期内的到期时间；非试用（或已过期）为 nil。
    public var trialEndsAt: Date?

    public init(
        id: UUID,
        email: String,
        remainingCharacters: Int,
        hasSilentSessionPayload: Bool,
        trialEndsAt: Date? = nil
    ) {
        self.id = id
        self.email = email
        self.remainingCharacters = remainingCharacters
        self.hasSilentSessionPayload = hasSilentSessionPayload
        self.trialEndsAt = trialEndsAt
    }

    public func isTrialActive(now: Date) -> Bool {
        guard let trialEndsAt else { return false }
        return trialEndsAt > now
    }
}

public struct SmartSwitchDecision: Equatable, Sendable {
    public var path: SmartSwitchPath
    public var targetAccountID: UUID?
    public var targetEmail: String?
    public var reason: String

    public init(path: SmartSwitchPath, targetAccountID: UUID?, targetEmail: String?, reason: String) {
        self.path = path
        self.targetAccountID = targetAccountID
        self.targetEmail = targetEmail
        self.reason = reason
    }
}

/// 「预检命令」（`node --check` 之类）执行结果的判定语义。
///
/// 必须把「命令跑完并失败」和「我们没能完成检查」分开，因为处置完全相反：
///   * `failed`     —— 脚本确实有语法错误，跑不起来，**必须中止**；
///   * `unverified` —— 超时 / 无法执行，只是「没验证过」，**不该拦**。
///
/// v2.6.0 实测教训：`node --check` 明明 0.03 秒就能跑完，却因为进程等待机制
/// 占用线程池、在系统高负载下排不上队而报「命令超时」，
/// 把一次完全正常的全自动注册判成失败（needsAttention）。
/// 语法检查只是**廉价预检**，真正的判据是紧接着的真实执行。
public enum PreflightVerdict: Equatable, Sendable {
    case ok
    case failed
    case unverified

    /// `SwitchboardStore.runProcess` 约定的超时退出码。
    public static let timeoutExitStatus: Int32 = -2

    /// - Parameter exitStatus: 子进程退出码；`timeoutExitStatus` 表示超时。
    public static func from(exitStatus: Int32) -> PreflightVerdict {
        if exitStatus == 0 { return .ok }
        if exitStatus == timeoutExitStatus { return .unverified }
        return .failed
    }

    /// 这个判定是否应当中止流程。只有「确实失败」才拦。
    public var shouldBlock: Bool { self == .failed }
}

/// v2.6.0 的一次性存量数据迁移：官方周额度 8000 → 2000。
///
/// 抽成纯函数是为了能被测试**直接**覆盖，而不是靠「源码里有没有这句话」的字符串断言。
/// 这个迁移出过一次典型静默失效：旧实现只改内存、把「已迁移」标记写进 UserDefaults，
/// 却从不落盘 —— 标记被烧掉、数据没变、没有任何报错。本机实测就是这样：
/// 标记为 `true`，而 store.json 里的阈值还停在 200。
public enum LegacyQuotaRescale {
    /// 幂等键。
    ///
    /// **这个记录必须落在 store.json 里**，不能只记 UserDefaults：
    /// UserDefaults 与 store.json 是两套独立存储，可以互相矛盾，而且矛盾时无法自愈
    /// （UserDefaults 说改过了，文件说没改，谁都发现不了）。
    /// 放进 store.json 后，「数据」和「数据已迁移」同生共死。
    public static let migrationKey = "didRescaleQuotaFor2000WeeklyLimit_v1"

    /// 8000 时代的旧默认阈值。
    public static let legacyThreshold = 200
    /// 8000 时代的旧周额度。
    public static let legacyWeeklyLimit = 8000

    /// 这次迁移是否还没跑过。
    public static func shouldApply(appliedMigrations: [String]) -> Bool {
        !appliedMigrations.contains(migrationKey)
    }

    /// 阈值换算。只动「恰好等于旧默认值」的数据 —— 用户手改过的一律不碰，
    /// 否则会把「我就是想要 200」的用户悄悄改成 120。
    public static func rescaledThreshold(_ current: Int) -> Int {
        current == legacyThreshold ? SmartSwitchPolicy.defaultRemainingThreshold : current
    }

    /// 账号周额度换算。同样只动「恰好等于旧上限 8000」的数据。
    public static func rescaledWeeklyLimit(_ current: Int) -> Int {
        current == legacyWeeklyLimit ? QuotaCycleEngine.defaultWeeklyLimit : current
    }
}

/// 统一「点一下换号」与后台额度监测的决策逻辑，避免 UI / monitor 各写一套。
public enum SmartSwitchPolicy {
    /// 剩余字数低于该值时立刻静默换号。
    ///
    /// v2.6.0 从 200 下调到 120；**v2.7.4 按用户明确要求（"低于 200 就切换"）调回 200**。
    ///
    /// 安全不变式仍成立：`defaultRemainingThreshold × (urgentRemainingMultiplier − 1) ≥
    /// assumedDictationWordsPerMinute` ⇒ 200 × 3 = 600 ≥ 200 ✓，不会在听写中途撞到 0。
    /// 代价是预留占比回到 200/2000 = 10%（白扔的额度变多），这是用户主动接受的取舍。
    ///
    /// 注意：官方额度 API 自 2026-10-14 起被 Cloudflare 指纹墙挡死（HTTP 418），App 读不到
    /// 实时剩余 ⇒ 降级模式下阈值按 `quotaDegradedThresholdMultiplier` 放大（×3 = 600）且走
    /// 90 分钟定时轮换，阈值本身不触发。要让"<200 就切"真正生效，需接 Accessibility 读屏取真实剩余。
    public static let defaultRemainingThreshold = 200
    /// 常规巡检间隔（分钟）；额度接近阈值时会自动加速。
    public static let defaultCheckIntervalMinutes = 1
    /// App 启动后首次巡检等待：尽量短，让菜单栏尽快显示真实剩余字数。
    public static let defaultStartupDelaySeconds: UInt64 = 2
    /// 额度接近阈值时的加速巡检间隔（秒）。
    public static let urgentCheckIntervalSeconds: UInt64 = 20
    /// remaining < threshold * urgentMultiplier 时进入加速巡检。
    ///
    /// v2.6.0 从 2 提到 4：阈值下调后必须更早进入 20 秒一轮的精细档，
    /// 否则 1 分钟一轮的粗档会在最后 200 字里直接跨过阈值。推导见 `defaultRemainingThreshold`。
    public static let urgentRemainingMultiplier = 4
    /// 本机实测平均听写语速（字/分）。官方 `/user/usage_stats` 的 `avg_wpm` 实测 ≈ 200。
    ///
    /// 它不是设置项，而是**安全不变式的输入**：
    /// `defaultRemainingThreshold × (urgentRemainingMultiplier − 1) ≥ assumedDictationWordsPerMinute`。
    /// 不满足就说明「两次常规巡检之间能烧穿预留量」，会在听写中途撞到 0。
    /// 改这个数等于改安全边界，`runThresholdBoundaryChecks` 会一起验。
    public static let assumedDictationWordsPerMinute = 200
    /// 热备池目标：始终尽量保有这么多「可静默注入」的备用号。
    public static let defaultHotSpareTarget = 1
    /// v3.0.0：当前 Pro 试用剩余不足这个时长时，才去注册新的试用备用号。
    ///
    /// 不能一换完就立刻注册 —— 那样新号和当前号的 3 天试用几乎同时到期，
    /// 备用号等于白建。留 6 小时余量：新号到期时间会比当前号晚约 66 小时。
    public static let trialProvisionLeadSeconds: TimeInterval = 6 * 3600
    /// 备用试用号至少要比当前试用号晚这么多到期（否则「切过去马上也到期」）。
    public static let trialSpareFreshMarginSeconds: TimeInterval = 3600
    public static let sessionCaptureRetryAttempts = 8
    public static let sessionCaptureRetryDelaySeconds: UInt64 = 2
    /// 静默注入后等待桌面端读入新会话 / 生成新 device.cache 的**最长**秒数。
    ///
    /// v2.6.0 从 2 秒上调到 120 秒。原来的 2 秒是一个**实测错误**，不是保守取值：
    ///
    /// - Typeless 是 Electron 应用，冷启动到读盘完成实测需要约 **120 秒**
    ///   （本机 2026-09-29 反复实测；同一台机器上热启动只要 5～10 秒）。
    /// - 旧实现「死等 2 秒 + 8 轮 × 2 秒校验」合计最多 18 秒，冷启动时必然等不到 App 读盘，
    ///   于是静默换号报「注入后未能确认目标账号已生效」——**会话其实已经写好了**。
    ///   上层把这个误判当失败，还会继续换下一个号，白白烧掉一个账号的额度。
    ///
    /// 现在的等待是**轮询**而不是死等：只要本地能解出目标账号就立刻返回。
    /// 热启动 5～10 秒完成，只有真正的冷启动才会吃满这个上限。
    public static let silentInjectSettleSeconds: UInt64 = 120
    /// 轮询「本地会话是否已解出目标账号」的间隔（秒）。
    public static let silentInjectPollIntervalSeconds: UInt64 = 1
    /// 拉起桌面端后**至少**等待的秒数。
    ///
    /// 不能让轮询从 0 秒就开始：App 还没读盘，此时解出的仍是旧会话，
    /// 会在第一轮就把「注入失败」误判出来。3 秒是实测「App 已起但尚未读盘」的下界。
    public static let silentInjectMinSettleSeconds: UInt64 = 3

    public static func isQuotaLow(remaining: Int, threshold: Int) -> Bool {
        remaining < max(threshold, 0)
    }

    /// 监控文案：额度充足时只巡检不换号；低于阈值才触发静默/全自动换号。
    public static func monitorIdleStatus(remaining: Int, threshold: Int) -> String {
        let normalized = max(threshold, 0)
        if remaining >= normalized {
            return "监控中：剩余 \(remaining) ≥ 阈值 \(normalized)，只巡检不换号"
        }
        return "额度偏低：剩余 \(remaining) < 阈值 \(normalized)，准备换号"
    }

    public static func monitorIdleDecisionReason(remaining: Int, threshold: Int) -> String {
        let normalized = max(threshold, 0)
        if remaining >= normalized {
            return "当前额度充足（剩余 \(remaining)，阈值 \(normalized)）：持续监控，暂不换号"
        }
        return "当前额度低于阈值 \(normalized)（剩余 \(remaining)）"
    }

    /// Typeless 2.7.0 起对非官方客户端返回的「客户端不受支持」错误（HTTP 403 / code 20006）。
    ///
    /// **这不是网络抖动，重试一万次也没用**：官方轮换了签名密钥或改了签名协议。
    /// 必须显性报出来。反面教材就在眼前 —— 2.4.0 → 2.7.0 那次密钥轮换后，
    /// 额度接口一直 403，而旧代码把它归成「额度没刷新」静默跳过，
    /// 于是自动换号停摆了两周，日志里全是「跳过换号决策」，谁也没发现。
    public static func isClientNotSupportedError(_ message: String?) -> Bool {
        guard let message else { return false }
        let lower = message.lowercased()
        return lower.contains("client_not_supported")
            || lower.contains("this client is not supported")
            || lower.contains("please use the official typeless app")
            || lower.contains("20006")
    }

    /// Typeless 服务端「同一设备登录用户数超限」类错误。命中后应重置设备身份并优先走全自动换号。
    public static func isDeviceUserLimitError(_ message: String?) -> Bool {
        guard let message else { return false }
        // 官方文案偶发缺空格（如 hasexceeded）；同时做「折叠空白」和「去空白」两套匹配。
        let lower = message.lowercased()
        let spaced = lower.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let compact = lower.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let spacedNeedles = [
            "number of users logged into this device has exceeded the limit",
            "users logged into this device has exceeded",
            "device has exceeded the limit",
            "device user limit",
            "too many users on this device",
            "登录该设备的用户数已超过限制",
            "设备登录用户数已超",
            "设备用户数超限",
            "此设备登录的用户数已超过限制"
        ]
        if spacedNeedles.contains(where: { spaced.contains($0) }) {
            return true
        }
        let compactNeedles = [
            "numberofusersloggedintothisdevicehasexceededthelimit",
            "usersloggedintothisdevicehasexceeded",
            "devicehasexceededthelimit",
            "deviceuserlimit",
            "toomanyusersonthisdevice",
            "登录该设备的用户数已超过限制",
            "设备登录用户数已超",
            "设备用户数超限",
            "此设备登录的用户数已超过限制"
        ]
        return compactNeedles.contains { compact.contains($0) }
    }

    public static func isApproachingQuotaLimit(remaining: Int, threshold: Int) -> Bool {
        let normalized = max(threshold, 0)
        return remaining < normalized * urgentRemainingMultiplier
    }

    /// 根据当前剩余额度选择本轮 sleep 秒数：接近阈值时 20 秒一轮，否则按分钟配置。
    public static func nextCheckDelaySeconds(remaining: Int?, threshold: Int, intervalMinutes: Int) -> UInt64 {
        if let remaining, isApproachingQuotaLimit(remaining: remaining, threshold: threshold) {
            return urgentCheckIntervalSeconds
        }
        return UInt64(normalizeCheckIntervalMinutes(intervalMinutes)) * 60
    }

    public static func silentReadyCount(in candidates: [SmartSwitchCandidate]) -> Int {
        candidates.filter { $0.hasSilentSessionPayload && $0.remainingCharacters > 0 }.count
    }

    public static func needsHotSpare(candidates: [SmartSwitchCandidate], target: Int) -> Bool {
        silentReadyCount(in: candidates) < max(target, 0)
    }

    /// 自动注册退避时长（秒）。`consecutiveFailures <= 0` 或没有尝试记录 → 0（不退避）。
    ///
    /// v2.6.9 新增。背景：注册失败后旧逻辑没有任何退避，守护**每分钟重试一次**
    /// 全自动注册 —— 每轮新建一个 MoeMail 地址、跑一遍 Playwright，一天 1440 个
    /// 废地址 + 1440 次浏览器会话。用户明确要求过「别过度占用资源」。
    ///
    /// 退避曲线：5 → 10 → 20 → 40 → 60 分钟封顶（`2^(n−1) × 5`）。
    /// 瞬时故障 5 分钟后就恢复重试；持续故障最多一小时一次。
    public static func registrationCooldownSeconds(
        consecutiveFailures: Int,
        lastAttemptAt: Date?,
        now: Date = Date()
    ) -> TimeInterval {
        let failures = max(consecutiveFailures, 0)
        guard failures > 0, let last = lastAttemptAt else { return 0 }
        let minutes = min(5.0 * pow(2.0, Double(failures - 1)), 60.0)
        return max(0, minutes * 60 - now.timeIntervalSince(last))
    }

    /// 退避中的状态文案（含剩余分钟数）；不在退避期返回空串。
    public static func registrationCooldownStatus(
        consecutiveFailures: Int,
        lastAttemptAt: Date?,
        now: Date = Date()
    ) -> String {
        let remaining = registrationCooldownSeconds(
            consecutiveFailures: consecutiveFailures,
            lastAttemptAt: lastAttemptAt,
            now: now
        )
        guard remaining > 0 else { return "" }
        return "自动注册连续失败 \(max(consecutiveFailures, 0)) 次，退避中（约 \(Int(remaining / 60) + 1) 分钟后重试）"
    }

    /// - Parameters:
    ///   - forceSwitch: 用户主动点换号时为 true，忽略“额度仍充足”。
    ///   - allowFullAutomaticReplacement: 监测场景在无 API Key / 关闭自动创建时可关掉全自动注册。
    public static func decide(
        currentRemaining: Int?,
        threshold: Int,
        forceSwitch: Bool,
        candidates: [SmartSwitchCandidate],
        allowFullAutomaticReplacement: Bool,
        currentTrialEndsAt: Date? = nil,
        now: Date = Date(),
        trialSwitchLeadSeconds: TimeInterval = 2 * 3600
    ) -> SmartSwitchDecision {
        let normalizedThreshold = max(threshold, 0)

        // v3.0.0：试用号优先。新号 3 天 Pro（23333 字/周），到期后回落 2000 字/周
        // 仍留在池子里当免费号轮换。所以排序是：仍在试用期 > 其它，再按剩余额度。
        let silentReady = candidates
            .filter { $0.hasSilentSessionPayload && $0.remainingCharacters > 0 }
            .sorted { lhs, rhs in
                let lhsTrial = lhs.isTrialActive(now: now)
                let rhsTrial = rhs.isTrialActive(now: now)
                if lhsTrial != rhsTrial { return lhsTrial }
                // v4.2.2：同为试用号时，**到期越晚越优先**（即使剩余额度略少）。
                // 这样到期切换总是切到能撑最久的那个会员号，保证连续覆盖不断档；
                // 之前按剩余额度排序，可能切到马上也要到期的号，几小时后又得切一次。
                if lhsTrial, let le = lhs.trialEndsAt, let re = rhs.trialEndsAt, le != re {
                    return le > re
                }
                if lhs.remainingCharacters != rhs.remainingCharacters {
                    return lhs.remainingCharacters > rhs.remainingCharacters
                }
                return lhs.email.localizedCaseInsensitiveCompare(rhs.email) == .orderedAscending
            }

        let currentTrialActive = (currentTrialEndsAt ?? .distantPast) > now

        // 3 天试用即将到期：只要池里有「仍在试用期、且额度越过阈值」的备用号，
        // 就提前切过去（而不是等它降级成免费号、额度掉到 2000 才被动处理）。
        if !forceSwitch,
           let endsAt = currentTrialEndsAt,
           endsAt > now,
           endsAt.timeIntervalSince(now) <= trialSwitchLeadSeconds {
            let nextTrial = silentReady.first {
                $0.isTrialActive(now: now)
                    && $0.remainingCharacters >= normalizedThreshold
                    && ($0.trialEndsAt ?? .distantPast) > endsAt.addingTimeInterval(trialSpareFreshMarginSeconds)
            }
            if let next = nextTrial {
                let hours = max(1, Int(ceil(endsAt.timeIntervalSince(now) / 3600)))
                return SmartSwitchDecision(
                    path: .silentPoolSwitch,
                    targetAccountID: next.id,
                    targetEmail: next.email,
                    reason: "Pro 试用约 \(hours) 小时后到期，切换到新的试用账号「\(next.email)」（剩余 \(next.remainingCharacters)）"
                )
            }
        }

        // 当前是免费档（或试用已过期），池里有仍在 3 天试用期的备用号 → 直接切到试用号。
        // 用户的使用模型就是「3 天一个会员号」：有试用号就用试用号，免费号留作兜底。
        if !forceSwitch, !currentTrialActive {
            let trialReady = silentReady.first {
                $0.isTrialActive(now: now)
                    && $0.remainingCharacters >= normalizedThreshold
                    && ($0.trialEndsAt ?? .distantPast) > now.addingTimeInterval(trialSwitchLeadSeconds)
            }
            if let trial = trialReady {
                return SmartSwitchDecision(
                    path: .silentPoolSwitch,
                    targetAccountID: trial.id,
                    targetEmail: trial.email,
                    reason: "存在 Pro 试用账号「\(trial.email)」（剩余 \(trial.remainingCharacters)），从免费档切换到试用号"
                )
            }
        }

        if !forceSwitch, let remaining = currentRemaining, !isQuotaLow(remaining: remaining, threshold: normalizedThreshold) {
            return SmartSwitchDecision(
                path: .none,
                targetAccountID: nil,
                targetEmail: nil,
                reason: monitorIdleDecisionReason(remaining: remaining, threshold: normalizedThreshold)
            )
        }

        // v2.6.9：**自治**切换只切到能越过阈值的备用号。
        //
        // 旧逻辑是「有就切」：当前号剩 90、备用号剩 100 也切。问题是一次切换并不免费 ——
        // 要轮换设备身份、重写桌面会话、等桌面端读盘（热启动 5～10 秒，冷启动实测到过
        // 120 秒），期间用户正在听写。为一个「同样低于阈值」的目标付这些代价，
        // 只是把问题搬了个家，还会把原账号标记成 exhausted 白烧额度。
        //
        // 整个池都探不过阈值时，正确动作是**注册一个新号**（fullAutomaticReplacement），
        // 而不是在死账号之间搬运。手动换号（forceSwitch）保持原语义：用户显式要求切换，
        // 「有个能用的」比「没有」好，由用户自己承担代价。
        let switchTarget = forceSwitch
            ? silentReady.first
            : silentReady.first(where: { $0.remainingCharacters >= normalizedThreshold })

        if let best = switchTarget {
            return SmartSwitchDecision(
                path: .silentPoolSwitch,
                targetAccountID: best.id,
                targetEmail: best.email,
                reason: forceSwitch
                    ? "池内静默切换到「\(best.email)」（剩余 \(best.remainingCharacters)）"
                    : "额度低于 \(normalizedThreshold)，静默切换到「\(best.email)」（剩余 \(best.remainingCharacters)）"
            )
        }

        if allowFullAutomaticReplacement {
            return SmartSwitchDecision(
                path: .fullAutomaticReplacement,
                targetAccountID: nil,
                targetEmail: nil,
                reason: forceSwitch
                    ? "账号池没有可静默注入的会话，执行全自动注册换号"
                    : (!silentReady.isEmpty
                        ? "池内可注入备用号剩余额度都低于阈值 \(normalizedThreshold)，切换无收益，自动创建并切换新账号"
                        : "额度偏低且没有可静默注入的备用号，自动创建并切换新账号")
            )
        }

        let usableWithoutPayload = candidates.filter { $0.remainingCharacters > 0 && !$0.hasSilentSessionPayload }
        if !usableWithoutPayload.isEmpty {
            return SmartSwitchDecision(
                path: .none,
                targetAccountID: nil,
                targetEmail: nil,
                reason: "池中有 \(usableWithoutPayload.count) 个可用账号但缺少桌面会话缓存；请先「同步官方 App 登录与额度」，或开启自动创建新号"
            )
        }

        // v2.6.9：有备用号但都探不过阈值、又不允许自动注册时，说清楚「为什么不切」。
        // 旧逻辑在这里会静默换成其中最满的那个，用户看到的就是「搞来搞去却越来越没额度」。
        if !silentReady.isEmpty {
            return SmartSwitchDecision(
                path: .none,
                targetAccountID: nil,
                targetEmail: nil,
                reason: "池内 \(silentReady.count) 个可注入备用号剩余额度都低于阈值 \(normalizedThreshold)（最高 \(silentReady[0].remainingCharacters)），切换无收益；可开启自动创建新号，或手动「智能换号」强制切换"
            )
        }

        return SmartSwitchDecision(
            path: .none,
            targetAccountID: nil,
            targetEmail: nil,
            reason: "没有可用备用账号，且未允许自动创建新号"
        )
    }

    /// 把浏览器 profile 里的 token JSON 转成桌面端 `user-data.json` 明文结构，供静默注入复用。
    public static func desktopUserDataPayload(fromBrowserTokenInfo tokenInfoJSON: String) -> String? {
        guard let data = tokenInfoJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let accessToken = (object["accessToken"] as? String)
            ?? (object["access_token"] as? String)
            ?? ""
        let refreshToken = (object["refreshToken"] as? String)
            ?? (object["refresh_token"] as? String)
            ?? ""
        let userID = (object["userId"] as? String)
            ?? (object["user_id"] as? String)
            ?? ""
        let email = (object["email"] as? String) ?? ""

        guard !accessToken.isEmpty, !userID.isEmpty else { return nil }

        let credentials: [String: Any] = [
            "access_token": accessToken,
            "refresh_token": refreshToken,
            "user_id": userID,
            "email": email
        ]
        guard let credentialsData = try? JSONSerialization.data(withJSONObject: credentials, options: []),
              let credentialsString = String(data: credentialsData, encoding: .utf8) else {
            return nil
        }

        let wrapper: [String: Any] = ["userData": credentialsString]
        guard let wrapperData = try? JSONSerialization.data(withJSONObject: wrapper, options: []),
              let wrapperString = String(data: wrapperData, encoding: .utf8) else {
            return nil
        }
        return wrapperString
    }

    public static func normalizeCheckIntervalMinutes(_ minutes: Int) -> Int {
        min(max(minutes, 1), 120)
    }

    public static func normalizeThreshold(_ threshold: Int) -> Int {
        min(max(threshold, 0), 50_000)
    }

    public static func normalizeHotSpareTarget(_ target: Int) -> Int {
        min(max(target, 0), 5)
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }

    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - v2.5.2 完整配置包导入导出

/// 完整配置包：账号 + 设置 + 统计。
///
/// **不包含**（在钥匙串或本地缓存里，跨设备带不走）：
/// - MoeMail API Key（macOS Keychain）
/// - 各账号强密码（macOS Keychain）
/// - Typeless 设备凭据（macOS Keychain）
/// - 浏览器登录态快照（local SQLite）
///
/// **目标场景**：
/// - 换 Mac：新机装好 App，点导入即可拥有完整的账号池和个性化设置
/// - 分享：脱敏后给同事、朋友，让他们了解这个工具的样例
/// - 备份：定期导出，避免 store.json 损坏或误删
///
/// **隐私分级**：
/// - `kind == .full`：自己用，含真实邮箱、备注、设置
/// - `kind == .public`：分享用，把 `Account.email` 替换成 `user[N]@example.com`，
///   把 `Account.notes` 清空，导出后再手动核查无 PII
public struct ConfigurationBundle: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case full      // 私密版：原样导出真实数据
        case publicEdition  // 公开版：脱敏后导出，可发 GitHub
    }

    public let schemaVersion: Int
    public let appVersion: String
    public let exportedAt: Date
    public let kind: Kind
    public let accounts: [ConfigurationBundleAccount]
    public let settings: BundleSettings

    public init(
        schemaVersion: Int = 2,
        appVersion: String,
        exportedAt: Date = Date(),
        kind: Kind,
        accounts: [ConfigurationBundleAccount],
        settings: BundleSettings
    ) {
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.kind = kind
        self.accounts = accounts
        self.settings = settings
    }
}

/// bundle 里的账号脱敏表示 —— 砍掉一切本地专属字段。
public struct ConfigurationBundleAccount: Codable, Equatable, Sendable {
    public let name: String
    public let email: String
    public let domain: String
    public let role: String
    public let typelessUsername: String?
    public let notes: String
    public let createdAt: Date
    public let status: String  // 原始是 enum；导出时用 rawValue 字符串

    public init(name: String, email: String, domain: String, role: String,
                typelessUsername: String?, notes: String, createdAt: Date, status: String) {
        self.name = name
        self.email = email
        self.domain = domain
        self.role = role
        self.typelessUsername = typelessUsername
        self.notes = notes
        self.createdAt = createdAt
        self.status = status
    }
}

/// bundle 里的设置快照（裁剪过的 PersistedState 子集）
public struct BundleSettings: Codable, Equatable, Sendable {
    public let autoRotateRemainingThreshold: Int
    public let autoRotateCheckIntervalMinutes: Int
    public let keepRunningInBackground: Bool
    public let hotSpareTarget: Int
    public let moeMailBaseURL: String
    public let allowFullAutomaticReplacement: Bool

    public init(autoRotateRemainingThreshold: Int, autoRotateCheckIntervalMinutes: Int,
                keepRunningInBackground: Bool, hotSpareTarget: Int, moeMailBaseURL: String,
                allowFullAutomaticReplacement: Bool) {
        self.autoRotateRemainingThreshold = autoRotateRemainingThreshold
        self.autoRotateCheckIntervalMinutes = autoRotateCheckIntervalMinutes
        self.keepRunningInBackground = keepRunningInBackground
        self.hotSpareTarget = hotSpareTarget
        self.moeMailBaseURL = moeMailBaseURL
        self.allowFullAutomaticReplacement = allowFullAutomaticReplacement
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case autoRotateRemainingThreshold
        case autoRotateCheckIntervalMinutes
        case keepRunningInBackground
        case hotSpareTarget
        case moeMailBaseURL
        case allowFullAutomaticReplacement
    }
}

public enum ConfigurationBundleIO {
    public static let currentSchemaVersion = 2

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// 解析并做 schema 校验。失败返回 nil（调用方负责提示用户）。
    public static func parse(_ data: Data) -> ConfigurationBundle? {
        guard let bundle = try? decoder.decode(ConfigurationBundle.self, from: data) else { return nil }
        guard bundle.schemaVersion == currentSchemaVersion else { return nil }
        return bundle
    }

    /// 脱敏为 public 版：邮箱换成占位、notes 清空、保留其他结构性字段。
    /// 脱敏：邮箱、域名、用户名、备注全部换成占位值，可安全发到公开场合。
    ///
    /// v2.5.6 修的两处泄漏（都是实测抓到的，不是想象出来的）：
    /// 1. `settings` 整个照搬 → `moeMailBaseURL` 带着**真实的邮箱服务地址**，
    ///    等于把自建服务的入口直接公布出去了；
    /// 2. `typelessUsername` 原样保留 → 它是从真实邮箱的 local part 推导出来的
    ///    （`sharp.writer.375478@x.com` → `sharp_writer_375478`），
    ///    邮箱脱敏了但用户名还在，等于没脱。
    ///
    /// 判定标准很简单：脱敏后的 JSON 里**不该出现任何原 bundle 的字符串**，
    /// `runConfigurationBundleChecks` 里有一条断言专门盯这个。
    public static func sanitize(_ bundle: ConfigurationBundle) -> ConfigurationBundle {
        let sanitizedAccounts: [ConfigurationBundleAccount] = bundle.accounts.enumerated().map { idx, acc in
            ConfigurationBundleAccount(
                name: "演示账号 \(idx + 1)",
                email: "demo\(idx + 1)@example.com",
                domain: "example.com",
                role: acc.role,
                typelessUsername: "demo_user_\(idx + 1)",
                notes: "",
                createdAt: acc.createdAt,
                status: acc.status
            )
        }
        // 真实域名必须连根换掉：邮箱服务地址里含它，留着就等于泄露自建服务入口。
        let realDomains = Set(
            bundle.accounts.map(\.domain).filter { !$0.isEmpty }
        )
        var sanitizedBaseURL = bundle.settings.moeMailBaseURL
        for domain in realDomains {
            sanitizedBaseURL = sanitizedBaseURL.replacingOccurrences(of: domain, with: "example.com")
        }
        let sanitizedSettings = BundleSettings(
            autoRotateRemainingThreshold: bundle.settings.autoRotateRemainingThreshold,
            autoRotateCheckIntervalMinutes: bundle.settings.autoRotateCheckIntervalMinutes,
            keepRunningInBackground: bundle.settings.keepRunningInBackground,
            hotSpareTarget: bundle.settings.hotSpareTarget,
            moeMailBaseURL: sanitizedBaseURL,
            allowFullAutomaticReplacement: bundle.settings.allowFullAutomaticReplacement
        )
        return ConfigurationBundle(
            schemaVersion: bundle.schemaVersion,
            appVersion: bundle.appVersion,
            exportedAt: bundle.exportedAt,
            kind: .publicEdition,
            accounts: sanitizedAccounts,
            settings: sanitizedSettings
        )
    }
}
