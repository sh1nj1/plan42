import { jest } from '@jest/globals'

jest.unstable_mockModule('../../services/cable', () => ({createSubscription: jest.fn()}))
jest.unstable_mockModule('../../lib/utils/markdown', () => ({highlightCodeBlocks: jest.fn()}))
jest.unstable_mockModule('../../lib/utils/table_download', () => ({addTableDownloadButtons: jest.fn()}))

await import('../slide_view')

test('decorates the server-rendered first slide without fetching it', () => {
  document.body.innerHTML = '<div id="slide-view" data-slide-ids="1,2"><div id="slide-content"><a download href="/file" data-filesize="2048">slides.pptx</a><a download href="/image"><img src="/image"></a></div></div>'
  globalThis.history = window.history
  const fetchMock = jest.spyOn(globalThis, 'fetch')
  document.dispatchEvent(new window.Event('DOMContentLoaded'))
  const link = document.querySelector('#slide-content a')
  expect(link.classList.contains('attachment-link')).toBe(true)
  expect(link.textContent).toBe('slides.pptx')
  expect(link.querySelector('.attachment-link-size').dataset.filesizeLabel).toBe('2 KB')
  expect(document.querySelector('#slide-content img')).not.toBeNull()
  expect(fetchMock).not.toHaveBeenCalled()
  fetchMock.mockRestore()
})


test('shared initializer leaves attachment viewer initialization to its module', () => {
  document.body.innerHTML = '<div id="slide-view"><div id="slide-content">PPT attachment</div></div>'
  const errors = []
  const listener = event => { errors.push(event.error); event.preventDefault() }
  window.addEventListener('error', listener)
  document.dispatchEvent(new window.Event('DOMContentLoaded'))
  window.removeEventListener('error', listener)
  expect(errors).toEqual([])
  expect(document.querySelector('#slide-content').textContent).toBe('PPT attachment')
})


test('decorates all document formats on a nonzero initial slide and after navigation', async () => {
  document.head.innerHTML = '<meta name="ppt-preview-url-template" content="/previews/PPT_BLOB_ID">'
  document.body.innerHTML = '<div id="slide-view" data-slide-ids="1,2" data-initial-index="1"><div id="slide-content"></div></div>'
  globalThis.history = window.history
  const animationFrame = globalThis.requestAnimationFrame
  globalThis.requestAnimationFrame = callback => callback()
  const formats = ['pptx', 'md', 'html', 'pdf']
  const description = formats.map(format => `<a download="file.${format}" href="/rails/active_storage/blobs/redirect/blob-${format}/file.${format}">file.${format}</a>`).join('')
  const fetchMock = jest.spyOn(globalThis, 'fetch').mockResolvedValue({json: async () => ({description})})
  const settle = () => new Promise(resolve => setTimeout(resolve, 0))
  const expectPreviews = () => {
    const frames = [...document.querySelectorAll('#slide-content iframe')]
    expect(frames.map(frame => frame.title)).toEqual(formats.map(format => `file.${format}`))
    expect(frames.map(frame => frame.getAttribute('src'))).toEqual(formats.map(format => `/previews/blob-${format}`))
    expect(document.querySelectorAll('#slide-content [data-controller="document-preview"][aria-busy="true"]')).toHaveLength(4)
    expect(document.querySelector('#slide-content a[download]')).toBeNull()
  }
  try {
    document.dispatchEvent(new window.Event('DOMContentLoaded'))
    await settle()
    expect(fetchMock).toHaveBeenCalledWith('/creatives/2.json')
    expectPreviews()
    for (const [key, id] of [['ArrowLeft', 1], ['ArrowRight', 2]]) {
      fetchMock.mockClear()
      window.dispatchEvent(new window.KeyboardEvent('keydown', {key}))
      await settle()
      expect(fetchMock).toHaveBeenCalledWith(`/creatives/${id}.json`)
      expectPreviews()
    }
  } finally {
    globalThis.requestAnimationFrame = animationFrame
    fetchMock.mockRestore()
    document.head.innerHTML = ''
    document.body.innerHTML = ''
  }
})


