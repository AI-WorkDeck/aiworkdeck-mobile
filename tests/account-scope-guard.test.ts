// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#3091: a screen gets captures only from the one place that filters them by account. The full list of the
// phone may be read by the files below alone; a new page that reads it fails here.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'

const root = join(import.meta.dirname, '..')
interface End { name: string, dir: string, ext: RegExp, full: RegExp, allowed: string[], refreshOnly?: [string, RegExp] }

const ends: End[] = [
  { name: 'iOS', dir: 'ios/Sources', ext: /\.swift$/, full: /\bloadAllAccounts\b/,
    allowed: ['Services/EvidenceStore.swift', 'Services/UploadQueue.swift', 'Services/ArchiveMoveQueue.swift', 'Services/CloudEpoch.swift', 'App/AppModel.swift'],
    refreshOnly: ['App/AppModel.swift', /^    func refresh\(\) async \{$/] },
  { name: 'Android', dir: 'android/app/src/main/kotlin/com/aiworkdeck/mobile', ext: /\.kt$/, full: /\bloadAllAccounts\b/,
    allowed: ['services/EvidenceStore.kt', 'services/UploadQueue.kt', 'services/ArchiveMoveQueue.kt', 'services/CloudEpoch.kt', 'AppModel.kt'],
    refreshOnly: ['AppModel.kt', /^    (private )?suspend fun refresh\(/] },
  { name: 'HarmonyOS', dir: 'harmony/entry/src/main/ets', ext: /\.ets$/, full: /\bloadAllAccounts\b/,
    allowed: ['services/EvidenceStore.ets', 'services/UploadQueue.ets', 'services/CloudEpoch.ets', 'ScreenshotMode.ets', 'AppModel.ets'],
    refreshOnly: ['AppModel.ets', /^  (private )?async refresh\(/] },
  // utils/api.ts only adds a missing projectUid to rows of the queue and hands nothing to a page.
  { name: 'mini program', dir: 'miniprogram', ext: /\.(ts|wxml|wxs)$/, full: /awd\.queue/, allowed: ['utils/queue.ts', 'utils/api.ts'] },
]
const code = (text: string) => text.replace(/\/\*[\s\S]*?\*\//g, c => c.replace(/[^\n]/g, '')).replace(/(^|\s)\/\/.*$/gm, '$1')

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
    entry.isDirectory() ? (entry.name === 'node_modules' ? [] : files(join(dir, entry.name))) : [join(dir, entry.name)])
}
function offenders(end: End, sources: Array<[string, string]>): string[] {
  const found: string[] = []
  for (const [path, text] of sources) {
    const lines = code(text).split('\n')
    lines.forEach((line, i) => {
      if (!end.full.test(line)) return
      if (!end.allowed.includes(path)) { found.push(path + ':' + (i + 1)); return }
      if (end.refreshOnly?.[0] !== path) return
      // The enclosing member is the last one that starts at member indentation.
      const indent = end.name === 'HarmonyOS' ? /^  [a-z].*\{$/ : /^    (?=\S).*\bfunc?\b/
      const member = lines.slice(0, i + 1).reverse().find(l => indent.test(l)) ?? ''
      if (!end.refreshOnly[1].test(member)) found.push(path + ':' + (i + 1))
    })
  }
  return found
}
const sourcesOf = (end: End): Array<[string, string]> => files(join(root, end.dir)).filter(f => end.ext.test(f))
  .map(f => [relative(join(root, end.dir), f), readFileSync(f, 'utf8')])

for (const end of ends) {
  test(end.name + ': no page reads the captures of every account', () => {
    const sources = sourcesOf(end)
    for (const path of end.allowed) assert.ok(sources.some(([p, text]) => p === path && end.full.test(code(text))), path + ' no longer needs to be on the list')
    assert.deepEqual(offenders(end, sources), [])
  })
  test(end.name + ': the check catches a page that does', () => {
    const line = end.name === 'mini program' ? "wx.getStorageSync('awd.queue')" : 'let all = await store.loadAllAccounts()'
    assert.deepEqual(offenders(end, [['pages/NewPage', '// loadAllAccounts awd.queue\n' + line]]), ['pages/NewPage:2'])
    if (!end.refreshOnly) return
    const [path] = end.refreshOnly
    const real = sourcesOf(end).find(([p]) => p === path)![1]
    const added = end.name === 'HarmonyOS' ? '\n  async shortcut() {\n    ' : end.name === 'iOS' ? '\n    func shortcut() {\n        ' : '\n    fun shortcut() {\n        '
    assert.equal(offenders(end, [[path, real + added + line]]).length, 1)
  })
}
