import { test } from 'node:test'
import assert from 'node:assert/strict'
let definition: any
;(globalThis as any).Page = (value: any) => { definition = value }
await import('../miniprogram/pages/start/start.ts')
const intro = definition
await import('../miniprogram/pages/personal/personal.ts')
const personal = definition

test('signed-out entry shows an overview without requesting account or platform authorization', () => {
  const routes: string[] = []
  ;(globalThis as any).wx = {
    getStorageSync: () => undefined,
    reLaunch: ({ url }: any) => routes.push(url),
    navigateTo: ({ url }: any) => routes.push(url),
    getSystemInfoSync: () => ({ language: 'en' }),
    request() { assert.fail('overview must not request cloud data') },
    login() { assert.fail('overview must not authorize WeChat') },
  }
  ;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
  // WeChat review (2026-11-16): no redirect on entry; the main page shows the overview in place.
  const main = { ...personal, data: {}, setData(value: any) { Object.assign(this.data, value) } }
  main.onShow()
  assert.deepEqual(routes, [])
  assert.equal(main.data.guest, true)
  assert.ok(main.data.guestText)
  const page = { ...intro, data: {}, setData(value: any) { Object.assign(this.data, value) } }
  page.onLoad(); page.onShow()
  assert.equal(routes.length, 0)
  assert.ok(page.data.hint)
  page.onEnterApp()
  assert.equal(routes.at(-1), '/pages/login/login')
  page.onRegister()
  // WeChat review 1.12.3: registration is explained in the mini program, not handed to a copied website link.
  assert.equal(routes.at(-1), '/pages/login/login?help=register')
})
