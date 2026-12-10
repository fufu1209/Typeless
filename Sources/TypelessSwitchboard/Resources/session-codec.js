'use strict';

// Shared electron-store session format. The platform and architecture must match
// the OFFICIAL client that wrote the file, not the architecture of this process.
const crypto = require('node:crypto');

function sessionDerivedPassword(iv, platform = process.platform, arch = process.arch) {
  const fingerprint = crypto.createHash('sha256').update(`${platform}-${arch}`).digest('hex');
  const key = crypto.pbkdf2Sync(fingerprint + 'Typeless', 'typeless-user-service', 10000, 32, 'sha256');
  return crypto.pbkdf2Sync(key, iv.toString(), 10000, 32, 'sha512');
}

function parseSession(rawJson) {
  let credentials;
  try {
    const outer = JSON.parse(rawJson);
    credentials = typeof outer?.userData === 'string' ? JSON.parse(outer.userData) : outer?.userData;
  } catch {
    throw new Error('Invalid session JSON');
  }
  if (!credentials || typeof credentials.email !== 'string' ||
      !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(credentials.email) ||
      typeof credentials.access_token !== 'string' || !credentials.access_token ||
      typeof credentials.user_id !== 'string' || !credentials.user_id) {
    throw new Error('Session must contain email, access_token and user_id');
  }
  return credentials;
}

function decodeSession(data, platform, arch) {
  if (!Buffer.isBuffer(data) || data.length < 33 || data[16] !== 0x3a) {
    throw new Error('Invalid encrypted session format');
  }
  const iv = data.subarray(0, 16);
  let rawJson;
  try {
    const decipher = crypto.createDecipheriv('aes-256-cbc', sessionDerivedPassword(iv, platform, arch), iv);
    rawJson = Buffer.concat([decipher.update(data.subarray(17)), decipher.final()]).toString('utf8');
  } catch {
    throw new Error('Session decryption failed; check client platform, architecture and file integrity');
  }
  return { rawJson, credentials: parseSession(rawJson) };
}

function encodeSession(rawJson, platform, arch) {
  parseSession(rawJson);
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv('aes-256-cbc', sessionDerivedPassword(iv, platform, arch), iv);
  return Buffer.concat([iv, Buffer.from(':'), cipher.update(rawJson, 'utf8'), cipher.final()]);
}

module.exports = { sessionDerivedPassword, parseSession, decodeSession, encodeSession };
