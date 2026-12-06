/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

jest.unstable_mockModule('collavre/lib/utils/dialog', () => ({
  alertDialog: jest.fn()
}))

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

describe('doorkeeper_token copy feedback', () => {
  let writeText

  beforeAll(async () => {
    // jsdom does not implement innerText; map it to textContent for these tests.
    Object.defineProperty(HTMLElement.prototype, 'innerText', {
      get() { return this.textContent },
      set(value) { this.textContent = value },
      configurable: true
    })
    document.body.innerHTML = `
      <div id="token-modal">
        <span id="generated-token">secret-token</span>
        <button data-action="copy-token">Copy</button>
      </div>
    `
    writeText = jest.fn(() => Promise.resolve())
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true })
    await import('../doorkeeper_token.js')
  })

  afterEach(() => {
    jest.useRealTimers()
  })

  test('restores the original label after repeated clicks', async () => {
    jest.useFakeTimers({ doNotFake: ['setImmediate', 'queueMicrotask', 'nextTick'] })
    const btn = document.querySelector('[data-action="copy-token"]')

    window.copyToken()
    await Promise.resolve()
    await Promise.resolve()
    expect(btn.innerText).toBe('Copied!')

    window.copyToken()
    await Promise.resolve()
    await Promise.resolve()
    expect(btn.innerText).toBe('Copied!')

    jest.advanceTimersByTime(2000)
    expect(btn.innerText).toBe('Copy')
    expect(writeText).toHaveBeenCalledWith('secret-token')
  })

  test('a second click restarts the restore timer', async () => {
    jest.useFakeTimers({ doNotFake: ['setImmediate', 'queueMicrotask', 'nextTick'] })
    const btn = document.querySelector('[data-action="copy-token"]')

    window.copyToken()
    await Promise.resolve()
    await Promise.resolve()
    jest.advanceTimersByTime(1500)

    window.copyToken()
    await Promise.resolve()
    await Promise.resolve()
    jest.advanceTimersByTime(1500)
    expect(btn.innerText).toBe('Copied!')

    jest.advanceTimersByTime(500)
    expect(btn.innerText).toBe('Copy')
  })

  test('shows failure feedback when every copy method fails', async () => {
    writeText.mockImplementationOnce(() => Promise.reject(new Error('denied')))
    document.execCommand = jest.fn(() => false)
    const errorSpy = jest.spyOn(console, 'error').mockImplementation(() => {})
    const btn = document.querySelector('[data-action="copy-token"]')

    window.copyToken()
    await flush()

    expect(btn.innerText).toBe('Failed')
    expect(errorSpy).toHaveBeenCalledWith('execCommand copy returned false')
    errorSpy.mockRestore()
  })
})
