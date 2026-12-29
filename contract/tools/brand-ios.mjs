// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-ios.mjs — build settings, permission texts, icon and system colours of the iPhone and Watch apps.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { BRAND_HEADER } from './brand.mjs'

export function iosIds(brand) {
  const { ios } = brand.loaded.brand.ids
  if (!ios) return null // this brand has no iPhone app
  const keychainService = ios.keychainService ?? `${ios.bundleId}.session`
  return { ...ios, keychainService, prefix: keychainService.replace(/\.session$/, '') }
}

/** Provisioning profiles, made by hand in App Store Connect under these names. */
function profiles(brand) {
  const name = brand.loaded.brand.name.locales['en-US']?.full ?? brand.loaded.brand.name.full
  return { app: `${name} AppStore`, liveActivity: `${name} LiveActivity AppStore`, watch: `${name} Watch AppStore` }
}

function colorset(light, dark) {
  const color = (hex) => {
    const [red, green, blue] = [1, 3, 5].map((i) => `0x${hex.slice(i, i + 2).toUpperCase()}`)
    return { 'color-space': 'srgb', components: { red, green, blue, alpha: '1.000' } }
  }
  const dim = { appearances: [{ appearance: 'luminosity', value: 'dark' }] }
  return json({ colors: [{ idiom: 'universal', color: color(light) }, { idiom: 'universal', ...dim, color: color(dark) }] })
}
const json = (value) => JSON.stringify({ ...value, info: { author: 'xcode', version: 1 } }, null, 2) + '\n'

/** InfoPlist.strings of one app: the texts in ios/InfoPlist plus the app name where a language has its own. */
function infoPlistStrings(c, app, folder) {
  const { brand, root } = c
  const base = brand.loaded.brand.name.short
  const text = (code) => {
    const file = join(root, 'ios', 'InfoPlist', `${app}.${code}.strings`)
    return existsSync(file) ? readFileSync(file, 'utf8') : null
  }
  return brand.locales.flatMap((code) => {
    const name = brand.names[code]
    const own = text(code)
    if (own === null && name === base) return []
    const nameLine = name === base ? '' : `"CFBundleDisplayName" = ${JSON.stringify(name)};\n`
    return [[`${folder}/${code}.lproj/InfoPlist.strings`, `/* ${BRAND_HEADER} */\n${nameLine}${brand.resolve(own ?? text(code === 'zh-Hant' ? 'zh-Hans' : 'en'), code)}`]]
  })
}

export function iosBuildFiles(c) {
  const { brand } = c
  const ids = iosIds(brand)
  if (!ids) return []
  const names = profiles(brand)
  const { logo } = brand.loaded.palette
  // The launch screen of the default brand still has the paper colour of the palette before last; kept because the
  // default brand must not change. Other brands start on their own page colour.
  const launch = brand.isDefault ? ['#F1EFE7', '#191713'] : [c.tokens.L.bg, brand.darkMode ? c.tokens.D.bg : c.tokens.L.bg]
  const icon = readFileSync(brand.neededAsset('appIcon.mobile', 'iPhone'))
  const iconset = (platform) => json({ images: [{ filename: 'Icon-1024.png', idiom: 'universal', platform, size: '1024x1024' }] })
  const phone = 'ios/Generated/Resources', watch = 'ios/Generated/WatchResources'
  return [
    ['ios/Generated/Brand.xcconfig', `// ${BRAND_HEADER}
BRAND_DISPLAY_NAME = ${brand.loaded.brand.name.short}
BRAND_TEAM_ID = ${ids.teamId}
BRAND_BUNDLE_ID = ${ids.bundleId}
BRAND_PROFILE_APP = ${names.app}
BRAND_PROFILE_LIVE_ACTIVITY = ${names.liveActivity}
BRAND_PROFILE_WATCH = ${names.watch}
BRAND_INTERFACE_STYLE = ${brand.darkMode ? 'Automatic' : 'Light'}
`],
    // The same values for fastlane and scripts/check-ios-release.py.
    ['ios/Generated/ios.json', JSON.stringify({
      teamId: ids.teamId,
      bundleId: ids.bundleId,
      profiles: { [ids.bundleId]: names.app, [`${ids.bundleId}.LiveActivity`]: names.liveActivity, [`${ids.bundleId}.watchkitapp`]: names.watch },
    }, null, 2) + '\n'],
    [`${phone}/Brand.xcassets/Contents.json`, json({})],
    [`${phone}/Brand.xcassets/AppIcon.appiconset/Contents.json`, iconset('ios')],
    [`${phone}/Brand.xcassets/AppIcon.appiconset/Icon-1024.png`, icon],
    [`${phone}/Brand.xcassets/AccentColor.colorset/Contents.json`, colorset(logo['mark-deep'], logo['mark-light'])],
    [`${phone}/Brand.xcassets/LaunchBackground.colorset/Contents.json`, colorset(...launch)],
    [`${watch}/Brand.xcassets/Contents.json`, json({})],
    [`${watch}/Brand.xcassets/AppIcon.appiconset/Contents.json`, iconset('watchos')],
    [`${watch}/Brand.xcassets/AppIcon.appiconset/Icon-1024.png`, icon],
    ...infoPlistStrings(c, 'app', phone),
    ...infoPlistStrings(c, 'watch', watch),
  ]
}
