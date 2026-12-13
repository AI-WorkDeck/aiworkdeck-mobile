// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// 1.12.4 simulator walk (2026-12-13): pages with the native navigation bar inherited app.json's black title text and
// WeChat's default black bar, so 用户协议 / 隐私政策 showed no title, back arrow or status bar (looked like a dead end
// on the reviewer's own path). The guest "return to tabs" button on the capture page took WeChat's default 184px
// button width and covered the library thumbnail.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, existsSync } from 'node:fs'

const root = new URL('../miniprogram/', import.meta.url)
const app = JSON.parse(readFileSync(new URL('app.json', root), 'utf8'))

function luminance(hex: string): number {
  const m = /^#([0-9a-f]{6})$/i.exec(hex)
  assert.ok(m, 'navigationBarBackgroundColor must be #RRGGBB, got ' + hex)
  const n = parseInt(m[1], 16)
  const ch = [n >> 16, (n >> 8) & 255, n & 255].map(v => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4 })
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2]
}

test('every page with the native navigation bar shows its title and back arrow (text contrasts with the bar)', () => {
  const nativeNav: string[] = []
  for (const p of app.pages as string[]) {
    const file = new URL(p + '.json', root)
    const cfg = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {}
    const style = cfg.navigationStyle ?? app.window.navigationStyle
    if (style !== 'default') continue
    nativeNav.push(p)
    const bg = cfg.navigationBarBackgroundColor ?? app.window.navigationBarBackgroundColor ?? '#000000'
    const text = cfg.navigationBarTextStyle ?? app.window.navigationBarTextStyle ?? 'white'
    const textLum = text === 'black' ? 0 : 1
    const bgLum = luminance(bg)
    const ratio = (Math.max(textLum, bgLum) + 0.05) / (Math.min(textLum, bgLum) + 0.05)
    assert.ok(ratio >= 4.5, `${p}: ${text} title on ${bg} has contrast ${ratio.toFixed(2)} (needs 4.5)`)
  }
  assert.ok(nativeNav.includes('pages/legal/legal'), 'legal page uses the native bar (title + back arrow)')
})

test('capture page: the guest return button is compact and kept off the shutter row', () => {
  const wxml = readFileSync(new URL('pages/index/index.wxml', root), 'utf8')
  const wxss = readFileSync(new URL('pages/index/index.wxss', root), 'utf8')
  const btn = /<button[^>]*class="personal-return"[^>]*>/.exec(wxml)
  assert.ok(btn, 'personal-return button exists')
  assert.match(btn[0], /size="mini"/, 'mini size: a default WeChat button is 184px wide and covered the library thumbnail')
  const finder = wxml.indexOf('<view class="finder">')
  const ctrl = wxml.indexOf('<view class="ctrl">')
  const at = wxml.indexOf(btn[0])
  assert.ok(finder >= 0 && at > finder && at < ctrl, 'button sits in the viewfinder, not over the control row')
  const rule = /\.personal-return\s*\{([^}]*)\}/.exec(wxss)
  assert.ok(rule, '.personal-return rule exists')
  assert.match(rule[1], /\btop:/, 'anchored to the top of the viewfinder')
  assert.doesNotMatch(rule[1], /\bbottom:/, 'not anchored above the shutter row')
})
