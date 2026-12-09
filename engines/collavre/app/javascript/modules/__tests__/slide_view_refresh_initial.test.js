import { jest } from '@jest/globals'

jest.unstable_mockModule('../../services/cable', () => ({ createSubscription: jest.fn(() => ({ perform: jest.fn() })) }))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({ highlightCodeBlocks: jest.fn() }))
jest.unstable_mockModule('../../lib/utils/table_download', () => ({ addTableDownloadButtons: jest.fn() }))

await import('../slide_view')

const settle = () => new Promise(resolve => setTimeout(resolve, 0))

// Opened at a later slide (?slide=1), the page shows the server-rendered root
// until that slide's content arrives.
test('a refetch before the initial slide arrives leaves its announcement to the load', async () => {
  document.body.innerHTML = `
    <div id="slide-view" data-slide-ids="5,6" data-slide-parent-ids=",5" data-initial-index="1" data-root-id="5">
      <div id="slide-content">Deck</div>
    </div>
    <div id="slide-counter">2 / 2</div>
    <a id="slide-goto" href="/creatives/6">→</a>`
  globalThis.history = window.history
  globalThis.requestAnimationFrame = callback => callback()
  const announced = []
  document.addEventListener('slide-view:changed', event => announced.push(event.detail))
  let resolveContent
  const fetchMock = jest.spyOn(globalThis, 'fetch').mockImplementation(url => url.endsWith('slide_view.json')
    ? Promise.resolve({ ok: true, json: async () => ({ slide_ids: [ 5, 4, 6 ], slide_parent_ids: [ null, 5, 5 ] }) })
    : new Promise(resolve => { resolveContent = () => resolve({ ok: true, json: async () => ({ description: 'Problem' }) }) }))
  document.dispatchEvent(new window.Event('DOMContentLoaded'))

  document.dispatchEvent(new window.CustomEvent('slide-view:slides-changed'))
  await settle()
  expect(document.getElementById('slide-counter').textContent).toBe('3 / 3')
  expect(document.getElementById('slide-content').textContent).toBe('Deck')
  expect(announced).toEqual([])

  resolveContent()
  await settle()
  expect(document.getElementById('slide-content').textContent).toBe('Problem')
  expect(announced).toEqual([ { id: 6, index: 2, total: 3 } ])
  fetchMock.mockRestore()
})
