'use strict';

const { app, BrowserWindow, Tray, Menu, ipcMain, safeStorage, shell, dialog, nativeImage } = require('electron');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { getWindowsProfile, findTypeless } = require('./platform.cjs');
const { Repository, validateSettings } = require('./repository.cjs');
const { TypelessClient } = require('./client.cjs');

const PRODUCT = 'Typeless Switchboard';
const PAGE = path.join(__dirname, 'index.html');
const PAGE_URL = pathToFileURL(PAGE).href;
const profile = getWindowsProfile();
let window;
let tray;
let repository;
let client;
let timer;
let busy = false;
let quitting = false;

// The smoke harness supplies an isolated Chromium data directory.
if (app.commandLine.hasSwitch('user-data-dir')) app.setPath('userData', path.resolve(app.commandLine.getSwitchValue('user-data-dir')));
const ownsLock = app.requestSingleInstanceLock();
if (!ownsLock) app.quit();

function sharedModule(name, developmentPath) {
  return require(app.isPackaged ? path.join(process.resourcesPath, 'shared', name) : developmentPath);
}
function publicState() {
  return { ...repository.publicState(), typelessPath: findTypeless(profile), profile: { executable: profile.executable } };
}
function publish() { if (window && !window.isDestroyed()) window.webContents.send('state', publicState()); }
function status(message, type = 'info') {
  if (window && !window.isDestroyed()) window.webContents.send('status', { message, type, busy });
  tray?.setToolTip(`${PRODUCT} — ${message}`.slice(0, 127));
}
async function exclusive(operation) {
  if (busy) throw new Error('已有任务运行中，请等待完成');
  busy = true;
  status('正在处理…');
  try { return await operation(); }
  finally { busy = false; publish(); status('准备就绪'); }
}
function register(channel, handler, writes = false) {
  ipcMain.handle(channel, async (event, value) => {
    if (!window || event.sender !== window.webContents || event.senderFrame !== window.webContents.mainFrame || event.senderFrame.url !== PAGE_URL) {
      throw new Error('拒绝不可信页面调用');
    }
    return writes ? exclusive(() => handler(value)) : handler(value);
  });
}
function showWindow() { window?.show(); window?.focus(); }
function createWindow() {
  window = new BrowserWindow({ width: 1200, height: 820, minWidth: 920, minHeight: 640, show: false,
    backgroundColor: '#f4f6f8', title: PRODUCT,
    webPreferences: { preload: path.join(__dirname, 'preload.cjs'), contextIsolation: true, nodeIntegration: false, sandbox: true } });
  window.removeMenu();
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (event) => event.preventDefault());
  window.webContents.session.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  window.webContents.session.setPermissionCheckHandler(() => false);
  window.once('ready-to-show', () => { showWindow(); publish(); });
  window.on('close', (event) => { if (!quitting) { event.preventDefault(); window.hide(); } });
  window.loadFile(PAGE).catch(() => { dialog.showErrorBox(PRODUCT, '界面资源无法加载'); quitting = true; app.quit(); });
}
function trayIcon() {
  const pixels = Buffer.alloc(16 * 16 * 4);
  for (let y = 0; y < 16; y++) {
    for (let x = 0; x < 16; x++) {
      const i = (y * 16 + x) * 4;
      const white = (y >= 3 && y <= 5 && x >= 3 && x <= 12) || (y >= 5 && y <= 12 && x >= 7 && x <= 9);
      pixels[i] = white ? 255 : 62;
      pixels[i + 1] = white ? 255 : 72;
      pixels[i + 2] = white ? 255 : 213;
      pixels[i + 3] = 255;
    }
  }
  return nativeImage.createFromBitmap(pixels, { width: 16, height: 16 });
}
async function captureSession() {
  const captured = client.capture();
  return repository.importSession(captured.rawJson, true).email;
}
async function refreshQuota() {
  const captured = client.capture();
  const quota = await client.readQuota();
  if (!quota.email || quota.email.toLowerCase() !== captured.credentials.email.toLowerCase()) throw new Error('渲染页面与本机会话邮箱不一致，未更新额度');
  repository.importSession(captured.rawJson, true);
  return repository.applyQuota(quota);
}
async function importSession() {
  const selection = await dialog.showOpenDialog(window, { title: '导入 Typeless 会话 JSON', properties: ['openFile'], filters: [{ name: 'JSON', extensions: ['json'] }] });
  if (selection.canceled) return null;
  const filename = selection.filePaths[0];
  if (fs.statSync(filename).size > 1024 * 1024) throw new Error('会话文件不能超过 1 MiB');
  const source = fs.readFileSync(filename, 'utf8');
  let value;
  try { value = JSON.parse(source); } catch { throw new Error('会话文件不是有效 JSON'); }
  const rawJson = typeof value?.rawJson === 'string' ? value.rawJson : source;
  return repository.importSession(rawJson).email;
}
async function verifyMail(config) {
  const settings = validateSettings({ ...repository.state.settings, moeMailBaseURL: String(config?.baseURL || '') });
  if (!settings.moeMailBaseURL) throw new Error('请填写 MoeMail 服务地址');
  const apiKey = String(config.apiKey || repository.apiKey()).trim();
  if (!apiKey) throw new Error('请填写 MoeMail API Key');
  const response = await fetch(new URL('/api/config', settings.moeMailBaseURL), {
    headers: { 'X-API-Key': apiKey }, redirect: 'error', signal: AbortSignal.timeout(10_000)
  });
  if (!response.ok) throw new Error(`MoeMail 返回 HTTP ${response.status}`);
  await response.json();
  repository.saveMailSettings(settings.moeMailBaseURL, apiKey);
  return true;
}
async function checkGuard() {
  if (busy || !repository.state.settings.autoSwitch) return;
  try {
    const message = await exclusive(async () => {
      const quota = await refreshQuota();
      if (quota.remaining >= repository.state.settings.threshold) return `当前剩余 ${quota.remaining} 字`;
      const candidate = repository.candidate();
      if (!candidate) return '额度不足，但没有额度足够且数据新鲜的备用账号；未执行切换';
      await client.switchSession(repository, candidate.id);
      return `已验证切换到 ${candidate.email}`;
    });
    status(message);
  } catch { status('额度守护检查失败，未根据陈旧额度换号；请打开窗口手动检查', 'error'); }
}
function setupIPC() {
  register('state:get', publicState);
  register('settings:save', (settings) => { repository.saveSettings(settings); return true; }, true);
  register('account:import-session', importSession, true);
  register('account:capture', captureSession, true);
  register('account:remove', (id) => { repository.removeAccount(id); return true; }, true);
  register('account:switch', async (id) => {
    if (id === repository.state.activeAccountId) throw new Error('目标账号已经是当前账号');
    const target = repository.session(id).account;
    const confirmation = await dialog.showMessageBox(window, { type: 'warning', title: '切换 Typeless 账号',
      message: `切换到 ${target.email}？`, detail: '将关闭 Typeless、备份当前会话并替换登录态。若客户端邮箱校验失败，将恢复原会话。',
      buttons: ['取消', '切换'], defaultId: 0, cancelId: 0 });
    if (confirmation.response !== 1) return null;
    return { email: await client.switchSession(repository, id) };
  }, true);
  register('quota:refresh', refreshQuota, true);
  register('moemail:verify', verifyMail, true);
  register('app:open-typeless', () => client.launch(), true);
  register('app:reveal-data', () => shell.openPath(repository.directory));
}

