'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Repository, validateSettings } = require('../src/repository.cjs');
const { TypelessClient, validateTarget } = require('../src/client.cjs');
const codec = require('../../Sources/TypelessSwitchboard/Resources/session-codec.js');

function fakeStorage(available = true) {
  return {
    isEncryptionAvailable: () => available,
    encryptString: (value) => Buffer.from(`dpapi:${value}`, 'utf8'),
    decryptString: (value) => {
      const text = value.toString('utf8');
      assert.match(text, /^dpapi:/);
      return text.slice(6);
    }
  };
}
function raw(email) {
  return JSON.stringify({ userData: JSON.stringify({ email, user_id: `id-${email}`, access_token: 'access', refresh_token: 'refresh' }) });
}
function makeRepository(available = true) {
  return new Repository(fs.mkdtempSync(path.join(os.tmpdir(), 'typeless-switchboard-')), fakeStorage(available), codec);
}

test('repository encrypts credentials and exposes only account metadata', () => {
  const repository = makeRepository();
  const account = repository.importSession(raw('one@example.test'), true);
  assert.equal(account.email, 'one@example.test');
  assert.equal(repository.publicState().accounts[0].hasSession, true);
  assert.equal(JSON.stringify(repository.publicState()).includes('access'), false);
  assert.equal(repository.session(account.id).credentials.email, 'one@example.test');
  assert.throws(() => repository.removeAccount(account.id), /先切换账号/);
  repository.state.activeAccountId = null;
  repository.removeAccount(account.id);
  assert.equal(repository.state.accounts.length, 0);
});

test('repository updates an existing account rather than creating duplicates', () => {
  const repository = makeRepository();
  const first = repository.importSession(raw('one@example.test'));
  const second = repository.importSession(raw('ONE@example.test'));
  assert.equal(second.id, first.id);
  assert.equal(repository.state.accounts.length, 1);
});

test('repository refuses plaintext credentials when DPAPI is unavailable', () => {
  const repository = makeRepository(false);
  assert.throws(() => repository.importSession(raw('one@example.test')), /DPAPI/);
  assert.throws(() => repository.saveMailSettings('https://mail.example.test', 'key'), /DPAPI/);
});

test('settings accept HTTPS and local HTTP only', () => {
  assert.deepEqual(validateSettings({ threshold: 120, autoSwitch: true, moeMailBaseURL: 'https://mail.example.test/path' }), {
    threshold: 120, autoSwitch: true, moeMailBaseURL: 'https://mail.example.test'
  });
  assert.equal(validateSettings({ threshold: 120, autoSwitch: false, moeMailBaseURL: 'http://127.0.0.1:3000/' }).moeMailBaseURL, 'http://127.0.0.1:3000');
  assert.throws(() => validateSettings({ threshold: 0 }), /阈值/);
  assert.throws(() => validateSettings({ threshold: 120, moeMailBaseURL: 'http://mail.example.test' }), /HTTPS/);
  assert.throws(() => validateSettings({ threshold: 120, moeMailBaseURL: 'https://user:pass@mail.example.test' }), /凭据/);
});

test('quota updates only matching accounts and candidate data must be fresh', () => {
  const repository = makeRepository();
  const first = repository.importSession(raw('one@example.test'));
  const second = repository.importSession(raw('two@example.test'));
  repository.applyQuota({ email: first.email, used: 199, limit: 200 });
  repository.applyQuota({ email: second.email, used: 1, limit: 200 });
  assert.equal(repository.state.activeAccountId, second.id);
  assert.equal(repository.candidate(), undefined);
  repository.applyQuota({ email: first.email, used: 1, limit: 200 });
  repository.applyQuota({ email: second.email, used: 1, limit: 200 });
  assert.equal(repository.candidate().id, first.id);
  assert.equal(repository.candidate(Date.now() + 25 * 60 * 60 * 1000), undefined);
  assert.equal(repository.candidate(Date.now() - 60_000), undefined);
  assert.throws(() => repository.applyQuota({ email: 'missing@example.test', used: 1, limit: 200 }), /尚未加入/);
  assert.throws(() => repository.applyQuota({ email: second.email, used: -1, limit: 200 }), /数据不完整/);
});

test('CDP target must be a local page from the configured Typeless app', () => {
  const target = { url: 'file:///C:/Users/test/AppData/Local/Programs/Typeless/resources/app.asar/dist/renderer/hub.html', webSocketDebuggerUrl: 'ws://127.0.0.1:9333/devtools/page/1' };
  const executable = 'C:/Users/test/AppData/Local/Programs/Typeless/Typeless.exe';
  assert.doesNotThrow(() => validateTarget(target, executable, 9333));
  assert.throws(() => validateTarget({ ...target, url: 'file:///C:/evil/app.asar/hub.html' }, executable, 9333), /不属于/);
  assert.throws(() => validateTarget({ ...target, webSocketDebuggerUrl: 'ws://192.168.1.2:9333/devtools/page/1' }, executable, 9333), /本机/);
});

for (const succeeds of [true, false]) {
  test(`session handoff ${succeeds ? 'commits only after client verification' : 'restores original bytes after verification failure'}`, async () => {
    const repository = makeRepository();
    const old = repository.importSession(raw('old@example.test'), true);
    const target = repository.importSession(raw('target@example.test'));
    const executable = path.join(repository.directory, 'Typeless.exe');
    const userDataFile = path.join(repository.directory, 'client', 'user-data.json');
    fs.mkdirSync(path.dirname(userDataFile));
    fs.writeFileSync(executable, 'fixture');
    const original = codec.encodeSession(raw('old@example.test'), 'win32', 'x64');
    fs.writeFileSync(userDataFile, original);
    const client = new TypelessClient({ executable, userDataFile }, codec, {});
    let stops = 0;
    let launches = 0;
    client.stop = async () => { stops++; };
    client.launch = async () => { launches++; };
    client.verifyEmail = async (email) => {
      assert.equal(email, 'target@example.test');
      if (!succeeds) throw new Error('fixture verification failure');
    };
    if (succeeds) {
      assert.equal(await client.switchSession(repository, target.id), target.email);
      assert.equal(repository.state.activeAccountId, target.id);
      assert.equal(codec.decodeSession(fs.readFileSync(userDataFile), 'win32', 'x64').credentials.email, target.email);
      assert.equal(stops, 1);
      assert.equal(launches, 1);
    } else {
      await assert.rejects(client.switchSession(repository, target.id), /已恢复原会话/);
      assert.deepEqual(fs.readFileSync(userDataFile), original);
      assert.equal(repository.state.activeAccountId, old.id);
      assert.equal(stops, 2);
      assert.equal(launches, 2);
    }
    const backups = fs.readdirSync(path.join(repository.directory, 'backups'));
    assert.equal(backups.length, 1);
    const backup = fs.readFileSync(path.join(repository.directory, 'backups', backups[0]), 'utf8');
    assert.deepEqual(Buffer.from(repository.decrypt(backup), 'base64'), original);
  });
}
