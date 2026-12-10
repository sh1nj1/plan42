import { jest } from '@jest/globals'

const perform = jest.fn()
jest.unstable_mockModule('../../services/cable', () => ({
  createSubscription: jest.fn(() => ({ perform }))
}))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({ highlightCodeBlocks: jest.fn() }))
jest.unstable_mockModule('../../lib/utils/table_download', () => ({ addTableDownloadButtons: jest.fn() }))

await import('../slide_view')

test('the chevrons at the ends of the controls page the deck and stop at its ends', () => {
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="5,6,7" data-slide-parent-ids=",5,5" data-initial-index="0" data-root-id="5">
      <div id="slide-content"><div class="creative-content">Deck</div></div>
    </div>
    <div id="slide-controls">
      <button type="button" id="slide-prev"></button>
      <div id="slide-counter">1 / 3</div>
      <button type="button" id="slide-next" disabled></button>
    </div>`
  globalThis.history = window.history
  globalThis.requestAnimationFrame = callback => callback()
  const prev = document.getElementById('slide-prev')
  const next = document.getElementById('slide-next')
  const counter = document.getElementById('slide-counter')
  const fetchMock = jest.spyOn(globalThis, 'fetch')
    .mockImplementation(() => Promise.resolve({ json: async () => ({ description: 'Slide' }) }))
  document.dispatchEvent(new window.Event('DOMContentLoaded'))

  // On the first slide only "next" works.
  expect(prev.disabled).toBe(true)
  expect(next.disabled).toBe(false)

  next.click()
  expect(counter.textContent).toBe('2 / 3')
  expect(fetchMock).toHaveBeenLastCalledWith('/creatives/6.json?root_id=5')
  expect(perform).toHaveBeenLastCalledWith('change', { index: 1, sender: expect.any(String) })
  expect(prev.disabled).toBe(false)
  expect(next.disabled).toBe(false)

  next.click()
  expect(counter.textContent).toBe('3 / 3')
  expect(next.disabled).toBe(true)

  prev.click()
  prev.click()
  expect(counter.textContent).toBe('1 / 3')
  expect(prev.disabled).toBe(true)
  expect(next.disabled).toBe(false)
})
