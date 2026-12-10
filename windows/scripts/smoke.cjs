'use strict';

const { _electron: electron } = require('playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

async function main() {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'typeless-electron-smoke-'));
  const root = path.resolve(__dirname, '..');
  const env = { ...process.env };
  delete env.ELECTRON_RUN_AS_NODE;
  let application;
  const errors = [];
  try {
    const packaged = process.argv.includes('--packaged');
    application = await electron.launch({
      ...(packaged ? { executablePath: path.join(root, 'dist/win-unpacked/Typeless Switchboard.exe') } : {}),
      args: [...(packaged ? [] : [root]), `--user-data-dir=${directory}`], env, timeout: 30_000
    });
    const window = await application.firstWindow();
    window.on('pageerror', (error) => errors.push(error.message));
    await window.waitForFunction(() => Boolean(window.switchboard));
    await window.locator('#secureStorage').filter({ hasText: 'DPAPI 加密可用' }).waitFor({ state: 'attached' });
    const state = await window.evaluate(() => window.switchboard.getState());
    assert.equal(state.accounts.length, 0);
    assert.equal(state.secureStorageAvailable, true);
    assert.equal(await window.evaluate(() => typeof require), 'undefined');
    const result = await application.evaluate(({ safeStorage }) => {
      const input = 'switchboard-smoke-test-only';
      const encrypted = safeStorage.encryptString(input);
      return { roundTrip: safeStorage.decryptString(encrypted) === input, encrypted: !encrypted.includes(Buffer.from(input)) };
    });
    assert.deepEqual(result, { roundTrip: true, encrypted: true });
    const settings = window.locator('[data-page="settings"]');
    await settings.click();
    await window.locator('#threshold').fill('250');
    await window.locator('#saveSettings').click();
    await window.waitForFunction(async () => (await window.switchboard.getState()).settings.threshold === 250);
    await window.waitForFunction(() => !document.body.classList.contains('busy'));
    await window.locator('[data-page="accounts"]').click();
    await window.locator('#refreshQuota').click();
    await window.locator('#toast.error').waitFor({ state: 'visible' });
    await window.waitForFunction(() => !document.body.classList.contains('busy'));
    assert.equal((await window.evaluate(() => window.switchboard.getState())).accounts.length, 0);
    const filename = path.join(root, 'dist', `smoke-${packaged ? 'packaged' : 'development'}.png`);
    fs.mkdirSync(path.dirname(filename), { recursive: true });
    await window.screenshot({ path: filename });
    assert.deepEqual(errors, []);
    console.log(`Electron ${packaged ? 'packaged' : 'development'} smoke passed: UI, IPC, DPAPI, settings persistence, missing-client error, renderer isolation`);
  } finally {
    if (application) await application.close();
    fs.rmSync(directory, { recursive: true, force: true, maxRetries: 4, retryDelay: 250 });
  }
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
