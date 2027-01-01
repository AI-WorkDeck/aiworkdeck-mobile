// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import { http } from '@kit.NetworkKit'
import { JSON as ArkJson } from '@kit.ArkTS'
import { ApiError } from '../model/Envelope'
import { L10n, tr } from '../design/L10n'

/** The service is down on purpose (dev-board#3198). The message is the sentence to show, so every page that shows an error shows it. */
export class MaintenanceError extends ApiError {
  constructor(line: string) {
    super(503, line)
  }
}

/** A 502 whose body says the request may have been carried out all the same: look first, then decide; never sent again by itself. */
export class MaybeProcessedError extends ApiError {
  constructor() {
    super(502, tr('error.maybeProcessed'))
  }
}

/** A page's own sentence for a request that failed, unless maintenance or "may already be done" was the reason. */
export function knownOr(e: Object, other: string): string {
  return e instanceof MaintenanceError || e instanceof MaybeProcessedError ? (e as Error).message : other
}

/** What a maintenance answer says; `until` is the server's text, null when it names no time. */
export interface MaintenanceNotice { until: string | null }

function recordOf(value: Object | null | undefined): Record<string, Object> | null {
  return value === undefined || value === null || typeof value !== 'object' || Array.isArray(value) ? null : value as Record<string, Object>
}

/** The object a body holds; null when it is not JSON or not an object. */
function rootOf(body: Object | null | undefined): Record<string, Object> | null {
  if (typeof body !== 'string') return recordOf(body)
  try { return recordOf(ArkJson.parse(body as string)) } catch (_) { return null }
}

/** A 502 that says the request may have been carried out all the same; not maintenance. */
export function maybeProcessed(status: number, body: Object | null | undefined): boolean {
  const root: Record<string, Object> | null = status === 502 ? rootOf(body) : null
  return root !== null && root['reason'] === 'maybe_processed'
}

/** The one reader of a maintenance answer; null for every other answer, including an ordinary 503. */
export function maintenanceOf(status: number, body: Object | null | undefined): MaintenanceNotice | null {
  if (status !== 503) return null
  const root: Record<string, Object> | null = rootOf(body)
  const found: Record<string, Object> | null = root === null ? null : recordOf(root['maintenance'])
  if (found === null) return null
  const until: Object | undefined = found['until']
  return { until: typeof until === 'string' ? until as string : null }
}

function untilTime(until: string | null): number {
  if (until === null || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/.test(until)) return 0
  const ms: number = Date.parse(until)
  return Number.isNaN(ms) ? 0 : ms
}

const shown: Set<string> = new Set<string>()
/** Whether a stored line is a maintenance sentence, so it can be updated or cleared. */
export function isMaintenanceLine(text: string): boolean { return shown.has(text) }

/** The sentence to show, in the phone's time zone. */
export function maintenanceLine(until: string | null, now: number = Date.now()): string {
  const ms: number = untilTime(until)
  let text: string = tr('maintenance.later')
  if (ms > now) {
    const d: Date = new Date(ms)
    const time: string = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
    if (d.toDateString() === new Date(now).toDateString()) text = tr('maintenance.today', { 'time': time })
    else {
      const date: string = new Intl.DateTimeFormat(L10n.locale, { month: 'short', day: 'numeric' }).format(d)
      text = tr('maintenance.day', { 'date': date, 'time': time })
    }
  }
  shown.add(text)
  return text
}

class Down {
  until: string | null = null
  waitSeconds: number = 60
  text: string = ''
  probeTimer: number = -1
  untilTimer: number = -1
}
const downs: Map<string, Down> = new Map<string, Down>()
/** The question on its way, per address: there is never a second one. */
const asking: Map<string, Promise<void>> = new Map<string, Promise<void>>()
let nextToken: number = 1
const listeners: Map<number, (base: string, text: string) => void> = new Map<number, (base: string, text: string) => void>()
function notify(base: string, text: string): void { for (const fn of Array.from(listeners.values())) fn(base, text) }

function waitSecondsOf(header: Object | null | undefined): number {
  const values: Record<string, Object> | null = recordOf(header)
  if (values === null) return 60
  const name: string | undefined = Object.keys(values).find((key: string): boolean => key.toLowerCase() === 'retry-after')
  const raw: string = name === undefined ? '' : `${values[name]}`.trim()
  return /^\d+$/.test(raw) ? Math.min(300, Math.max(30, Number(raw))) : 60
}