app.on('second-instance', showWindow);
app.on('before-quit', (event) => {
  if (busy) { event.preventDefault(); status('请等待当前操作完成再退出', 'error'); return; }
  quitting = true;
  clearInterval(timer);
});
if (ownsLock) app.whenReady().then(() => {
  if (process.platform !== 'win32' || process.arch !== 'x64') throw new Error('当前版本仅支持 Windows x64');
  const codec = sharedModule('session-codec.js', path.join(__dirname, '../../Sources/TypelessSwitchboard/Resources/session-codec.js'));
  const cdp = sharedModule('probe-quota-cdp.js', path.join(__dirname, '../../scripts/probe-quota-cdp.js'));
  repository = new Repository(app.getPath('userData'), safeStorage, codec);
  repository.load();
  client = new TypelessClient(profile, codec, cdp);
  setupIPC();
  createWindow();
  tray = new Tray(trayIcon());
  tray.setToolTip(PRODUCT);
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: '打开控制台', click: showWindow },
    { label: '检查额度', click: () => exclusive(refreshQuota).then((quota) => status(`当前剩余 ${quota.remaining} 字`)).catch(() => status('额度读取失败，请打开窗口检查', 'error')) },
    { type: 'separator' }, { label: '退出', click: () => app.quit() }
  ]));
  tray.on('double-click', showWindow);
  timer = setInterval(checkGuard, 60_000);
}).catch((error) => { dialog.showErrorBox(PRODUCT, `启动失败：${error.message}`); quitting = true; app.quit(); });
