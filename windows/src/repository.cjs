'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { randomUUID } = require('node:crypto');

function atomicWrite(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const temporary = `${file}.${randomUUID()}.tmp`;
  try {
    fs.writeFileSync(temporary, data, { flag: 'wx', mode: 0o600 });
    fs.renameSync(temporary, file);
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

function validateSettings(value) {
  if (!value || typeof value !== 'object') throw new Error('设置格式错误');
  const threshold = value.threshold;
  if (!Number.isInteger(threshold) || threshold < 1 || threshold > 1_000_000) {
    throw new Error('额度阈值必须为 1 到 1,000,000 的整数');
  }
  let moeMailBaseURL = '';
  if (value.moeMailBaseURL) {
    const url = new URL(value.moeMailBaseURL);
    const local = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
    if (url.protocol !== 'https:' && !(local && url.protocol === 'http:')) {
      throw new Error('MoeMail 必须使用 HTTPS；仅本机服务允许 HTTP');
    }
    if (url.username || url.password) throw new Error('请勿在服务地址中包含凭据');
    moeMailBaseURL = url.origin;
  }
  return { threshold, autoSwitch: value.autoSwitch === true, moeMailBaseURL };
}

class Repository {
  constructor(directory, safeStorage, codec) {
    this.directory = directory;
    this.file = path.join(directory, 'vault.json');
    this.safeStorage = safeStorage;
    this.codec = codec;
    this.state = { version: 1, settings: { threshold: 120, autoSwitch: false, moeMailBaseURL: '' }, accounts: [], activeAccountId: null };
  }

  load() {
    if (!fs.existsSync(this.file)) return;
    const state = JSON.parse(fs.readFileSync(this.file, 'utf8'));
    if (state.version !== 1 || !Array.isArray(state.accounts)) throw new Error('本地账号库格式不受支持，未覆盖原文件');
    state.settings = validateSettings(state.settings);
    const ids = new Set();
    const emails = new Set();
    for (const account of state.accounts) {
      if (typeof account.id !== 'string' || typeof account.email !== 'string' || typeof account.sessionCipher !== 'string' ||
          ids.has(account.id) || emails.has(account.email.toLowerCase())) throw new Error('本地账号库包含无效或重复记录');
      ids.add(account.id);
      emails.add(account.email.toLowerCase());
    }
    this.state = state;
  }

  commit(next) {
    atomicWrite(this.file, JSON.stringify(next, null, 2));
    this.state = next;
  }

  encryptionAvailable() { return this.safeStorage.isEncryptionAvailable(); }

  encrypt(text) {
    if (!this.encryptionAvailable()) throw new Error('Windows DPAPI 不可用，拒绝以明文保存凭据');
    return this.safeStorage.encryptString(text).toString('base64');
  }

  decrypt(cipher) {
    if (!this.encryptionAvailable()) throw new Error('Windows DPAPI 不可用，无法解密凭据');
    return this.safeStorage.decryptString(Buffer.from(cipher, 'base64'));
  }

  publicState() {
    return {
      settings: { ...this.state.settings },
      activeAccountId: this.state.activeAccountId,
      accounts: this.state.accounts.map(({ sessionCipher: _session, ...account }) => ({ ...account, hasSession: true })),
      hasApiKey: Boolean(this.state.apiKeyCipher),
      secureStorageAvailable: this.encryptionAvailable()
    };
  }

  saveSettings(settings) {
    this.commit({ ...this.state, settings: validateSettings(settings) });
  }

  saveMailSettings(baseURL, apiKey) {
    const settings = validateSettings({ ...this.state.settings, moeMailBaseURL: baseURL });
    this.commit({ ...this.state, settings, apiKeyCipher: this.encrypt(apiKey) });
  }

  apiKey() { return this.state.apiKeyCipher ? this.decrypt(this.state.apiKeyCipher) : ''; }

  importSession(rawJson, active = false) {
    const credentials = this.codec.parseSession(rawJson);
    const email = credentials.email.trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new Error('会话邮箱格式错误');
    const existing = this.state.accounts.find((item) => item.email.toLowerCase() === email);
    const account = {
      id: existing?.id || randomUUID(), name: email.split('@')[0], email,
      usedCharacters: existing?.usedCharacters ?? null,
      weeklyLimit: existing?.weeklyLimit ?? null,
      lastQuotaSyncAt: existing?.lastQuotaSyncAt ?? null,
      status: existing?.status || 'available',
      importedAt: existing?.importedAt || new Date().toISOString(),
      sessionCipher: this.encrypt(rawJson)
    };
    const accounts = this.state.accounts.filter((item) => item.id !== account.id).concat(account);
    this.commit({ ...this.state, accounts, activeAccountId: active ? account.id : this.state.activeAccountId });
    return account;
  }

  session(id) {
    const account = this.state.accounts.find((item) => item.id === id);
    if (!account) throw new Error('找不到目标账号');
    const rawJson = this.decrypt(account.sessionCipher);
    const credentials = this.codec.parseSession(rawJson);
    if (credentials.email.toLowerCase() !== account.email.toLowerCase()) throw new Error('会话与账号邮箱不一致');
    return { account, rawJson, credentials };
  }

  removeAccount(id) {
    if (id === this.state.activeAccountId) throw new Error('请先切换账号，再删除当前账号');
    if (!this.state.accounts.some((item) => item.id === id)) throw new Error('找不到目标账号');
    this.commit({ ...this.state, accounts: this.state.accounts.filter((item) => item.id !== id) });
  }

  applyQuota(quota) {
    if (typeof quota.email !== 'string' || !quota.email || !Number.isSafeInteger(quota.used) || quota.used < 0 ||
        !Number.isSafeInteger(quota.limit) || quota.limit <= 0) throw new Error('客户端返回的额度数据不完整，未更新账号库');
    const current = this.state.accounts.find((item) => item.email.toLowerCase() === quota.email.toLowerCase());
    if (!current) throw new Error('客户端当前邮箱尚未加入账号池，请先捕获当前会话');
    const account = { ...current, usedCharacters: quota.used, weeklyLimit: quota.limit,
      lastQuotaSyncAt: new Date().toISOString(), status: quota.limit - quota.used < this.state.settings.threshold ? 'nearlySpent' : 'available' };
    this.commit({ ...this.state, activeAccountId: account.id, accounts: this.state.accounts.map((item) => item.id === account.id ? account : item) });
    return { ...quota, remaining: Math.max(0, quota.limit - quota.used) };
  }

  candidate(now = Date.now()) {
    return this.state.accounts.filter((item) => item.id !== this.state.activeAccountId && item.status === 'available' &&
      item.weeklyLimit - item.usedCharacters >= this.state.settings.threshold && item.lastQuotaSyncAt &&
      now >= Date.parse(item.lastQuotaSyncAt) && now - Date.parse(item.lastQuotaSyncAt) < 24 * 60 * 60 * 1000)
      .sort((a, b) => (b.weeklyLimit - b.usedCharacters) - (a.weeklyLimit - a.usedCharacters))[0];
  }

  backupSession(data) {
    const filename = path.join(this.directory, 'backups', `${Date.now()}-${randomUUID()}.dpapi`);
    atomicWrite(filename, this.encrypt(data.toString('base64')));
    return filename;
  }
}

module.exports = { Repository, atomicWrite, validateSettings };
