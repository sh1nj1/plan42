/**
 * @jest-environment jsdom
 */
import {
  bodyText,
  compactText,
  domRangesAt,
  findTextIn,
  rangeOffsetsIn,
  textNodesIn,
} from '../quote_text_ranges'

function body(html) {
  const element = document.createElement('div')
  element.innerHTML = html
  document.body.appendChild(element)
  return element
}

afterEach(() => {
  document.body.innerHTML = ''
})

describe('textNodesIn / bodyText', () => {
  test('skips text inside non-text UI', () => {
    const element = body('Alpha <button>Copy</button><b>Beta</b><span class="creative-progress-area">50%</span>')
    expect(textNodesIn(element).map(node => node.data)).toEqual(['Alpha ', 'Beta'])
    expect(bodyText(element)).toBe('Alpha Beta')
  })

  test('a missing body has no text', () => {
    expect(textNodesIn(null)).toEqual([])
  })

  test('keeps text when the non-text ancestor is outside the body', () => {
    const button = document.createElement('button')
    button.innerHTML = '<span>Inside</span>'
    document.body.appendChild(button)
    expect(bodyText(button.querySelector('span'))).toBe('Inside')
  })
})

test('compactText drops all whitespace', () => {
  expect(compactText(' a \n b\tc ')).toBe('abc')
  expect(compactText(null)).toBe('')
})

describe('rangeOffsetsIn', () => {
  test('offsets across elements, trimmed of surrounding whitespace', () => {
    const element = body('<p>One <b>two</b> three</p>')
    const range = document.createRange()
    range.setStart(element.querySelector('p').firstChild, 3)
    range.setEnd(element.querySelector('p').lastChild, 3)
    expect(rangeOffsetsIn(element, range)).toEqual({ start: 4, end: 10, text: 'two th' })
  })

  test('element boundaries cover whole text nodes', () => {
    const element = body('<p>One</p><p>Two</p>')
    const range = document.createRange()
    range.selectNodeContents(element)
    expect(rangeOffsetsIn(element, range)).toEqual({ start: 0, end: 6, text: 'OneTwo' })
  })

  test('null when the range touches only whitespace or nothing', () => {
    const element = body('<p>Text</p><p>   </p>')
    const blank = element.lastChild.firstChild
    const range = document.createRange()
    range.setStart(blank, 0)
    range.setEnd(blank, 3)
    expect(rangeOffsetsIn(element, range)).toBeNull()

    const other = body('Elsewhere')
    range.selectNodeContents(other)
    expect(rangeOffsetsIn(element, range)).toBeNull()
  })

  test('a boundary at the end of a node adds no text', () => {
    const element = body('<b>ab</b><i>cd</i>')
    const range = document.createRange()
    range.setStart(element.querySelector('b').firstChild, 2)
    range.setEnd(element.querySelector('i').firstChild, 1)
    expect(rangeOffsetsIn(element, range)).toEqual({ start: 2, end: 3, text: 'c' })
  })
})

describe('domRangesAt', () => {
  test('one range per text node, skipping UI between them', () => {
    const element = body('Hello <button>x</button><b>world</b>')
    const ranges = domRangesAt(element, 3, 9)
    expect(ranges.map(range => range.toString())).toEqual(['lo ', 'wor'])
  })

  test('out of bounds or empty spans give nothing', () => {
    const element = body('Short')
    expect(domRangesAt(element, 0, 99)).toEqual([])
    expect(domRangesAt(element, 3, 3)).toEqual([])
    expect(domRangesAt(element, -1, 2)).toEqual([])
  })
})

describe('findTextIn', () => {
  test('finds text in one body ignoring whitespace', () => {
    const element = body('<p>The   quick\nbrown fox</p>')
    const [segment] = findTextIn([element], 'quick brown')
    expect(segment.body).toBe(element)
    expect(bodyText(element).slice(segment.start, segment.end)).toBe('quick\nbrown')
  })

  test('splits a match that spans bodies', () => {
    const first = body('Alpha beta')
    const second = body('gamma delta')
    const segments = findTextIn([first, second], 'beta\ngamma')
    expect(segments).toEqual([
      { body: first, start: 6, end: 10 },
      { body: second, start: 0, end: 5 },
    ])
  })

  test('returns nothing for blank or missing text', () => {
    const element = body('Alpha')
    expect(findTextIn([element], '   ')).toEqual([])
    expect(findTextIn([element], 'Omega')).toEqual([])
  })
})
