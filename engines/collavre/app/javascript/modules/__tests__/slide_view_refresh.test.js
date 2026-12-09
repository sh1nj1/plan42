import { jest } from '@jest/globals'

const perform = jest.fn()
jest.unstable_mockModule('../../services/cable', () => ({ createSubscription: jest.fn(() => ({ perform })) }))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({ highlightCodeBlocks: jest.fn() }))
jest.unstable_mockModule('../../lib/utils/table_download', () => ({ addTableDownloadButtons: jest.fn() }))

await import('../slide_view')

const settle = () => new Promise(resolve => setTimeout(resolve, 0))
const json = (body, ok = true) => Promise.resolve({ ok, json: async () => body })
const slides = (slideIds, parentIds) => json({ slide_ids: slideIds, slide_parent_ids: parentIds })
const changed = async () => {
  document.dispatchEvent(new window.CustomEvent('slide-view:slides-changed'))
  await settle()
}

test('refetches the slides when they change, staying on the slide on screen', async () => {
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="5" data-slide-parent-ids="" data-initial-index="0" data-root-id="5">
      <div id="slide-content">Deck</div>
    </div>
    <div id="slide-counter">1 / 1</div>
    <a id="slide-goto" href="/creatives/5">→</a>`
  globalThis.history = window.history
  globalThis.requestAnimationFrame = callback => callback()
  const view = document.getElementById('slide-view')
  const counter = document.getElementById('slide-counter')
  const fetchMock = jest.spyOn(globalThis, 'fetch')
  document.dispatchEvent(new window.Event('DOMContentLoaded'))

  // The PDD writer added slides after the page loaded.
  fetchMock.mockImplementation(() => slides([ 5, 6, 7 ], [ null, 5, 5 ]))
  await changed()
  expect(fetchMock).toHaveBeenCalledWith('/creatives/5/slide_view.json', { headers: { Accept: 'application/json' } })
  expect(view.dataset.slideIds).toBe('5,6,7')
  expect(view.dataset.slideParentIds).toBe(',5,5')
  expect(counter.textContent).toBe('1 / 3')
  expect(document.getElementById('slide-content').textContent).toBe('Deck')

  // The new slides can be navigated to.
  fetchMock.mockImplementation(() => json({ description: 'Problem', depth: 2 }))
  window.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight' }))
  await settle()
  expect(fetchMock).toHaveBeenLastCalledWith('/creatives/6.json?root_id=5')
  expect(counter.textContent).toBe('2 / 3')

  // A slide inserted before the one on screen keeps the viewer on it, and
  // announces its new position (modules/slide_chat labels quotes by it).
  const announced = jest.fn()
  document.addEventListener('slide-view:changed', event => announced(event.detail))
  fetchMock.mockImplementation(() => slides([ 5, 4, 6, 7 ], [ null, 5, 5, 5 ]))
  await changed()
  expect(announced).toHaveBeenLastCalledWith({ id: 6, index: 2, total: 4, moved: true })

  expect(counter.textContent).toBe('3 / 4')
  expect(document.getElementById('slide-goto').getAttribute('href')).toBe('/creatives/6')
  expect(new URL(window.location.href).searchParams.get('slide')).toBe('2')

  // A refresh during a pending page turn leaves the announcement to the slide
  // once its content is on screen.
  let resolveNext
  fetchMock.mockImplementation(() => new Promise(resolve => { resolveNext = () => resolve({ ok: true, json: async () => ({ description: 'Next' }) }) }))
  window.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight' }))
  fetchMock.mockImplementation(() => slides([ 5, 4, 3, 6, 7 ], [ null, 5, 5, 5, 5 ]))
  await changed()
  expect(counter.textContent).toBe('5 / 5')
  expect(announced).toHaveBeenLastCalledWith({ id: 6, index: 2, total: 4, moved: true })
  resolveNext()
  await settle()
  expect(announced).toHaveBeenLastCalledWith({ id: 7, index: 4, total: 5 })
  fetchMock.mockImplementation(() => json({ description: 'Problem' }))
  window.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowLeft' }))
  await settle()

  // The slide on screen was removed: show the one now at its place.
  fetchMock.mockImplementation(url => url.endsWith('slide_view.json') ? slides([ 5, 7 ], [ null, 5 ]) : json({ description: 'Solution' }))
  await changed()
  expect(fetchMock).toHaveBeenLastCalledWith('/creatives/7.json?root_id=5')
  expect(counter.textContent).toBe('2 / 2')
  expect(document.getElementById('slide-content').textContent).toBe('Solution')

  // A refetch moving the slide whose content is still loading keeps that load.
  let resolveContent
  fetchMock.mockImplementation(url => url.endsWith('slide_view.json')
    ? slides([ 5, 3, 7 ], [ null, 5, 5 ])
    : new Promise(resolve => { resolveContent = () => resolve({ ok: true, json: async () => ({ description: 'Pending' }) }) }))
  document.dispatchEvent(new window.CustomEvent('slide-view:reload'))
  await changed()
  expect(counter.textContent).toBe('3 / 3')
  resolveContent()
  await settle()
  expect(document.getElementById('slide-content').textContent).toBe('Pending')
  fetchMock.mockImplementation(url => url.endsWith('slide_view.json') ? slides([ 5, 7 ], [ null, 5 ]) : json({ description: 'Solution' }))
  await changed()

  // Overlapping refetches: an older response arriving last is ignored.
  const pending = []
  fetchMock.mockImplementation(() => new Promise(resolve => pending.push(resolve)))
  document.dispatchEvent(new window.CustomEvent('slide-view:slides-changed'))
  document.dispatchEvent(new window.CustomEvent('slide-view:slides-changed'))
  pending[1]({ ok: true, json: async () => ({ slide_ids: [ 5, 7, 8 ], slide_parent_ids: [ null, 5, 5 ] }) })
  await settle()
  pending[0]({ ok: true, json: async () => ({ slide_ids: [ 5, 7 ], slide_parent_ids: [ null, 5 ] }) })
  await settle()
  expect(view.dataset.slideIds).toBe('5,7,8')
  expect(counter.textContent).toBe('2 / 3')
  fetchMock.mockImplementation(url => url.endsWith('slide_view.json') ? slides([ 5, 7 ], [ null, 5 ]) : json({ description: 'Solution' }))
  await changed()

  // Failed, empty or offline refetches keep the slides as they are.
  for (const response of [ () => json({}, false), () => slides([], []), () => Promise.reject(new Error('offline')) ]) {
    fetchMock.mockImplementation(response)
    await changed()
    expect(view.dataset.slideIds).toBe('5,7')
    expect(counter.textContent).toBe('2 / 2')
  }
  fetchMock.mockRestore()
})
