// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// dev-board#2341: the first-run privacy notice is shown in short paragraphs. Layout only: with the line breaks taken
// out, every language is byte-identical to the text published before the change (sha256 of main at e46a10d).
import { trIn } from '../harmony/entry/src/main/ets/design/L10n.ets'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'

const PUBLISHED: Record<string, string> = {
  'ar': '6ac5ccb63706bef60da5a1184102a353322883976fbf2b290d1b724393e5a884',
  'de': '5e1f686e82e76a21335a974b0c7921ca26bba2ab80de7a0e0dae1fe840da2e8f',
  'el': '281ec8d369c5dacd218a6ac2fcf72bec6faa6ff2ad292f3fa4e34e8dd13832f7',
  'en': '682a9144c15e8e84cd439543a9bd8c5a97829585150a3af10ad2563a445ed5fd',
  'es': '18a4ec12c3a2e9f2a4daffc8fe25cbcc6f5611d434d50c0543e9970746f464ce',
  'fr': '5b7a3cda66c93aa0465db8c27609f06580143d3a56702b6e5428bda6cf3ba0e0',
  'hi': '58965e76ea99e55eb40a7fdfe88e7ce44be8e9f0ff85dfdd4cf360b40b4f1062',
  'id': '747fd5cc345eccdfdea21c3fea570089ee8ad2827c20355526ab19b5177ee301',
  'it': 'cc5bc88966fd426eb6c3d22dd743c3edfcb76fa6019f96ec34aabd436b1b98f6',
  'ja': '45e052f5f211760a524d5b4fdde88119c2ce1db16a6a608fd6c570355a849399',
  'ko': 'b0255893923b8d1fe2e3e99101395a4c74737d2470dde03ea8011a7220b5fb48',
  'ms': '41818820fabc523c97ea4d973bf85f1dd7ba06f7bf3e68d06110ea985d58a6c4',
  'nl': '091d5f2d48bde5d137a54cfa2af2a2a65cc59e27f69d00ab125b6cfe57d68b13',
  'pt-BR': 'b793c545bdcc2bb53e525c41b6b48f03877cecb4d3ea6d2f162c044382373315',
  'ru': 'fdfa14c904fb914724d42197d19a533a3b545b571b02fe90b3d486f44acd4352',
  'th': '65c7e2d16ed7050b14e80f4763f17823c3be650f239c8d6296ab203c45e43d42',
  'tr': '017ed7c2719c23e247b9dda3c7f500265e5fd331828af78c95421f0ad7d98916',
  'vi': 'a34f402b98a2016be509d2102a1da7e52fcda6c20346f5e6581a09a6be049b35',
  'zh-Hans': '7d0f4dd41719cc079bc17d1d13a3edd12681705dd1441ba0dd9b4545498ba877',
  'zh-Hant': '7a44199e0d28b6d56cae482ce220f6108d91104fc4d8f2ebea71dcff63765e6a',
}
const dir = new URL('../contract/strings/', import.meta.url)
const summary = (locale: string): string => trIn(locale, 'privacy.summary')

test('privacy notice: not one character of the text changed in any language, only paragraph breaks were added', () => {
  assert.deepEqual(readdirSync(dir).map(f => f.replace('.json', '')).sort(), Object.keys(PUBLISHED).sort())
  for (const [locale, sha] of Object.entries(PUBLISHED)) {
    assert.equal(createHash('sha256').update(summary(locale).replaceAll('\n', '')).digest('hex'), sha, locale)
  }
})

test('privacy notice: every language is split into at least five short paragraphs', () => {
  for (const locale of Object.keys(PUBLISHED)) {
    const parts = summary(locale).split('\n\n')
    assert.ok(parts.length >= 5 && parts.every(p => p.trim().length > 0), locale + ' ' + parts.length)
  }
})
