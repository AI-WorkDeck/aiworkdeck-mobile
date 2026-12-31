// Narrow, expiring exception: glob 7 GHSA-c6wh (fixed only in 14.0.6, whose API
// the dev-only SDK/archiver/rimraf/eslint chain cannot use; needs braces in root/cwd, which the gate forbids).
// miniprogram-ci 2.1.49 upgraded uuid to 11.1.1 and dropped html-minifier/jimp; npm audit reports 0 vulnerabilities.
// All other advisories remain blocking.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const EXPIRES = '2027-02-14T00:00:00Z';
const ALLOWED = new Set(['GHSA-c6wh-w8c3-cv3g']);
const GLOB_CHAIN = ['glob', 'archiver-utils/node_modules/glob', 'rimraf/node_modules/glob', 'zip-stream/node_modules/glob',
  'archiver-utils', 'zip-stream/node_modules/archiver-utils', 'zip-stream', 'archiver', 'rimraf', 'flat-cache',
  'file-entry-cache', 'eslint', '@babel/eslint-parser', 'read-package-json', 'read-package-tree'];
const LOCATIONS = ['miniprogram-ci', ...GLOB_CHAIN].map((name) => `node_modules/${name}`);

function validateAudit(report, lock, now = new Date()) {
  if (!report || report.auditReportVersion !== 2 || report.error || !report.vulnerabilities || !report.metadata) throw new Error('Invalid npm audit report');
  const vulnerabilities = report.vulnerabilities;
  if (Object.keys(vulnerabilities).length) {
    if (lock.packages['node_modules/miniprogram-ci']?.version !== '2.1.49') throw new Error('Exception version changed: miniprogram-ci');
  }
  if (report.metadata.vulnerabilities?.total !== Object.keys(vulnerabilities).length) throw new Error('Incomplete npm audit report');
  function inspect(name, seen = new Set()) {
    if (seen.has(name)) throw new Error(`Cyclic vulnerability evidence: ${name}`);
    const item = vulnerabilities[name];
    if (!item || !item.via.length || !item.nodes.length) throw new Error(`Unresolved vulnerability: ${name}`);
    const next = new Set(seen).add(name);
    for (const node of item.nodes) {
      if (lock.packages[node]?.dev !== true) throw new Error(`Exception cannot cover runtime dependency: ${node}`);
      if (!LOCATIONS.includes(node)) throw new Error(`Unexpected exception location: ${node}`);
    }
    for (const via of item.via) {
      if (typeof via === 'string') inspect(via, next);
      else {
        const id = via.url?.split('/').pop();
        if (!ALLOWED.has(id)) throw new Error(`Unreviewed advisory: ${id || name}`);
        if (now >= new Date(EXPIRES)) throw new Error('Dependency exception expired');
        if (id === 'GHSA-c6wh-w8c3-cv3g' && name !== 'glob') throw new Error(`Unexpected advisory package: ${name}`);
      }
    }
  }
  for (const name of Object.keys(vulnerabilities)) inspect(name);
}

function verifyReachabilityEvidence(root) {
  if (/[{}]/.test(root)) throw new Error('glob exception requires a project path without braces');
  const sdk = path.dirname(require.resolve('miniprogram-ci/package.json', { paths: [root] }));
  if (JSON.parse(fs.readFileSync(path.join(sdk, 'package.json'))).version !== '2.1.49') throw new Error('SDK exception requires renewed review');
}

if (require.main === module) {
  let stdout;
  try { stdout = execFileSync('npm', ['audit', '--json'], { encoding: 'utf8', maxBuffer: 10 * 1024 * 1024 }); }
  catch (error) {
    if (error.status !== 1 || !error.stdout) throw error;
    stdout = error.stdout.toString();
  }
  const report = JSON.parse(stdout);
  validateAudit(report, JSON.parse(fs.readFileSync('package-lock.json', 'utf8')));
  if (Object.keys(report.vulnerabilities).length === 0) {
    console.log('Dependency gate passed; 0 vulnerabilities reported by npm audit');
  } else {
    verifyReachabilityEvidence(process.cwd());
    console.log(`Dependency gate passed; only reviewed glob-braces exception allowed until ${EXPIRES}`);
  }
}
module.exports = { validateAudit, verifyReachabilityEvidence };
