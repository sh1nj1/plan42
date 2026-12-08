/**
 * @jest-environment jsdom
 */
import { jest } from '@jest/globals'
import { HIGHLIGHT_NAME, SlideReveal, revealIndex, slideQuoteRanges } from '../slide_reveal'

class FakeHighlight {
  constructor(...ranges) {
    this.ranges = ranges
  }
}

let highlights
let reveal
const painted = () => highlights.get(HIGHLIGHT_NAME)?.ranges.map(range => range.toString())

function renderSlide(html = '<div class="creative-content"><h2>Tiny title</h2><p>second point</p></div>') {
  document.body.innerHTML = `<div id="slide-view" data-slide-ids="3,4,5"><div id="slide-content">${html}</div></div>`
}

beforeEach(() => {
  renderSlide()
  highlights = new Map()
  window.CSS = { highlights }
  window.Highlight = FakeHighlight
  Element.prototype.scrollIntoView = jest.fn()
  jest.spyOn(window, 'requestAnimationFrame').mockImplementation((cb) => { cb(0); return 1 })
  reveal = new SlideReveal(document, window)
})

afterEach(() => {
  jest.restoreAllMocks()
  delete window.Highlight
  delete Element.prototype.scrollIntoView
  document.body.innerHTML = ''
})

describe('revealIndex', () => {
  test('the first quoted creative that is a slide', () => {
    expect(revealIndex([ 3, 4, 5 ], [ '9', '5', '4' ])).toBe(2)
    expect(revealIndex([ '3' ], [ '9' ])).toBe(-1)
    expect(revealIndex([ '3' ], undefined)).toBe(-1)
  })
})

describe('slideQuoteRanges', () => {
  const content = () => document.getElementById('slide-content')

  test('uses a stored range while the slide still has its text there', () => {
    const ranges = slideQuoteRanges(content(), '4', [ { text: 'Tiny', ranges: [ { id: 4, start: 0, end: 4, text: 'Tiny' } ] } ])
    expect(ranges.map(String)).toEqual([ 'Tiny' ])
  })

  test('looks the text up again when the range is stale or for another slide', () => {
    expect(slideQuoteRanges(content(), '4', [ { text: 'title', ranges: [ { id: 4, start: 0, end: 4 } ] } ]).map(String))
      .toEqual([ 'title' ])
    expect(slideQuoteRanges(content(), '4', [ { text: 'point', ranges: [ { id: 9, start: 0, end: 4 } ] } ]).map(String))
      .toEqual([ 'point' ])
  })

  test('finds a clipped slide quote by the part it kept', () => {
    expect(slideQuoteRanges(content(), '4', [ { text: 'Tiny title sec…' } ]).map(String))
      .toEqual([ 'Tiny title', 'sec' ])
    // A slide that itself has the mark keeps it in the match.
    renderSlide('<p>Wait…</p><p>Wait for it</p>')
    expect(slideQuoteRanges(content(), '4', [ { text: 'Wait…' } ]).map(String)).toEqual([ 'Wait…' ])
    expect(slideQuoteRanges(content(), '4', [ { text: 'Nope…' } ])).toEqual([])
  })

  test('a whole-slide quote spans its blocks; unknown text and no slide find nothing', () => {
    expect(slideQuoteRanges(content(), '4', [ { text: 'Tiny title second point' } ]).map(String))
      .toEqual([ 'Tiny title', 'second point' ])
    expect(slideQuoteRanges(content(), '4', [ { ranges: [] } ])).toEqual([])
    expect(slideQuoteRanges(content(), '4', undefined)).toEqual([])
    expect(slideQuoteRanges(null, '4', [ { text: 'Tiny' } ])).toEqual([])
  })
})

describe('SlideReveal', () => {
  const quotes = [ { text: 'Tiny', ranges: [ { id: 4, start: 0, end: 4, text: 'Tiny' } ] } ]

  test('highlights the quote on the slide on screen', () => {
    reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 4 })
    expect(painted()).toEqual([ 'Tiny' ])
    expect(document.querySelector('h2').scrollIntoView).toHaveBeenCalledWith({ behavior: 'smooth', block: 'center' })
  })

  test('goes to another slide and highlights it once shown', () => {
    const goto = jest.fn()
    document.addEventListener('slide-view:goto', goto)
    reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 5 })

    expect(goto.mock.calls[0][0].detail).toEqual({ index: 1 })
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)

    reveal.showing({ id: 4 })
    expect(painted()).toEqual([ 'Tiny' ])
    reveal.showing({ id: 5 })
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
    reveal.showing({ id: 4 })
    expect(painted()).toEqual([ 'Tiny' ])
    document.removeEventListener('slide-view:goto', goto)
  })

  test('clearing drops the highlight for good', () => {
    reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 4 })
    reveal.clear()
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
    reveal.showing({ id: 4 })
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
  })

  test('opens a creative outside the deck in a new tab', () => {
    const open = jest.spyOn(window, 'open').mockImplementation(() => null)
    reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 4 })
    reveal.reveal({ creativeIds: [ '9' ], quotes, url: '/creatives/9' }, { id: 4 })
    reveal.reveal({ creativeIds: [ '9' ], quotes }, { id: 4 })

    expect(open).toHaveBeenCalledTimes(1)
    expect(open).toHaveBeenCalledWith('/creatives/9', '_blank', 'noopener')
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)
  })

  test('still pages without highlight support, or with no match', () => {
    delete window.Highlight
    reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 4 })
    expect(highlights.has(HIGHLIGHT_NAME)).toBe(false)

    window.CSS = {}
    renderSlide('')
    reveal = new SlideReveal(document, window)
    expect(() => reveal.reveal({ creativeIds: [ '4' ], quotes }, { id: 4 })).not.toThrow()
    expect(() => reveal.clear()).not.toThrow()
  })

  test('reads no slides from a page without the slide view', () => {
    document.body.innerHTML = ''
    expect(new SlideReveal(document, window).slideIds).toEqual([])
  })
})
