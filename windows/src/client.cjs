'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { spawn, execFile } = require('node:child_process');
const { promisify } = require('node:util');
const { atomicWrite } = require('./repository.cjs');
const execFileAsync = promisify(execFile);
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function validateTarget(target, executable, port) {
  const root = pathToFileURL(path.join(path.dirname(executable), 'resources', 'app.asar')).href.toLowerCase() + '/';
  if (!target.url.toLowerCase().startsWith(root)) throw new Error('调试页面不属于已配置的 Typeless 安装目录');
  const socket = new URL(target.webSocketDebuggerUrl);
  if (socket.protocol !== 'ws:' || !['127.0.0.1', 'localhost', '[::1]'].includes(socket.hostname) || Number(socket.port) !== port) {
    throw new Error('拒绝连接非本机 Typeless 调试地址');
  }
}

class TypelessClient {
  constructor(profile, codec, cdp) {
    this.profile = profile;
    this.codec = codec;
    this.cdp = cdp;
    this.port = 9333;
  }

  requireInstalled() {
    if (!fs.existsSync(this.profile.executable)) throw new Error(`未找到 Typeless：${this.profile.executable}`);
  }

  async launch() {
    this.requireInstalled();
    const env = { ...process.env };
    delete env.ELECTRON_RUN_AS_NODE;
    const child = spawn(this.profile.executable, [`--remote-debugging-address=127.0.0.1`, `--remote-debugging-port=${this.port}`],
      { detached: true, stdio: 'ignore', env, windowsHide: true });
    await new Promise((resolve, reject) => { child.once('spawn', resolve); child.once('error', reject); });
    child.unref();
  }

  async stop() {
    // Encoded, constant PowerShell program; never interpolate user-controlled paths.
    const script = "$ErrorActionPreference='Stop'; $items=@(Get-Process -Name Typeless -ErrorAction SilentlyContinue); foreach($p in $items){ if(!$p.Path -or $p.Path -ne $env:TYPELESS_EXPECTED_EXE){throw 'A Typeless process has an unexpected executable path'}; Stop-Process -Id $p.Id -Force -ErrorAction Stop; if(!$p.WaitForExit(10000)){throw 'Typeless did not stop'} }";
    await execFileAsync('powershell.exe', ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')],
      { windowsHide: true, timeout: 30_000, env: { ...process.env, TYPELESS_EXPECTED_EXE: this.profile.executable } });
  }

  capture() {
    this.requireInstalled();
    return this.codec.decodeSession(fs.readFileSync(this.profile.userDataFile), 'win32', 'x64');
  }

  async target() {
    this.requireInstalled();
    const base = `http://127.0.0.1:${this.port}`;
    let version;
    try { version = await this.cdp.fetchJSON(`${base}/json/version`, 1500); }
    catch {
      await this.launch();
      const deadline = Date.now() + 15_000;
      while (!version && Date.now() < deadline) {
        await wait(750);
        try { version = await this.cdp.fetchJSON(`${base}/json/version`, 1500); } catch { /* bounded startup readiness */ }
      }
    }
    if (!version) throw new Error('Typeless 未开放调试端口，请先退出 Typeless 再通过本应用打开');
    if (!/Electron|Typeless/.test(version['User-Agent'] || '')) throw new Error('调试端口不是 Typeless Electron 客户端');
    const target = this.cdp.pickTarget(await this.cdp.fetchJSON(`${base}/json/list`, 5000));
    if (!target) throw new Error('Typeless 没有可用的渲染页面');
    validateTarget(target, this.profile.executable, this.port);
    return target;
  }

  async readQuota() {
    const target = await this.target();
    const data = JSON.parse(await this.cdp.evaluate(target.webSocketDebuggerUrl, this.cdp.PROBE_EXPRESSION, 15_000));
    if (!data.ok) throw new Error('Typeless 未返回额度；客户端可能已登出或模块格式已变化');
    return { email: data.email, used: data.used, limit: data.limit };
  }

  async verifyEmail(expected) {
    const target = await this.target();
    const expression = "(async () => { const auth = await window.ipcRenderer.invoke('auth:get-current'); return typeof auth?.email === 'string' ? auth.email : ''; })()";
    const email = await this.cdp.evaluate(target.webSocketDebuggerUrl, expression, 10_000);
    if (typeof email !== 'string' || email.toLowerCase() !== expected.toLowerCase()) throw new Error('Typeless 未确认目标账号登录，已拒绝标记切换成功');
  }

  async switchSession(repository, id) {
    const { account, rawJson } = repository.session(id);
    this.requireInstalled();
    const original = fs.existsSync(this.profile.userDataFile) ? fs.readFileSync(this.profile.userDataFile) : null;
    if (!original) throw new Error('请先登录 Typeless 并捕获当前会话，之后才可切换');
    // Prove rollback data is decodable before stopping or changing anything.
    this.codec.decodeSession(original, 'win32', 'x64');
    await this.stop();
    // Client shutdown may flush refreshed credentials: take the final version.
    const rollback = fs.readFileSync(this.profile.userDataFile);
    this.codec.decodeSession(rollback, 'win32', 'x64');
    repository.backupSession(rollback);
    try {
      atomicWrite(this.profile.userDataFile, this.codec.encodeSession(rawJson, 'win32', 'x64'));
      await this.launch();
      await wait(3000);
      await this.verifyEmail(account.email);
      const updated = this.capture();
      if (updated.credentials.email.toLowerCase() !== account.email.toLowerCase()) throw new Error('落盘会话邮箱与目标账号不一致');
      repository.importSession(updated.rawJson, true);
      return account.email;
    } catch (error) {
      try {
        await this.stop();
        atomicWrite(this.profile.userDataFile, rollback);
        await this.launch();
      } catch (restoreError) {
        throw new Error(`切换失败且恢复失败；请停止自动守护，并从本地 DPAPI 备份恢复。原因：${restoreError.message}`, { cause: error });
      }
      throw new Error('切换未通过客户端邮箱验证，已恢复原会话；账号库未标记切换成功', { cause: error });
    }
  }
}

module.exports = { TypelessClient, validateTarget };
