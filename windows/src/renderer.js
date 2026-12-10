'use strict';

const titles = {
  accounts: ['账号池', '自动切换到仍有额度的 Typeless 账号'],
  settings: ['连接设置', '额度守护与 MoeMail 邮箱服务'],
  diagnostics: ['自检排障', 'Windows 客户端、凭据和本地数据状态']
};
let state;
let toastTimer;
const $ = (selector) => document.querySelector(selector);

function toast(message, error = false) {
  const element = $('#toast');
  element.textContent = message;
  element.classList.toggle('error', error);
  element.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => element.classList.remove('show'), 4000);
}
function formatNumber(value) { return new Intl.NumberFormat('zh-CN').format(Number(value) || 0); }
function setBusy(value) {
  document.querySelectorAll('button').forEach((button) => { button.disabled = value; });
  document.body.classList.toggle('busy', value);
}
function render(next) {
  state = next;
  const accounts = next.accounts || [];
  $('#totalCount').textContent = accounts.length;
  $('#usableCount').textContent = accounts.filter((item) => ['available', 'nearlySpent'].includes(item.status) && item.hasSession).length;
  $('#monitorState').textContent = next.settings.autoSwitch ? '运行中' : '已关闭';
  $('#secureStorage').textContent = next.secureStorageAvailable ? 'DPAPI 加密可用' : 'Windows 加密存储不可用';
  $('#secureStorage').className = next.secureStorageAvailable ? 'quota-good' : '';
  $('#typelessPath').textContent = next.typelessPath || next.profile.executable;
  $('#threshold').value = next.settings.threshold || 120;
  $('#autoSwitch').checked = next.settings.autoSwitch === true;
  $('#moemailURL').value = next.settings.moeMailBaseURL || '';
  const active = accounts.find((item) => item.id === next.activeAccountId);
  $('#remainingCount').textContent = active?.weeklyLimit ? formatNumber(Math.max(0, active.weeklyLimit - active.usedCharacters)) : '—';
  renderAccounts();
}
function emptyState(container, query) {
  const wrapper = document.createElement('div');
  wrapper.className = 'empty';
  const icon = document.createElement('div');
  icon.className = 'empty-icon';
  icon.textContent = '◎';
  const heading = document.createElement('h2');
  heading.textContent = query ? '没有匹配账号' : '还没有账号';
  const description = document.createElement('p');
  description.textContent = query ? '请调整搜索词。' : '从 Typeless 导出登录会话 JSON 后导入，账号会加密保存到当前 Windows 用户配置。';
  wrapper.append(icon, heading, description);
  if (!query) {
    const button = document.createElement('button');
    button.className = 'primary';
    button.textContent = '导入第一个会话';
    button.addEventListener('click', importSession);
    wrapper.append(button);
  }
  container.replaceChildren(wrapper);
}
function textElement(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  element.textContent = text;
  return element;
}
function renderAccount(account) {
  const active = state.activeAccountId === account.id;
  const limit = Number(account.weeklyLimit) || 0;
  const used = Number(account.usedCharacters) || 0;
  const remaining = Math.max(limit - used, 0);
  const root = document.createElement('article');
  root.className = 'account';
  const details = document.createElement('div');
  const top = document.createElement('div');
  top.className = 'account-top';
  top.append(textElement('h3', '', account.name || account.email));
  const badge = textElement('span', 'badge', active ? '当前账号' : account.status === 'paused' ? '已暂停' : account.status === 'nearlySpent' ? '额度偏低' : '可用');
  if (active) badge.classList.add('active');
  else if (account.status === 'paused') badge.classList.add('paused');
  else if (account.status === 'nearlySpent') badge.classList.add('nearly');
  top.append(badge);
  details.append(top, textElement('div', 'account-meta', `${account.email} · ${account.lastQuotaSyncAt ? `同步于 ${new Date(account.lastQuotaSyncAt).toLocaleString()}` : `添加于 ${new Date(account.importedAt).toLocaleDateString()}`}`));
  const progress = document.createElement('div');
  progress.className = 'account-progress';
  const label = document.createElement('div');
  label.className = 'progress-label';
  label.append(textElement('span', '', '本周用量'), textElement('span', '', limit ? `${formatNumber(used)} / ${formatNumber(limit)} · 剩余 ${formatNumber(remaining)}` : '尚未同步'));
  const track = document.createElement('div');
  track.className = 'progress';
  const bar = document.createElement('span');
  bar.style.width = `${limit ? Math.min(100, used / limit * 100) : 0}%`;
  if (account.status === 'nearlySpent') bar.classList.add('warn');
  track.append(bar);
  progress.append(label, track);
  details.append(progress);
  const actions = document.createElement('div');
  actions.className = 'account-actions';
  if (!active) {
    const switchButton = textElement('button', 'icon-btn', '切换');
    switchButton.title = '切换到此账号';
    switchButton.setAttribute('aria-label', switchButton.title);
    switchButton.addEventListener('click', () => confirmSwitch(account.id));
    actions.append(switchButton);
  }
  const removeButton = textElement('button', 'icon-btn danger', '删除');
  removeButton.title = '删除账号及本地会话';
  removeButton.setAttribute('aria-label', '删除账号');
  removeButton.addEventListener('click', () => removeAccount(account.id));
  actions.append(removeButton);
  root.append(details, actions);
  return root;
}
function renderAccounts() {
  if (!state) return;
  const query = $('#search').value.trim().toLowerCase();
  const accounts = state.accounts.filter((item) => !query || `${item.email} ${item.name}`.toLowerCase().includes(query));
  if (!accounts.length) {
    emptyState($('#accountList'), query);
    return;
  }
  $('#accountList').replaceChildren(...accounts.map(renderAccount));
}
async function run(button, operation, successMessage) {
  if (button) button.disabled = true;
  try {
    const result = await operation();
    if (successMessage) toast(typeof successMessage === 'function' ? successMessage(result) : successMessage);
    return result;
  } catch (error) { toast(error.message || String(error), true); return null; }
  finally { if (button) button.disabled = false; }
}
async function importSession() {
  const email = await run($('#importSession'), () => window.switchboard.importSession());
  if (email) toast(`已导入 ${email}。`);
}
async function confirmSwitch(id) {
  const account = state.accounts.find((item) => item.id === id);
  if (!account) return;
  const result = await run(null, () => window.switchboard.switchAccount(id));
  if (result) toast(`已通过客户端邮箱验证，切换到 ${result.email}。`);
}
async function removeAccount(id) {
  const account = state.accounts.find((item) => item.id === id);
  if (!account || !window.confirm(`删除 ${account.email} 的本地会话备份和账号记录？`)) return;
  const ok = await run(null, () => window.switchboard.removeAccount(id));
  if (ok) toast('账号和本地会话备份已删除。');
}

