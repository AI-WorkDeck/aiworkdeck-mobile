// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
/** Capability responses are authoritative; legacy fallback is only for older servers. */
export interface CloudAccess { canUse: boolean; canWrite: boolean; canRead: boolean; reason: string; epoch?: number; includedStorageBytes?: number; caseId?: string | null; cleanupEligible?: boolean; notificationStatus?: string; frozen?: boolean; cleanupState?: string }
export interface CloudState { cloudAccess?: CloudAccess; billing?: Partial<PostpaidBilling> | null; subscriptionActive: boolean }
export function cloudCanRead(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canRead === true : state.subscriptionActive }
export function cloudCanWrite(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canWrite === true : state.subscriptionActive }
export function cloudCanUse(state: CloudState): boolean { return state.cloudAccess ? state.cloudAccess.canUse === true : state.subscriptionActive }
/** Text key for "no cloud access". Pay as you go is named only while Settings can turn it on: the server has a switch for it. */
export function cloudNoticeKey(state: CloudState, base: 'backup.subscriptionRequired' | 'personal.subscription'): string {
  const billing = state.billing
  if (state.cloudAccess?.frozen === true || billing?.accepted === true) return 'postpaid.restricted'
  return billing?.accepted === false && billing.acceptEnabled === true && !!billing.egressPrice ? `${base}.postpaid` : base
}

export interface PostpaidBilling {
  policyVersion: string; accepted: boolean; acceptEnabled: boolean; unit: string; cashCurrency: 'CNY' | 'USD';
  creditLimitCents: number; debtCents: number; reservedCreditCents: number; availableCreditCents: number;
  overLimitAt: string | null; remindAt: string | null; cleanupAt: string | null;
  storagePrice: { cashCentsPerGiBMonth: number; cashCurrency: 'CNY' | 'USD'; periodSeconds: number; gibBytes: number };
  egressPrice?: { cashCentsPerGiB: number; cashCurrency: 'CNY' | 'USD'; gibBytes: number };
}
export interface PostpaidState { billing: PostpaidBilling; cloudAccess: CloudAccess }
