// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-miniprogram.mjs — the JSON files WeChat reads as they are, and the legal texts of the mini program.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { BRAND_HEADER, fillTemplate } from './brand.mjs'

const TEMPLATES = {
  'project.config.json': 'project.config.json',
  'app.json': 'miniprogram/app.json',
  'pages/index/index.json': 'miniprogram/pages/index/index.json',
  'pages/legal/legal.json': 'miniprogram/pages/legal/legal.json',
}

const plain = (s) => s.replace(/!\[[^\]]*\]\([^)]*\)/g, '').replace(/\[([^\]]+)\]\([^)]*\)/g, '$1').replace(/(\*\*|__|`)(.+?)\1/g, '$2').replace(/\s+/g, ' ').trim()

function withoutComments(text) {
  let before
  do { before = text; text = text.replace(/<!--[\s\S]*?-->/g, '') } while (text !== before)
  return text
}

/** Markdown to the blocks of pages/legal: headings, paragraphs, list items and table rows. */
export function legalBlocks(markdown) {
  const out = []
  let paragraph = []
  const flush = () => { if (paragraph.length) out.push({ kind: 'text', text: plain(paragraph.join(' ')) }); paragraph = [] }
  for (const raw of withoutComments(markdown).split('\n')) {
    const line = raw.trim()
    const heading = /^(#{1,6})\s+(.*)$/.exec(line)
    const item = /^(?:[-*+]|\d+[.)])\s+(.*)$/.exec(line)
    if (!line || heading || item || line.startsWith('|')) flush()
    if (heading) out.push({ kind: heading[1] === '#' ? 'title' : 'heading', text: plain(heading[2]) })
    else if (item) out.push({ kind: 'item', text: plain(item[1]) })
    else if (line.startsWith('|')) {
      const cells = line.split('|').map(plain).filter(Boolean)
      if (!cells.every((cell) => /^:?-+:?$/.test(cell))) out.push({ kind: 'item', text: cells.join(' · ') })
    } else if (line) paragraph.push(line)
  }
  flush()
  return out.filter((b) => b.text)
}

/** { cn: { terms, privacy }, intl: ... } A site the brand does not have shows the texts of its default site. */
function legalTexts(c) {
  const { brand, root } = c
  // The default brand shows the published pages, copied by scripts/sync-mp-legal.mjs.
  if (brand.isDefault) return JSON.parse(readFileSync(join(root, 'legal/miniprogram.json'), 'utf8'))
  const read = (site, lang, names) => {
    const { textsDir } = brand.loaded.brand.sites[site].legal
    const file = names.map((n) => join(brand.loaded.dir, textsDir, lang, `${n}.md`)).find((f) => existsSync(f))
    if (!file) {
      if (brand.loaded.draft) return [{ kind: 'text', text: 'TODO' }]
      throw new Error(`the brand folder has no ${textsDir}/${lang}/${names.at(-1)}.md: the mini program shows this text`)
    }
    return legalBlocks(brand.resolve(readFileSync(file, 'utf8'), lang, site))
  }
  const site = (id) => {
    const lang = id === 'cn' ? 'zh-CN' : 'en-US'
    return { terms: read(id, lang, ['terms']), privacy: read(id, lang, ['mobile-privacy', 'privacy']) }
  }
  return Object.fromEntries(['cn', 'intl'].map((id) => [id, site(brand.sites[id] ? id : brand.defaultSite)]))
}

export function miniprogramFiles(c) {
  const hasApp = Boolean(c.brand.loaded.brand.ids.miniprogram?.appId)
  return [
    ...Object.entries(TEMPLATES).filter(([file]) => hasApp || file !== 'project.config.json').map(([file, out]) => [out, fillTemplate(c, `miniprogram-templates/${file}`)]),
    ['miniprogram/legal/text.ts', `// ${BRAND_HEADER}
export interface LegalBlock { kind: 'title' | 'heading' | 'text' | 'item'; text: string }
export const LEGAL_TEXT: Record<'cn' | 'intl', Record<'terms' | 'privacy', LegalBlock[]>> = ${JSON.stringify(legalTexts(c), null, 1)}
`],
  ]
}
