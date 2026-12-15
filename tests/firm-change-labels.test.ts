// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'

const read = (path: string) => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const KEYS = ['before', 'after', 'added', 'removed'].map(k => 'firm.change.' + k)

test('every kind of change is named by a word, not by colour alone, on iOS and Android', () => {
  for (const path of ['ios/Sources/Features/Firm/FirmMatterView.swift', 'android/app/src/main/kotlin/com/aiworkdeck/mobile/features/firm/FirmMatterScreen.kt']) {
    for (const key of KEYS) assert.ok(read(path).includes(`tr("${key}")`), `${path}: ${key}`)
  }
})

test('the four words differ in every language', () => {
  for (const file of readdirSync(new URL('../contract/strings/', import.meta.url))) {
    const s = JSON.parse(read('contract/strings/' + file))
    assert.equal(new Set(KEYS.map(k => s[k])).size, 4, file)
  }
})
