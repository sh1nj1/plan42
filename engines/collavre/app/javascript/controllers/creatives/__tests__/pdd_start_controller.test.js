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
  let chatOpen

  beforeEach(async () => {
    csrfFetch.mockReset()
    alertDialog.mockClear()
    document.body.innerHTML = `
      <div class="creative-row-end">
        <button class="comments-btn" data-creative-id="7"></button>
        <button class="pdd-start-btn" data-controller="creatives--pdd-start"
                data-action="creatives--pdd-start#start"
                data-creatives--pdd-start-url-value="/creatives/7/pdd_start"
                data-creatives--pdd-start-error-value="Could not start PDD">PDD</button>
      </div>`
    button = document.querySelector('.pdd-start-btn')
    commentsButton = document.querySelector('.comments-btn')
    rowClick = jest.fn()
    document.body.addEventListener('click', rowClick)
    chatOpen = jest.fn()
    document.addEventListener('creative-comments-click', chatOpen)

    application = Application.start()
    application.register('creatives--pdd-start', PddStartController)
    await flush()
  })

  afterEach(() => {
    application.stop()
    document.body.removeEventListener('click', rowClick)
    document.removeEventListener('creative-comments-click', chatOpen)
    document.body.innerHTML = ''
  })

  test('starts PDD, removes the button and opens the chat on the kickoff topic', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: false, json: () => Promise.resolve({ creative_id: 7, topic_id: 42 }) })

    button.click()
    await flush()

    expect(csrfFetch).toHaveBeenCalledWith('/creatives/7/pdd_start', { method: 'POST', headers: { Accept: 'application/json' } })
    expect(rowClick).not.toHaveBeenCalled()
    expect(document.querySelector('.pdd-start-btn')).toBeNull()
    expect(chatOpen).toHaveBeenCalledTimes(1)
    expect(chatOpen.mock.calls[0][0].detail).toEqual({
      button: commentsButton, creativeId: '7', topicId: '42', openRequested: true,
    })
  })

  test('still opens the chat when the success body is unreadable', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: false, json: () => Promise.reject(new Error('html')) })

    button.click()
    await flush()

    expect(chatOpen.mock.calls[0][0].detail.topicId).toBeNull()
  })

  test('opens the chat without a topic when the response names none', async () => {
    csrfFetch.mockResolvedValue({ ok: true, redirected: false, json: () => Promise.resolve({}) })

    button.click()
    await flush()

    expect(chatOpen.mock.calls[0][0].detail.topicId).toBeNull()
  })

  test('only removes the button when the row has no chat button', async () => {
    commentsButton.remove()
    csrfFetch.mockResolvedValue({ ok: true, redirected: false, json: () => Promise.resolve({ topic_id: 42 }) })

    button.click()
    await flush()

    expect(document.querySelector('.pdd-start-btn')).toBeNull()
    expect(chatOpen).not.toHaveBeenCalled()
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
    expect(chatOpen).not.toHaveBeenCalled()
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
    expect(chatOpen).not.toHaveBeenCalled()
    redirect.mockRestore()
  })
})
