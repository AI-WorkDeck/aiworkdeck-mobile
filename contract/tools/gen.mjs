#!/usr/bin/env node
// contract/tools/gen.mjs — 写出四端生成物并刷新 contract.json 的 sha 清单。用法：node contract/tools/gen.mjs [--root DIR] [--brand]
// --brand: only the files that depend on the brand (ignored by git). Every app build runs it, so AWD_BRAND_DIR always counts.
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join, relative, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'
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
  // A brand without a mini program must not upload with the id of the one before it.
  if (!files.has('project.config.json')) rmSync(join(root, 'project.config.json'), { force: true })
  for (const dir of ['ios/Generated', 'android/generated']) {
    if (!existsSync(join(root, dir))) continue
    for (const e of readdirSync(join(root, dir), { recursive: true, withFileTypes: true })) {
      const rel = relative(root, join(e.parentPath, e.name)).split(sep).join('/')
      if (e.isFile() && !files.has(rel)) { rmSync(join(root, rel)); console.log('removed', rel) }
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