test('announces each slide for the slide chat and reloads it on request', async () => {
  document.body.innerHTML = '<div id="slide-view" data-slide-ids="1,2"><div id="slide-content">First</div></div>'
  globalThis.history = window.history
  const animationFrame = globalThis.requestAnimationFrame
  globalThis.requestAnimationFrame = callback => callback()
  const fetchMock = jest.spyOn(globalThis, 'fetch').mockResolvedValue({json: async () => ({description: 'Second', depth: 4})})
  const settle = () => new Promise(resolve => setTimeout(resolve, 0))
  const announced = []
  const record = event => announced.push(event.detail)
  document.addEventListener('slide-view:changed', record)
  try {
    document.dispatchEvent(new window.Event('DOMContentLoaded'))
    expect(announced).toEqual([{id: 1, index: 0, total: 2}])

    window.dispatchEvent(new window.KeyboardEvent('keydown', {key: 'ArrowRight'}))
    await settle()
    expect(announced[1]).toEqual({id: 2, index: 1, total: 2})
    expect(document.querySelector('#slide-content > .creative-content').tagName).toBe('DIV')

    fetchMock.mockClear()
    document.dispatchEvent(new window.CustomEvent('slide-view:reload'))
    await settle()
    expect(fetchMock).toHaveBeenCalledWith('/creatives/2.json')
    expect(announced[2]).toEqual({id: 2, index: 1, total: 2})

    document.dispatchEvent(new window.CustomEvent('slide-view:navigate', {detail: {step: -1}}))
    await settle()
    expect(announced.at(-1)).toEqual({id: 1, index: 0, total: 2})
    expect(fetchMock).toHaveBeenLastCalledWith('/creatives/1.json')

    document.dispatchEvent(new window.CustomEvent('slide-view:goto', {detail: {index: 1}}))
    await settle()
    expect(announced.at(-1)).toEqual({id: 2, index: 1, total: 2})
    expect(fetchMock).toHaveBeenLastCalledWith('/creatives/2.json')
  } finally {
    document.removeEventListener('slide-view:changed', record)
    globalThis.requestAnimationFrame = animationFrame
    fetchMock.mockRestore()
    document.body.innerHTML = ''
  }
})


test('ignores a slide that arrives after the viewer paged past it', async () => {
  document.body.innerHTML = '<div id="slide-view" data-slide-ids="7,8,9"><div id="slide-content">Seven</div></div>'
  globalThis.history = window.history
  const animationFrame = globalThis.requestAnimationFrame
  globalThis.requestAnimationFrame = callback => callback()
  const pending = {}
  const fetchMock = jest.spyOn(globalThis, 'fetch').mockImplementation(url => new Promise(resolve => {
    pending[url] = description => resolve({json: async () => ({description})})
  }))
  const settle = () => new Promise(resolve => setTimeout(resolve, 0))
  const announced = []
  const record = event => { if (event.detail.id >= 7) announced.push(event.detail.id) }
  document.addEventListener('slide-view:changed', record)
  try {
    document.dispatchEvent(new window.Event('DOMContentLoaded'))
    window.dispatchEvent(new window.KeyboardEvent('keydown', {key: 'ArrowRight'}))
    window.dispatchEvent(new window.KeyboardEvent('keydown', {key: 'ArrowRight'}))

    pending['/creatives/9.json']('Nine')
    await settle()
    pending['/creatives/8.json']('Eight')
    await settle()

    expect(document.querySelector('#slide-content').textContent).toBe('Nine')
    expect(announced).toEqual([7, 9])
  } finally {
    document.removeEventListener('slide-view:changed', record)
    globalThis.requestAnimationFrame = animationFrame
    fetchMock.mockRestore()
    document.body.innerHTML = ''
  }
})


test('leaves the slide alone when a focused control already handled the arrow key', async () => {
  document.body.innerHTML = '<div id="slide-view" data-slide-ids="1,2"><div id="slide-content">First</div></div>'
  globalThis.history = window.history
  const fetchMock = jest.spyOn(globalThis, 'fetch').mockResolvedValue({json: async () => ({description: 'Second'})})
  const handled = event => event.preventDefault()
  window.addEventListener('keydown', handled, {capture: true})
  try {
    document.dispatchEvent(new window.Event('DOMContentLoaded'))
    window.dispatchEvent(new window.KeyboardEvent('keydown', {key: 'ArrowRight', cancelable: true}))
    await new Promise(resolve => setTimeout(resolve, 0))
    expect(fetchMock).not.toHaveBeenCalled()
  } finally {
    window.removeEventListener('keydown', handled, {capture: true})
    fetchMock.mockRestore()
    document.body.innerHTML = ''
  }
})
