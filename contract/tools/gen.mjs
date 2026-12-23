#!/usr/bin/env node
// contract/tools/gen.mjs — 写出四端生成物并刷新 contract.json 的 sha 清单。用法：node contract/tools/gen.mjs [--root DIR] [--brand]
// --brand: only the files that depend on the brand (ignored by git). Every app build runs it, so AWD_BRAND_DIR always counts.
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
import { STORE_FOLDERS } from './brand-store.mjs'
import { loadContract, outputs, brandOutputs, manifestFor, syncStringsJson } from './lib.mjs'

const args = process.argv.slice(2)
const i = args.indexOf('--root')
const root = resolve(i >= 0 ? args[i + 1] : join(dirname(fileURLToPath(import.meta.url)), '..', '..'))
const brandOnly = args.includes('--brand')

/** Unchanged files keep their time stamp, so builds stay incremental. Pictures are Buffers. */
function write(files) {
  for (const [rel, content] of files) {
    const abs = join(root, rel)
    if (existsSync(abs) && readFileSync(abs).equals(Buffer.from(content))) continue
    mkdirSync(dirname(abs), { recursive: true })
    writeFileSync(abs, content)
    console.log('wrote', rel)
  }
}

/** These folders hold nothing but brand files, so what the previous brand left there goes away. */
function removeLeftovers(files) {
  // A brand without a mini program, HarmonyOS app or dark theme must not build with the file of the one before it.
  for (const file of ['project.config.json', 'harmony/AppScope/app.json5', 'harmony/entry/src/main/resources/dark/element/color.json']) if (!files.has(file)) rmSync(join(root, file), { force: true })
  for (const dir of ['ios/Generated', 'android/generated', ...STORE_FOLDERS]) {
    if (!existsSync(join(root, dir))) continue
    for (const e of readdirSync(join(root, dir), { recursive: true, withFileTypes: true })) {
      const rel = relative(root, join(e.parentPath, e.name)).split(sep).join('/')
      // Review contacts are private and our own; README files are tracked.
      if (e.isFile() && !files.has(rel) && !rel.includes('/review_information/') && !rel.endsWith('.md')) { rmSync(join(root, rel)); console.log('removed', rel) }
    }
  }
}

if (!brandOnly) syncStringsJson(root)
const c = loadContract(root)
const brandFiles = brandOutputs(c)
removeLeftovers(brandFiles)
write(brandFiles)
if (!brandOnly) {
  write(outputs(c))
  writeFileSync(join(root, 'contract', 'contract.json'), JSON.stringify(manifestFor(root, c.manifest.version), null, 2) + '\n')
  console.log('refreshed contract/contract.json')
}
