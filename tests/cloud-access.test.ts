// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import test from 'node:test'
import assert from 'node:assert/strict'
import { cloudCanRead, cloudCanWrite, cloudCanUse, cloudNoticeKey, type CloudAccess } from '../miniprogram/utils/cloud-access.ts'
const access: CloudAccess = {canUse: true, canWrite: true, canRead: true, reason: 'ready', epoch: 1, includedStorageBytes: 0, cleanupEligible: false, notificationStatus: 'none', frozen: false, cleanupState: 'none'}
test('non subscribers receive authoritative cloud permissions without becoming subscribers', () => {
 const value = {subscriptionActive: false, cloudAccess: access}
 assert.equal(cloudCanUse(value), true); assert.equal(cloudCanWrite(value), true); assert.equal(cloudCanRead(value), true)
 assert.equal(value.subscriptionActive, false)
})
test('restricted subscriber can still read but cannot start paid work or upload', () => {
 const value = {subscriptionActive: true, cloudAccess: {...access, canUse: false, canWrite: false}}
 assert.equal(cloudCanUse(value), false); assert.equal(cloudCanWrite(value), false); assert.equal(cloudCanRead(value), true)
})
test('cleanup denies access regardless of stale subscription; absent fields use legacy response only', () => {
 const value = {subscriptionActive: true, cloudAccess: {...access, canUse: false, canWrite: false, canRead: false, cleanupState: 'complete'}}
 assert.equal(cloudCanUse(value), false); assert.equal(cloudCanRead(value), false); assert.equal(cloudCanWrite(value), false)
 assert.equal(cloudCanRead({subscriptionActive: true}), true)
 assert.equal(cloudCanRead({subscriptionActive: false}), false)
})

const none = {subscriptionActive: false, cloudAccess: {...access, canUse: false, canWrite: false, canRead: false, reason: 'policy_required'}}
const offer = {accepted: false, acceptEnabled: true, egressPrice: {cashCentsPerGiB: 60, cashCurrency: 'CNY', gibBytes: 1073741824}} as const
test('the missing-access sentence names pay as you go only while this app can turn it on', () => {
 for (const base of ['backup.subscriptionRequired', 'personal.subscription'] as const) {
  assert.equal(cloudNoticeKey({...none, billing: offer}, base, 'open'), `${base}.postpaid`)
  for (const billing of [undefined, null, 'x', {}, {...offer, acceptEnabled: false}, {...offer, acceptEnabled: 'true'}, {...offer, egressPrice: undefined}] as any[]) {
   assert.equal(cloudNoticeKey({...none, billing}, base, 'open'), base, JSON.stringify(billing))
  }
  assert.equal(cloudNoticeKey({subscriptionActive: false}, base, 'open'), base, 'older server')
 }
})
test('someone who already accepted, or is frozen, is sent to the account status', () => {
 assert.equal(cloudNoticeKey({...none, billing: {...offer, accepted: true}}, 'personal.subscription', 'open'), 'postpaid.restricted')
 assert.equal(cloudNoticeKey({...none, cloudAccess: {...none.cloudAccess, frozen: true}, billing: offer}, 'personal.subscription', 'open'), 'postpaid.restricted')
})
