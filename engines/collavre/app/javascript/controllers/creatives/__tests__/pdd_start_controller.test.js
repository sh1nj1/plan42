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
  let commentsButton
  let rowClick

  beforeEach(async () => {
    csrfFetch.mockReset()
    alertDialog.mockClear()
    document.body.innerHTML = `
      <div class="creative-row-end">
        <button class="comments-btn"></button>
        <button class="pdd-start-btn" data-controller="creatives--pdd-start"
                data-action="creatives--pdd-start#start"
                data-creatives--pdd-start-url-value="/creatives/7/pdd_start"
                data-creatives--pdd-start-error-value="Could not start PDD">PDD</button>
      </div>`
    button = document.querySelector('.pdd-start-btn')
    commentsButton = document.querySelector('.comments-btn')
    commentsButton.click = jest.fn()
    rowClick = jest.fn()
    document.body.addEventListener('click', rowClick)

    application = Application.start()
    application.register('creatives--pdd-start', PddStartController)
    await flush()
  })

  afterEach(() => {
    application.stop()
    document.body.removeEventListener('click', rowClick)
    document.body.innerHTML = ''
  })

  test('starts PDD, removes the button and opens the chat', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: false })

    button.click()
    await flush()

    expect(csrfFetch).toHaveBeenCalledWith('/creatives/7/pdd_start', { method: 'POST', headers: { Accept: 'application/json' } })
    expect(rowClick).not.toHaveBeenCalled()
    expect(document.querySelector('.pdd-start-btn')).toBeNull()
    expect(commentsButton.click).toHaveBeenCalled()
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
    expect(commentsButton.click).not.toHaveBeenCalled()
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
    const redirect = jest.spyOn(PddStartController.prototype, 'redirectTo').mockImplementation(() => {})
    csrfFetch.mockResolvedValue({ ok: true, redirected: true, url: 'http://localhost/session/new' })

    button.click()
    await flush()

    expect(redirect).toHaveBeenCalledWith('http://localhost/session/new')
    expect(commentsButton.click).not.toHaveBeenCalled()
    redirect.mockRestore()
  })
})
