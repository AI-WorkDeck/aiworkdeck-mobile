// 1.12.5 simulator walk (2026-12-13), lead cards:
// (a) a capture that could not be saved told a signed-out user to "assign it to a project and finish uploading" —
//     a guest cannot do that, and when the camera returns no file there is nothing to assign at all.
// (b) the library page draws a dark header but inherited app.json's black status-bar text (time/battery invisible).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync, existsSync } from 'node:fs'
import { t } from '../miniprogram/utils/i18n.ts'

let storage: Record<string, any> = {}
let saves: any[] = []
const modals: any[] = []
;(globalThis as any).wx = {
  getStorageSync: (key: string) => structuredClone(storage[key]),
  setStorageSync: (key: string, value: any) => { storage[key] = structuredClone(value) },
  getFileSystemManager: () => ({ saveFile: (o: any) => saves.push(o), removeSavedFile() {} }),
  getRecorderManager: () => ({ onPause() {}, onResume() {}, onFrameRecorded() {}, onStart() {}, onStop() {}, onError() {}, onInterruptionBegin() {} }),
  showModal: (o: any) => modals.push(o),
  uploadFile: (o: any) => { o.success({ statusCode: 200, data: JSON.stringify({ code: 0 }) }); return {} },
  request: (o: any) => o.success({ statusCode: 200, data: {} }),
  showToast() {}, vibrateShort() {}, setNavigationBarColor() {}, nextTick: (cb: () => void) => cb(),
  navigateTo() {}, navigateBack() {}, reLaunch() {}, authorize: (o: any) => o.success(),
}
let definition: any
;(globalThis as any).Page = (page: any) => { definition = page }
;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
;(globalThis as any).getCurrentPages = () => [{}, {}]
const { enqueueCapture } = await import('../miniprogram/utils/queue.ts')
await import('../miniprogram/pages/gallery/gallery.ts')
const gallery = definition
await import('../miniprogram/pages/index/index.ts')
const capture = definition

function instance(def: any) {
  return { ...def, data: structuredClone(def.data), selected: new Set(),
    setData(patch: any) { Object.assign(this.data, patch) }, refresh: def.refresh,
    unsubscribe() {}, startPolling() {}, startWatermark() {}, startRecordTimer() {} }
}
function reset(signedIn: boolean) {
  storage = signedIn ? { 'awd.session': 'synthetic-session' } : {}
  saves = []; modals.length = 0
}

test('the capture-again wording exists in every locale', () => {
  const dir = new URL('../contract/strings/', import.meta.url)
  for (const file of readdirSync(dir)) {
    const text = JSON.parse(readFileSync(new URL(file, dir), 'utf8'))['capture.notSaved']
    assert.ok(typeof text === 'string' && text.length > 0, `${file}: capture.notSaved`)
  }
  assert.equal(t('capture.notSaved'), '这段影像未能保存，请重新拍摄。')
})

test('signed out, a capture whose file cannot be kept says to capture again, not to assign it to a project', () => {
  reset(false)
  enqueueCapture('/synthetic/photo', 'image', null)
  saves[0].fail()
  assert.equal(modals.length, 1)
  assert.equal(modals[0].content, t('capture.notSaved'))
  assert.equal(storage['awd.queue'][0].errorMessage, t('capture.notSaved'))
})

test('signed in, an unassigned capture that cannot be kept still offers assigning it to a project', () => {
  reset(true)
  enqueueCapture('/synthetic/photo', 'image', null)
  saves[0].fail()
  assert.equal(modals.length, 1)
  assert.equal(modals[0].content, t('capture.saveFailed'))
})

for (const signedIn of [false, true]) {
  test(`camera returns no video file (${signedIn ? 'signed in' : 'signed out'}): nothing to assign, say capture again`, () => {
    reset(signedIn)
    const page = instance(capture)
    page.onLoad()
    page.segmentHandled = false // a video segment is recording
    page.onVideoSegmentEnd({}, false)
    assert.equal(modals.length, 1)
    assert.equal(modals[0].content, t('capture.notSaved'))
  })
}

