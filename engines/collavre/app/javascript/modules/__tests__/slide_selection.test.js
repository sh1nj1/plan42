/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { installSlideSelection, slideSelection } from '../slide_selection'

function renderSlide() {
  document.body.innerHTML = `
    <div id="slide-content"><h2 class="creative-content">Tiny title</h2><p>second <button>btn</button></p></div>
    <p id="outside">elsewhere</p>
  `
  return document.getElementById('slide-content')
}

function select(node, start, end, endNode = node) {
  const range = document.createRange()
  range.setStart(node, start)
  range.setEnd(endNode, end)
  const selection = window.getSelection()
  selection.removeAllRanges()
  selection.addRange(range)
  return selection
}

const titleText = () => document.querySelector('h2').firstChild

// The popup only shows on a fine pointer that hovers, as in document mode.
function testWindow({ fine = true } = {}) {
  return Object.assign(Object.create(window), {
    AbortController: window.AbortController,
    getSelection: () => window.getSelection(),
    matchMedia: () => ({ matches: fine }),
    requestAnimationFrame: callback => callback(),
  })
}

const popupEl = () => document.querySelector('.quote-selection-popup')
const items = () => [ ...document.querySelectorAll('.quote-selection-popup .common-popup-item') ]

// jsdom lays nothing out, so ranges have no geometry of their own.
const RECT = { left: 10, right: 60, top: 20, bottom: 30, width: 50, height: 10 }
beforeAll(() => {
  window.Range.prototype.getBoundingClientRect = () => RECT
})
afterAll(() => {
  delete window.Range.prototype.getBoundingClientRect
})

let selection
afterEach(() => {
  selection?.destroy()
  selection = null
  window.getSelection().removeAllRanges()
  document.body.innerHTML = ''
})

describe('slideSelection', () => {
  test('reads the selected slide text with its offsets', () => {
    const content = renderSlide()
    const picked = slideSelection(select(titleText(), 5, 10), content)
    expect(picked.text).toBe('title')
    expect(picked.ranges).toEqual([ { start: 5, end: 10, text: 'title' } ])
    expect(picked.rect).toBe(RECT)
  })

  test('is nothing for an empty, outside or UI selection', () => {
    const content = renderSlide()
    expect(slideSelection(null, content)).toBeNull()
    expect(slideSelection(select(titleText(), 0, 10), null)).toBeNull()
    expect(slideSelection(select(titleText(), 2, 2), content)).toBeNull()
    expect(slideSelection(select(titleText(), 4, 5), content)).toBeNull()
    expect(slideSelection(select(document.getElementById('outside').firstChild, 0, 4), content)).toBeNull()
    expect(slideSelection(select(document.querySelector('button').firstChild, 0, 3), content)).toBeNull()
    const button = document.querySelector('button')
    expect(slideSelection(select(button, 0, 1), content)).toBeNull()
  })

  test('keeps the text when the offsets cannot be read', () => {
    const content = renderSlide()
    const sel = select(titleText(), 0, 4)
    const fake = { isCollapsed: false, rangeCount: 1, toString: () => 'Tiny', getRangeAt: () => ({
      commonAncestorContainer: content, getBoundingClientRect: () => ({}),
      intersectsNode: () => false,
    }) }
    expect(sel).toBeTruthy()
    expect(slideSelection(fake, content)).toEqual({ text: 'Tiny', ranges: [], rect: {} })
  })
})

describe('installSlideSelection', () => {
  const dataset = { reviewButtonText: '검토', askButtonText: '질문' }

  test('does nothing without a slide', () => {
    document.body.innerHTML = ''
    expect(installSlideSelection(document, testWindow(), dataset, jest.fn())).toBeNull()
  })

  test('offers Review / Ask under a selection and hands over the pick', () => {
    const content = renderSlide()
    const onPick = jest.fn()
    selection = installSlideSelection(document, testWindow(), dataset, onPick)

    select(titleText(), 5, 10)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    expect(popupEl().style.display).not.toBe('none')
    expect(items().map(item => item.textContent)).toEqual([ '검토', '질문' ])

    items()[1].click()
    expect(onPick).toHaveBeenCalledWith({ kind: 'question', text: 'title', ranges: [ { start: 5, end: 10, text: 'title' } ] })
    expect(popupEl().style.display).toBe('none')
    expect(window.getSelection().isCollapsed).toBe(true)
  })

  test('hides when the selection is gone or the slide changes', () => {
    const content = renderSlide()
    const onPick = jest.fn()
    selection = installSlideSelection(document, testWindow(), dataset, onPick)

    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 1, index: 0 } }))
    select(titleText(), 0, 4)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    // The same slide at a new position (a refetched slide list) keeps the selection.
    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 1, index: 1, moved: true } }))
    expect(popupEl().style.display).not.toBe('none')
    // The same slide reloaded (an agent edited it) replaces the selected text.
    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 1, index: 1 } }))
    expect(popupEl().style.display).toBe('none')
    select(titleText(), 0, 4)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    expect(popupEl().style.display).not.toBe('none')
    // Another slide moved into place is still another slide.
    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 3, index: 1, moved: true } }))
    expect(popupEl().style.display).toBe('none')
    select(titleText(), 0, 4)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    document.dispatchEvent(new window.CustomEvent('slide-view:changed', { detail: { id: 2 } }))
    expect(popupEl().style.display).toBe('none')

    window.getSelection().removeAllRanges()
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    expect(popupEl().style.display).toBe('none')

    // A pick after the popup was dismissed hands over nothing.
    selection.pick('review')
    expect(onPick).not.toHaveBeenCalled()
  })

  test('leaves touch devices to native selection', () => {
    const content = renderSlide()
    selection = installSlideSelection(document, testWindow({ fine: false }), dataset, jest.fn())

    select(titleText(), 0, 4)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    expect(popupEl()).toBeNull()
  })

  test('removes its popup when destroyed', () => {
    const content = renderSlide()
    selection = installSlideSelection(document, testWindow(), dataset, jest.fn())
    selection.destroy()
    select(titleText(), 0, 4)
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    expect(popupEl()).toBeNull()

    selection = installSlideSelection(document, testWindow(), dataset, jest.fn())
    content.dispatchEvent(new window.MouseEvent('mouseup', { bubbles: true }))
    selection.destroy()
    expect(popupEl()).toBeNull()
  })
})
