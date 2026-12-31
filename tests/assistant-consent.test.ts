// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** What the user reads before turning on the assistant (dev-board#3076): four parts, and each site names its own processor. */
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'

const folder = new URL('../contract/strings/', import.meta.url)
const KEYS = ['title', 'content.title', 'content', 'processor.title', 'processor.cn', 'processor.intl', 'billing.title', 'billing', 'off.title', 'off']
  .map((key) => 'personal.assistantConsent.' + key)
const BAILIAN = /Bailian|百炼|百煉/
const DATABASES = /Qichacha|企查查/

for (const file of readdirSync(folder).filter((name) => name.endsWith('.json'))) {
  test(`assistant consent, ${file}: every part is written and each site names its own processor`, () => {
    const texts = JSON.parse(readFileSync(new URL(file, folder), 'utf8'))
    const strings: Record<string, string> = texts.strings ?? texts
    for (const key of [...KEYS, 'personal.assistantConsent']) assert.ok(strings[key]?.trim(), key)
    const cn = strings['personal.assistantConsent.processor.cn'], intl = strings['personal.assistantConsent.processor.intl']
    assert.match(cn, BAILIAN); assert.doesNotMatch(cn, /OpenRouter/)
    assert.match(intl, /OpenRouter/); assert.doesNotMatch(intl, BAILIAN)
    for (const text of [cn, intl]) { assert.match(text, DATABASES); assert.ok(text.includes('[[brand]]')) }
  })
}

test('assistant consent: there are 20 languages', () => {
  assert.equal(readdirSync(folder).filter((name) => name.endsWith('.json')).length, 20)
})
