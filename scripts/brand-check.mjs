#!/usr/bin/env node
// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Checks the brand in AWD_BRAND_DIR (else the default brand) for the phone apps: the folder, the colours, and that every
// generated file can be made. Says which apps this brand builds.
import { spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { ensureBrandKit } from './fetch-brand-kit.mjs'

const root = join(fileURLToPath(import.meta.url), '..', '..')
const kit = ensureBrandKit()
const dir = process.env.AWD_BRAND_DIR || join(kit, 'aiworkdeck') // brand-ok: folder name of the default brand
const mode = process.env.AWD_BRAND_DRAFT === '1' ? '--draft' : '--release'
const run = (...args) => spawnSync(process.execPath, args, { cwd: root, stdio: 'inherit' }).status === 0

if (!run(join(kit, 'tools/validate.mjs'), mode, dir)) process.exit(1)
if (!run('contract/tools/gen.mjs', '--brand')) process.exit(1)
if (!run('scripts/check-palette.mjs')) process.exit(1)

const { loadContract } = await import('../contract/tools/lib.mjs')
const { missingListings } = await import('../contract/tools/brand-store.mjs')
const c = loadContract(root)
const { ids, name } = c.brand.loaded.brand
const apps = {
  'iPhone and Watch': ids.ios?.bundleId,
  'Android, mainland': ids.android?.applicationIdCn,
  'Android, Google Play': ids.android?.applicationIdIntl,
  'WeChat mini program': ids.miniprogram?.appId,
  HarmonyOS: ids.harmony?.bundleName,
}
console.log(`\n${name.full}:`)
for (const [app, id] of Object.entries(apps)) console.log(`  ${app}: ${id ?? 'not built, no id in brand.json'}`)
const missing = missingListings(c)
for (const folder of missing) console.log(`  No complete store listing in ${folder}/<language>/: write it before you publish.`)
if (missing.length && c.brand.isDefault) process.exit(1)
