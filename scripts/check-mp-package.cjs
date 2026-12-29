// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Compile the real upload payload without uploading it. Uses the upload key only
// for the SDK's read-only project configuration lookup.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ci = require('miniprogram-ci');
const { root, mpProject } = require('./mp-project');

async function main() {
  const { appid, keyPath } = mpProject();
  const project = new ci.Project({
    appid,
    type: 'miniProgram',
    projectPath: root,
    privateKeyPath: keyPath,
    ignores: ['node_modules/**/*', '.brand-kit/**/*', 'ios/**/*', 'docs/**/*', 'scripts/**/*', 'fastlane/**/*'],
  });
  const files = await ci.getCompiledResult({
    project,
    setting: { es6: true, enhance: true, minify: true },
    threads: 2,
    onProgressUpdate: () => {},
  }, process.argv[2]);
  const notices = ['MINIMP3-LICENSE', 'LIBFVAD-LICENSE', 'LIBFVAD-PATENTS', 'LIBFVAD-AUTHORS'];
  for (const name of [...notices, 'speech.wasm']) {
    const file = `vendor/speech/${name}${name === 'speech.wasm' ? '' : '.md'}`;
    assert.ok(Object.hasOwn(files, file), `Compiled package is missing ${file}`);
    const original = fs.readFileSync(path.join(root, 'miniprogram/vendor/speech', name));
    assert.deepEqual(Buffer.from(files[file]), original, `Compiled ${file} differs from the original`);
    console.log(`Verified ${file}: ${original.length} bytes, identical to original`);
  }
  console.log(`Mini-program package: ${Object.keys(files).length} files; speech WASM and all four original notices verified`);
}
main().then(() => process.exit(0), error => { console.error(error.message); process.exit(1); });
