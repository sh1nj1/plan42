import { jest } from '@jest/globals'

const perform = jest.fn()
let handlers
jest.unstable_mockModule('../../services/cable', () => ({
  createSubscription: jest.fn((_identifier, callbacks) => {
    handlers = callbacks
    return { perform }
  })
}))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({ highlightCodeBlocks: jest.fn() }))
jest.unstable_mockModule('../../lib/utils/table_download', () => ({ addTableDownloadButtons: jest.fn() }))

await import('../slide_view')

const settle = () => new Promise(resolve => setTimeout(resolve, 0))

test('follows another window but not the echo of its own page turns', async () => {
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="5,6,7" data-slide-parent-ids=",5,5" data-initial-index="0" data-root-id="5">
      <div id="slide-content"><div class="creative-content">Deck</div></div>
    </div>
    <div id="slide-counter">1 / 3</div>`
  globalThis.history = window.history
  globalThis.requestAnimationFrame = callback => callback()
  const counter = document.getElementById('slide-counter')
  const fetchMock = jest.spyOn(globalThis, 'fetch')
    .mockImplementation(() => Promise.resolve({ json: async () => ({ description: 'Slide' }) }))
  document.dispatchEvent(new window.Event('DOMContentLoaded'))

  // Each page turn says which window made it.
  const sender = perform.mock.calls[0][1].sender
  expect(sender).toEqual(expect.any(String))
  window.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight' }))
  window.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight' }))
  expect(perform).toHaveBeenLastCalledWith('change', { index: 2, sender })
  expect(counter.textContent).toBe('3 / 3')

  // The first turn's broadcast arrives after the second: it must not turn the slide back.
  fetchMock.mockClear()
  handlers.received({ index: 1, sender })
  await settle()
  expect(counter.textContent).toBe('3 / 3')
  expect(fetchMock).not.toHaveBeenCalled()

  // Another window of the same user still moves this one.
  handlers.received({ index: 1, sender: 'another-window' })
  await settle()
  expect(counter.textContent).toBe('2 / 3')
  expect(fetchMock).toHaveBeenLastCalledWith('/creatives/6.json?root_id=5')

  // Anything without a slide number is ignored.
  fetchMock.mockClear()
  handlers.received({ sender: 'another-window' })
  expect(fetchMock).not.toHaveBeenCalled()
})
