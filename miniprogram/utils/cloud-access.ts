// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { BQT_RECHARGE_HINT, RECHARGE, SITE } from './contract/brand'

/** Capability responses are authoritative; legacy fallback is only for older servers. */
export interface CloudAccess { canUse: boolean; canWrite: boolean; canRead: boolean; reason: string; epoch?: number; includedStorageBytes?: number; caseId?: string | null; cleanupEligible?: boolean; notificationStatus?: string; frozen?: boolean; cleanupState?: string }
export interface CloudState { cloudAccess?: CloudAccess; billing?: Partial<PostpaidBilling> | null; subscriptionActive: boolean }
export function cloudCanRead(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canRead === true : state.subscriptionActive }
export function cloudCanWrite(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canWrite === true : state.subscriptionActive }
export function cloudCanUse(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canUse === true : state.subscriptionActive }
/**
 * Whether Settings offers pay as you go to this account: Settings hides the entry, and every sentence naming it, by this
 * one answer. BQT accounts have no entry, when the brand sends them to the BQT app. `unknown`: the balance has not been read, so nothing is promised.
 */
export type PostpaidEntry = 'open' | 'bqt' | 'unknown'
export function postpaidEntry(balance: { billingLine?: string } | null): PostpaidEntry {
  if (!balance) return 'unknown'
  return BQT_RECHARGE_HINT && balance.billingLine === 'bqt' ? 'bqt' : 'open'
}
/**
 * Text key for "no cloud access". Pay as you go is named only while Settings can turn it on: this account has the entry
 * and the server has a switch for it. `.intl` names no way to pay; it also serves BQT accounts, who cannot buy Pro here.
 */
export function cloudNoticeKey(state: CloudState, base: 'backup.subscriptionRequired' | 'personal.subscription', entry: PostpaidEntry): string {
  const billing = state.billing
  if (state.cloudAccess?.frozen === true || billing?.accepted === true) return 'postpaid.restricted'
  if (entry === 'bqt') return `${base}.intl`
  return entry === 'open' && RECHARGE && billing?.accepted === false && billing.acceptEnabled === true && !!billing.egressPrice ? `${base}.postpaid` : base
}
/** The notice links to the account settings only where the account site sells something that opens cloud access. */
export const NOTICE_LINKS_ACCOUNT: boolean = SITE.plan || SITE.topUp

export interface PostpaidBilling {
  policyVersion: string; accepted: boolean; acceptEnabled: boolean; unit: string; cashCurrency: 'CNY' | 'USD';
  creditLimitCents: number; debtCents: number; reservedCreditCents: number; availableCreditCents: number;
  overLimitAt: string | null; remindAt: string | null; cleanupAt: string | null;
  storagePrice: { cashCentsPerGiBMonth: number; cashCurrency: 'CNY' | 'USD'; periodSeconds: number; gibBytes: number };
  egressPrice?: { cashCentsPerGiB: number; cashCurrency: 'CNY' | 'USD'; gibBytes: number };
}
export interface PostpaidState { billing: PostpaidBilling; cloudAccess: CloudAccess }
