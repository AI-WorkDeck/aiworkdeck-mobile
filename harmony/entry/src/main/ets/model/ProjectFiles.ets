import { RelayProject } from './Capture'
import { BQT_RECHARGE_HINT, ContractCapabilities } from 'contract'
import { tr } from '../design/L10n'
import { AccountRegion, billingAvailableIn, postpaidShownIn } from './AccountRegion'
import { ApiError } from './Envelope'
import { asArray, asRecord, getBoolean, getNumber, getString } from '../services/ApiTypes'

export const MAX_PREVIEW_BYTES: number = 200 * 1024 * 1024
export interface ProjectFile {
  id: string
  uid?: string
  name: string
  path: string
  size: number
  source?: string
  deviceId?: string
  projectKey?: string
  online?: boolean
  isFolder?: boolean
}
export interface FileListing { files: ProjectFile[]; truncated: boolean }
export interface FileEntry { key: string; name: string; path: string; folder: boolean; file?: ProjectFile }
export interface BackupConsent { enabled: boolean; decided: boolean; subscriptionActive: boolean; canWriteCloud: boolean; canReadCloud: boolean; state: Record<string, Object> }

export function fileExtension(name: string): string {
  const dot: number = name.lastIndexOf('.')
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase()
}
export function validatePreview(file: ProjectFile): void {
  if (file.isFolder || !ContractCapabilities.previewExtensions.includes(fileExtension(file.name))) {
    throw new ApiError(1, tr('files.unsupported'))
  }
  if (!Number.isSafeInteger(file.size) || file.size < 0 || file.size > MAX_PREVIEW_BYTES) {
    throw new ApiError(1, tr('files.error.tooLarge'))
  }
}
export function normalizedPath(path: string): string {
  return path.replace(/\\/g, '/').split('/').filter((p: string): boolean => p.length > 0 && p !== '.' && p !== '..').join('/')
}
export function folderEntries(files: ProjectFile[], folder: string = ''): FileEntry[] {
  const prefix: string = folder.length > 0 ? folder + '/' : ''
  const entries: Map<string, FileEntry> = new Map<string, FileEntry>()
  for (const file of files) {
    const path: string = normalizedPath(file.path || file.name)
    if (!path.startsWith(prefix) || path === folder) continue
    const parts: string[] = path.substring(prefix.length).split('/')
    if (parts.length > 1 || file.isFolder) {
      const child: string = prefix + parts[0]
      const entry: FileEntry = { key: 'folder:' + child, name: parts[0], path: child, folder: true }
      entries.set(entry.key, entry)
    } else {
      const key: string = 'file:' + (file.uid ?? `${file.deviceId ?? ''}:${file.projectKey ?? ''}:${file.id}`)
      const entry: FileEntry = { key: key, name: file.name, path: path, folder: false, file: file }
      entries.set(key, entry)
    }
  }
  return Array.from(entries.values()).sort((a: FileEntry, b: FileEntry): number =>
    Number(b.folder) - Number(a.folder) || a.name.localeCompare(b.name))
}
export function decodeFileListing(value: Object | null): FileListing {
  const root: Record<string, Object> | null = asRecord(value)
  const rows: Object[] | null = root === null ? null : asArray(root['files'])
  if (root === null || rows === null) throw new ApiError(1, tr('files.error.response'))
  const files: ProjectFile[] = []
  for (const row of rows) {
    const o: Record<string, Object> | null = asRecord(row)
    if (o === null) throw new ApiError(1, tr('files.error.response'))
    const id: string | undefined = getString(o, 'id')
    const name: string | undefined = getString(o, 'name')
    const size: number | undefined = getNumber(o, 'size')
    if (id === undefined || name === undefined || size === undefined || !Number.isSafeInteger(size) || size < 0) {
      throw new ApiError(1, tr('files.error.response'))
    }
    const file: ProjectFile = { id: id, name: name, size: size, path: getString(o, 'path') ?? name,
      uid: getString(o, 'uid'), source: getString(o, 'source'), deviceId: getString(o, 'deviceId'),
      projectKey: getString(o, 'projectKey'), online: getBoolean(o, 'online'), isFolder: getBoolean(o, 'isFolder') }
    files.push(file)
  }
  return { files: files, truncated: getBoolean(root, 'truncated') ?? files.length >= 2000 }
}
export function mergeLiveFiles(catalog: ProjectFile[], live: ProjectFile[]): ProjectFile[] {
  const files: ProjectFile[] = catalog.slice()
  for (const file of live) {
    const at: number = files.findIndex((other: ProjectFile): boolean =>
      (file.uid !== undefined && file.uid === other.uid) ||
      (file.id === other.id && file.deviceId === other.deviceId && file.projectKey === other.projectKey))
    if (at < 0) files.push(file)
    else {
      if (file.uid === undefined) file.uid = files[at].uid
      files[at] = file
    }
  }
  return files
}
/**
 * Whether Settings offers pay as you go to this account: Settings hides the entry, and every sentence naming it, by this
 * one answer. BQT accounts have no entry, when the brand sends them to the BQT app. null: the balance has not been read, so nothing is promised.
 */