function refreshText(base: string, down: Down): void {
  const text: string = maintenanceLine(down.until)
  if (text === down.text) return
  down.text = text
  notify(base, text)
}

/**
 * Every HTTP answer goes through here. A maintenance answer starts (or updates) maintenance for that address;
 * any other answer ends it, except 502 and 504. No answer at all is not reported here, so it changes nothing.
 */
export function observeAnswer(base: string, status: number, body: Object | null | undefined, header?: Object): MaintenanceNotice | null {
  const found: MaintenanceNotice | null = maintenanceOf(status, body)
  const known: Down | undefined = downs.get(base)
  if (found === null) {
    if (known !== undefined && status !== 502 && status !== 504) {
      clearTimeout(known.probeTimer)
      clearTimeout(known.untilTimer)
      downs.delete(base)
      notify(base, '')
    }
    return null
  }
  const down: Down = known ?? new Down()
  downs.set(base, down)
  down.until = found.until
  down.waitSeconds = waitSecondsOf(header)
  clearTimeout(down.untilTimer)
  const left: number = untilTime(found.until) - Date.now()
  // setTimeout cannot wait longer than 2^31 ms; so far ahead every probe refreshes the sentence anyway.
  if (left > 0 && left < 2147483648) down.untilTimer = setTimeout((): void => refreshText(base, down), left)
  if (known === undefined) scheduleProbe(base, down)
  refreshText(base, down)
  return found
}

/** Same as observeAnswer, and throws the maintenance error when that is what the answer says. */
export function checkMaintenance(base: string, status: number, body: Object | null | undefined, header?: Object): void {
  if (observeAnswer(base, status, body, header) !== null) throw new MaintenanceError(maintenanceText(base))
}

function scheduleProbe(base: string, down: Down): void {
  clearTimeout(down.probeTimer)
  down.probeTimer = setTimeout((): void => { ask(base) }, down.waitSeconds * 1000 * (0.8 + Math.random() * 0.4))
}

function ask(base: string): Promise<void> {
  const running: Promise<void> | undefined = asking.get(base)
  if (running !== undefined) return running
  const down: Down | undefined = downs.get(base)
  if (down !== undefined) clearTimeout(down.probeTimer)
  const question: Promise<void> = askReady(base).then((answer: http.HttpResponse | null): void => {
    asking.delete(base)
    const now: Down | undefined = downs.get(base)
    if (now === down) {
      if (answer !== null) observeAnswer(base, answer.responseCode, answer.result as Object, answer.header)
      if (now !== undefined && downs.get(base) === now) refreshText(base, now)
    }
    // Ask again later if it is still down (or down anew: this answer was then about the previous time).
    const after: Down | undefined = downs.get(base)
    if (after !== undefined) scheduleProbe(base, after)
  })
  asking.set(base, question)
  return question
}

/** null: no answer. Carries nothing about who is signed in. */
async function askReady(base: string): Promise<http.HttpResponse | null> {
  const client: http.HttpRequest = http.createHttp()
  try {
    return await client.request(base + '/api/health/ready', {
      method: http.RequestMethod.GET, expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000, readTimeout: 15000, maxRedirects: 0,
    })
  } catch (_) {
    return null
  } finally { client.destroy() }
}

/** Asks once now (foreground, retry); does nothing when that address is not in maintenance. */
export function probeMaintenance(base: string): void {
  if (downs.has(base)) ask(base)
}

/**
 * For a transfer whose 503 came without a readable body: asks the address once and throws the maintenance error if
 * that is the reason. Any other status is taken as it is.
 */
export async function checkUnreadable(base: string, status: number): Promise<void> {
  if (status !== 503) { observeAnswer(base, status, null); return }
  await ask(base)
  if (downs.has(base)) throw new MaintenanceError(maintenanceText(base))
}

/** The sentence while that address is in maintenance, otherwise ''. */
export function maintenanceText(base: string): string {
  const down: Down | undefined = downs.get(base)
  return down === undefined ? '' : maintenanceLine(down.until)
}

/** Called with the new sentence whenever it changes, and with '' once maintenance is over. Returns the number to unsubscribe with. */
export function subscribeMaintenance(fn: (base: string, text: string) => void): number {
  const token: number = nextToken++
  listeners.set(token, fn)
  return token
}
export function unsubscribeMaintenance(token: number): void { listeners.delete(token) }
