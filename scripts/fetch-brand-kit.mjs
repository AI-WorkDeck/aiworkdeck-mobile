#!/usr/bin/env node
// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Puts brand/ of the main repo, at the commit in brand-kit.lock, into .brand-kit/ (ignored by git).
// Nobody has to run it by hand: contract/tools/lib.mjs calls ensureBrandKit() before it reads the brand.
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const KIT = join(ROOT, '.brand-kit')

/** Returns the kit folder (it holds tools/, the default brand and fixtures/); fetches it when the pinned commit is not there yet. */
export function ensureBrandKit() {
  const { repo, commit } = JSON.parse(readFileSync(join(ROOT, 'brand-kit.lock'), 'utf8'))
  const stamp = join(KIT, 'commit')
  if (existsSync(stamp) && readFileSync(stamp, 'utf8').trim() === commit) return join(KIT, 'brand')

  if (!/^[0-9a-f]{40}$/.test(commit) || !repo.startsWith('https://')) throw new Error('brand-kit.lock needs an https repo and a full commit SHA')
  console.error(`fetching the brand kit at ${commit.slice(0, 9)}`)
  const clone = mkdtempSync(join(tmpdir(), 'brand-kit-'))
  const next = mkdtempSync(join(ROOT, '.brand-kit-'))
  try {
    const git = (...args) => execFileSync('git', ['-C', clone, ...args], { stdio: ['ignore', 'ignore', 'inherit'], env: cleanGitEnv() })
    git('init', '-q')
    git('remote', 'add', 'origin', repo)
    git('sparse-checkout', 'set', 'brand')
    git('fetch', '-q', '--depth', '1', '--filter=blob:none', 'origin', commit)
    git('-c', 'advice.detachedHead=false', 'checkout', '-q', commit)
    cpSync(join(clone, 'brand'), join(next, 'brand'), { recursive: true })
    writeFileSync(join(next, 'commit'), commit + '\n')
    rmSync(KIT, { recursive: true, force: true })
    renameSync(next, KIT)
  } finally {
    rmSync(clone, { recursive: true, force: true })
    rmSync(next, { recursive: true, force: true })
  }
  return join(KIT, 'brand')
}

/** Inside a git hook GIT_DIR points at this repo; the clone must not inherit it. */
function cleanGitEnv() {
  return Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')))
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) console.log(ensureBrandKit())
