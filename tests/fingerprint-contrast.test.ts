// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2338: in the transfer detail, the line that says what the file fingerprint is for must be readable
// (WCAG 4.5:1 on the page background), and where the file is comes before the fingerprint.
import { loadContract } from '../contract/tools/lib.mjs'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = (path: string) => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const tokens = loadContract(new URL('..', import.meta.url).pathname).tokens
const luminance = (hex: string) => {
  const [r, g, b] = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255).map(c => c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)
  return 0.2126 * r! + 0.7152 * g! + 0.0722 * b!
}
const contrast = (a: string, b: string) => { const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x); return (hi! + 0.05) / (lo! + 0.05) }

for (const [platform, path, label, lines] of [
  // An adaptive role (T.LD.x) is checked by its light value; the dark pairs are gated by scripts/check-palette.mjs.
  ['iOS', 'ios/Sources/Features/Queue/QueueView.swift', /tr\("details\.fingerprint"\).*T\.LD?\.(\w+)/, 'ios/Sources/Model/CapturePresentation.swift'],
  ['Android', 'android/app/src/main/kotlin/com/aiworkdeck/mobile/features/queue/QueueScreen.kt', /tr\("details\.fingerprint"\).*Tk\.L\.(\w+)/, 'android/app/src/main/kotlin/com/aiworkdeck/mobile/features/queue/QueueSections.kt'],
] as const) {
  test(`${platform} transfer detail: the fingerprint line is at least 4.5:1 and comes after where the file is`, () => {
    const source = read(path)
    const match = label.exec(source)
    assert.ok(match, 'fingerprint line not found')
    const ratio = contrast(tokens.L[match[1]!], tokens.L.bg)
    assert.ok(ratio >= 4.5, `${match[1]} on bg is ${ratio.toFixed(2)}:1`)
    // The status lines, where the file is among them, come from queueDetailLines.
    assert.match(read(lines), /queueDetailLines\([\s\S]*?item\.state\.whereItIs/)
    const destination = source.lastIndexOf('queueDetailLines(item', match.index)
    assert.ok(destination > 0 && destination < match.index, 'destination must precede the fingerprint')
  })
}
