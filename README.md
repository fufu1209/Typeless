# Typeless Switchboard

**Typeless 3 天 Pro 试用到期 / 免费额度快用完时，自动换到下一个有额度的账号，你完全感觉不到。**

[![Platform](https://img.shields.io/badge/macOS-13%2B-blue.svg)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange.svg)](https://swift.org)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Version](https://img.shields.io/badge/version-4.3.0-blue.svg)](CHANGELOG.md)

> 🌍 [English README](README.en.md)

Typeless 是一款很好用的 macOS 语音输入 / 转写工具，但免费账号**每周只有 2000 字**。
用完之后，你得手动退出、登录另一个号、再走一遍新手引导 —— 一天可能要来两三次。

这个工具把整套流程自动化：新号到手先吃满 **3 天 Pro 试用**，到期前自动换新的会员号；
过期会员号回落到免费档（每周 2000 字）留在号池里兜底，额度低了就**静默切换** ——
切换过程不打断你打字，也不用再走新手引导。

> ⚠️ 本项目**只包含代码**，不含任何密钥、密码或账号数据。
> 你的数据只存在本机 `~/Library/Application Support/TypelessSwitchboard/` 与 macOS Keychain。

## 界面预览

界面是中文的，下面的截图脱敏后展示。真实邮箱、域名、用户名、密码等都打码。

v4.0.0 起改为**侧边栏 + 6 页**：总览 / 会员 / 号池 / 额度守护 / 注册与邮箱 / 自检排障。
核心原则：**会员是会员，号池是号池** —— 会员页只放 3 天 Pro 试用号，号池页只放免费号（含过期会员）。

### 总览

![总览](docs/images/screenshot-1-overview.png)

### 会员（3 天 Pro 试用号）

![会员](docs/images/screenshot-2-membership.png)

### 号池（免费号）

![号池](docs/images/screenshot-3-pool.png)

### 额度守护

![额度守护](docs/images/screenshot-4-quota-guard.png)

> 「注册与邮箱」「自检排障」两页在 App 内查看。

---

## 快速开始

**前置条件**：macOS 13+，Xcode 命令行工具（提供 Swift 6），一个域名。
可选：`brew install mihomo`（启用每号独立出口；订阅在 App「独立出口」页填入即可）。
换电脑/新 Mac 部署见 [docs/PORTABLE-SETUP.md](docs/PORTABLE-SETUP.md)。

```bash
# 1. 克隆并构建安装，产物落在 /Applications/TypelessSwitchboard.app
git clone https://github.com/fufu1209/Typeless.git
cd Typeless
./scripts/build-app.sh --install

# 2. 打开 App，按「自检排障」页把需要的 macOS 权限开了
open /Applications/TypelessSwitchboard.app

# 3. 想要「自动注册新号」的话，还需要一个能收验证码的邮箱服务
#    完整教程（买域名 → DNS → 部署邮箱 API）见 docs/DEPLOYMENT.md
```

> 💡 **建议先跑一次 `./scripts/create-signing-identity.sh`**（一次性，之后自动生效）。
> 本工具默认用 ad-hoc 签名，而 ad-hoc 的签名指纹**每次构建都变**；macOS 钥匙串条目的
> 授权记录的恰恰是「创建它的那个 app 的签名指纹」。于是每次重装 app 都会弹一次
> 「想要使用你储存在钥匙串中的机密信息」，不点它 GUI 窗口不会出来、开机守护也会卡住。
> 换成一把固定的自签名证书后就不再重复要授权，也顺带杜绝了「安装窗口期签名校验失败」。

只有第 3 步需要额外配置。**如果你已经有一批 Typeless 账号，前两步就够用了** ——
手动把账号加进池子，工具就能自动轮换。

> 第一次用建议先读 [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)，
> 里面有验证邮箱服务是否接通的三条 `curl`，先确认通了再往下走，
> 否则后面报「取不到验证码」时分不清是邮箱没通还是注册流程的问题。

---

## 目录

- [这个工具能做什么](#这个工具能做什么)
- [这个工具不会做什么](#这个工具不会做什么)
- [推荐使用方式](#推荐使用方式)
- [macOS 权限](#macos-权限)
- [全自动一键换号流程](#全自动一键换号流程)
- [额度直读（CDP）](#额度直读cdp)
- [开机轻量额度守护](#开机轻量额度守护推荐不必一直开着-app)
- [数据保存位置](#数据保存位置)
- [域名邮箱搭建](docs/DEPLOYMENT.md)
- [从零部署教程](docs/DEPLOYMENT.md)
- [常见问题](#常见问题)
- [参与贡献](#参与贡献)
- [许可](#许可)

---

## 更新记录

**当前版本 v4.3.0**（2026-12-29）。完整记录见 [CHANGELOG.md](CHANGELOG.md)。

最近的主要变化：**界面与信息架构大改版**（v4.0.0 —— 侧边栏 + 6 页：总览 / 会员 / 号池 / 额度守护 / 注册与邮箱 / 自检排障；「会员是会员，号池是号池」，会员页只放 3 天 Pro 试用号，号池页只放免费号；全新卡片设计系统与顶部状态带）、
**3 天 Pro 试用轮换管线**（v3.0.0 —— 新号 = 3 天 Pro（23333 字/周），
到期前 2 小时自动切到新的试用备用号；备用号在到期前 6 小时才注册，避免两个试用号
同时到期；过期试用号回落 2000 字/周，继续留在池里轮换。同时修掉池子僵死
（额度用完不标 exhausted、周度复活失效）和自动注册卡在 Playwright 下载的问题——
现在自带 Chromium 不在时自动改用系统 Chrome）、
**稳定性大版本**（v2.9.0 —— 热备注册移出巡检关键路径、超时杀整棵进程树、
会话 payload 改走 stdin、注册前抓当前会话、日志去重、`--health` / `--repair-login`、
诊断页「修复登录」；完整审计见 [docs/AUDIT-v2.9.md](docs/AUDIT-v2.9.md)）、
**修「一直让我登录」**（v2.8.2 —— 额度读不到时不再盲轮换；
所有拉起 Typeless 的路径统一带调试端口；注册失败自动恢复原账号会话；
GUI 与守护用跨进程锁串行化，消除 1 分钟内双轮换）、
**启动即直读**（v2.8.1 —— 修掉「链路正常但菜单栏显示『需直读』」：
App 启动后先异步读一次额度，0.2–0.8 秒，不写会话、不换号）、
**额度直读（CDP）**（v2.8.0 —— 官方 `/user/usage_stats` 同时被
客户端签名和 JA3/TLS 指纹墙挡着，Node 直连必然 418。现在改为连 Typeless 自己的
DevTools 端口，在渲染进程里用**它自己的 API 客户端**发请求：两道门一起过，
读到的是服务端原值，不需要屏幕录制权限。实测一次读取 0.2–0.8 秒；
`--probe-quota` / `scripts/probe-quota-cdp.js` 可独立验证。
顺带修掉读屏解析的三个坑：把日期当额度、把「上限」当「剩余」、把`已用 X/Y` 的方向弄反）、
**账号池扩容管线**（v2.7.0 —— CLI 批量注册上限 5→100，
新增 `--auto-switch-preserve-current` 热备模式：只加号、不碰桌面登录态，
轮次间隔默认 30 秒防速率压力；支撑「池子 50 个左右、承载高压测试」的运维需求）、
**选号算法稳定化**（v2.6.9 —— 审查 7069 行守护日志证实算法本身不抖，
「搞来搞去」实为注册无退避每分钟烧地址 + 往低于阈值的死号里硬切；现在注册失败指数
退避 5→60 分钟，自治切换只切能越过阈值的备用号，手动换号保持原语义）、
**守护进程不再卡死在钥匙串上**（v2.6.8 —— ad-hoc 签名重签后
钥匙串 ACL 失效，无界面守护弹不出授权框，`SecItemCopyMatching` 永久挂死，
launchd 却显示一切正常；现在守护只读 0600 边车密源，另加 20 分钟看门狗兜底）、
**注册页点了终于真的会注册**（v2.6.7 —— 原来的「创建注册候选账号」
只建资料不跑流程，全仓库没有 UI 入口能调到 Playwright；现在补上「一键注册新账号」，
走完整 12 步链路、热备模式不打断你正在用的号）、
**额度接口失效后自动换号不再停摆**（v2.6.7 —— Typeless 服务端 10-14 起对
`/user/usage_stats` 上线 JA3/TLS 指纹白名单，HTTP 418；连续失败达阈值即降级用
本地缓存估算驱动换号，阈值放大 3 倍并在界面标注「估算模式」）、
**会话复活**（Token 过期的账号一键恢复可用，不必重新注册）、
适配 **Typeless 2.8.x** 的新签名协议（密钥按形状从 App 现场提取，跨版本不再硬编码）、
额度口径改为**每周 2000 字**并重算换号阈值（默认 120）、周期口径改为**实测观测**（不再靠猜）、
界面「可用账号 / 剩余额度」口径与选号逻辑对齐（v2.6.4）、
**GUI 落盘不再还原维护脚本的成果**（v2.6.5，见下方「账号池运维脚本」）、
**写入不再被静默丢弃 + 会制造静默失效的操作不再放行**（v2.6.6 —— 含修掉「设备重置
漏删 `device.cache` 导致重置假成功、桌面端被判设备用户数超限」这个坑）。

## 这个工具能做什么

- 管理 Typeless 账号、邮箱、域名、额度和备注。
- 自动挑出下一个可用账号。
- 一键打开 Typeless 登录页、MoeMail 控制台或账号对应的邮箱入口。
- 可打开本机 Typeless App、Typeless 官网，并检查 Typeless 入口是否可访问。
- 一键自检 Typeless App、官网入口、MoeMail 配置、Node/npm/Playwright 缓存、macOS 权限和账号池可切换状态。
- 复制邮箱地址，记录已用字数，标记本周额度已用完。
- 保存本地切换检查清单，避免每次手动换号时漏步骤。
- 本地保存 MoeMail API Key 到 macOS 钥匙串；密钥不会写入仓库。
- 从 MoeMail 读取已有邮箱列表，并导入到账号池。
- 通过 MoeMail API 生成邮箱并导入账号池。
- 一键用 MoeMail 生成注册候选账号：创建真实邮箱、生成用户名、复制强密码，并放入兜底确认队列。
- 读取当前已关联 MoeMail 邮箱的邮件摘要，方便兜底查看验证码邮件。
- **额度实时同步（v2.8.0）**：GUI 常驻时旁听 Typeless 自己的额度刷新（CDP Network 事件），
  App 一刷新我们立刻同步，**不额外发请求、不解析界面文字**。
- **换号历史 / 运营看板（v2.8.0）**：每次换号记一条「结果 + 耗时 + 原账号 → 新账号 + 触发方式」，
  给出近 7 天成功率与中位耗时，可一键复制 CSV。
- **注册失败现场证据（v2.8.0）**：注册卡住时自动落盘整页截图 + DOM 快照，
  「自检排障」页可直接打开，不用再靠口述截图。
- **额度直读（CDP，v2.8.0）**：直接问 Typeless 自己的渲染进程要 `usage_stats` ——
  签名、Cookie、TLS 指纹都是官方的，所以既不会被 JA3 指纹墙挡（HTTP 418），
  也不需要屏幕录制权限。读到的是**服务端原值**（`week_word_usage_value / _limit`）。
- **开机轻量额度守护（推荐，不必常驻 GUI）**：用 macOS LaunchAgent 定时执行 `--daemon-check`。**只有剩余字数 &lt; 阈值（默认 120）才自动换号**；额度够只检查就退出。登录后自动跑，不要求一直开着本窗口。
- **App 内循环监控（可选）**：打开 App 时可勾选「打开本 App 时循环监控」；默认关闭，避免占后台。
- **热备池**：额度还够时，后台预注册 1 个带静默会话缓存的备用号；真正低额度时秒切，尽量让你感觉不到。
- **换会员号（手动）**：顶部状态带 / 会员页 / 总览大卡点一下即可。优先切到仍在试用期的会员号；没有时切到池里可用的免费号；失败再全自动注册。
- **每号独立出口（IP 隔离，见 [docs/VIP-AUTOPILOT.md](docs/VIP-AUTOPILOT.md)）**：独立 mihomo 出口层只读复用 FlClash 节点或界面里填写的 Clash 订阅；每个账号固定一个节点 + 本地端口；浏览器注册与账号浏览器会话走该端口（已实测出口 IP 随节点变化）。订阅更新后自动做延迟测速并随机分配健康节点。「独立出口」页有订阅链接输入框。Typeless 2.18.0 桌面端会覆盖 `--proxy-server`，桌面端出口目前仍跟随 FlClash 全局节点（已知限制）。
- **静默换号也会轮换设备身份**：注入新号会话前按 `resetDevice` 清理 Keychain / `device.cache` / 桌面登录残留，避免同一 deviceId 挂过多账号触发 Typeless「设备登录用户数超限」。
- **设备用户数超限自动降级**：同步额度或静默切换时若识别到 `The number of users logged into this device has exceeded the limit`（及中文同类文案），会跳过静默池切换，自动走全自动重置设备并注册/换号。
- 全自动注册换号：创建 MoeMail 邮箱、Playwright 注册、验证码填表；成功后从浏览器 profile 固化桌面静默会话缓存。热备注册不会清理/切换你当前正在用的桌面号。
- 自动生成 Playwright 注册脚本，脚本和账号专属浏览器登录态目录保存在本机 Application Support 目录，可自动运行，也可在页面结构变化时手动重试。
- 注册成功后会把 Google Chrome 的 Typeless 网页会话切到新账号，再打开 Typeless handoff / desktop deep link，让桌面 App 接到新号；如果出现 Chrome 的“要打开 Typeless.app 吗？”提示，会先勾选“始终允许 www.typeless.com...”，再点击“打开 Typeless.app”。桌面端新手引导会尽量自动完成或跳过。最近一次自动换号结果会保留在「自检排障」页，可复制排查；账号专属 Playwright/Chromium profile 只保留作兜底，不会在成功后自动弹出额外浏览器，只有手动点“打开新账号会话”才会打开。
- 「自检排障」页提供“打开权限设置”和“复制权限清单”，可快速处理辅助功能、自动化、麦克风、输入监听、屏幕录制、Chrome 外部协议和钥匙串授权。
- 随机生成候选用户名、邮箱地址和强密码，减少手动输入。
- 提供注册助手 / 兜底面板：自动流程卡住时，可复制邮箱、用户名、验证码，打开注册页和邮箱，记录核验完成。
- 提供“准备切换”：把当前账号标记为本周已用完，选择下一个可用账号，复制邮箱，并打开 Typeless 与邮箱入口。
- 批量生成候选账号资料，方便之后自动注册或逐个兜底核验。
- 候选账号只在自动化无法证明注册完成时进入“兜底确认队列”；正常全自动一键换号成功后会直接自动确认。
- 通过剪贴板复制/恢复账号池 JSON 备份。
- 通过剪贴板复制/导入账号 CSV，方便和表格工具配合整理大批账号。
- 每周新周期开始时批量复活已确认账号的额度。
- 在「号池」页搜索账号，并按全部、可用、待确认、用完、暂停筛选。
- 「号池」页显示可用、待确认、用完、暂停等运营摘要；账号行显示状态标签。
- 复制当前账号切换摘要，方便兜底核验或留档。
- 复制账号池体检报告，快速检查重复邮箱、空邮箱、待确认核和低额度账号。
- 打开本地数据文件夹或复制数据文件路径，方便备份和排查。
- 融入 `typeless-toolkit` 的 macOS 路径探测思路，可复制 Typeless App、可执行文件、登录态目录、缓存目录和凭据名的只读环境报告。
- 可导入 `typeless-toolkit` 账号里的 token 字段并生成本地 token 指纹报告；只保存 sha256 指纹，不保存明文 token。
- 可生成登录态快照清单，记录登录态目录中的文件路径、大小和修改时间，便于备份核验。
- 可复制设备信息报告，包含主机名、系统版本、设备型号、Typeless App 路径、登录态目录和缓存目录。
- 可复制注册准备包，汇总邮箱、用户名、注册入口、验证码处理和兜底步骤。
- 可复制完整排障包，汇总 Typeless 入口、MoeMail、账号池和最近自检结果；不包含 API Key、密码或验证码。
- 可从 `typeless-toolkit` 的 `accounts.json` 导入账号元数据；导入昵称、邮箱、角色、user_id，并把 token 字段转为指纹记录。

## 这个工具不会做什么

- 不自动绕过免费额度。
- 不破解 Cloudflare Turnstile、图形验证码或其它真人校验。
- 不通过私有协议或隐藏接口代替正常网页注册流程；自动化只驱动本机浏览器页面。
- 不清理无关网站数据；一键换号只按 `typeless-toolkit resetDevice` 相关逻辑重置 Typeless 本机设备身份、隔离 Typeless 桌面登录态、工具自己的浏览器 profile，并清理 Google Chrome 中 `typeless.com` 相关网页登录态。
- 不把 `typeless-toolkit` 的明文 token 写入本地账号库；设备身份重置只用于本机 Typeless 登录态清理。
- 不保存或使用 `typeless-toolkit` 的明文 token；导入时只记录不可逆指纹，便于本地审计和去重。

## 推荐使用方式

1. 打开应用后，进入「注册与邮箱」页填写 MoeMail 地址和 API Key，然后保存密钥。
2. 先点“一键自检”，确认 Typeless App、官网入口、MoeMail、Node/npm/Playwright 自动化环境、macOS 权限和账号池是否准备好；自检会预热 Playwright 包和 Chromium，并在后续换号中复用缓存，减少正式换号时等待或失败。
3. 点“打开 App”或“打开官网”确认 Typeless 能正常打开；入口异常时点“检查入口”。
4. 点击“同步域名”和“读取列表”，把你已有的邮箱导入账号池。
5. 当前账号额度用完时，点击“标记已用完”，再点“选择下一个可用账号”。
6. 使用“打开 Typeless”“打开邮箱”“复制邮箱”完成手动登录或注册核验。
7. 如果账号已关联 MoeMail ID，可以点“读取当前账号邮件”查看邮件摘要，再兜底处理验证码。
8. 日常推荐：装好权限与 MoeMail API Key 后，让 **Typeless Switchboard 在后台跑着**（菜单栏有图标；关窗默认不退出）。它会自己监测额度，剩余 &lt; 120 时静默换号。
9. 在「额度守护」页确认开机插件已安装（推荐，每分钟巡检一次），「池空时自动注册新号」保持打开。需要立刻换号时点顶部 **「换会员号」**；会员页也可以点「注册新会员号」。
9. 如果本机没有 Node/npm/Playwright，或 Typeless 页面结构发生变化，工具会保留自动化脚本路径、邮箱、用户名、验证码和最近日志；可复制结果后手动兜底。
10. 需要集中准备资料时，在“账号池工具”里批量生成候选账号。
11. 在“兜底确认队列”里核验每个候选账号，点“确认”后才会进入可用池。
12. 只想半自动换已有账号时点“准备切换”，工具会打开本机 Typeless App、选择账号、复制邮箱并打开邮箱入口。
13. 账号很多时，用“复制 CSV / 导入 CSV”和表格工具批量整理；每周新周期用「复活已用尽的账号」。
14. 在「号池」页用搜索和状态筛选快速定位账号；需要留档时点“复制摘要”。
15. 定期点“复制体检报告”，检查重复邮箱、未填邮箱、待确认核和低额度账号。
16. 需要核验本机环境时，可点“复制设备信息”或“生成登录态快照”，得到可留档的本机报告。
17. 遇到“不知道卡在哪”时，先点“一键自检”，再点“复制权限清单”或“复制完整排障包”查看入口、邮箱、权限和账号池状态。
18. 如果已有 `typeless-toolkit/accounts.json`，复制其内容后点“导入 toolkit 账号”；导入后会进入待确认核队列，token 字段会转为指纹记录。

## macOS 权限

为了让“一键换号”能真正退出旧号、清理 Chrome 网页会话、接收验证码并把新号交给桌面 App，建议一次性打开：

- 辅助功能 Accessibility：给 `TypelessSwitchboard.app`，用于自动点击 Chrome / System Events 弹窗。
- 自动化 Automation / Apple Events：给 `TypelessSwitchboard.app` 控制 Google Chrome、System Events、Typeless.app。
- Google Chrome 外部协议：Chrome 弹出“要打开 Typeless.app 吗？”时勾选“始终允许 www.typeless.com 在关联的应用中打开此类链接”。
- 麦克风 Microphone：给 `Typeless.app`，新号切入后可直接录音/转写。
- 输入监听 Input Monitoring：给 `Typeless.app`，保证全局快捷键/Fn 键可用。
- 屏幕录制 Screen Recording：给 `Typeless.app`，保证浮窗、上下文识别和引导步骤不被权限卡住。
- 通知 Notifications：给 `Typeless.app`，方便接收后台状态提醒。
- 钥匙串 Keychain：允许 `TypelessSwitchboard.app` 读取 MoeMail API Key 并保存新账号强密码。

在「自检排障」页可以点“打开权限设置”直达对应系统设置页，也可以点“复制权限清单”发给手动排障。

## 全自动一键换号流程

点一次「全自动一键换号」，工具会做完这些事：

1. **预检**：macOS 权限 + Node/npm/Playwright/Chromium 运行环境，缺什么先补什么
2. **清场**：退出 Typeless、备份隔离旧的桌面登录态与浏览器登录态、清 Chrome 的 Typeless 站点数据
3. **建号**：调 MoeMail 生成新邮箱 → 生成用户名与强密码（**密码只进 Keychain，不落明文**）
4. **注册**：用账号专属的 Chromium profile 跑 Playwright 脚本填表，
   脚本文件不含明文密码，密码经进程环境变量注入
5. **收码**：轮询 MoeMail 取验证码，写进桥接文件交给浏览器脚本继续提交
6. **判定**：只有浏览器结果证明注册完成（进到 Dashboard/成功页）才算成功，
   否则保留为「待兜底确认」，旧账号状态不变 —— **不会把你正在用的号弄丢**
7. **收尾**：同步 Chrome 的网页登录态到新号、打开 Typeless handoff、跳过桌面端新手引导

每一步的完整细节、脚本路径、以及注册卡住时的排查方法，见
**[docs/AUTOMATION.md](docs/AUTOMATION.md)**。

## 账号池运维脚本

四个独立脚本，覆盖「体检 → 复活 → 校准 → 验收」：

| 脚本 | 用途 | 是否写数据 |
| --- | --- | --- |
| `scripts/audit-account-pool.js` | 逐账号问官方「本周还剩多少字」，给出 verdict（`usable` / `exhausted` / `token-expired` / `dead` / `no-session` / `device-limit` …） | **只读** |
| `scripts/revive-account-sessions.js` | 让静默会话过期的账号重新可用（借官方桌面端自己的刷新能力，外部进程刷不动）。**「换发成功」要过四关**：会话仍可解密 → token 确实换了新的 → `user_id` 与目标账号一致 → 新 token 未过期；最后仍以官方接口返回 200 为准。开工前会**自检并发写者并拒绝开工**，收尾还会回读账号池**校验落盘真的还在** | 写会话与账号池 |
| `scripts/sync-account-quotas.js` | 把账号池里的 `monthlyLimit` / `usedCharacters` 刷成服务端真实值 | 写账号池 |
| `scripts/verify-silent-switch.js` | 真机端到端验证「账号能不能正常更换」，逐个走一遍换号并记录耗时。开工前同样会**自检并发写者并拒绝开工**（v2.6.5 起）—— 不这么做会出**假失败**：GUI 会把「剩余低于阈值」的号换走 | 写会话（结束会恢复原账号） |

```bash
# 只读体检
node scripts/audit-account-pool.js

# 把额度字段刷成真实值（先看会改什么）
node scripts/sync-account-quotas.js --dry-run

# 验证换号（会重启 Typeless；结束自动恢复原账号）
node scripts/verify-silent-switch.js --limit 3
```

> ⚠️ 跑真机换号验证（`verify-silent-switch.js`）前**必须先停掉自动轮换**，
> 否则 GUI / 守护会把你刚切上去的账号换走。v2.6.5 起脚本会**自检并拒绝开工**，
> 并打印要执行的命令 —— 照它说的做即可：
>
> ```bash
> osascript -e 'tell application "TypelessSwitchboard" to quit'
> launchctl bootout "gui/$(id -u)/local.typeless.switchboard.quota-guard"
> # …跑验证…
> launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/local.typeless.switchboard.quota-guard.plist
> ```
>
> 忘了装回来也不要紧 —— 打开 App 时「额度守护」页会**自动检测并重新加载**。
>
> **v2.6.5 之前**这只是一条「运维纪律」：`store.json` 是整份覆写，GUI 任意一次落盘
> 都会把脚本写回的结果**静默还原**（脚本那侧却报「已写回」、接口当场也 200）。
> 现在 `save()` 落盘前会先采纳外部改动（`AccountExternalFieldMerge`，Core 纯函数），
> 纪律降级为「跨版本升级、或手工改其它字段时仍需遵守」。改动留痕在
> `Logs/external-merge.log`。

### 开机守护「不会静默死掉」的保证

守护是一个 launchd 任务。历史上它会在「近阈值加速」时改写自己的 plist，再
`launchctl bootout` 让改动生效 —— 但 **bootout 会把调用者所在的 job 一起停掉**，
紧随其后的 `bootstrap` 永远执行不到。于是 plist 还在（界面据此报「已安装」），
launchd 里却空无一物，额度守护静默失效 24 小时而无人察觉（2026-09-29 实测）。
现在有三条硬规矩：

1. 守护**从 job 内一律拒绝重载** —— 改巡检间隔只由 App 做；
2. 任何重载都要 `launchctl print` **校验**通过才算成功，失败自动重试；
3. 「额度守护」页把「已安装」与「运行中」分开看，未运行时显式告警，并在 App
   启动时**自动自愈**（重新 `bootstrap` + 把巡检间隔校正回配置值）。

## 跨平台兼容

- 本台 macOS 是当前最高优先级和已真实验证路径；不要为 Windows 适配破坏这条稳定链路。
- `Sources/TypelessSwitchboardCore/PlatformCompatibility.swift` 固化了 typeless-toolkit 的 macOS / Windows 路径、凭据、device.cache 和 resetDevice 差异。
- `scripts/typeless-portable-preflight.js` 提供 Windows/macOS 只读预检：不删凭据、不删文件、不启动 Typeless，只检查配置和默认路径是否就绪。
- 详细矩阵见 `docs/cross-platform-compatibility.md`。

只读预检：

```bash
node scripts/typeless-portable-preflight.js
```

Windows 可用：

```powershell
node scripts/typeless-portable-preflight.js --config config.local.json
```

## 额度直读（CDP）

**为什么需要它**：Typeless 的 `POST /user/usage_stats` 现在有两道门 ——
客户端签名（`code 20006`）和 JA3/TLS 指纹白名单（`HTTP 418 / ja3_tls_code`）。
`node` / `curl` 这类客户端**在签名被看到之前**就被 TLS 握手拒了，所以
「脚本自己发请求读额度」这条路已经结构性死亡，换密钥也救不回来。

**怎么绕开**：Typeless 是 Electron 应用，带上调试端口启动后，它的渲染进程可以被
本机 CDP 客户端连上；而渲染进程里的 API 客户端是**可被页面 `import()` 的 ES 模块**。
我们只是「请 App 自己的客户端帮忙发一次请求」——签名、Cookie、TLS 指纹全是官方的：

```text
读取路径：本 App ──CDP──▶ Typeless 渲染进程 ──App 自己的客户端──▶ api.typeless.com
```

**怎么用**：

1. App「额度守护」页 → 打开「启用额度直读（推荐）」（默认已开），端口 9333；
2. 点一次 **「带端口重启 Typeless」**（只做一次；之后每次换号、每次从本 App
   打开 Typeless 都会自动带端口）；
3. 点「自检直读」应看到 `直读正常：已用 …/…，剩余 …`。

命令行验证（不需要编译、不需要开 GUI）：

```bash
# 端口上已经有 Typeless 的 DevTools
node scripts/probe-quota-cdp.js

# 还没有：自动带端口拉起 Typeless（会先清掉 ELECTRON_RUN_AS_NODE）
node scripts/probe-quota-cdp.js --launch

# 给脚本消费的一行 JSON
node scripts/probe-quota-cdp.js --json

# 编译好的 App 也能直接读一次（无界面、不写数据）
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --probe-quota

# 一行一条的健康报告（排障时贴这个就够）
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --health

# 桌面端变未登录时，一键恢复到可用账号（优先当前账号）
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --repair-login
```

设计细节、失败模式对照表、以及「Typeless 下个大版本改了渲染层怎么修」的排查顺序，
都在 **[docs/CDP-QUOTA.md](docs/CDP-QUOTA.md)**。

**实时模式**：App 开着的时候还会旁听 Typeless 自己的 `usage_stats` 请求
（`--watch-quota` 可单独验证）：你打开主窗口、切回首页，额度立刻跟着变，
不需要等下一轮轮询，也不会额外发一次请求。

失败时它会**直接说原因**（端口没监听 / 端口上是别的应用 / 找不到渲染页面 /
`no-client`），不会静默降级成「看起来还在监控」。读不到时额度守护会自动退回
读屏 OCR 与本地缓存估算，行为与 v2.7.6 一致。

> ⚠️ 重启 Mac 之后：如果 Typeless 是被它自己的登录项拉起的（不带调试端口），
> 直读会读不到 —— 点一次「带端口重启 Typeless」即可恢复；从本 App 里「打开 Typeless」
> 也会自动带端口。
>
> ⚠️ 另外两个容易踩的点：
> ① 从自带 `ELECTRON_RUN_AS_NODE=1` 的终端（很多 IDE / Agent 环境会设）里启动
> Typeless，会退化成 node 解释器并拒绝 `--remote-debugging-port` —— 这不是启动器
> 的限制，去掉该环境变量即可；
> ② 直读只覆盖**当前登录账号**；池里其它账号要切换后才知道额度。

---

## 开机轻量额度守护（推荐：不必一直开着 App）

适合「不想让工具常驻后台，但额度低了要自动换号」：

```bash
# 打包 App（若还没有）并安装 LaunchAgent：登录后 + 每 1 分钟单次巡检
./scripts/install-quota-guard.sh

# 立刻手动跑一轮（无界面）
./scripts/install-quota-guard.sh --run-once

# 查看状态 / 卸载
./scripts/install-quota-guard.sh --status
./scripts/install-quota-guard.sh --uninstall
```

或在 App 侧栏点 **「安装/更新开机插件」**。

行为说明：

1. 插件定时唤醒：`TypelessSwitchboard.app … --daemon-check`
2. 读取本机 Typeless 登录态，并**优先用 CDP 直读**真实额度（读不到才退回接口/读屏）
3. **剩余 ≥ 阈值**：只记日志，进程退出（不换号）
4. **剩余 &lt; 阈值**：静默换号（含设备身份轮换）；失败则全自动注册换号
5. 日志：`~/Library/Application Support/TypelessSwitchboard/Logs/`

也可用自定义间隔（分钟）：

```bash
INTERVAL_MINUTES=5 ./scripts/install-quota-guard.sh
```


## 重试最近自动化

当全自动流程因为网络、Playwright、页面加载或验证码等待暂时失败时，不需要重新创建邮箱账号。「自检排障」页的“最近自动换号”会保留账号 ID、脚本路径、验证码桥接文件、账号专属浏览器登录态目录和浏览器结果 JSON。点击“重试最近自动化”后，工具会：

1. 读取上次账号 ID 和 Keychain 密码。
2. 如果已有验证码，重新写入验证码桥接文件。
3. 复用上次 Playwright 脚本重新执行；脚本会忽略上次遗留的旧 `NO_CODE` 桥接内容，继续等待本次新写入的验证码或新的 `NO_CODE`。
4. 重新读取浏览器结果 JSON。
5. 只有结果证明注册完成时，才把账号标记为可用，并可通过“打开新账号会话”进入保留登录态的浏览器窗口。

## 验证和打包

运行本地运营能力验收：

```bash
./scripts/test-operational-features.sh
```


运行本地浏览器自动化 smoke check（默认只做快速、可控检查，不触发外部浏览器下载）：

```bash
./scripts/test-browser-automation-smoke.sh
```

需要完整本地 Playwright 页面驱动验证时再显式启用：

```bash
RUN_PLAYWRIGHT_SMOKE=1 ./scripts/test-browser-automation-smoke.sh
```

完整 smoke 会创建本地 mock 注册页，验证脚本填表、验证码桥接、提交和结果 JSON 回写；如果 npm/Chromium 下载环境异常，常规验收不会被卡死。

也可以直接通过 SwiftPM 执行验收 target：

```bash
swift run OperationalFeatureChecks
```

打包 macOS App：

```bash
./scripts/build-app.sh
```

打包产物位于：

```text
$HOME/Library/Caches/TypelessSwitchboard/TypelessSwitchboard.app
```

`build-app.sh` 会在组装 `.app` 后执行本机 ad-hoc 签名，方便用 `codesign --verify --deep --strict TypelessSwitchboard.app` 做本地完整性校验。

## 数据保存位置

账号和设置保存在：

```text
~/Library/Application Support/TypelessSwitchboard/store.json
```

自动化脚本、验证码桥接、结果 JSON、新号浏览器 profile，以及旧桌面/网页登录态备份保存在：

```text
~/Library/Application Support/TypelessSwitchboard/Automation/
```

需要重置工具数据时，退出应用后删除这个文件即可。

---

## 📧 邮箱服务配置

自动注册新号需要一个能收验证码的邮箱。在 App 的「注册与邮箱」页填三项：

| 配置项 | 填什么 |
|---|---|
| 官方注册入口 | 默认 `https://www.typeless.com/login` |
| 邮箱服务 URL | 你自建服务的 API 根路径，如 `https://mail.yourdomain.com`（**必须 HTTPS**） |
| API Key / 卡密 | 你自己设的访问令牌，防止域名邮箱被别人盗刷 |

**怎么搭这个服务**：完整教程见 **[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)** ——
从买域名、DNS 托管 Cloudflare、配置 MX/SPF/DKIM/DMARC，到部署邮箱 API，
附可直接粘贴的 Cloudflare Worker 代码（约 100 行）和三条验证用的 `curl`。

需要的接口只有 4 个（鉴权头统一是 `X-API-Key`）：

| 方法 | 路径 | 用途 |
|---|---|---|
| GET | `/api/config` | 自检 + 取可用域名 |
| GET | `/api/emails` | 列出已有邮箱 |
| POST | `/api/emails/generate` | 生成随机邮箱 |
| GET | `/api/emails/{id}` | 取该邮箱收到的邮件（轮询验证码） |

字段名有容错：邮件对象认 `id/_id/messageId`、正文认 `text/body/content/preview`、
时间认 `createdAt/receivedAt/date`，用哪个都行。

也可以直接用现成的开源项目 [moemail](https://github.com/beilunyang/moemail)，
它本身就是按这套 API 设计的。

---

## 常见问题

### Typeless 反复让我登录？

先点「自检排障 → 修复登录」，或在终端跑：

```bash
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --repair-login
```

它会挑一个「刷新令牌仍有效、优先你刚才在用的号」把会话写回去并验证额度。
根因（2026-11-19 事故）与修复见 [docs/AUDIT-v2.9.md](docs/AUDIT-v2.9.md)：
额度读不到时不再盲换号、注册失败自动恢复会话、拉起 Typeless 时强制清掉
`ELECTRON_RUN_AS_NODE`（否则 Electron 会退化成 node 直接退出）。

### 双击 App 没反应？

v2.9.0 已修：以前如果正好有一次 `--daemon-check` 在跑，LaunchServices 会「激活」
那个后台进程而不是开窗口；现在守护收到 reopen 会另起 GUI 实例。


**Q：一定要自建邮箱服务吗？**
只有「自动注册新号」需要。已经有一批账号的话，直接加进池子就能自动轮换，
邮箱服务可以完全不碰。

**Q：免费额度到底怎么刷新，是周一还是用满 7 天？**
**官方没有说明**（定价页与账单 FAQ 只写「每周 8000 字」）。所以本工具不替你下定论：
它每次拿到额度就采样，发现数值骤降就记为一次真实重置，攒够样本后自动校准口径。
在「额度守护」页底部可以看到当前结论是「待确认」还是「已确认，依据 N 次实测」。
系统时区与实际所在地不一致的话，那里还能一键改刷新时区，**不用重启**。

**Q：注册时取不到验证码？**
按顺序排查：① `docs/DEPLOYMENT.md` 里的三条 `curl` 是否全通；
② `dig MX 你的域名.com` 看 MX 是否生效；③ Catch-All 规则的 Action 是不是 **Send to Worker**；
④ 验证码邮件可能被判垃圾，去邮箱原始内容里翻一下。

**Q：中国大陆自建会踩 25 端口的坑吗？**
按本文的 Cloudflare 方案**不会** —— 收信只需要 MX 记录指向 Cloudflare，
你自己从不主动发起 SMTP 连接。只有「自建邮局」（Mailu / Poste.io 之类）才会踩到
国内云厂商默认封禁 25 出方向的问题。

**Q：换台电脑怎么办？**
```bash
# 旧机器导出
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --export-full-bundle
# 新机器导入（按邮箱去重，已有账号不会重复添加）
/Applications/TypelessSwitchboard.app/Contents/MacOS/TypelessSwitchboard --import-bundle <文件路径>
```
密码在 macOS Keychain、登录态与设备身份绑定，这两样要在新机器上重建 ——
这是 Typeless 服务端的限制，绕不过去。

**Q：会不会把我正在用的号弄丢？**
不会。只有浏览器结果明确证明注册完成（进到 Dashboard / 成功页）才会切换，
否则新号保留为「待兜底确认」，**旧账号状态不变**。

**Q：密码安全吗？**
强密码只写进 macOS Keychain，账号池里只存一句「已保存到 Keychain」的提示。
生成的自动化脚本不含明文密码，密码经进程环境变量注入。

---

## 参与贡献

欢迎提 Issue 和 PR。动手前请注意：

- 改动**必须**跑通 `swift run OperationalFeatureChecks`（当前 451 条断言）与
  `./scripts/test-browser-automation-smoke.sh`
- 不要在本仓库提交任何真实账号、密码、API Key 或 `store.json`
- 涉及 Typeless 客户端内部行为的改动，请在描述里说明**是怎么验证的** ——
  这个项目吃过「以为对了其实没验证」的亏

相关文档：

- [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) —— 从零部署
- [docs/AUTOMATION.md](docs/AUTOMATION.md) —— 一键换号每一步的细节
- [docs/cross-platform-compatibility.md](docs/cross-platform-compatibility.md) —— 跨平台兼容矩阵
- [CHANGELOG.md](CHANGELOG.md) —— 版本记录

---

## 许可

[MIT](LICENSE)。你可以自由使用、修改、分发，包括商用。

Typeless 是第三方产品，本项目与之无隶属关系。请遵守 Typeless 自身的
[服务条款](https://www.typeless.com/terms)。批量注册多账号存在被限制的风险，请自行判断。
