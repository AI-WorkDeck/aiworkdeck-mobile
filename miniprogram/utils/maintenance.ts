/**
 * 「正在维护」（dev-board#3198）：状态码 503 且响应体带 `maintenance` 对象才算，不看 message。
 * 按服务器地址分开记，只记在内存里；维护期间只留一个探测，恢复后通知订阅方重新拉取、续传。
 */
import { getLocale, t } from './i18n'
import { SITE } from './contract/brand'

export interface Maintenance { until: string | null }

/** The one reader of a maintenance answer; null for every other answer, including an ordinary 503. */
export function maintenanceOf(status: number, body: unknown): Maintenance | null {
  if (status !== 503 || !body || typeof body !== 'object') return null
  const value = (body as { maintenance?: unknown }).maintenance
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null
  const until = (value as { until?: unknown }).until
  return { until: typeof until === 'string' ? until : null }
}

function untilTime(until: string | null): number | null {
  if (!until || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/.test(until)) return null
  const ms = Date.parse(until)
  return Number.isNaN(ms) ? null : ms
}

const shown = new Set<string>()
/** Whether a stored line is a maintenance sentence, so it can be updated or cleared. */
export function isMaintenanceLine(text: unknown): boolean { return typeof text === 'string' && shown.has(text) }
/** The sentence to show, in the phone's time zone. */
export function maintenanceLine(until: string | null, now = Date.now()): string {
  const ms = untilTime(until)
  let text = t('maintenance.later')
  if (ms !== null && ms > now) {
    const d = new Date(ms)
    const time = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
    text = d.toDateString() === new Date(now).toDateString() ? t('maintenance.today', { time })
      : t('maintenance.day', { date: d.toLocaleString(getLocale(), { month: 'short', day: 'numeric' }), time })
  }
  shown.add(text)
  return text
}

interface Down {
  until: string | null
  waitSeconds: number
  text: string
  probing: boolean
  probeTimer: ReturnType<typeof setTimeout>
  untilTimer: ReturnType<typeof setTimeout>
}
const downs = new Map<string, Down>()
const listeners = new Set<(base: string, text: string) => void>()
function notify(base: string, text: string): void { for (const fn of [...listeners]) fn(base, text) }

function waitSecondsOf(header: Record<string, unknown> | undefined): number {
  const name = Object.keys(header ?? {}).find((key) => key.toLowerCase() === 'retry-after')
  const raw = String((name && header?.[name]) ?? '').trim()
  return /^\d+$/.test(raw) ? Math.min(300, Math.max(30, Number(raw))) : 60
}

function refreshText(base: string, down: Down): void {
  const text = maintenanceLine(down.until)
  if (text === down.text) return
  down.text = text
  notify(base, text)
}

/**
 * Every HTTP answer goes through here. A maintenance answer starts (or updates) maintenance for that address;
 * any other answer ends it, except 502 and 504. No answer at all is not reported here, so it changes nothing.
 */
export function observeAnswer(base: string, status: number, body: unknown, header?: Record<string, unknown>): Maintenance | null {
  const found = maintenanceOf(status, body)
  let down = downs.get(base)
  if (!found) {
    if (down && status !== 502 && status !== 504) {
      clearTimeout(down.probeTimer); clearTimeout(down.untilTimer)
      downs.delete(base)
      notify(base, '')
    }
    return null
  }
  const fresh = !down
  if (!down) { down = { until: null, waitSeconds: 60, text: '', probing: false, probeTimer: 0, untilTimer: 0 }; downs.set(base, down) }
  down.until = found.until
  down.waitSeconds = waitSecondsOf(header)
  clearTimeout(down.untilTimer)
  const left = (untilTime(found.until) ?? 0) - Date.now()
  // setTimeout cannot wait longer than 2^31 ms; so far ahead every probe refreshes the sentence anyway.
  if (left > 0 && left < 2 ** 31) down.untilTimer = setTimeout(() => refreshText(base, down!), left)
  if (fresh) scheduleProbe(base, down)
  refreshText(base, down)
  return found
}

function scheduleProbe(base: string, down: Down): void {
  clearTimeout(down.probeTimer)
  down.probeTimer = setTimeout(() => probeMaintenance(base), down.waitSeconds * 1000 * (0.8 + Math.random() * 0.4))
}

/** Asks once now (foreground, retry); does nothing when that address is not in maintenance or already being asked. */
export function probeMaintenance(base: string = SITE.backend): void {
  const down = downs.get(base)
  if (!down || down.probing) return
  down.probing = true
  clearTimeout(down.probeTimer)
  const after = (observe?: () => void) => {
    down.probing = false
    if (downs.get(base) !== down) return
    observe?.()
    if (downs.get(base) !== down) return
    refreshText(base, down)
    scheduleProbe(base, down)
  }
  wx.request({
    url: base + '/api/health/ready', method: 'GET', timeout: 15000,
    success: (res) => after(() => { observeAnswer(base, res.statusCode, res.data, res.header) }),
    fail: () => after(),
  })
}

/** The sentence while that address is in maintenance, otherwise ''. */
export function maintenanceText(base: string = SITE.backend): string {
  const down = downs.get(base)
  return down ? maintenanceLine(down.until) : ''
}

/** A 502 that says the request may have been carried out all the same; not maintenance. */
export function maybeProcessed(statusCode: number, body: unknown): boolean {
  return statusCode === 502 && !!body && typeof body === 'object' && (body as { reason?: unknown }).reason === 'maybe_processed'
}

/** Called with the new sentence whenever it changes, and with '' once maintenance is over. */
export function subscribeMaintenance(fn: (text: string) => void, base: string = SITE.backend): () => void {
  const listener = (changed: string, text: string) => { if (changed === base) fn(text) }
  listeners.add(listener)
  return () => { listeners.delete(listener) }
}

/** Page lines that show the maintenance sentence: kept current, then cleared and loaded again once it is over. */
export function followMaintenance<D extends object>(page: { data: D; setData(patch: Partial<D>): void }, keys: Array<keyof D & string>, reload: () => void): () => void {
  return subscribeMaintenance((text) => {
    const mine = keys.filter((key) => isMaintenanceLine(page.data[key]))
    if (!mine.length) return
    page.setData(Object.fromEntries(mine.map((key) => [key, text])) as Partial<D>)
    if (!text) reload()
  })
}
