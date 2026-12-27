// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import * as types from '../../harmony/entry/src/main/ets/services/ApiTypes.ets'
import * as money from '../../harmony/entry/src/main/ets/model/Money.ets'

test('billing snapshot carries the currency; an old answer without it takes the account site', () => {
  const sub = { active: true, availableCents: 2500, monthlyLimitCents: 74500, monthlyUsedCents: 22, weeklyLimitCents: 20000, weeklyUsedCents: 18600 }
  const intl = types.decodeBillingSnapshot({ balanceCents: 0, currency: 'USD', subscription: sub } as any, 'CNY')
  assert.equal(intl.currency, 'USD')
  assert.equal(intl.subscription?.availableCents, 2500)
  assert.equal(intl.billingLine, 'standard')
  assert.equal(types.decodeBillingSnapshot({ balanceCents: 0 } as any, 'CNY').currency, 'CNY')
})

test('fixture: balance display', () => {
  const cases = JSON.parse(readFileSync(new URL('../../contract/fixtures/billing.json', import.meta.url), 'utf8')).balance
  for (const k of cases) assert.equal(money.formatMoney(k.json.balanceCents, k.json.currency), k.display ?? k.expect.display, k.name)
})
