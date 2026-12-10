'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const root = path.resolve(__dirname, '..');
const folders = ['src', 'scripts', 'test'];
const files = folders.flatMap((folder) => {
  const walk = (directory) => fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(directory, entry.name);
    return entry.isDirectory() ? walk(full) : /\.(cjs|js)$/.test(full) ? [full] : [];
  });
  const directory = path.join(root, folder);
  return fs.existsSync(directory) ? walk(directory) : [];
});
files.push(
  path.resolve(root, '../Sources/TypelessSwitchboard/Resources/session-codec.js'),
  path.resolve(root, '../Sources/TypelessSwitchboard/Resources/extract-active-session.js'),
  path.resolve(root, '../scripts/probe-quota-cdp.js')
);
let failed = false;
for (const file of files) {
  const check = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' });
  if (check.status !== 0) {
    failed = true;
    process.stderr.write(`${path.relative(root, file)}\n${check.stderr}`);
  }
}
if (failed) process.exitCode = 1;
else console.log(`JavaScript syntax OK (${files.length} files)`);
