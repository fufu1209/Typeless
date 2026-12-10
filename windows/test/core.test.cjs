'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { encodeSession, decodeSession, parseSession } = require('../../Sources/TypelessSwitchboard/Resources/session-codec.js');
const { getWindowsProfile, findTypeless, expandWindowsPath } = require('../src/platform.cjs');

const credentials = { email: 'voice@example.test', user_id: 'user-123', access_token: 'access-secret', refresh_token: 'refresh-secret' };
const rawJson = JSON.stringify({ userData: JSON.stringify(credentials) });

test('Windows session codec round-trips and keeps tokens out of serialized account metadata', () => {
  const encoded = encodeSession(rawJson, 'win32', 'x64');
  assert.notEqual(encoded.toString('utf8'), rawJson);
  assert.equal(encoded[16], 0x3a);
  assert.deepEqual(decodeSession(encoded, 'win32', 'x64'), { rawJson, credentials });
  assert.notEqual(encodeSession(rawJson, 'win32', 'x64').toString('hex'), encoded.toString('hex'));
});

test('session codec rejects malformed payloads and missing credentials', () => {
  assert.throws(() => decodeSession(Buffer.from('bad'), 'win32', 'x64'), /Invalid encrypted session/);
  assert.throws(() => parseSession(JSON.stringify({ userData: '{}' })), /email, access_token and user_id/);
  assert.throws(() => parseSession('{'), /Invalid session JSON/);
});

test('Windows client profile derives all paths from the selected profile', () => {
  const profile = getWindowsProfile({ APPDATA: 'C:\\Users\\test\\Roaming', LOCALAPPDATA: 'C:\\Users\\test\\Local' });
  assert.equal(profile.executable, 'C:\\Users\\test\\Local\\Programs\\Typeless\\Typeless.exe');
  assert.equal(profile.userData, 'C:\\Users\\test\\Roaming\\Typeless.exe');
  assert.equal(profile.deviceCache, 'C:\\Users\\test\\Roaming\\Typeless\\Cache\\device.cache');
  assert.equal(profile.credentialTarget, 'Typeless.deviceIdentifier');
  assert.equal(profile.resetDirectories.length, 4);
  assert.equal(findTypeless(profile), null);
});

test('Windows environment expansion leaves unresolved variables visible', () => {
  assert.equal(expandWindowsPath('%APPDATA%\\Typeless', { APPDATA: 'D:\\Profile' }), 'D:\\Profile\\Typeless');
  assert.equal(expandWindowsPath('%MISSING%\\Typeless', {}), '%MISSING%\\Typeless');
});
