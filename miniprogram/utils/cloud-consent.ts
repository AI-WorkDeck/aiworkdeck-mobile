// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// 云端功能用 AI 的单独同意（dev-board#2650）。不用 wx.showModal：它放不下「查看告知」，按钮文字也有长度上限。
import { captureOrganizationEnabled, cloudConsent, getSession } from './api'

let asked: string | null = null
let answer: ((agreed: boolean) => void) | null = null

/** 打开询问页；true = 得到同意并已记下。没有回答就返回也算没有同意，但不替用户记「不」。 */
export function openCloudConsent(mode: 'ask' | 'blocked' | 'yes'): Promise<boolean> {
  return new Promise((resolve) => {
    answer?.(false)
    answer = resolve
    wx.navigateTo({ url: `/pages/cloud-consent/cloud-consent?mode=${mode}`, fail: () => finishCloudConsent(false) })
  })
}
export function finishCloudConsent(agreed: boolean): void {
  const done = answer
  answer = null
  done?.(agreed)
}

/** 打开采集页时调：开着自动整理、又还没有回答过的人先问一次，免得第一件采集件没整理、也不打断录制。每次登录只查一次。 */
export async function askCloudConsentBeforeCapture(): Promise<void> {
  const session = getSession()
  if (!session || asked === session || !captureOrganizationEnabled()) return
  asked = session
  try {
    const { state } = await cloudConsent()
    if (session === getSession() && state === 'ask') await openCloudConsent('ask')
  } catch {
    asked = null // 没查到：下次打开采集页再查；期间不整理
  }
}
