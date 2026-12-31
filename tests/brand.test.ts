// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// The brand folder reaches the four apps, and a brand build leaves every tracked file alone.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { loadContract, outputs, brandOutputs } from '../contract/tools/lib.mjs'
import { legalBlocks } from '../contract/tools/brand-miniprogram.mjs'
import { missingListings } from '../contract/tools/brand-store.mjs'
import { ensureBrandKit } from '../scripts/fetch-brand-kit.mjs'
import { STRINGS } from '../miniprogram/utils/contract/strings'
import { BRAND_TOKENS, SUPPORTED_LOCALES } from '../miniprogram/utils/contract/brand'
import { getLocale, setLocale, t, type Locale } from '../miniprogram/utils/i18n'
import { trIn } from '../harmony/entry/src/main/ets/design/L10n.ets'

const ROOT = join(import.meta.dirname, '..')
const ACME = join(ensureBrandKit(), 'fixtures', 'acme')
const ONESITE = join(ensureBrandKit(), 'fixtures', 'onesite')
const load = (dir?: string) => loadContract(ROOT, { env: dir ? { AWD_BRAND_DIR: dir } : {} })

/** A copy of the test brand with one file changed. */
function brandWith(t: { after(fn: () => void): void }, file: string, change: (json: any) => void): string {
  const dir = mkdtempSync(join(tmpdir(), 'awd-brand-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  cpSync(ACME, dir, { recursive: true })
  const json = JSON.parse(readFileSync(join(dir, file), 'utf8'))
  change(json)
  writeFileSync(join(dir, file), JSON.stringify(json))
  return dir
}

test('mini program and HarmonyOS: every text in every language comes out without a token', () => {
  const before = getLocale()
  for (const { code } of SUPPORTED_LOCALES) {
    setLocale(code as Locale)
    for (const key of Object.keys(STRINGS)) {
      assert.ok(!t(key).includes('[['), `${code} ${key}`)
      assert.equal(trIn(code, key), t(key), `${code} ${key}`)
    }
  }
  if (BRAND_TOKENS.tr) {
    setLocale('tr')
    assert.equal(t('assistants.updateDesktop'), `Lütfen bilgisayarınızdaki ${BRAND_TOKENS.tr['brand:acc']} en son sürüme güncelleyin.`)
  }
  setLocale('zh-Hans')
  assert.equal(t('delete.title', { n: '[[brand]]' }), '删除 [[brand]] 件', 'a value is never touched')
  setLocale(before)
})

test('another brand changes only the ignored files, and none of them names the default brand', () => {
  const ours = load(), acme = load(ACME)
  assert.deepEqual([...outputs(acme)], [...outputs(ours)])
  assert.deepEqual([...outputs(load(ONESITE))], [...outputs(ours)])
  for (const [path, content] of brandOutputs(acme)) {
    // com.aiworkdeck.contract is the Kotlin namespace, the same in every brand.
    assert.doesNotMatch(String(content).replaceAll('com.aiworkdeck.contract', ''), /ai[ .-]?workdeck|workdeck\.ai|公富|gong fu|1E4D45/i, path)
  }
  for (const p of ['miniprogram/styles/tokens.wxss', 'ios/Generated/Brand.swift', 'ios/Generated/Resources/Brand.xcassets/AppIcon.appiconset/Icon-1024.png', 'android/generated/kotlin/com/aiworkdeck/contract/Brand.kt', 'harmony/contract/src/main/ets/Brand.ets']) assert.notDeepEqual(brandOutputs(acme).get(p), brandOutputs(ours).get(p), p)
  assert.equal(acme.brand.tokens['ko']['brand:obj'], '애크미 데스크를')
})

test('firm portals: a brand that names none accepts none', (ctx) => {
  assert.equal(load().brand.firmPortals.length, 7)
  const none = load(brandWith(ctx, 'brand.json', (b) => { for (const s of ['cn', 'intl']) delete b.sites[s].hosts.firmPortals }))
  assert.deepEqual(none.brand.firmPortals, [])
  assert.match(brandOutputs(none).get('ios/Generated/Brand.swift')!, /firmPortals: \[String\] = \[\]/)
  assert.match(brandOutputs(none).get('android/generated/kotlin/com/aiworkdeck/contract/Brand.kt')!, /firmPortals: List<String> = listOf\(\)/)
})

test('a brand offers only its own languages, and a missing phone colour group stops the build', (ctx) => {
  const zh = load(brandWith(ctx, 'brand.json', (b) => { b.features.locales = ['zh-CN'] }))
  assert.deepEqual(Object.keys(zh.brand.tokens), ['zh-Hans'])
  assert.equal(zh.brand.defaultLocale, 'zh-Hans')
  const dir = brandWith(ctx, 'palette.json', (p) => { delete p.mobile.D })
  assert.throws(() => load(dir), /mobile\.D/)
})

test('iPhone and Watch: ids, names and permission texts come from the brand; a brand without keychainService gets its own', (ctx) => {
  const ours = brandOutputs(load())
  assert.deepEqual(JSON.parse(ours.get('ios/Generated/ios.json')!), {
    teamId: '8WKHZVR2W8',
    bundleId: 'com.aiworkdeck.mobile.cn',
    profiles: {
      'com.aiworkdeck.mobile.cn': 'AI WorkDeck AppStore',
      'com.aiworkdeck.mobile.cn.LiveActivity': 'AI WorkDeck LiveActivity AppStore',
      'com.aiworkdeck.mobile.cn.watchkitapp': 'AI WorkDeck Watch AppStore',
    },
  })
  // The default name is the same in every language, so no new InfoPlist.strings appears.
  assert.deepEqual([...ours.keys()].filter((p) => p.endsWith('InfoPlist.strings')).sort(), ['Resources/en', 'Resources/zh-Hans', 'WatchResources/en', 'WatchResources/zh-Hans'].map((d) => `ios/Generated/${d}.lproj/InfoPlist.strings`))

  const dir = brandWith(ctx, 'brand.json', (b) => { delete b.ids.ios.keychainService; b.features.darkMode = false; b.sites.intl.enabled = false })
  const acme = brandOutputs(load(dir))
  assert.match(acme.get('ios/Generated/Brand.swift')!, /keychainService = "example\.acmedesk\.mobile\.session"/)
  assert.doesNotMatch(acme.get('ios/Generated/Brand.swift')!, /"intl": Site/)
  assert.match(acme.get('ios/Generated/Brand.xcconfig')!, /BRAND_INTERFACE_STYLE = Light/)
  assert.match(acme.get('ios/Generated/Resources/zh-Hans.lproj/InfoPlist.strings')!, /"CFBundleDisplayName" = "顶点";/)
  assert.match(acme.get('ios/Generated/WatchResources/en.lproj/InfoPlist.strings')!, /sync it to Acme Desk on your paired iPhone/)
})

test('mini program: today\'s project file; another brand brings its own id, page colours and legal texts', (ctx) => {
  const ours = brandOutputs(load())
  const project = JSON.parse(ours.get('project.config.json')!)
  assert.equal(project.appid, 'wx67b9a7d0449be0b4')
  assert.equal(project.projectname, 'AI Workdeck 移动端')
  assert.equal(JSON.parse(ours.get('miniprogram/app.json')!).window.backgroundColor, '#E8EFEA')
  assert.match(ours.get('miniprogram/utils/contract/brand.ts')!, /"backend":"https:\/\/addin\.aiworkdeck\.com"/)

  const acme = brandOutputs(load(ACME))
  assert.notEqual(JSON.parse(acme.get('project.config.json')!).appid, project.appid)
  assert.match(acme.get('miniprogram/legal/text.ts')!, /顶点测试有限公司 不收集任何真实数据/)
  assert.equal(brandOutputs(load(ONESITE)).get('project.config.json'), undefined, 'no mini program, no project file')

  const dir = brandWith(ctx, 'brand.json', () => {})
  rmSync(join(dir, 'legal/cn/zh-CN/terms.md'))
  assert.throws(() => brandOutputs(load(dir)), /legal\/cn\/zh-CN\/terms\.md/)
})

test('legal Markdown becomes the blocks of the legal page', () => {
  assert.deepEqual(legalBlocks('<!-- note -->\n# Terms\n\nOne\ntwo [link](https://a.example) **bold**.\n\n## Part\n- a\n1. b\n\n| x | y |\n|---|---|\n| 1 | 2 |\n'), [
    { kind: 'title', text: 'Terms' }, { kind: 'text', text: 'One two link bold.' }, { kind: 'heading', text: 'Part' },
    { kind: 'item', text: 'a' }, { kind: 'item', text: 'b' }, { kind: 'item', text: 'x · y' }, { kind: 'item', text: '1 · 2' },
  ])
})

test('store texts and HarmonyOS: another brand brings its own; nothing of ours is used when it has none', () => {
  const ours = brandOutputs(load())
  assert.equal(ours.get('fastlane/metadata/copyright.txt'), '2026 北京公富信息技术有限公司\n')
  assert.equal(String(ours.get('fastlane/metadata/zh-Hant/support_url.txt')).trim(), 'https://www.aiworkdeck.com/zh-hant/faq')
  assert.match(String(ours.get('harmony/AppScope/app.json5')), /"bundleName": "com\.aiworkdeck\.mobile\.huawei"/)

  const acme = brandOutputs(load(ACME))
  assert.equal(String(acme.get('fastlane/metadata/en-US/name.txt')).trim(), 'Acme Desk')
  assert.equal(acme.has('fastlane/metadata/en-US/release_notes.txt'), false, 'our release notes are not used')
  assert.equal(String(acme.get('fastlane/metadata/en-US/marketing_url.txt')).trim(), 'https://www.acmedesk.example/en')
  assert.equal(brandOutputs(load(ONESITE)).has('harmony/AppScope/app.json5'), false)
})

test('the 包晴天 recharge hint is a switch, on only in the default brand', () => {
  assert.match(String(brandOutputs(load()).get('ios/Generated/Brand.swift')), /bqtRechargeHint = true/)
  for (const dir of [ACME, ONESITE]) assert.match(String(brandOutputs(load(dir)).get('ios/Generated/Brand.swift')), /bqtRechargeHint = false/)
})

test('a light-only brand gets nothing that follows the dark setting of the phone', (ctx) => {
  const light = brandOutputs(load(brandWith(ctx, 'brand.json', (b) => { b.features.darkMode = false })))
  assert.match(String(light.get('ios/Generated/Brand.xcconfig')), /BRAND_INTERFACE_STYLE = Light/)
  assert.match(String(light.get('ios/Generated/Brand.swift')), /darkMode = false/)
  assert.match(String(light.get('android/generated/kotlin/com/aiworkdeck/contract/Brand.kt')), /darkMode: Boolean = false/)
  for (const path of light.keys()) assert.doesNotMatch(path, /values-night|resources\/dark/)
  const colours = JSON.parse(String(light.get('ios/Generated/Resources/Brand.xcassets/LaunchBackground.colorset/Contents.json'))).colors
  assert.deepEqual(colours[0].color, colours[1].color, 'the launch screen is the same in light and dark')
})

test('a theme that sets only some radii keeps the neutral others; a colour group must be complete', (ctx) => {
  const own = load(brandWith(ctx, 'theme.json', (t) => { t.radius.mobile = { md: 7 } }))
  for (const file of ['ios/Generated/Tokens.swift', 'android/generated/kotlin/com/aiworkdeck/contract/Tokens.kt', 'harmony/contract/src/main/ets/Tokens.ets']) {
    const text = String(brandOutputs(own).get(file))
    assert.match(text, /\bmd\b.*7/, file)
    for (const key of ['sm', 'lg', 'field', 'pill']) assert.match(text, new RegExp(`\\b${key}\\b`), `${file} ${key}`)
  }
  const dir = brandWith(ctx, 'palette.json', (p) => { delete p.mobile.S.moving })
  assert.throws(() => load(dir), /mobile\.S\.moving/)
})

test('legal texts name the address of their own site', () => {
  const text = String(brandOutputs(load(ACME)).get('miniprogram/legal/text.ts'))
  const legal = JSON.parse(text.slice(text.indexOf('LegalBlock[]>> = ') + 'LegalBlock[]>> = '.length))
  assert.match(JSON.stringify(legal.cn.terms), /help@acmedesk\.example/)
  assert.match(JSON.stringify(legal.intl.terms), /help@acmedesk\.test/)
  assert.doesNotMatch(JSON.stringify(legal.intl), /acmedesk\.example/)
})

test('store texts: the default brand has every listing we publish, and a missing channel is reported', (ctx) => {
  assert.deepEqual(missingListings(load()), [])
  assert.equal([...brandOutputs(load()).keys()].filter((p) => /^(fastlane\/metadata|android\/store\/listing|harmony\/store\/listing)\//.test(p)).length, 46)
  const dir = brandWith(ctx, 'brand.json', () => {})
  rmSync(join(dir, 'store'), { recursive: true })
  assert.deepEqual(missingListings(load(dir)), ['store/appstore', 'store/googleplay', 'store/harmony'])
})

test('review 2635: store texts are built from store/ when brand.json does not name the folder', (ctx) => {
  const listing = (dir: string) => [...brandOutputs(load(dir))].filter(([p]) => /^(fastlane\/metadata|android\/store\/listing|harmony\/store\/listing)\//.test(p)).map(([p, text]) => [p, String(text)])
  const named = listing(brandWith(ctx, 'brand.json', (b) => { b.store = { ...b.store, dir: 'store' } }))
  for (const channel of ['fastlane/metadata', 'android/store/listing', 'harmony/store/listing']) assert.ok(named.some(([p]) => p.startsWith(channel)), channel)
  assert.deepEqual(listing(brandWith(ctx, 'brand.json', (b) => { delete b.store.dir })), named)
  const bare = listing(brandWith(ctx, 'brand.json', (b) => { delete b.store }))
  assert.deepEqual(bare, named.filter(([p]) => !/_category\.txt$/.test(p)), 'without a store block only the categories are missing')
})

test('review 2635: the brand build searches the exported .ipa and uploads nothing but the archive and the .ipa', () => {
  const ios = readFileSync(join(ROOT, '.github/workflows/brand-build.yml'), 'utf8').split('\n  ios:\n')[1]!
  const step = ios.split('- name: Export the .ipa')[1]!.split('\n      - ')[0]!
  assert.match(step, /-exportPath "\$RUNNER_TEMP\/export"/, 'export logs stay out of the upload')
  assert.ok(step.indexOf('-exportArchive') < step.indexOf('check-output.mjs "${ipas[@]}"') && step.indexOf('check-output.mjs') < step.indexOf('cp "${ipas[@]}"'), 'searched after the export and before the copy')
  const upload = /upload-artifact@v4\n\s+with:\n([\s\S]*?)\n      - /.exec(ios)![1]!
  assert.deepEqual(upload.match(/out\/\S+/g), ['out/App.xcarchive.zip', 'out/*.ipa'])
})

test('the name under the icon, the selected mark and the debug name belong to the brand', () => {
  const acme = brandOutputs(load(ACME)), ours = brandOutputs(load())
  const label = (files: Map<string, any>, path: string, name: string) => JSON.parse(String(files.get(path))).string.find((s: any) => s.name === name).value
  const zh = 'harmony/entry/src/main/resources/base/element/string.json', en = 'harmony/entry/src/main/resources/en_US/element/string.json'
  assert.equal(label(acme, zh, 'EntryAbility_label'), '顶点')
  assert.equal(label(acme, en, 'EntryAbility_label'), 'Acme')
  assert.match(String(ours.get('miniprogram/utils/contract/brand.ts')), /"selected":"#4C7A52"/)
  assert.doesNotMatch(String(acme.get('miniprogram/utils/contract/brand.ts')), /#4C7A52|#B8842B/)
  assert.match(String(ours.get('android/generated/brand.properties')), /^devLabel=AWD Dev$/m)
  assert.match(String(acme.get('android/generated/brand.properties')), /^devLabel=Acme Dev$/m)
})

test('Android release workflow leaves the key alias to the brand', () => {
  assert.doesNotMatch(readFileSync(join(ROOT, '.github/workflows/android-release.yml'), 'utf8'), /keyAlias=/)
  assert.match(String(brandOutputs(load()).get('android/generated/brand.properties')), /^signingKeyAlias=aiworkdeck$/m)
  assert.match(String(brandOutputs(load(ACME)).get('android/generated/brand.properties')), /^signingKeyAlias=acmedesk$/m)
})

test('the palette check reads the files the builds compile', (ctx) => {
  const file = join(ROOT, 'ios/Generated/Tokens.swift')
  const before = readFileSync(file)
  ctx.after(() => writeFileSync(file, before))
  const check = (dir: string) => spawnSync(process.execPath, ['scripts/check-palette.mjs'], { cwd: ROOT, encoding: 'utf8', env: { ...process.env, AWD_BRAND_DIR: dir } }).status === 0
  // The files are there for one brand; the check has to accept that one and no other.
  const generated = ['', ACME, ONESITE].filter(check)
  assert.equal(generated.length, 1)
  writeFileSync(file, '// not colours')
  assert.equal(check(generated[0]!), false)
})

test('a missing app icon stops the build and is named', (ctx) => {
  const without = (change: (b: any) => void) => () => brandOutputs(load(brandWith(ctx, 'brand.json', change)))
  assert.throws(without((b) => { delete b.assets.appIcon.mobile }), /assets\.appIcon\.mobile: the iPhone app/)
  assert.throws(without((b) => { delete b.assets.appIcon.mobile; delete b.ids.ios }), /assets\.appIcon\.mobile: the HarmonyOS app/)
  assert.throws(without((b) => { delete b.assets.appIcon.androidForeground }), /androidForeground/)
})

test('a brand with only an international site gets no address of a mainland site', (ctx) => {
  const files = brandOutputs(load(brandWith(ctx, 'brand.json', (b) => { b.sites.default = 'intl'; b.sites.cn.enabled = false })))
  for (const [path, content] of files) assert.doesNotMatch(String(content), /acmedesk\.example\b/, path)
  assert.match(String(files.get('ios/Generated/Brand.swift')), /defaultSite = "intl"/)
})

test('phone radii are whole numbers: Kotlin and ArkTS take no other', (ctx) => {
  for (const value of [18.5, -1, 1e10, '18']) {
    const dir = brandWith(ctx, 'theme.json', (t) => { t.radius.mobile.field = value })
    assert.throws(() => load(dir), /radius\.mobile\.field/, String(value))
    // The same through the commands a build runs.
    const run = spawnSync(process.execPath, ['contract/tools/gen.mjs', '--brand'], { cwd: ROOT, encoding: 'utf8', env: { ...process.env, AWD_BRAND_DIR: dir } })
    assert.notEqual(run.status, 0)
    assert.match(run.stderr, /radius\.mobile\.field/)
  }
})
