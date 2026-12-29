# VIP 自动运营（会员连续覆盖 + 每号独立出口）

这份文档说明 v4.x 起「不用管、一直有 3 天 Pro 会员号用、注册与浏览器会话每号独立出口 IP」
的完整设计、配置项和自动启动方式。

> 私有凭证（订阅 token、MoeMail API Key、邮箱、账号会话）只保存在本机
> `~/Library/Application Support/TypelessSwitchboard/` 与 macOS Keychain，
> **不会进入公开 GitHub 仓库**。

## 1. 会员号连续覆盖（3 天 Pro 试用轮换）

- 新注册的 Typeless 账号 = **3 天 Pro 试用**（23,333 字/周），到期后回落到免费档
  （2,000 字/周），继续留在号池做兜底。
- 当前会员号：剩余 <= 阈值（默认 200 字）→ 立刻切到试用备用号 / 免费号；
  试用到期前 **2 小时** 且存在「到期时间比当前晚 1 小时以上」的试用备用号 → 提前切换；
  免费档时只要池里有试用号 → 直接切回试用号。
- 切换时总是优先 **到期最晚** 的试用号（保证一次切换撑最久）；过期会员号不会被删除，
  自动落到免费号池继续轮换。
- 会员备用号（热备）：当前试用剩余 <= **6 小时**、或当前额度接近阈值、或当前不是试用号时，
  守护自动在后台**无声注册** 1 个新的试用号（不重启 Typeless、不切当前账号、不碰 Chrome），
  新号从注册那一刻起有完整 3 天试用，所以覆盖自然向后延续。
- 注册失败有指数退避（5→60 分钟），不会疯狂消耗邮箱；失败不会动当前账号。

## 2. 每号独立出口（浏览器链路 IP 隔离）

- 独立 `mihomo` 进程（本工具自己的目录 `Egress/`，绑定物理网卡，**不修改 FlClash**，
  也不改系统代理），从订阅/FlClash 节点生成固定端口：
  `127.0.0.1:18200+i` → 第 i 个节点。
- 账号字段 `egressNode` 固定绑定一个节点；Playwright 注册脚本与「打开账号浏览器会话」都注入
  `proxy = socks5://127.0.0.1:<port>`（注册脚本已实测带 proxy 且 `node --check` 通过）。
- 更新订阅时自动做节点延迟测速（mihomo 控制器 `/proxies/<node>/delay`），只把健康节点
  **随机分配**给活跃账号（当前号 > 试用号 > 可用号，每号不重复）；节点不足时回收低优先级账号节点。
- 订阅可在 App「独立出口 → 代理订阅」里粘贴 Clash 订阅链接并保存；在线拉取失败时自动：
  ① 用 FlClash 数据库里**同 token** 的同步域名再拉一次；② FlClash 本地订阅缓存；
  ③ FlClash 当前配置（只读）。
- 已知限制：Typeless 2.18.0 桌面端会在会话层覆盖 `--proxy-server`（死端口验证仍可联网），
  所以桌面端本体实际出口仍跟随 FlClash 全局节点；每号独立 IP 目前对**浏览器注册/会话**生效。
- 运行中若出现多个 mihomo：已用跨进程锁 + 启动前清理全部同配置旧实例修复，保证单实例。

## 3. 自动启动 / 不需手动开启

- 安装包时写入 LaunchAgent（`~/Library/LaunchAgents/local.typeless.switchboard.quota-guard.plist`），
  开机登录后每 **1 分钟** 执行一次 `TypelessSwitchboard --daemon-check`。
- 守护每轮都会：确保出口层运行（不在则启动/按配置重建）→ CDP 直读额度 →
  判断是否换号 / 补热备 → 写日志。
- GUI 启动时也会确保出口层在运行；安装 LaunchAgent 后 App 内循环守护会被自动关闭
  （避免双开轮询），因此侧栏显示「App 内守护未开 / 开机守护运行中」是正常状态。
- 常用自检命令：
  - `TypelessSwitchboard --health`（版本、额度、试用状态、出口状态）
  - `TypelessSwitchboard --egress-check`（确保出口层 + 实测当前账号出口 IP）
  - `TypelessSwitchboard --silent-register`（真实无声注册端到端自检）
  - `TypelessSwitchboard --egress-subscribe <url>`（保存并应用订阅链接）

## 4. 本机配置项（store.json → settings）

| 键 | 默认 | 说明 |
|---|---|---|
| `isAutoRotateEnabled` | false（装 LaunchAgent 后强制 false） | App 内循环；有 LaunchAgent 时不需要 |
| `autoRotateCheckIntervalMinutes` | 1 | LaunchAgent 巡检间隔（分钟） |
| `autoRotateRemainingThreshold` | 200 | 剩余 <= 阈值时按量换号/补热备 |
| `autoCreateWhenPoolEmpty` | true | 没有可用号/热备时自动注册 |
| `hotSpareTargetCount` | 1 | 目标「新鲜会员备用号」数量 |
| `isCDPQuotaEnabled` / `cdpQuotaPort` | true / 9333 | CDP 直读额度（秒级、不占屏录） |
| `egressSubscriptionURL` | 空 | Clash 订阅链接（仅存本机） |

出口层文件位于 `~/Library/Application Support/TypelessSwitchboard/Egress/`：
`subscription.yaml`（订阅缓存）、`subscription-meta.json`、`config.yaml`、`ports.json`、
`health.json`、`mihomo.pid`、`mihomo.log`。

## 5. 为什么不会影响正常使用

- 不修改 FlClash 的配置/节点/模式；不切换系统代理；不接管你的日常流量。
- 无声注册只在独立 Playwright profile 里进行（不退出/不重启 Typeless、不切 Chrome）。
- 换号沿用既有的无感注入（写入会话 + 重置设备身份 + 后台拉起），只在额度用完或
  试用到期前 2 小时发生；过期号留池兜底，不会没有号可用。
