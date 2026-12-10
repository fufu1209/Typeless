# Windows 桌面端（预览版）

本版本为 **Windows 10/11 x64** 提供 Electron 窗口和系统托盘。它是 Typeless 的账号管理工具，使用已登录的官方 Windows 客户端，不包含语音转写引擎。macOS 客户端继续独立使用 SwiftUI。

## 使用方法

安装官方 Typeless Windows x64 客户端，先登录一个已有账号。打开 Switchboard，点击「捕获当前会话」，再点击「刷新额度」。重复登录和捕获即可建立账号池，也可导入由本项目导出的会话 JSON。

手动切换需在原生对话框中确认。Switchboard 会关闭 Typeless、备份最终落盘的原会话、写入目标会话，然后重新启动客户端。**只有客户端通过 IPC 返回目标邮箱、且落盘会话邮箱一致，才记录切换成功**。验证失败会恢复原会话；若恢复也失败，会报告错误并保留加密备份。

「连接设置」中的后台守护默认关闭。开启后每 60 秒检查一次，低于阈值才考虑切换。候选账号必须有会话、上次观测仍有足够额度、观测时间在过去 24 小时以内；未知、陈旧或未来时间的额度不会作为切换依据。守护随托盘进程运行，退出程序后停止；当前没有开机启动或独立 Windows 服务。

MoeMail 页目前仅实现连接检查和 API Key 保存。**自动注册、验证码、热备注册、设备身份重置、Chrome 会话同步和 onboarding 自动化尚未移植**，本版本尚未达到 macOS 功能对等。设备账号数限制出现时需手动处理，不能依赖此预览版自动解除。

## 开发与构建

开发需要 Node.js 22.12+；安装后的应用自带 Electron，无需另装 Node.js。

```powershell
cd windows
npm ci
npm run check
npm test
npm run test:smoke
npm start
npm run build
node scripts/smoke.cjs --packaged
```

共享文件格式回归：在仓库根目录运行 `node --test Tests/SessionCodecChecks/session-codec.test.cjs`。

产物为 `windows/dist/TypelessSwitchboard-0.1.0-windows-x64.exe`。该安装包未签名，需发布者自行配置证书。开发冒烟和打包冒烟均使用临时用户目录，不读取已有账号库。

## 数据与系统边界

| 项目 | 位置或行为 |
|---|---|
| 官方客户端 | `%LOCALAPPDATA%\Programs\Typeless\Typeless.exe` |
| 官方会话 | `%APPDATA%\Typeless.exe\user-data.json` |
| Switchboard 账号库 | Electron `userData` 下的 `vault.json`，可从自检页打开 |
| API Key、账号会话 | `vault.json` 中使用 Windows DPAPI 加密；不会发到 renderer |
| 切换备份 | `userData\backups\*.dpapi`，保存经 DPAPI 加密的原始会话文件 |
| 额度访问 | 官方客户端自己的 DevTools 本地端口 `127.0.0.1:9333` |

本机 DevTools 端口可访问客户端执行上下文；只在可信的本地 Windows 用户环境中使用，不应转发或暴露端口。连接前会校验 WebSocket 为本机地址且页面属于预期 Typeless 安装目录，但这不能防御已能控制当前 Windows 用户进程的攻击者。

DPAPI 数据绑定当前 Windows 用户。不要把 `vault.json` 当成跨机器可恢复的明文备份。备份恢复需要在同一用户下通过 Electron `safeStorage.decryptString()` 解密 `.dpapi` 文本，得到 base64 后解码为原始 `user-data.json`，在 Typeless 完全退出后替换；当前未提供恢复界面。删除账号会删除账号库中的会话，已有切换备份仍保留供恢复。

## JSON 导入

支持直接导入 `{"userData":"<credentials JSON>"}`，或本项目本地会话读取工具输出的 `{"rawJson":"<完整 user-data JSON>"}`。内部 credentials 必须包含有效格式的 `email`、`user_id` 和 `access_token`。最大文件为 1 MiB；按邮箱去重，重新导入会更新原记录。

不要公开上传会话 JSON，其中含有登录令牌。导入后会转成 DPAPI 密文；客户端实际使用的会话文件仍遵循官方客户端原有格式。

## 验证范围

已在开发 Windows 环境执行单元测试、跨平台格式回归和 Electron 冒烟。冒烟覆盖界面加载、IPC、Windows DPAPI 加解密、设置保存、renderer 无 Node.js 访问，以及未安装 Typeless 时的错误处理。切换成功和失败恢复通过文件 fixture 与模拟客户端验证。

**本机没有安装官方 Typeless，因此真实账号登录、服务端额度读取、实际进程关闭/启动和真实会话交接仍未验证**。macOS 缺少 Swift 工具链，未执行 Swift 构建。预览版应在目标设备完成这些验收后再评估生产使用。

生产依赖审计无告警；构建工具链目前有 11 项中危传递依赖告警（glob/minimatch 等）。已通过 `tar@8.1.7` override 修复高危 tar 依赖，并验证构建。未使用 `npm audit fix --force` 降级构建工具。
