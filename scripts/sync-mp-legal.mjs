// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copies the published terms and mobile privacy pages into the mini program as plain text blocks
// (WeChat review 1.12.3: no copied external links; there is no 业务域名 for web-view).
// Run after the website's legal pages change: node scripts/sync-mp-legal.mjs, then commit legal/miniprogram.json.
// Only for the default brand; other brands bring legal/<site>/<lang>/{terms,mobile-privacy}.md in their brand folder.
import { writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { loadMobileBrand } from '../contract/tools/brand.mjs'

const entities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', '#39': "'" }
const decode = (s) => s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e) => e[0] === '#'
  ? String.fromCodePoint(e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : Number(e.slice(1)))
  : entities[e] ?? m)
// Tag boundaries become spaces (so "<span>01</span><p>text" stays "01 text"), except between two CJK characters.
const CJK = '\\u3000-\\u303f\\u4e00-\\u9fff\\uff00-\\uffef'
const finish = (parts) => decode(parts.join('')).replace(/\s+/g, ' ')
  .replace(new RegExp(`([${CJK}]) (?=[${CJK}])`, 'g'), '$1').trim()

/** Splits HTML into tags and text with a single left-to-right scan (no regex stripping, so nothing can be re-formed). */
function tokens(html) {
  const out = []
  let i = 0
  while (i < html.length) {
    if (html.startsWith('<!--', i)) { const j = html.indexOf('-->', i + 4); i = j < 0 ? html.length : j + 3; continue }
    if (html[i] === '<') {
      const j = html.indexOf('>', i + 1)
      if (j < 0) break
      const raw = html.slice(i + 1, j)
      const close = raw.startsWith('/')
      const name = (raw.slice(close ? 1 : 0).match(/^[a-zA-Z][a-zA-Z0-9]*/)?.[0] ?? '').toLowerCase()
      const roleMatch = !close ? raw.match(/\brole\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/i) : null
      const role = (roleMatch?.[1] ?? roleMatch?.[2] ?? roleMatch?.[3] ?? '').toLowerCase()
      out.push({ tag: name, close, self: raw.endsWith('/'), role })
      i = j + 1
    } else {
      const j = html.indexOf('<', i)
      out.push({ text: html.slice(i, j < 0 ? html.length : j) })
      i = j < 0 ? html.length : j
    }
  }
  return out
}

const BLOCKS = { h1: 'title', h2: 'heading', h3: 'heading', p: 'text', li: 'item', tr: 'item' }
const SKIP = new Set(['nav', 'script', 'style'])

/** Main content only, without the table of contents and cross-links (nav), as heading / paragraph / item blocks. */
export function blocks(html) {
  const out = []
  let inMain = false, sawMain = false, skip = 0, block = null
  const asideStack = []
  let noteDepth = 0
  let noteParts = []
  const flushNote = () => {
    if (!noteParts.length) return
    const value = finish(noteParts)
    noteParts = []
    if (value) out.push({ kind: 'text', text: value })
  }
  for (const t of tokens(html)) {
    if (t.tag === 'main') { inMain = !t.close; sawMain = true; continue }
    if (!inMain) continue
    if (t.tag && SKIP.has(t.tag) && !t.self) { skip += t.close ? -1 : 1; if (skip < 0) skip = 0; continue }
    if (skip) continue
    if (t.tag === 'aside' && !t.self) {
      if (!t.close) {
        const isNote = t.role === 'note'
        asideStack.push(isNote)
        if (isNote) noteDepth++
      } else if (asideStack.length) {
        const wasNote = asideStack.pop()
        if (wasNote) {
          flushNote()
          noteDepth = Math.max(0, noteDepth - 1)
        }
      }
      continue
    }
    if (!block) {
      if (t.tag && !t.close && BLOCKS[t.tag]) {
        if (noteDepth > 0) flushNote()
        block = { tag: t.tag, parts: [], cells: [] }
      } else if (noteDepth > 0) {
        if (t.text !== undefined) noteParts.push(t.text)
        else noteParts.push(' ')
      }
      continue
    }
    if (t.text !== undefined) { block.parts.push(t.text); continue }
    if (block.tag === 'tr' && (t.tag === 'td' || t.tag === 'th')) {
      if (t.close) { block.cells.push(finish(block.parts)); block.parts = [] }
      continue
    }
    if (t.tag === block.tag && t.close) {
      const value = block.tag === 'tr' ? block.cells.filter(Boolean).join(' · ') : finish(block.parts)
      if (value) out.push({ kind: BLOCKS[block.tag], text: value })
      block = null
      continue
    }
    block.parts.push(' ')
  }
  if (!sawMain) throw new Error('no <main> element')
  if (out.length < 20) throw new Error('too little content: ' + out.length)
  return out
}

async function main() {
  const { isDefault, sites: { cn, intl } } = loadMobileBrand()
  if (!isDefault) throw new Error('unset AWD_BRAND_DIR: this script copies the pages of the default brand')

  const PAGES = {
    cn: { terms: cn.web + '/zh/legal/terms?site=cn', privacy: cn.web + '/zh/legal/mobile-privacy?site=cn' },
    intl: { terms: intl.shortWeb + '/mobile-account/en/terms?site=intl', privacy: intl.shortWeb + '/mobile-account/en/privacy?site=intl' },
  }

  const result = {}
  for (const [region, kinds] of Object.entries(PAGES)) {
    result[region] = {}
    for (const [kind, url] of Object.entries(kinds)) {
      const res = await fetch(url, { headers: { 'user-agent': 'Mozilla/5.0' } })
      if (!res.ok) throw new Error(url + ' ' + res.status)
      result[region][kind] = blocks(await res.text())
    }
  }
  writeFileSync(new URL('../legal/miniprogram.json', import.meta.url), JSON.stringify(result, null, 1) + '\n')
  console.log(Object.entries(result).map(([r, k]) => `${r}: terms ${k.terms.length} blocks, privacy ${k.privacy.length} blocks`).join('; '))
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main()
}
