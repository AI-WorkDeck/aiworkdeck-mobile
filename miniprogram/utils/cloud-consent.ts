// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// 云端功能用 AI 的单独同意（dev-board#2650）。不用 wx.showModal：它放不下「查看告知」，按钮文字也有长度上限。
import { captureOrganizationEnabled, cloudConsent, getSession } from './api'

let settled: string | null = null
let busy = false
let returning = false
let waiting: ((agreed: boolean) => void) | null = null

/** 打开询问页；true = 得到同意并已记下。没有回答就返回也算没有同意，但不替用户记「不」。 */
export function openCloudConsent(mode: 'ask' | 'blocked' | 'yes'): Promise<boolean> {
  return new Promise((resolve) => {
    waiting = resolve
    wx.navigateTo({ url: `/pages/cloud-consent/cloud-consent?mode=${mode}`, fail: () => { waiting = null; returning = false; resolve(false) } })
  })
}
/** 询问页打开时领走自己的回话口：上一页迟到的保存结果只回给它自己的那一问。 */
export function claimCloudConsent(): (agreed: boolean) => void {
  const done = waiting
  waiting = null
  return done ?? (() => {})
}

/**
 * 打开采集页时调：开着自动整理、又还没有回答过的人先问一次，免得第一件采集件没整理。
 * free：此刻采集页还开着、也没在录——查的时候用户可能已经开始录了，录像会被询问页打断。
 */
export async function askCloudConsentBeforeCapture(free: () => boolean): Promise<void> {
  const session = getSession()
  // 从询问页退回来也会走到这里：这一次不问，等下次再打开采集页
  if (returning) { returning = false; return }
  if (!session || busy || settled === session || !captureOrganizationEnabled() || !free()) return
  busy = true
  try {
    const { state } = await cloudConsent()
    if (session !== getSession()) return
    if (state !== 'ask') { settled = session; return }
    if (!free()) return
    returning = true
    await openCloudConsent('ask')
  } catch {
    // 没查到：下次打开采集页再查；期间不整理
  } finally { busy = false }
}
