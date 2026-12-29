// Narrow, expiring exceptions: uuid v4-only usage, and glob 7 GHSA-c6wh (fixed only in 14.0.6, whose API
// the dev-only SDK/archiver/rimraf/eslint chain cannot use; needs braces in root/cwd, which the gate forbids).
// These are not package fixes; all other advisories remain blocking.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const EXPIRES = '2027-02-14T00:00:00Z';
const ALLOWED = new Set(['GHSA-c6wh-w8c3-cv3g', 'GHSA-w5hq-g745-h8pq']);
const GLOB_CHAIN = ['glob', 'archiver-utils/node_modules/glob', 'rimraf/node_modules/glob', 'zip-stream/node_modules/glob',
  'archiver-utils', 'zip-stream/node_modules/archiver-utils', 'zip-stream', 'archiver', 'rimraf', 'flat-cache',
  'file-entry-cache', 'eslint', '@babel/eslint-parser', 'read-package-json', 'read-package-tree'];
const LOCATIONS = ['uuid', 'miniprogram-ci', ...GLOB_CHAIN].map((name) => `node_modules/${name}`);

function validateAudit(report, lock, now = new Date()) {
  if (!report || report.auditReportVersion !== 2 || report.error || !report.vulnerabilities || !report.metadata) throw new Error('Invalid npm audit report');
  const vulnerabilities = report.vulnerabilities;
  if (Object.keys(vulnerabilities).length) {
    for (const [name, version] of Object.entries({ uuid: '3.4.0', 'miniprogram-ci': '2.1.48' })) {
      if (lock.packages[`node_modules/${name}`]?.version !== version) throw new Error(`Exception version changed: ${name}`);
    }
    for (const [location, pkg] of Object.entries(lock.packages)) {
      for (const field of ['dependencies', 'optionalDependencies', 'peerDependencies', 'devDependencies']) {
        for (const name of ['uuid']) {
          if (pkg[field]?.[name] && location !== 'node_modules/miniprogram-ci') throw new Error(`New exception consumer: ${location} -> ${name}`);
        }
      }
    }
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
        if ((id === 'GHSA-c6wh-w8c3-cv3g' && name !== 'glob') || (id === 'GHSA-w5hq-g745-h8pq' && name !== 'uuid')) throw new Error(`Unexpected advisory package: ${name}`);
      }
    }
  }
  for (const name of Object.keys(vulnerabilities)) inspect(name);
}

function verifyReachabilityEvidence(root) {
  if (/[{}]/.test(root)) throw new Error('glob exception requires a project path without braces');
  const sdk = path.dirname(require.resolve('miniprogram-ci/package.json', { paths: [root] }));
  if (JSON.parse(fs.readFileSync(path.join(sdk, 'package.json'))).version !== '2.1.48') throw new Error('SDK exception requires renewed review');
  let uuidImports = 0;
  function scan(directory) {
    for (const item of fs.readdirSync(directory, { withFileTypes: true })) {
      if (item.name === 'node_modules') continue;
      const target = path.join(directory, item.name);
      if (item.isDirectory()) scan(target);
      else if (item.isFile()) {
        const bytes = fs.readFileSync(target);
        if (target.endsWith('package.json') || target.endsWith('.map') || target.endsWith('.d.ts')) continue;
        if (target.endsWith('.js')) {
          const source = bytes.toString('utf8');
          for (const match of source.matchAll(/require\(["'](uuid(?:\/[^"']*)?)["']\)/g)) {
            if (match[1] !== 'uuid/v4') throw new Error(`Unsupported UUID API: ${target}`);
            uuidImports++;
          }
        }
      }
    }
  }
  scan(sdk);
  if (uuidImports !== 1) throw new Error('UUID call-site evidence changed');
  const caller = fs.readFileSync(path.join(sdk, 'dist/modules/nativecompiler/ios/buildCloud.js'));
  if (createHash('sha256').update(caller).digest('hex') !== '05a4984b95419f29fcf393b1bf87b9270bd62274a434715d58443cda527f9d5f') throw new Error('UUID call-site fingerprint changed');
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
    console.log(`Dependency gate passed; only reviewed UUID-v4 / glob-braces exceptions allowed until ${EXPIRES}`);
  }
}
module.exports = { validateAudit, verifyReachabilityEvidence };
