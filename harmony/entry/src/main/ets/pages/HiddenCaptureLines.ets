// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { AppModel } from '../AppModel'
import { tr } from '../design/L10n'
import { Tk } from '../design/Tokens'
import { HiddenCaptures, nothingHidden } from '../model/CaptureVisibility'
import { probeMaintenance } from '../services/Maintenance'
import { ServiceLocator } from '../services/ServiceLocator'

/** Says how many captures on this phone the signed-in account does not see, and why (dev-board#3091). */
@Component
export struct HiddenCaptureLines {
  @Prop hidden: HiddenCaptures = nothingHidden()
  @Prop dark: boolean = false
  /** The queue page offers another try at verifying the account; the library only says what is going on. */
  @Prop retry: boolean = false

  /** Not given on the queue page: the old captures may be in other projects, so they are shown from the library. */
  onView?: (batch: HiddenCaptures) => void

  // Counts go straight into build(): a by-value @Builder parameter would not follow them.
  build() {
    Column() {
      if (this.hidden.verifying > 0) {
        Text(tr('library.hiddenVerifying', { 'n': this.hidden.verifying }))
          .fontSize(Tk.Ty.micro)
          .fontColor(this.dark ? Tk.D.fgMuted : Tk.L.fgMuted)
          .width('100%')
          .padding({ top: Tk.Sp.s3 })
        if (this.retry) this.action(tr('project.retry'), (): void => this.verify())
      }
      if (this.hidden.unrecorded.length > 0) {
        Text(tr('library.hiddenUnrecorded', { 'n': this.hidden.unrecorded.length }))
          .fontSize(Tk.Ty.micro)
          .fontColor(this.dark ? Tk.D.fgMuted : Tk.L.fgMuted)
          .width('100%')
          .padding({ top: Tk.Sp.s3 })
        if (this.onView !== undefined) this.action(tr('library.unrecordedView'), (): void => this.ask())
      }
      if (this.hidden.otherAccount > 0) {
        Text(tr('library.hiddenOther', { 'n': this.hidden.otherAccount }))
          .fontSize(Tk.Ty.micro)
          .fontColor(this.dark ? Tk.D.fgMuted : Tk.L.fgMuted)
          .width('100%')
          .padding({ top: Tk.Sp.s3 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  action(label: string, run: () => void) {
    Text(label)
      .fontSize(Tk.Ty.small)
      .fontColor(this.dark ? Tk.D.fg : Tk.L.accent)
      .height(Tk.touchMin)
      .onClick((): void => run())
  }

  private verify(): void {
    probeMaintenance(ServiceLocator.baseUrl())
    AppModel.shared.verifyAccount().then((ok: boolean): void => {
      if (ok) return
      const line: string = ServiceLocator.maintenanceLine()
      this.getUIContext().getPromptAction().showToast({ message: line.length > 0 ? line : tr('queue.accountUnverified') })
    }).catch((): void => {})
  }

  private ask(): void {
    // The batch the question is about: a capture found later is not shown by an answer given earlier.
    const batch: HiddenCaptures = {
      otherAccount: 0, verifying: 0, unrecorded: this.hidden.unrecorded.slice(), accountScope: this.hidden.accountScope,
    }
    this.getUIContext().showAlertDialog({
      title: tr('library.unrecordedConfirm.title', { 'n': batch.unrecorded.length }),
      message: tr('library.unrecordedConfirm.text'),
      autoCancel: true,
      primaryButton: { value: tr('common.cancel'), action: (): void => {} },
      secondaryButton: {
        value: tr('library.unrecordedView'),
        action: (): void => { this.onView?.(batch) },
      },
    })
  }
}
