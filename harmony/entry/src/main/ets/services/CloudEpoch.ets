import { Prefs } from './Prefs'
import { EvidenceStore } from './EvidenceStore'
import { TransferState } from '../model/TransferState'
import { http } from '@kit.NetworkKit'
import { JSON as ArkJson } from '@kit.ArkTS'
import { AccountUser, asRecord, decodeAccountUser } from './ApiTypes'
import { ApiError } from '../model/Envelope'
import { checkMaintenance } from './Maintenance'
import { tr } from '../design/L10n'

let prefs: Prefs | null = null
let evidence: EvidenceStore | null = null
let generation: number = 0
export function configureCloudEpoch(p: Prefs, store: EvidenceStore): void {
  prefs = p; evidence = store; invalidateCloudEpoch()
}
export function cloudGeneration(): number { return generation }
/**
 * Sign-in / sign-out (dev-board#2949): drop cached epochs and fail uploads already prepared (generation), but do not
 * pause the queue. Which account a capture may go to is decided per capture (UploadAccount); pausing here also
 * stopped a same-account sign-in and every new capture.
 */
export async function cloudAccountChanged(): Promise<void> { invalidateCloudEpoch() }
export function invalidateCloudEpoch(): void { generation++; snapshots.clear() }
async function pauseCloud(): Promise<void> {
  const store: EvidenceStore | null = evidence
  if (store === null) throw new ApiError(1, tr('postpaid.refresh'))
  for (const item of await store.loadAllAccounts()) if (item.state === TransferState.waiting || item.state === TransferState.uploading || item.state === TransferState.failed) {
    await store.updateState(item.id, TransferState.failed, 0, null, true)
  }
}
export async function reconnectCloud(origin: string, sid: string, language: string): Promise<void> {
  invalidateCloudEpoch(); await pauseCloud(); await cloudEpoch(origin, sid, language, true)
}
const snapshots: Map<string, Promise<string | null>> = new Map<string, Promise<string | null>>()
export function requiresCloudEpoch(path: string, method: http.RequestMethod): boolean {
  return method !== http.RequestMethod.GET && !/^\/api\/(auth|account|feedback|mobile\/billing)(\/|$)/.test(path)
}
export async function cloudEpoch(origin: string, sid: string, language: string, explicit: boolean = false, expectedGeneration?: number): Promise<string | null> {
  const revision: number = expectedGeneration ?? generation
  if (revision !== generation) throw new ApiError(1, tr('postpaid.refresh'))
  const key: string = origin + '\n' + sid
  let pending: Promise<string | null> | undefined = snapshots.get(key)
  if (pending === undefined || explicit) {
    pending = loadEpoch(origin, sid, language)
    snapshots.set(key, pending)
  }
  try {
    const epoch: string | null = await pending
    const user: number = await accountId(origin, sid, language)
    const p: Prefs | null = prefs
    const store: EvidenceStore | null = evidence
    if (p === null || store === null || revision !== generation) throw new ApiError(1, tr('postpaid.refresh'))
    const scope: string = origin + ':' + String(user)
    const old: string = await p.cloudEpochBinding(scope)
    const current: string = epoch ?? 'legacy'
    if (revision !== generation) throw new ApiError(1, tr('postpaid.refresh'))
    // A changed epoch pauses everything. No epoch recorded yet (first use, or captures kept from an older app) is
    // recorded and allowed: whose captures may go is checked per capture (dev-board#2949).
    if (!explicit && old !== '' && old !== current) {
      await pauseCloud(); throw new ApiError(1, tr('postpaid.refresh'))
    }
    await p.setCloudEpochBinding(scope, current, (): boolean => revision === generation)
    if (revision !== generation) throw new ApiError(1, tr('postpaid.refresh'))
    return epoch
  } catch (error) { if (snapshots.get(key) === pending) snapshots.delete(key); throw error as Error }
}
async function loadEpoch(origin: string, sid: string, language: string): Promise<string | null> {
  const client: http.HttpRequest = http.createHttp()
  try {
    const header: Record<string, string> = { 'X-Session-Id': sid, 'X-App-Language': language }
    const response: http.HttpResponse = await client.request(origin + '/api/mobile/billing/cloud-state', {
      method: http.RequestMethod.GET, header: header, expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000, readTimeout: 30000, maxRedirects: 0,
    })
    checkMaintenance(origin, response.responseCode, response.result as Object, response.header)
    if (response.responseCode === 404) return null
    const root: Record<string, Object> | null = typeof response.result === 'string' ? asRecord(ArkJson.parse(response.result as string)) : null
    const access: Record<string, Object> | null = root === null ? null : asRecord(root['cloudAccess'])
    const epoch: number = access === null ? -1 : access['epoch'] as number
    if (response.responseCode !== 200 || !Number.isSafeInteger(epoch) || epoch < 0) throw new ApiError(1, tr('postpaid.refresh'))
    return String(epoch)
  } finally { client.destroy() }
}

export async function accountId(origin: string, sid: string, language: string): Promise<number> {
  return (await verifiedUser(origin, sid, language)).id
}

/** The account of `sid` per /api/auth/me; throws unless it names a real user. */
export async function verifiedUser(origin: string, sid: string, language: string): Promise<AccountUser> {
  const client: http.HttpRequest = http.createHttp()
  try {
    const response: http.HttpResponse = await client.request(origin + '/api/auth/me', {
      method: http.RequestMethod.GET, header: { 'X-Session-Id': sid, 'X-App-Language': language },
      expectDataType: http.HttpDataType.STRING, connectTimeout: 15000, readTimeout: 30000, maxRedirects: 0,
    })
    checkMaintenance(origin, response.responseCode, response.result as Object, response.header)
    const root: Record<string, Object> | null = typeof response.result === 'string' ? asRecord(ArkJson.parse(response.result as string)) : null
    const data: Record<string, Object> | null = root === null ? null : asRecord(root['data'])
    const id: number = data === null ? 0 : data['id'] as number
    if (response.responseCode !== 200 || root === null || data === null || root['code'] !== 0 || !Number.isSafeInteger(id) || id <= 0) throw new ApiError(1, tr('error.unauthorized'))
    return decodeAccountUser(data)
  } finally { client.destroy() }
}
