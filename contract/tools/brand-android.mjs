// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-android.mjs — application ids, app name, launcher icon and window theme of the Android app.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { BRAND_HEADER } from './brand.mjs'

const RES = 'android/generated/res'
const RES_LOCALE = { 'zh-Hans': 'zh', 'zh-Hant': 'b+zh+Hant', 'pt-BR': 'pt-rBR', id: 'in' }
const resources = (body) => `<?xml version="1.0" encoding="utf-8"?>\n<!-- ${BRAND_HEADER} -->\n<resources>\n${body}</resources>\n`
const xmlText = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/"/g, '\\"')
/** Java properties, read as UTF-8 by app/build.gradle.kts. */
const properties = (o) => `# ${BRAND_HEADER}\n${Object.entries(o).map(([k, v]) => `${k}=${String(v).replace(/\\/g, '\\\\')}`).join('\n')}\n`

export function androidBuildFiles(c) {
  const { brand, root } = c
  const { ids, name } = brand.loaded.brand
  if (!ids.android?.applicationIdCn && !ids.android?.applicationIdIntl) return [] // this brand has no Android app
  const background = brand.loaded.brand.assets.appIcon.androidBackground
  const colour = background?.startsWith('#')
  const foreground = brand.asset('appIcon.androidForeground')
  const monochrome = brand.asset('appIcon.androidMonochrome')
  if (!foreground || !background) throw new Error('brand.json lacks assets.appIcon.androidForeground or androidBackground: the Android launcher icon needs both')

  const icon = `<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@${colour ? 'color' : 'mipmap'}/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
${monochrome ? '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>\n' : ''}</adaptive-icon>
`
  const layers = Object.entries({ ic_launcher_foreground: foreground, ic_launcher_monochrome: monochrome, ...(colour ? {} : { ic_launcher_background: brand.asset('appIcon.androidBackground') }) })
  return [
    ['android/generated/brand.properties', properties({
      applicationIdIntl: ids.android.applicationIdIntl ?? '',
      applicationIdCn: ids.android.applicationIdCn ?? '',
      wxpayAppId: ids.android.wxpayAppId ?? '',
      signingKeyAlias: ids.android.signingKeyAlias ?? '',
      appLabel: name.short.replace(/['"\\]/g, '\\$&'),
      devLabel: brand.isDefault ? 'AWD Dev' : `${name.short.replace(/['"\\]/g, '\\$&')} Dev`,
      appName: name.full,
      keyFolder: `${ids.dataDirName}/android`,
    })],
    ...['ic_launcher', 'ic_launcher_round'].map((n) => [`${RES}/mipmap-anydpi-v26/${n}.xml`, icon]),
    ...(colour ? [[`${RES}/values/ic_launcher_background.xml`, resources(`    <color name="ic_launcher_background">${background}</color>\n`)]] : []),
    // Android scales the 432 px layers down. The default brand keeps its hand-made smaller sizes, so its icon stays exact.
    ...layers.filter(([, file]) => file).map(([layer, file]) => [`${RES}/mipmap-xxxhdpi/${layer}.png`, readFileSync(file)]),
    ...(brand.isDefault ? ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi'].flatMap((d) => ['foreground', 'monochrome'].map((l) => {
      const file = `mipmap-${d}/ic_launcher_${l}.png`
      return [`${RES}/${file}`, readFileSync(join(root, 'design/android-icon', file))]
    })) : []),
    ...(brand.darkMode ? [[`${RES}/values-night/themes.xml`, resources('    <style name="Theme.Workdeck" parent="@android:style/Theme.Material.NoActionBar" />\n')]] : []),
    // The name is a plain resource, not a resValue: lint wants a base text for every translated one.
    [`${RES}/values/app_label.xml`, resources(`    <string name="app_label">${xmlText(name.short)}</string>\n`)],
    ...Object.entries(brand.names).filter(([, n]) => n !== name.short)
      .map(([code, n]) => [`${RES}/values-${RES_LOCALE[code] ?? code}/app_label.xml`, resources(`    <string name="app_label">${xmlText(n)}</string>\n`)]),
  ]
}