$('#importSession').addEventListener('click', importSession);
$('#captureSession').addEventListener('click', (event) => run(event.currentTarget, () => window.switchboard.captureSession(), (email) => `已安全保存当前会话：${email}。`));
$('#search').addEventListener('input', renderAccounts);
$('#openTypeless').addEventListener('click', (event) => run(event.currentTarget, () => window.switchboard.openTypeless(), '正在打开 Typeless。'));
$('#refreshQuota').addEventListener('click', async (event) => {
  const result = await run(event.currentTarget, () => window.switchboard.refreshQuota());
  if (result) {
    state.lastQuota = result;
    $('#remainingCount').textContent = formatNumber(result.remaining);
    renderAccounts();
    toast(`本周已用 ${formatNumber(result.used)} / ${formatNumber(result.limit)}，剩余 ${formatNumber(result.remaining)}。`);
  }
});
$('#saveSettings').addEventListener('click', async (event) => {
  const result = await run(event.currentTarget, () => window.switchboard.saveSettings({ threshold: Number($('#threshold').value), autoSwitch: $('#autoSwitch').checked, moeMailBaseURL: $('#moemailURL').value }), '设置已保存。');
  if (result) render(await window.switchboard.getState());
});
$('#verifyMail').addEventListener('click', async (event) => {
  const ok = await run(event.currentTarget, () => window.switchboard.verifyMoeMail({ baseURL: $('#moemailURL').value, apiKey: $('#moemailKey').value }), 'MoeMail 连接成功，设置和 API Key 已保存。');
  if (ok) $('#moemailKey').value = '';
});
$('#revealData').addEventListener('click', (event) => run(event.currentTarget, () => window.switchboard.revealData()));
$('#emptyImport').addEventListener('click', importSession);
document.querySelectorAll('.nav').forEach((button) => button.addEventListener('click', () => {
  document.querySelectorAll('.nav').forEach((item) => item.classList.toggle('active', item === button));
  document.querySelectorAll('.page').forEach((item) => item.classList.toggle('active', item.id === button.dataset.page));
  [$('#pageTitle').textContent, $('#pageSubtitle').textContent] = titles[button.dataset.page];
}));
window.switchboard.onState(render);
window.switchboard.onStatus((status) => {
  $('#trayStatus').textContent = status.message;
  if (status.message !== '准备就绪') toast(status.message, status.type === 'error');
  setBusy(status.busy === true);
});
window.switchboard.getState().then(render).catch((error) => toast(error.message, true));
