/**
 * @jest-environment jsdom
 */

import { jest } from '@jest/globals'

const csrfFetch = jest.fn()
const alertDialog = jest.fn(() => Promise.resolve())

jest.unstable_mockModule('../../../lib/api/csrf_fetch', () => ({ default: csrfFetch }))
jest.unstable_mockModule('../../../lib/utils/dialog', () => ({ alertDialog }))

const { Application } = await import('@hotwired/stimulus')
const PddStartController = (await import('../pdd_start_controller')).default

const flush = async () => {
  for (let i = 0; i < 4; i += 1) await new Promise((resolve) => setTimeout(resolve, 0))
}

describe('CreativesPddStartController', () => {
  let application
  let button
  let redirect

  beforeEach(async () => {
    csrfFetch.mockReset()
    alertDialog.mockClear()
    window.history.replaceState(null, '', '/creatives/7/slide_view?slide=2&topic_id=5')
    document.body.innerHTML = `
      <div id="slide-controls">
        <button id="slide-chat-toggle"></button>
        <button id="slide-pdd-start" data-controller="creatives--pdd-start"
                data-action="creatives--pdd-start#start"
                data-creatives--pdd-start-url-value="/creatives/7/pdd_start"
                data-creatives--pdd-start-error-value="Could not start PDD">PDD</button>
      </div>`
    button = document.getElementById('slide-pdd-start')
    redirect = jest.spyOn(PddStartController.prototype, 'redirectTo').mockImplementation(() => {})

    application = Application.start()
    application.register('creatives--pdd-start', PddStartController)
    await flush()
  })

  afterEach(() => {
    application.stop()
    redirect.mockRestore()
    window.history.replaceState(null, '', '/')
    document.body.innerHTML = ''
  })

  test('starts PDD and reloads the slide view on the kickoff topic, same slide', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: false, json: () => Promise.resolve({ creative_id: 7, topic_id: 42 }) })

    button.click()
    await flush()

    expect(csrfFetch).toHaveBeenCalledWith('/creatives/7/pdd_start', { method: 'POST', headers: { Accept: 'application/json' } })
    expect(redirect).toHaveBeenCalledWith(`${window.location.origin}/creatives/7/slide_view?slide=2&topic_id=42`)
  })

  test('reloads without a topic when the success body is unreadable or names none', async () => {
    csrfFetch.mockResolvedValueOnce({ ok: true, redirected: false, json: () => Promise.reject(new Error('html')) })
    button.click()
    await flush()
    expect(redirect).toHaveBeenLastCalledWith(`${window.location.origin}/creatives/7/slide_view?slide=2`)

    button.disabled = false
    csrfFetch.mockResolvedValueOnce({ ok: true, redirected: false, json: () => Promise.resolve({}) })
    button.click()
    await flush()
    expect(redirect).toHaveBeenLastCalledWith(`${window.location.origin}/creatives/7/slide_view?slide=2`)
  })

  test('ignores clicks while a start is in flight', async () => {
    csrfFetch.mockReturnValue(new Promise(() => {}))

    button.click()
    button.click()
    await flush()

    expect(csrfFetch).toHaveBeenCalledTimes(1)
    expect(button.disabled).toBe(true)
  })

  test('shows the server error and re-enables the button', async () => {
    csrfFetch.mockResolvedValue({ ok: false, json: () => Promise.resolve({ error: 'Already a deck' }) })

    button.click()
    await flush()

    expect(alertDialog).toHaveBeenCalledWith('Already a deck')
    expect(button.disabled).toBe(false)
    expect(redirect).not.toHaveBeenCalled()
  })

  test('falls back to the generic error for unreadable responses and network failures', async () => {
    csrfFetch.mockResolvedValueOnce({ ok: false, json: () => Promise.reject(new Error('html')) })
    button.click()
    await flush()
    expect(alertDialog).toHaveBeenLastCalledWith('Could not start PDD')

    csrfFetch.mockRejectedValueOnce(new Error('offline'))
    button.click()
    await flush()
    expect(alertDialog).toHaveBeenLastCalledWith('Could not start PDD')
    expect(alertDialog).toHaveBeenCalledTimes(2)
  })

  test('follows a redirect to the sign-in page', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: true, url: 'http://localhost/session/new' })

    button.click()
    await flush()

    expect(redirect).toHaveBeenCalledWith('http://localhost/session/new')
    expect(redirect).toHaveBeenCalledTimes(1)
  })
})
