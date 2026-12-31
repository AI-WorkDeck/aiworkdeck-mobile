// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { common, Want } from '@kit.AbilityKit'
import { tr } from '../design/L10n'
import { privacyUrlOf } from '../model/AccountRegion'
import { ScreenshotMode } from '../ScreenshotMode'
import { CloudConsent } from './ApiTypes'
import { Prefs } from './Prefs'
import { ServiceLocator } from './ServiceLocator'
import { MaintenanceError } from './Maintenance'

export type CloudConsentQuestion = 'first' | 'afterNo' | 'agreed'

/** The separate consent for AI in the cloud (dev-board#2650). Both answers look the same: the choice must be free. */
export class CloudConsentService {
  /** The session that was asked in this run of the app, or needs no question. */
  private static settledFor: string = ''
  private static asking: boolean = false

  /**
   * With sorting switched on, asks right after a capture is finished and before it is sorted: not when the app starts and not
   * during a recording. free: nothing is being recorded and Capture is still open.
   */
  static async askAfterCapture(ui: UIContext, free: () => boolean): Promise<void> {
    const session: string | null = await ServiceLocator.session.current()
    if (ScreenshotMode.enabled || session === null || CloudConsentService.asking || CloudConsentService.settledFor === session || !free()) return
    if (!ServiceLocator.prefs.organizeCaptures(Prefs.organizationScope(ServiceLocator.baseUrl(), session))) return
    CloudConsentService.asking = true
    try {
      const consent: CloudConsent = await ServiceLocator.backend.cloudConsent(session)
      // The next recording may have started meanwhile: then after that one.
      if (consent.state === 'ask' && !free()) return
      CloudConsentService.settledFor = session
      if (consent.state === 'ask') await CloudConsentService.ask(ui, 'first', session)
    } catch (_) { /* asked after the next capture */
    } finally { CloudConsentService.asking = false }
  }

  /** true: agreed and saved. Closing the dialog is no answer. */
  static async ask(ui: UIContext, question: CloudConsentQuestion, session: string): Promise<boolean> {
    const agree: boolean | null = await CloudConsentService.show(ui, question)
    if (agree === null || session !== await ServiceLocator.session.current()) return false
    try {
      await ServiceLocator.backend.cloudConsent(session, agree)
    } catch (e) {
      ui.getPromptAction().showToast({ message: e instanceof MaintenanceError ? (e as Error).message : tr('cloudConsent.failed') })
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
        title: tr(question === 'agreed' ? 'cloudConsent.yes' : 'cloudConsent.title'),
        message: (question === 'afterNo' ? tr('cloudConsent.needed') + '\n\n' : '') + tr('cloudConsent.message') + (question === 'first' ? '\n\n' + tr('cloudConsent.once') : ''),
        autoCancel: true, cancel: (): void => resolve(null),
        buttonDirection: DialogButtonDirection.VERTICAL, buttons: buttons,
      })
    })
  }
}
