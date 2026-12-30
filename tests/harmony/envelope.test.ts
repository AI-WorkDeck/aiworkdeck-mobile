import { test } from 'node:test'
import assert from 'node:assert/strict'
import { checkEnvelope, refusesUploads, ApiError, Unauthorized } from '../../harmony/entry/src/main/ets/model/Envelope.ets'

test('code 4010 抛 Unauthorized', () => {
  assert.throws(() => checkEnvelope({ code: 4010, message: 'not logged in' }), Unauthorized)
})

test('非零 code 抛 ApiError，带 code 与 message', () => {
  assert.throws(() => checkEnvelope({ code: 1002, message: 'bad code' }), (e: unknown) => {
    assert.ok(e instanceof ApiError)
    assert.equal((e as ApiError).code, 1002)
    assert.equal((e as ApiError).message, 'bad code')
    return true
  })
})

test('非零 code 无 message 时用 code 兜底', () => {
  assert.throws(() => checkEnvelope({ code: 500 }), (e: unknown) => {
    assert.equal((e as ApiError).message, 'code 500')
    return true
  })
})

test('code 0 不抛', () => {
  assert.doesNotThrow(() => checkEnvelope({ code: 0, data: { sessionId: 'sess-1' } }))
})

test('无 code 的裸响应不抛', () => {
  assert.doesNotThrow(() => checkEnvelope({ deviceId: 'd1', key: 'k1' }))
})

test('kind 随 ApiError 带出，没有就是空串', () => {
  const kindOf = (o: Record<string, Object>): string => {
    try { checkEnvelope(o) } catch (e) { return (e as ApiError).kind }
    return 'did not throw'
  }
  assert.equal(kindOf({ code: 1, kind: 'UPLOAD_RESTRICTED', message: 'kept' }), 'UPLOAD_RESTRICTED')
  assert.equal(kindOf({ code: 1, message: 'other' }), '')
})

test('案卷不收和问不清只能手动重试，缺许可照常自动重试', () => {
  assert.equal(refusesUploads('UPLOAD_RESTRICTED'), true)
  assert.equal(refusesUploads('UPLOAD_POLICY_UNKNOWN'), true)
  assert.equal(refusesUploads('UPLOAD_PERMIT_REQUIRED'), false)
  assert.equal(refusesUploads(''), false)
})
