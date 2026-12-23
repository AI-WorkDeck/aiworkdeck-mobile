// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// contract/tools/brand-harmony.mjs — bundle name, app name and icon of the HarmonyOS app.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'
import { fillTemplate } from './brand.mjs'

const TEMPLATES = [
  'AppScope/app.json5',
  'AppScope/resources/base/element/string.json',
  'entry/src/main/resources/base/element/string.json',
  'entry/src/main/resources/en_US/element/string.json',
]

/** A square PNG in one colour, for the background layer of the icon. */
function solidPng(hex, size) {
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data])
    const length = Buffer.alloc(4), crc = Buffer.alloc(4)
    length.writeUInt32BE(data.length)
    crc.writeUInt32BE(crc32(body))
    return Buffer.concat([length, body, crc])
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(size, 0)
  header.writeUInt32BE(size, 4)
  header.set([8, 2, 0, 0, 0], 8) // 8 bits, RGB
  const row = Buffer.concat([Buffer.from([0]), Buffer.alloc(size * 3, Buffer.from(hex.slice(1), 'hex'))])
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', header), chunk('IDAT', deflateSync(Buffer.alloc(row.length * size, row))), chunk('IEND', Buffer.alloc(0))])
}

function icons(c) {
  const { brand, root } = c
  if (brand.isDefault) return Object.fromEntries(['app_icon', 'background', 'foreground', 'startIcon'].map((n) => [n, readFileSync(join(root, 'design/harmony-icon', `${n}.png`))]))
  const background = brand.loaded.brand.assets.appIcon.androidBackground ?? '#FFFFFF'
  const whole = readFileSync(brand.neededAsset('appIcon.mobile', 'HarmonyOS'))
  const foreground = brand.asset('appIcon.androidForeground')
  return {
    app_icon: whole,
    startIcon: whole,
    background: background.startsWith('#') ? solidPng(background, 1024) : readFileSync(brand.asset('appIcon.androidBackground')),
    foreground: foreground ? readFileSync(foreground) : whole,
  }
}

/** Dark start screen; a brand without a dark theme does not get it. */
const DARK = 'entry/src/main/resources/dark/element/color.json'

export function harmonyFiles(c) {
  if (!c.brand.loaded.brand.ids.harmony?.bundleName) return [] // this brand has no HarmonyOS app
  const { app_icon, startIcon, background, foreground } = icons(c)
  const app = 'harmony/AppScope/resources/base/media', entry = 'harmony/entry/src/main/resources/base/media'
  return [
    ...[...TEMPLATES, ...(c.brand.darkMode ? [DARK] : [])].map((file) => [`harmony/${file}`, fillTemplate(c, `harmony-templates/${file}`)]),
    [`${app}/app_icon.png`, app_icon], [`${app}/background.png`, background], [`${app}/foreground.png`, foreground],
    [`${entry}/startIcon.png`, startIcon], [`${entry}/background.png`, background], [`${entry}/foreground.png`, foreground],
  ]
}
