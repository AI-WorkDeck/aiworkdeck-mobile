#!/usr/bin/env node
// contract/tools/gen.mjs — 写出四端生成物并刷新 contract.json 的 sha 清单。用法：node contract/tools/gen.mjs [--root DIR] [--brand]
// --brand: only the files that depend on the brand (ignored by git). Every app build runs it, so AWD_BRAND_DIR always counts.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { loadContract, outputs, brandOutputs, manifestFor, syncStringsJson } from './lib.mjs'

const args = process.argv.slice(2)
const i = args.indexOf('--root')
const root = resolve(i >= 0 ? args[i + 1] : join(dirname(fileURLToPath(import.meta.url)), '..', '..'))
const brandOnly = args.includes('--brand')

/** Unchanged files keep their time stamp, so builds stay incremental. */
function write(files) {
  for (const [rel, content] of files) {
    const abs = join(root, rel)
    if (existsSync(abs) && readFileSync(abs, 'utf8') === content) continue
    mkdirSync(dirname(abs), { recursive: true })
    writeFileSync(abs, content)
    console.log('wrote', rel)
  }
}

if (!brandOnly) syncStringsJson(root)
const c = loadContract(root)
write(brandOutputs(c))
if (!brandOnly) {
  write(outputs(c))
  writeFileSync(join(root, 'contract', 'contract.json'), JSON.stringify(manifestFor(root, c.manifest.version), null, 2) + '\n')
  console.log('refreshed contract/contract.json')
}
