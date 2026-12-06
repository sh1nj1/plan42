/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

const isSupported = jest.fn()
const initializeApp = jest.fn(() => ({}))
const getMessaging = jest.fn(() => ({}))
const getToken = jest.fn(() => Promise.resolve(null))

jest.unstable_mockModule('firebase/app', () => ({ initializeApp }))
jest.unstable_mockModule('firebase/messaging', () => ({ getMessaging, getToken, isSupported }))
jest.unstable_mockModule('collavre/lib/utils/dialog', () => ({ confirmDialog: jest.fn() }))

const flush = () => new Promise((resolve) => setTimeout(resolve, 0))

describe('register_service_worker messaging support check', () => {
  beforeAll(async () => {
    document.head.innerHTML = '<meta name="notifications-enabled" content="true">'
    Object.defineProperty(navigator, 'serviceWorker', {
      value: { register: jest.fn(() => Promise.resolve({})) },
      configurable: true
    })
    global.Notification = { permission: 'granted' }
    window.firebaseConfig = { vapidKey: 'vapid' }
    await import('../register_service_worker.js')
  })

  beforeEach(() => {
    jest.clearAllMocks()
  })

  test('skips Firebase setup when messaging is not supported', async () => {
    isSupported.mockResolvedValue(false)
    const warnSpy = jest.spyOn(console, 'warn').mockImplementation(() => {})

    window.dispatchEvent(new Event('turbo:load'))
    await flush()

    expect(isSupported).toHaveBeenCalled()
    expect(warnSpy).toHaveBeenCalledWith('Notifications not supported')
    expect(initializeApp).not.toHaveBeenCalled()
    warnSpy.mockRestore()
  })

  test('initializes Firebase when messaging is supported', async () => {
    isSupported.mockResolvedValue(true)

    window.dispatchEvent(new Event('turbo:load'))
    await flush()

    expect(initializeApp).toHaveBeenCalledWith(window.firebaseConfig)
    expect(getToken).toHaveBeenCalled()
  })
})
