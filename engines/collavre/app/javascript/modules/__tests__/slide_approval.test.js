/** @jest-environment jsdom */
import { jest } from '@jest/globals'

const csrfFetch = jest.fn()
const createSubscription = jest.fn()
jest.unstable_mockModule('../../lib/api/csrf_fetch', () => ({ default: csrfFetch }))
jest.unstable_mockModule('../../services/cable', () => ({ createSubscription }))
const { SlideApproval } = await import('../slide_approval')

const STATE = { deck_id: 9, approved: 1, total: 2, slides: { 11: true, 12: false }, can_approve: true }

function html(initialIndex = 1) {
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="9,11,12" data-initial-index="${initialIndex}"></div>
    <div id="slide-approval" hidden data-url="/creatives/9/pdd_approval" data-deck-id="9"
         data-approve-label="Approve" data-approved-label="Approved" data-approve-title="Approve it"
         data-reopen-title="Reopen it" data-rate-label="%{approved}/%{total} approved" data-failed-label="Failed">
      <button type="button" id="slide-approve-toggle" aria-pressed="false" hidden></button>
      <span id="slide-approval-rate"></span>
    </div>`
  return document.getElementById('slide-approval')
}

const respond = (body, ok = true) => Promise.resolve({ ok, status: ok ? 200 : 403, json: () => Promise.resolve(body) })
const $ = selector => document.querySelector(selector)
const flush = () => new Promise(resolve => setTimeout(resolve, 0))
const shown = id => document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id } }))

beforeEach(() => {
  csrfFetch.mockReset()
  createSubscription.mockReset()
  globalThis.fetch = jest.fn(() => respond(STATE))
})

test('shows the deck rate and the approved state of the initial slide once it is on screen', async () => {
  const root = html()
  await new SlideApproval(root).start()

  // Opened at slide 1: the deck root is on screen until the slide view loads it.
  expect(root.hidden).toBe(false)
  expect($('#slide-approval-rate').textContent).toBe('1/2 approved')
  expect($('#slide-approve-toggle').hidden).toBe(true)
  await new SlideApproval(root).toggle()
  expect(csrfFetch).not.toHaveBeenCalled()

  shown(11)
  expect($('#slide-approval-rate').textContent).toBe('1/2 approved')
  expect($('#slide-approve-toggle').hidden).toBe(false)
  expect($('#slide-approve-toggle').getAttribute('aria-pressed')).toBe('true')
  expect($('#slide-approve-toggle').textContent).toBe('Approved')
  expect($('#slide-approve-toggle').title).toBe('Reopen it')
  expect(globalThis.fetch).toHaveBeenCalledWith('/creatives/9/pdd_approval', expect.objectContaining({ credentials: 'same-origin' }))
  expect(createSubscription).toHaveBeenCalledWith({ channel: 'Collavre::PddApprovalChannel', deck_id: '9' }, expect.any(Object))
})

test('follows the slide view and hides the toggle on the deck itself and for readers', async () => {
  const root = html(0)
  const approval = new SlideApproval(root)
  await approval.start()
  expect($('#slide-approve-toggle').hidden).toBe(true)

  document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 12 } }))
  expect($('#slide-approve-toggle').hidden).toBe(false)
  expect($('#slide-approve-toggle').textContent).toBe('Approve')
  expect($('#slide-approve-toggle').title).toBe('Approve it')

  document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: {} }))
  expect($('#slide-approve-toggle').hidden).toBe(true)

  globalThis.fetch = jest.fn(() => respond({ ...STATE, can_approve: false }))
  approval.showing(12)
  await approval.refresh()
  expect($('#slide-approve-toggle').hidden).toBe(true)
  expect($('#slide-approval-rate').textContent).toBe('1/2 approved')
})

test('toggling sets the slide progress and reloads the rate', async () => {
  const root = html(2)
  await new SlideApproval(root).start()
  shown(12)
  csrfFetch.mockReturnValue(respond({}))
  globalThis.fetch = jest.fn(() => respond({ ...STATE, approved: 2, slides: { 11: true, 12: true } }))

  $('#slide-approve-toggle').click()
  await flush()

  const [url, options] = csrfFetch.mock.calls[0]
  expect(url).toBe('/creatives/12.json')
  expect(options.method).toBe('PATCH')
  expect(options.body.get('creative[progress]')).toBe('1')
  expect(options.body.get('slide_approval')).toBe('1')
  expect($('#slide-approval-rate').textContent).toBe('2/2 approved')
  expect($('#slide-approve-toggle').getAttribute('aria-pressed')).toBe('true')
  expect($('#slide-approve-toggle').disabled).toBe(false)

  $('#slide-approve-toggle').click()
  await flush()
  expect(csrfFetch.mock.calls[1][1].body.get('creative[progress]')).toBe('0')
})

test('a failed toggle reports it and keeps the button usable', async () => {
  const root = html(2)
  const approval = new SlideApproval(root)
  await approval.start()
  shown(12)
  csrfFetch.mockReturnValue(respond({}, false))

  globalThis.fetch = jest.fn(() => respond({ ...STATE, slides: { 11: true } }))
  await approval.toggle()

  expect(globalThis.fetch).toHaveBeenCalled()
  expect($('#slide-approve-toggle').hidden).toBe(true)
  expect($('#slide-approval-rate').textContent).toBe('Failed')
  expect($('#slide-approve-toggle').disabled).toBe(false)
  approval.button.disabled = true
  await approval.toggle()
  expect(csrfFetch).toHaveBeenCalledTimes(1)
})

test('a broadcast reloads the state and the slide view\'s slides; failed loads keep the last one', async () => {
  const root = html()
  await new SlideApproval(root).start()
  const { received } = createSubscription.mock.calls[0][1]
  const slidesChanged = jest.fn()
  document.addEventListener('slide-view:slides-changed', slidesChanged)

  globalThis.fetch = jest.fn(() => respond({ ...STATE, approved: 0, slides: { 11: false, 12: false } }))
  await received({ approval_changed: true })
  expect($('#slide-approval-rate').textContent).toBe('0/2 approved')
  expect(slidesChanged).toHaveBeenCalledTimes(1)

  globalThis.fetch = jest.fn(() => respond({}, false))
  await received({})
  globalThis.fetch = jest.fn(() => Promise.reject(new Error('offline')))
  await received({})
  expect($('#slide-approval-rate').textContent).toBe('0/2 approved')
  document.removeEventListener('slide-view:slides-changed', slidesChanged)
})

test('catches up when the first slide is added before the subscription connects', async () => {
  const root = html(0)
  globalThis.fetch.mockReturnValueOnce(respond({ ...STATE, approved: 0, total: 0, slides: {} }))
  await new SlideApproval(root).start()
  expect(root.hidden).toBe(true)

  const slidesChanged = jest.fn(() => shown(12))
  document.addEventListener('slide-view:slides-changed', slidesChanged, { once: true })
  const { connected } = createSubscription.mock.calls[0][1]
  await connected?.()

  expect(slidesChanged).toHaveBeenCalledTimes(1)
  expect(root.hidden).toBe(false)
  expect($('#slide-approve-toggle').hidden).toBe(false)
})

test('a slow initial response cannot overwrite the state loaded on connection', async () => {
  const root = html()
  let resolveInitial
  globalThis.fetch.mockReturnValueOnce(new Promise(resolve => { resolveInitial = resolve }))
  const initial = new SlideApproval(root).start()
  const { connected } = createSubscription.mock.calls[0][1]
  await connected()

  resolveInitial(respond({ ...STATE, approved: 0, total: 0, slides: {} }))
  await initial

  expect(root.hidden).toBe(false)
  expect($('#slide-approval-rate').textContent).toBe('1/2 approved')
})

test('a deck without slides stays hidden, and nothing renders before the first load', async () => {
  const root = html()
  const approval = new SlideApproval(root)
  approval.render()
  expect(root.hidden).toBe(true)

  globalThis.fetch = jest.fn(() => respond({ ...STATE, approved: 0, total: 0, slides: {} }))
  await approval.start()
  expect(root.hidden).toBe(true)
})

test('starts on DOMContentLoaded when the approval controls are present', async () => {
  html()
  document.dispatchEvent(new window.Event('DOMContentLoaded'))
  await flush()
  expect($('#slide-approval-rate').textContent).toBe('1/2 approved')

  document.body.innerHTML = ''
  expect(() => document.dispatchEvent(new window.Event('DOMContentLoaded'))).not.toThrow()
})
