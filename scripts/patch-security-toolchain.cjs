// Adapt legacy SDK call sites to maintained parser APIs. Refuse upstream
// drift: these patches must be reviewed again when a caller changes.
const fs = require('node:fs');
const { createRequire } = require('node:module');
const { createHash } = require('node:crypto');
const path = require('node:path');
const automatorRequire = createRequire(require.resolve('miniprogram-automator'));
const automatorJimpRequire = createRequire(automatorRequire.resolve('jimp'));
const automatorCoreRequire = createRequire(automatorJimpRequire.resolve('@jimp/core'));
const patches = [
  {
    file: path.join(path.dirname(automatorCoreRequire.resolve('@jimp/core')), 'request.js'),
    originalHash: '1dd841cf3ceb0489519a57129f94ca01dcb1c4a7f7bce1770a95928afa461520',
    from: "require('phin')",
    to: "require('phin').unpromisified",
  },
];
const replacements = patches.map(({ file, originalHash, from, to }) => {
  const current = fs.readFileSync(file, 'utf8');
  const original = current.includes(to) ? current.replace(to, from) : current;
  if (createHash('sha256').update(original).digest('hex') !== originalHash || original.split(from).length !== 2) {
    throw new Error(`Security compatibility patch requires review: ${file}`);
  }
  return [file, original.replace(from, to)];
});
for (const [file, source] of replacements) fs.writeFileSync(file, source);
console.log('Applied verified mini-program parser compatibility patches');
