import { jest } from '@jest/globals'
import { arrangeSlide, fitSlide, installSlideLayout, MIN_SCALE } from '../slide_layout'

function slide(html) {
  document.body.innerHTML = `<div id="slide-view"><div id="slide-content"><div class="creative-content">${html}</div></div></div>`
  const contentEl = document.getElementById('slide-content')
  arrangeSlide(contentEl)
  return contentEl.firstElementChild
}

afterEach(() => { document.body.innerHTML = '' })

describe('arrangeSlide', () => {
  test('a leading heading is the title and later paragraph lines are separated', () => {
    const el = slide('<h2>Title</h2><p><strong>Label</strong><br>\ndetail<br>\n<strong>Step</strong> — more</p>')
    expect(el.querySelector('h2').classList.contains('slide-title')).toBe(true)
    const lines = [...el.querySelectorAll('.slide-line')]
    expect(lines.map(line => line.textContent.trim())).toEqual(['Label', 'detail', 'Step — more'])
    expect(lines.map(line => line.classList.contains('slide-label'))).toEqual([true, false, false])
    expect(el.classList.contains('slide-cover')).toBe(false)
    expect(el.textContent).toBe('TitleLabel\ndetail\nStep — more')
  })

  test('the first line of a leading paragraph is the title', () => {
    const el = slide('<p>Title<br>\nfirst<br>\nsecond</p>')
    expect(el.querySelector('.slide-title').textContent).toBe('Title')
    expect(el.querySelectorAll('.slide-line')).toHaveLength(2)
    expect(el.classList.contains('slide-cover')).toBe(false)
  })

  test('a title with at most one more line is a cover', () => {
    expect(slide('<p>Title<br>\nsubtitle <a href="/x">link</a></p>').classList.contains('slide-cover')).toBe(true)
    const single = slide('<p>Only a title</p>')
    expect(single.firstElementChild.classList.contains('slide-title')).toBe(true)
    expect(single.classList.contains('slide-cover')).toBe(true)
  })

  test('a one-line paragraph before other blocks is the title', () => {
    const el = slide('<p>Title</p><ul><li>one</li></ul><p>a<br><br>b</p>')
    expect(el.firstElementChild.className).toBe('slide-title')
    expect(el.classList.contains('slide-cover')).toBe(false)
    // Empty runs between two breaks get no line of their own.
    expect(el.querySelectorAll('.slide-line')).toHaveLength(2)
  })

  test('bare text becomes a title paragraph', () => {
    const el = slide('Just text')
    expect(el.innerHTML).toBe('<p class="slide-title">Just text</p>')
    expect(el.classList.contains('slide-cover')).toBe(true)
  })

  test('media, lists and tables do not become a title', () => {
    expect(slide('<p><img src="/a.png"><br>caption</p>').querySelector('.slide-title')).toBeNull()
    expect(slide('<ul><li>one</li></ul>').querySelector('.slide-title')).toBeNull()
    expect(slide('<ul><li>one</li></ul>').classList.contains('slide-cover')).toBe(false)
  })

  test('presentation slides, empty slides and other markup are left alone', () => {
    const ppt = slide('<div class="ppt-slide"><p>a<br>b</p></div>')
    expect(ppt.querySelector('.slide-line, .slide-title')).toBeNull()
    expect(slide('').innerHTML).toBe('')
    document.body.innerHTML = '<div id="slide-content">plain</div>'
    arrangeSlide(document.getElementById('slide-content'))
    expect(document.getElementById('slide-content').innerHTML).toBe('plain')
    expect(() => arrangeSlide(null)).not.toThrow()
  })
})

describe('fitSlide', () => {
  // The slide is `height(scale)` tall in a container with 100px of room.
  function sized(height, overflowing = () => false) {
    document.body.innerHTML = '<div id="slide-view" style="padding: 10px 0 20px"><div id="slide-content"></div></div>'
    const container = document.getElementById('slide-view')
    const contentEl = document.getElementById('slide-content')
    const scale = () => parseFloat(contentEl.style.getPropertyValue('--slide-scale'))
    Object.defineProperty(container, 'clientHeight', { get: () => 130 })
    Object.defineProperty(contentEl, 'offsetHeight', { get: () => height(scale()) })
    Object.defineProperty(contentEl, 'clientWidth', { get: () => 100 })
    Object.defineProperty(contentEl, 'scrollWidth', { get: () => (overflowing(scale()) ? 200 : 100) })
    return { container, contentEl, scale }
  }

  test('keeps full-size type when the slide fits', () => {
    const { container, contentEl, scale } = sized(() => 100)
    expect(fitSlide(container, contentEl)).toBe(1)
    expect(scale()).toBe(1)
  })

  test('shrinks to the largest scale that fits', () => {
    const { container, contentEl, scale } = sized(s => 125 * s)
    const applied = fitSlide(container, contentEl)
    expect(applied).toBeGreaterThan(0.78)
    expect(applied).toBeLessThanOrEqual(0.808)
    expect(scale()).toBe(applied)
  })

  test('shrinks until a wide table no longer overflows', () => {
    const { container, contentEl } = sized(() => 50, s => s > 0.75)
    const applied = fitSlide(container, contentEl)
    expect(applied).toBeLessThanOrEqual(0.75)
    expect(applied).toBeGreaterThan(0.73)
  })

  test('stops at the minimum scale when the slide cannot fit', () => {
    const { container, contentEl } = sized(() => 1000)
    expect(fitSlide(container, contentEl)).toBe(MIN_SCALE)
  })

  test('leaves presentation slides and missing elements alone', () => {
    const { container, contentEl, scale } = sized(() => 1000)
    contentEl.innerHTML = '<div class="ppt-slide"></div>'
    expect(fitSlide(container, contentEl)).toBe(1)
    expect(scale()).toBe(1)
    expect(fitSlide(null, contentEl)).toBe(1)
    expect(fitSlide(container, null)).toBe(1)
  })

  test('treats a container without padding as all room', () => {
    const { container, contentEl } = sized(() => 130)
    container.removeAttribute('style')
    expect(fitSlide(container, contentEl)).toBe(1)
  })
})

describe('installSlideLayout', () => {
  test('refits on resize and when media loads', () => {
    document.body.innerHTML = '<div id="slide-view"><div id="slide-content"><img></div></div>'
    const container = document.getElementById('slide-view')
    const contentEl = document.getElementById('slide-content')
    const observe = jest.fn()
    let resized
    window.ResizeObserver = function(callback) { resized = callback; this.observe = observe }
    try {
      const refit = installSlideLayout(container, contentEl)
      expect(observe).toHaveBeenCalledWith(container)
      refit()
      expect(contentEl.style.getPropertyValue('--slide-scale')).toBe('1')
      contentEl.style.removeProperty('--slide-scale')
      resized()
      expect(contentEl.style.getPropertyValue('--slide-scale')).toBe('1')
      contentEl.style.removeProperty('--slide-scale')
      contentEl.querySelector('img').dispatchEvent(new window.Event('load'))
      expect(contentEl.style.getPropertyValue('--slide-scale')).toBe('1')
    } finally {
      delete window.ResizeObserver
    }
  })

  test('works without ResizeObserver', () => {
    document.body.innerHTML = '<div id="slide-view"><div id="slide-content"></div></div>'
    expect(typeof installSlideLayout(document.getElementById('slide-view'), document.getElementById('slide-content'))).toBe('function')
  })
})
