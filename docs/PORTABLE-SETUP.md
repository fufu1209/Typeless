# 换电脑 / 新 Mac 部署（可移植性说明）

这套代码不依赖某一台机器：没有写死本机用户名、订阅 token、邮箱或账号数据。
换机后按下面步骤重新装一遍即可使用，旧机器的账号池可以用「配置包」迁移。

## 1. 前置条件（macOS 13+）

| 依赖 | 是否必须 | 说明 |
|---|---|---|
| Xcode 命令行工具（Swift 6） | 必须 | 没有完整 Xcode 时 `scripts/lib-sdk-fallback.sh` 会自动回退到可编译的 SDK |
| Node.js 18+ / npm | 自动注册需要 | App 首次注册时会自动准备 Playwright；也可以用 `TYPELESS_AUTOMATION_*` 环境变量自定义路径 |
| Google Chrome | 推荐 | Playwright 自带 Chromium 不在/下载失败时自动回退系统 Chrome |
| mihomo | 可选 | 每号独立出口需要：`brew install mihomo`；不装时自动跳过出口隔离，其他功能正常 |
| FlClash | 可选 | 独立出口可只读复用其节点配置；不装 FlClash 也可以，直接在 App「独立出口」页填订阅链接 |

## 2. 安装

```bash
git clone https://github.com/fufu1209/Typeless.git
cd Typeless
./scripts/create-signing-identity.sh   # 建议：固定签名，避免每次重装都弹钥匙串授权
./scripts/build-app.sh --install       # 构建并安装到 /Applications/TypelessSwitchboard.app
open /Applications/TypelessSwitchboard.app
```

首次打开后在界面里按顺序配置：

1. **自检排障** 页：按提示授予辅助功能 / 自动化 / 屏幕录制（可选）等权限，点「一键自检」。
2. **注册与邮箱** 页：填入你自己的 MoeMail 服务地址与 API Key（只保存在 macOS Keychain），
   点「同步域名」「读取列表」导入邮箱。
3. **独立出口** 页：粘贴你的 Clash 订阅链接 →「保存并更新订阅」。
   会自动拉取节点、延迟测速并把健康节点随机分配给活跃账号（不需要手动启动，开机守护会每分钟巡检）。
   可选：若在线订阅不可达，会优先用 FlClash 同 token 的同步域名/本地缓存/当前配置兜底。
4. **额度守护** 页：确认「开机插件」已安装并运行（每 1 分钟巡检一次）。
5. 正常登录一次 Typeless，App 会自动 CDP 直读额度。

## 3. 旧电脑的账号池如何迁移

- 旧机执行 `TypelessSwitchboard --export-full-bundle`（导出含真实邮箱与设置，但不含密码 / API Key / 会话缓存），
  或退出 App 后直接复制 `~/Library/Application Support/TypelessSwitchboard/` 整个目录到新机同位置。
- 新机执行 `TypelessSwitchboard --import-bundle <文件>`，或在 App「号池 → 账号池工具」导入 JSON。
- 密码在 macOS Keychain、登录会话与设备身份绑定：换机后每个号需要重新登录一次（或在 App 里修复登录/读取）。
- 订阅链接、MoeMail API Key 需要在新机重新填一次（属于私密凭证，不会随公开仓库或配置包分发）。
- 建议在新机执行 `TypelessSwitchboard --health` 和 `--egress-check` 自检：
  - `--health`：版本、CDP 直读、LaunchAgent、账号数、3 天试用状态、独立出口状态
  - `--egress-check`：确保出口层运行、分配节点、实测当前账号出口 IP

## 4. 哪些东西不会进 GitHub

仓库是 public，只包含代码、默认配置与文档模板。以下私有数据只留在本机
`~/Library/Application Support/TypelessSwitchboard/` 与 Keychain，换机需要重新配置：

- Clash 订阅链接与节点凭据（`Egress/subscription.yaml`、`settings.egressSubscriptionURL`）
- MoeMail API Key / 域名 / 邮箱
- 账号列表、邮箱地址、密码、桌面会话 payload（`store.json`）
- Playwright 浏览器 profile、自动化脚本与失败截图

## 5. 常见问题

- **没有 mihomo 时**：独立出口页会提示 `未找到 mihomo（brew install mihomo）`，其余功能不受影响。
- **没有 FlClash 配置时**：只要填了订阅链接就能用；没填订阅也没有 FlClash 时，注册仍能正常走系统网络。
- **LaunchAgent 不运行**：在「额度守护」页点「安装/更新开机插件」，或运行 `./scripts/install-quota-guard.sh`。
- **自检脚本**：`OperationalFeatureChecks`、`test-operational-features.sh`、`test-browser-automation-smoke.sh` 均只依赖仓库内代码与本机 Node/npm。
