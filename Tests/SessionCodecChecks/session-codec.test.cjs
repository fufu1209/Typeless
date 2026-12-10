'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const codec = require('../../Sources/TypelessSwitchboard/Resources/session-codec.js');
const credentials = { email: 'voice@example.test', user_id: 'user-123', access_token: 'test-access', refresh_token: 'test-refresh' };
const rawJson = JSON.stringify({ userData: JSON.stringify(credentials) });

for (const [platform, arch] of [['win32', 'x64'], ['darwin', 'arm64'], ['darwin', 'x64']]) {
  test(`session format matches the existing derivation on ${platform}/${arch}`, () => {
    const iv = Buffer.from('0123456789abcdef');
    const hash = crypto.createHash('sha256').update(platform + '-' + arch).digest('hex');
    const intermediate = crypto.pbkdf2Sync(hash + 'Typeless', 'typeless-user-service', 10000, 32, 'sha256');
    const expected = crypto.pbkdf2Sync(intermediate, iv.toString(), 10000, 32, 'sha512');
    assert.deepEqual(codec.sessionDerivedPassword(iv, platform, arch), expected);
    const legacyCipher = crypto.createCipheriv('aes-256-cbc', expected, iv);
    const legacyFile = Buffer.concat([iv, Buffer.from(':'), legacyCipher.update(rawJson), legacyCipher.final()]);
    assert.deepEqual(codec.decodeSession(legacyFile, platform, arch), { rawJson, credentials });
    const encrypted = codec.encodeSession(rawJson, platform, arch);
    assert.deepEqual(codec.decodeSession(encrypted, platform, arch), { rawJson, credentials });
    assert.notDeepEqual(codec.encodeSession(rawJson, platform, arch), encrypted);
  });
}

test('rejects invalid sessions without including secret source text in errors', () => {
  assert.throws(() => codec.parseSession('{"secret":"do-not-echo'), (error) => !error.message.includes('do-not-echo'));
  for (const value of ['null', '{}', '{"userData":"{}"}']) {
    assert.throws(() => codec.parseSession(value), /Session must contain/);
  }
  assert.throws(() => codec.parseSession(JSON.stringify({ userData: { ...credentials, email: 'bad email' } })), /Session must contain/);
  assert.throws(() => codec.decodeSession(Buffer.from('bad'), 'win32', 'x64'), /Invalid encrypted session/);
  assert.throws(() => codec.decodeSession(codec.encodeSession(rawJson, 'win32', 'x64'), 'darwin', 'arm64'));
});

test('SwiftPM resources and runtime deployment both include the shared dependency', () => {
  const root = path.resolve(__dirname, '../..');
  assert.match(fs.readFileSync(path.join(root, 'Package.swift'), 'utf8'), /\.copy\("Resources\/session-codec\.js"\)/);
  assert.match(fs.readFileSync(path.join(root, 'Sources/TypelessSwitchboard/Store/SwitchboardStore.swift'), 'utf8'), /"write-active-session\.js",\s*"session-codec\.js"/);
});
