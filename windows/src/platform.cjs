'use strict';

const path = require('node:path');
const os = require('node:os');
const fs = require('node:fs');

function expandWindowsPath(value, env = process.env) {
  return value.replace(/%([^%]+)%/g, (_match, name) => env[name] || `%${name}%`);
}

function getWindowsProfile(env = process.env) {
  const appData = env.APPDATA || path.join(os.homedir(), 'AppData', 'Roaming');
  const localAppData = env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local');
  const roaming = path.join(appData, 'Typeless.exe');
  return {
    processName: 'Typeless.exe',
    executable: path.join(localAppData, 'Programs', 'Typeless', 'Typeless.exe'),
    userData: roaming,
    deviceCache: path.join(appData, 'Typeless', 'Cache', 'device.cache'),
    electronStore: path.join(roaming, 'app-storage.json'),
    userDataFile: path.join(roaming, 'user-data.json'),
    appStorageFile: path.join(roaming, 'app-storage.json'),
    onboardingFile: path.join(roaming, 'app-onboarding.json'),
    resetDirectories: ['Local Storage', 'Network', 'Cookies', 'Session Storage'].map((name) => path.join(roaming, name)),
    credentialTarget: 'Typeless.deviceIdentifier'
  };
}

function findTypeless(profile = getWindowsProfile()) {
  return fs.existsSync(profile.executable) ? profile.executable : null;
}

module.exports = { expandWindowsPath, getWindowsProfile, findTypeless };
