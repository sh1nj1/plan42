/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { PENDING_KEY, storePending, takePending } from '../quote_source_pending'

const quote = { kind: 'creative', text: 'beta', ranges: [], scopeId: 2, extra: 'dropped' }

afterEach(() => {
  jest.restoreAllMocks()
  window.sessionStorage.clear()
})

test('keeps the plain quotes for the page the visit opens, once', () => {
  storePending([ quote ], window)
  expect(takePending(window)).toEqual([ { kind: 'creative', text: 'beta', ranges: [], scopeId: 2 } ])
  expect(takePending(window)).toBeNull()
})

test('a fresh quote waits for the chat message it was stored for', () => {
  storePending([ quote ], window, 70)
  expect(takePending(window, 71)).toBeNull()
  expect(takePending(window)).toBeNull()
  expect(takePending(window, '70')).toHaveLength(1)
})

test('drops a stale quote whatever it was stored for', () => {
  storePending([ quote ], window, 70)
  jest.spyOn(Date, 'now').mockReturnValue(Date.now() + 60000)
  expect(takePending(window)).toBeNull()
  expect(window.sessionStorage.getItem(PENDING_KEY)).toBeNull()
})

test('works without storage', () => {
  const win = { sessionStorage: { setItem: () => { throw new Error('denied') }, getItem: () => '{bad' } }
  expect(() => storePending([ quote ], win)).not.toThrow()
  expect(takePending(win)).toBeNull()
})
