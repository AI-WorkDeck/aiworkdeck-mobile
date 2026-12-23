// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { common, Want } from '@kit.AbilityKit'
import { tr } from '../design/L10n'
import { privacyUrlOf } from '../model/AccountRegion'
import { ScreenshotMode } from '../ScreenshotMode'
import { CloudConsent } from './ApiTypes'
import { Prefs } from './Prefs'
import { ServiceLocator } from './ServiceLocator'

export type CloudConsentQuestion = 'first' | 'afterNo' | 'agreed'

/** The separate consent for AI in the cloud (dev-board#2650). Both answers look the same: the choice must be free. */
export class CloudConsentService {
  /** The session that needs no question any more. */
  private static settledFor: string = ''

  /** Opening Capture with sorting switched on asks before the first capture is sorted, until there is an answer. free: nothing is being recorded. */
  static async askBeforeCapture(ui: UIContext, free: () => boolean): Promise<void> {
    const session: string | null = await ServiceLocator.session.current()
    if (ScreenshotMode.enabled || session === null || CloudConsentService.settledFor === session || !free()) return
    if (!ServiceLocator.prefs.organizeCaptures(Prefs.organizationScope(ServiceLocator.baseUrl(), session))) return
    try {
      const consent: CloudConsent = await ServiceLocator.backend.cloudConsent(session)
      if (consent.state !== 'ask') CloudConsentService.settledFor = session
      else if (free()) await CloudConsentService.ask(ui, 'first', session)
    } catch (_) { /* asked again when Capture opens next time */ }
  }

  /** true: agreed and saved. Closing the dialog is no answer. */
  static async ask(ui: UIContext, question: CloudConsentQuestion, session: string): Promise<boolean> {
    const agree: boolean | null = await CloudConsentService.show(ui, question)
    if (agree === null || session !== await ServiceLocator.session.current()) return false
    try {
      await ServiceLocator.backend.cloudConsent(session, agree)
    } catch (_) {
      ui.getPromptAction().showToast({ message: tr('cloudConsent.failed') })
      return false
    }
    // A no switches the sorting off: Settings shows it, and switching it on again offers the consent again.
    if (!agree) await ServiceLocator.prefs.setOrganizeCaptures(Prefs.organizationScope(ServiceLocator.baseUrl(), session), false)
    return agree
  }

  private static show(ui: UIContext, question: CloudConsentQuestion): Promise<boolean | null> {
    return new Promise<boolean | null>((resolve: (value: boolean | null) => void): void => {
      const buttons: AlertDialogButtonOptions[] = []
      if (question !== 'agreed') buttons.push({ value: tr('cloudConsent.agree'), action: (): void => resolve(true) })
      buttons.push({ value: tr(question === 'agreed' ? 'cloudConsent.withdraw' : 'cloudConsent.decline'), action: (): void => resolve(false) })
      buttons.push({ value: tr('cloudConsent.view'), action: (): void => {
        const want: Want = { action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: privacyUrlOf(ServiceLocator.region) }
        const ctx: common.UIAbilityContext = ui.getHostContext() as common.UIAbilityContext
        ctx.startAbility(want).catch((): void => { ui.getPromptAction().showToast({ message: tr('login.webError') }) })
        // Reading the notice is no answer: the question is still there when the user comes back.
        CloudConsentService.show(ui, question).then(resolve)
      } })
      ui.showAlertDialog({
        title: tr(question === 'first' ? 'cloudConsent.title' : question === 'afterNo' ? 'cloudConsent.needed' : 'cloudConsent.yes'),
        message: tr('cloudConsent.message') + (question === 'first' ? '\n\n' + tr('cloudConsent.once') : ''),
        autoCancel: true, cancel: (): void => resolve(null),
        buttonDirection: DialogButtonDirection.VERTICAL, buttons: buttons,
      })
    })
  }
}
