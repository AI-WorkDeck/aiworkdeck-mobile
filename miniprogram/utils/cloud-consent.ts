// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// 云端功能用 AI 的单独同意（dev-board#2650）。不用 wx.showModal：它放不下「查看告知」，按钮文字也有长度上限。
import { captureOrganizationEnabled, cloudConsent, getSession } from './api'

let settled: string | null = null
let busy = false
let nextId = 0
const waiting = new Map<string, (agreed: boolean) => void>()

/** 打开询问页；true = 得到同意并已记下。没有回答就返回也算没有同意，但不替用户记「不」。 */
export function openCloudConsent(mode: 'ask' | 'blocked' | 'yes'): Promise<boolean> {
  return new Promise((resolve) => {
    const id = String(++nextId)
    waiting.set(id, resolve)
    wx.navigateTo({
      url: `/pages/cloud-consent/cloud-consent?mode=${mode}&id=${id}`,
      fail: () => { waiting.delete(id); resolve(false) },
    })
  })
}
/** 询问页打开时按编号领走自己的回话口：每一问只由自己那一页回，迟到的保存、连开两页都不会串。 */
export function claimCloudConsent(id: string | undefined): (agreed: boolean) => void {
  settled = getSession() // 真的打开了才算问过
  const done = waiting.get(id ?? '')
  waiting.delete(id ?? '')
  return done ?? (() => {})
}

/**
 * 一件采集件拍完、录完时调：开着自动整理、又还没有回答过的人，在它被整理之前问一次。
 * 不在打开小程序时问，也不在录制中问；每次运行只问一次，没回答就先不整理。
 * free：采集页还开着、也没在录——查的时候用户可能已经开始录下一段了。
 */
export async function askCloudConsentAfterCapture(free: () => boolean): Promise<void> {
  const session = getSession()
  if (!session || busy || settled === session || !captureOrganizationEnabled() || !free()) return
  busy = true
  try {
    const { state } = await cloudConsent()
    if (session !== getSession() || (state === 'ask' && !free())) return
    if (state === 'ask') await openCloudConsent('ask')
    else settled = session
  } catch {
    // 没查到：下一件拍完再查；期间不整理
  } finally { busy = false }
}