export type PostpaidEntry = 'open' | 'bqt' | 'unknown'
export function postpaidEntry(billingLine: string | null): PostpaidEntry {
  if (billingLine === null) return 'unknown'
  return BQT_RECHARGE_HINT && billingLine === 'bqt' ? 'bqt' : 'open'
}
/**
 * Text key for "no cloud access". Pay as you go is named only where Settings can turn it on: this account has the entry
 * and the server has a switch for it. `.intl` names no way to pay; it also serves BQT accounts, who cannot buy Pro here.
 */
export function cloudNoticeKey(base: string, state: Record<string, Object>, region: AccountRegion, entry: PostpaidEntry): string {
  const access: Record<string, Object> | null = asRecord(state['cloudAccess'])
  const billing: Record<string, Object> | null = asRecord(state['billing'])
  if ((access !== null && getBoolean(access, 'frozen') === true) ||
    (billing !== null && getBoolean(billing, 'accepted') === true)) return 'postpaid.restricted'
  if (entry === 'bqt' || !billingAvailableIn(region)) return base + '.intl'
  return entry === 'open' && postpaidShownIn(region) && billing !== null && getBoolean(billing, 'accepted') === false && getBoolean(billing, 'acceptEnabled') === true &&
    asRecord(billing['egressPrice']) !== null ? base + '.postpaid' : base
}
/**
 * Text key above the assistant or the calendar, '' for none. `notice` stays '' until that tab's account state has been
 * read, so nothing is said about access while it loads or after it failed.
 */
export function personalGateKey(tab: string, notice: string, enabled: boolean, allowed: boolean): string {
  if (notice === '' || (enabled && allowed)) return ''
  return allowed ? 'personal.' + tab + 'Consent' : notice
}
export function decodeBackupConsent(value: Object | null): BackupConsent {
  const o: Record<string, Object> | null = asRecord(value)
  if (o === null || getBoolean(o, 'enabled') === undefined || getBoolean(o, 'decided') === undefined ||
    getBoolean(o, 'subscriptionActive') === undefined) throw new ApiError(1, tr('backup.error'))
  const access: Record<string, Object> | null = asRecord(o['cloudAccess'])
  return { enabled: getBoolean(o, 'enabled')!, decided: getBoolean(o, 'decided')!, subscriptionActive: getBoolean(o, 'subscriptionActive')!,
    canWriteCloud: access === null ? getBoolean(o, 'subscriptionActive')! : getBoolean(access, 'canWrite') === true,
    canReadCloud: access === null ? getBoolean(o, 'subscriptionActive')! : getBoolean(access, 'canRead') === true,
    state: o }
}

export function previewMime(name: string): string {
  const types: Record<string, string> = {
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'gif': 'image/gif', 'webp': 'image/webp', 'bmp': 'image/bmp',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'pdf': 'application/pdf',
    'm4a': 'audio/mp4a-latm', 'mp3': 'audio/mpeg', 'wav': 'audio/x-wav', 'aac': 'audio/aac', 'mp4': 'video/mp4',
  }
  return types[fileExtension(name)] ?? 'application/octet-stream'
}

export function pullIdentity(baseUrl: string, sessionKey: string, project: RelayProject, file: ProjectFile): string {
  return JSON.stringify([baseUrl, sessionKey, project.projectUid ?? `${project.deviceId}:${project.key}`,
    file.uid ?? `${file.deviceId ?? project.deviceId}:${file.projectKey ?? project.key}:${file.id}`])
}
