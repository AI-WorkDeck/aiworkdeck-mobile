// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-store.mjs — store texts, copied from <brand>/store/<channel>/<locale>/ to where the upload scripts
// read them. "What's new" of the default brand is written for every release, so it is in release-notes/ of this repo.
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

const CHANNELS = { appstore: 'fastlane/metadata', googleplay: 'android/store/listing', harmony: 'harmony/store/listing' }
/** Folder of the store texts inside the brand folder; store.dir may be left out. */
const storeDir = (store) => store?.dir ?? 'store'
export const STORE_FOLDERS = Object.values(CHANNELS)

const TEXTS = {
  appstore: ['name', 'subtitle', 'description', 'keywords'],
  googleplay: ['title', 'short_description', 'full_description'],
  harmony: ['name', 'short_description', 'full_description'],
}

/** Channels of the apps this brand builds that have no complete listing in any language, as paths in the brand folder. */
export function missingListings(c) {
  const { ids, store } = c.brand.loaded.brand
  const apps = { appstore: ids.ios?.bundleId, googleplay: ids.android?.applicationIdIntl, harmony: ids.harmony?.bundleName }
  const dir = storeDir(store)
  return Object.keys(CHANNELS).filter((channel) => {
    if (!apps[channel]) return false
    const source = join(c.brand.loaded.dir, dir, channel)
    if (!existsSync(source)) return true
    const locales = readdirSync(source, { withFileTypes: true }).filter((e) => e.isDirectory())
    return !locales.some((l) => TEXTS[channel].every((text) => existsSync(join(source, l.name, `${text}.txt`))))
  }).map((channel) => `${dir}/${channel}`)
}

export function storeFiles(c) {
  const { brand, root } = c
  const { store } = brand.loaded.brand
  const out = new Map()
  for (const [channel, target] of Object.entries(CHANNELS)) {
    const source = join(brand.loaded.dir, storeDir(store), channel)
    if (!existsSync(source)) continue
    for (const entry of readdirSync(source, { withFileTypes: true })) {
      if (entry.isFile() && entry.name.endsWith('.txt')) out.set(`${target}/${entry.name}`, readFileSync(join(source, entry.name), 'utf8'))
      if (!entry.isDirectory()) continue
      const locale = entry.name
      for (const file of readdirSync(join(source, locale)).filter((f) => f.endsWith('.txt'))) out.set(`${target}/${locale}/${file}`, readFileSync(join(source, locale, file), 'utf8'))
      const notes = `${target}/${locale}/release_notes.txt`, ours = join(root, 'release-notes', channel, `${locale}.txt`)
      if (!out.has(notes) && brand.isDefault && existsSync(ours)) out.set(notes, readFileSync(ours, 'utf8').replaceAll('[[brand]]', brand.loaded.brand.name.full))
    }
  }
  if ([...out.keys()].some((f) => f.startsWith(CHANNELS.appstore))) addAppStoreFields(out, brand, store)
  return [...out]
}

/** Links, categories and the copyright line of App Store Connect; a file of that name in the brand folder wins. */
function addAppStoreFields(out, brand, store) {
  const root = CHANNELS.appstore
  const set = (file, text) => { if (!out.has(`${root}/${file}`)) out.set(`${root}/${file}`, text + '\n') }
  const { web } = brand.sites[brand.defaultSite]
  const locales = new Set([...out.keys()].map((f) => f.split('/')).filter((p) => p[0] === 'fastlane' && p.length === 4).map((p) => p[2]))
  for (const locale of locales) {
    const page = `${web}/${brand.websiteCode(locale === 'en-US' ? 'en' : locale) ?? 'en'}`
    set(`${locale}/marketing_url.txt`, page)
    set(`${locale}/privacy_url.txt`, `${page}/legal/mobile-privacy`)
    set(`${locale}/support_url.txt`, `${page}/faq`)
  }
  set('copyright.txt', `${new Date().getFullYear()} ${brand.loaded.brand.company.legalName.zh}`)
  if (store?.primaryCategory) set('primary_category.txt', store.primaryCategory)
  if (store?.secondaryCategory) set('secondary_category.txt', store.secondaryCategory)
}
