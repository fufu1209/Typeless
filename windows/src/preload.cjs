'use strict';

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('switchboard', {
  getState: () => ipcRenderer.invoke('state:get'),
  onState: (handler) => ipcRenderer.on('state', (_event, value) => handler(value)),
  onStatus: (handler) => ipcRenderer.on('status', (_event, value) => handler(value)),
  saveSettings: (value) => ipcRenderer.invoke('settings:save', value),
  verifyMoeMail: (value) => ipcRenderer.invoke('moemail:verify', value),
  importSession: () => ipcRenderer.invoke('account:import-session'),
  captureSession: () => ipcRenderer.invoke('account:capture'),
  removeAccount: (id) => ipcRenderer.invoke('account:remove', id),
  switchAccount: (id) => ipcRenderer.invoke('account:switch', id),
  refreshQuota: () => ipcRenderer.invoke('quota:refresh'),
  openTypeless: () => ipcRenderer.invoke('app:open-typeless'),
  revealData: () => ipcRenderer.invoke('app:reveal-data')
});