test('library hint: signed out says captures stay on this phone; signed in keeps the long-press-to-assign hint', () => {
  reset(false)
  enqueueCapture('/synthetic/photo', 'image', null)
  saves[0].success({ savedFilePath: '/synthetic/saved' })
  const guestPage = instance(gallery)
  guestPage.refresh()
  assert.equal(guestPage.data.unassignedHint, t('guest.captureLocal'))

  storage['awd.session'] = 'synthetic-session'
  const userPage = instance(gallery)
  userPage.refresh()
  assert.equal(userPage.data.unassignedHint, t('workspace.unassignedHint'))
})

test('a page with a dark custom header uses white status-bar text; light headers keep black', () => {
  const root = new URL('../miniprogram/', import.meta.url)
  const app = JSON.parse(readFileSync(new URL('app.json', root), 'utf8'))
  const dark: string[] = []
  for (const p of app.pages as string[]) {
    const wxml = new URL(p + '.wxml', root)
    if (!existsSync(wxml)) continue
    // Attribute values may contain '>' ("{{a > 1}}"), so take the opening tag up to the next '<'.
    const nav = /<nav-bar\b[^<]*/.exec(readFileSync(wxml, 'utf8'))
    if (!nav) continue
    const file = new URL(p + '.json', root)
    const cfg = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {}
    const text = cfg.navigationBarTextStyle ?? app.window.navigationBarTextStyle
    const isDark = /\bdark="\{\{\s*true\s*\}\}"/.test(nav[0])
    if (isDark) dark.push(p)
    assert.equal(text, isDark ? 'white' : 'black', `${p}: status-bar text on a ${isDark ? 'dark' : 'light'} header`)
  }
  assert.ok(dark.includes('pages/gallery/gallery'), 'library page has the dark header')
})

// Lead walk of #228 (2026-12-13): the video save-failure modal was titled rec.notice.title ("Recording status" /
// 录音状态, reads as audio) and the queue one library.unknownProject ("Unassigned"); both now say "Not saved".
test('save-failure modals are titled "Not saved", not "Recording status" or "Unassigned"', () => {
  reset(false)
  enqueueCapture('/synthetic/photo', 'image', null)
  saves[0].fail()
  const page = instance(capture)
  page.onLoad()
  page.segmentHandled = false
  page.onVideoSegmentEnd({}, false)
  assert.equal(modals.length, 2)
  for (const m of modals) assert.equal(m.title, t('capture.notSavedTitle'))
  assert.equal(t('capture.notSavedTitle'), '未能保存')
})

// Lead walk of #228: the library filter chips (全部 / 录音) had no class and inherited app.wxss's light-theme ink
// (--fg) on the dark library background.
test('library page: text without its own colour gets the dark-theme ink, readable on the dark background', () => {
  const root = new URL('../miniprogram/', import.meta.url)
  const tokens = readFileSync(new URL('styles/tokens.wxss', root), 'utf8')
  const token = (name: string) => new RegExp(`--${name}:\\s*(#[0-9A-Fa-f]{6})`).exec(tokens)![1]
  const wxss = readFileSync(new URL('pages/gallery/gallery.wxss', root), 'utf8')
  const pageRule = /(^|\n)page\s*\{([^}]*)\}/.exec(wxss)
  assert.ok(pageRule, 'gallery.wxss has a page rule')
  const color = /color:\s*var\(--([\w-]+)\)/.exec(pageRule[2])
  assert.ok(color, 'page rule sets a text colour')
  const lum = (hex: string) => {
    const n = parseInt(hex.slice(1), 16)
    const ch = [n >> 16, (n >> 8) & 255, n & 255].map(v => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4 })
    return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2]
  }
  const fg = lum(token(color[1])), bg = lum(token('dk-bg'))
  const ratio = (Math.max(fg, bg) + 0.05) / (Math.min(fg, bg) + 0.05)
  assert.ok(ratio >= 4.5, `--${color[1]} on --dk-bg contrast ${ratio.toFixed(2)} (needs 4.5)`)
})
