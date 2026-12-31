import { CaptureItem } from './Capture'
import { TransferState, TransferPhase, TransferStateOps } from './TransferState'
import { CaptureStamp, isHeldOnPhone } from './UploadAccount'

/** 三桶计数。失败件不单列一桶，它是「上传中」桶里的异常，单独再数一次。 */
export interface StateTally {
  uploading: number
  failed: number
  staged: number
  landed: number
  total: number
}

export interface Tally extends StateTally {
  /** Waiting for its account (dev-board#2949): on the phone, not uploading. */
  held: number
}

export function tallyOf(states: TransferState[]): StateTally {
  let uploading: number = 0
  let failed: number = 0
  let staged: number = 0
  let landed: number = 0
  for (const s of states) {
    const p: TransferPhase = TransferStateOps.phaseOf(s)
    if (p === TransferPhase.uploading) uploading++
    else if (p === TransferPhase.staged) staged++
    else landed++
    if (s === TransferState.failed) failed++
  }
  const t: StateTally = {
    uploading: uploading, failed: failed, staged: staged, landed: landed,
    total: uploading + staged + landed,
  }
  return t
}

/** Unassigned waiting captures and ones held for their account are local, not uploads. Preserve them in the total. */
export function tallyForItems(items: CaptureItem[], now: CaptureStamp): Tally {
  const filed: CaptureItem[] = items.filter((i: CaptureItem): boolean => !i.isUnassignedWaiting)
  const going: CaptureItem[] = filed.filter((i: CaptureItem): boolean => !isHeldOnPhone(i, now))
  const s: StateTally = tallyOf(going.map((i: CaptureItem): TransferState => i.state))
  const t: Tally = {
    uploading: s.uploading, failed: s.failed, held: filed.length - going.length, staged: s.staged, landed: s.landed,
    total: items.length,
  }
  return t
}
