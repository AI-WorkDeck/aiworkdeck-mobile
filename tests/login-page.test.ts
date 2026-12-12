import { test } from 'node:test'
import assert from 'node:assert/strict'
let definition: any
;(globalThis as any).Page = (page: any) => { definition = page }
;(globalThis as any).wx = { getStorageSync: () => undefined }
await import('../miniprogram/pages/login/login.ts')
function page() {
  return { ...definition, data: structuredClone(definition.data),
    setData(patch: any, done?: () => void) { Object.assign(this.data, patch); done?.() } }
}
test('login starts in password mode; 首次使用 / 忘记密码 explain in place (no navigation, no copy) and clear the password', () => {
  const paths: string[] = []
  ;(globalThis as any).wx = { navigateTo: (o: any) => paths.push(o.url), redirectTo: (o: any) => paths.push('redirect ' + o.url),
    setClipboardData: () => assert.fail('WeChat review 1.12.3: login must not copy links') }
  const p = page()
  assert.equal(p.data.submitDisabled, true)
  p.onPhoneInput({ detail: { value: '13800000000' } })
  p.onPasswordInput({ detail: { value: '  synthetic password  ' } })
  assert.equal(p.data.password, '  synthetic password  ')
  assert.equal(p.data.submitDisabled, false)
  p.onRegister()
  assert.equal(p.data.help, 'register')
  assert.equal(p.data.password, '')
  assert.equal(p.data.submitDisabled, true)
  p.onCloseHelp()
  assert.equal(p.data.help, '')
  p.onReset()
  assert.equal(p.data.help, 'reset')
  assert.deepEqual(paths, [])
  // The sheet's main action keeps the visitor in the mini program, on the feature that works without an account.
  p.onKeepCapturing()
  assert.deepEqual(paths, ['redirect /pages/index/index'])
})
test('login opened with ?help=register shows the explanation at once', () => {
  ;(globalThis as any).getApp = () => ({ globalData: { metrics: {} } })
  const p = page()
  p.onLoad({ help: 'register' })
  assert.equal(p.data.help, 'register')
  const q = page()
  q.onLoad({ help: 'javascript:alert(1)' })
  assert.equal(q.data.help, '')
})
test('region change clears credentials and pending login prevents region/flow changes', () => {
  const p = page()
  p.data.phone = '13800000000'; p.data.password = 'synthetic'
  p.data.loggingIn = true
  p.onToggleRegion()
  assert.equal(p.data.region, 'cn')
  p.data.loggingIn = false
  p.onToggleRegion()
  assert.equal(p.data.region, 'intl')
  assert.equal(p.data.showLogin, false)
  assert.equal(p.data.phone, '')
  assert.equal(p.data.password, '')
})
test('there is no separate review login; a six-digit password is still a password', () => {
  const p = page()
  assert.equal(p.onReview, undefined)
  assert.equal('reviewMode' in p.data, false)
  p.onPhoneInput({ detail: { value: '13800000000' } })
  p.onPasswordInput({ detail: { value: '123456' } })
  assert.equal(p.data.password, '123456')
  assert.equal(p.data.submitDisabled, false)
})
