// Lays a creative out as a slide: a title, body lines with room between them,
// and type sized so the whole slide fits the screen.
//
// A description is Markdown, so a slide's title is either a leading heading or
// the first line of its first paragraph, and "lines" are <br> runs inside one
// <p>. arrangeSlide marks those with classes (text nodes stay in order, so
// quote offsets from lib/quote_text_ranges still match); slide_view.css styles them.

// The smallest type a crowded slide shrinks to before it scrolls instead.
export const MIN_SCALE = 0.5
var FIT_STEPS = 6
var HEADING = /^H[1-6]$/

// A line that is nothing but bold text heads the lines after it.
function isLabel(line) {
  var only = line.children.length === 1 ? line.firstElementChild : null
  return !!only && only.tagName === 'STRONG' && only.textContent.trim() === line.textContent.trim()
}

// Wraps each <br>-separated run of `block` in a block-level span; the first
// run takes `firstClass` when given. Blocks without a <br> are left alone.
function wrapLines(block, firstClass) {
  var runs = [[]]
  Array.from(block.childNodes).forEach(function(node) {
    if (node.nodeName === 'BR') runs.push([])
    else runs[runs.length - 1].push(node)
  })
  if (runs.length < 2) return false
  runs.forEach(function(nodes, i) {
    if (!nodes.some(function(node) { return node.nodeType === 1 || node.textContent.trim() })) return
    var line = document.createElement('span')
    line.className = i === 0 && firstClass ? firstClass : 'slide-line'
    nodes[0].before(line)
    nodes.forEach(function(node) { line.appendChild(node) })
    if (line.className === 'slide-line' && isLabel(line)) line.classList.add('slide-label')
  })
  return true
}

// Marks the slide's title: a leading heading, or the first line of a leading paragraph.
function markTitle(first) {
  if (HEADING.test(first.tagName)) {
    first.classList.add('slide-title')
  } else if (first.tagName === 'P' && !first.querySelector('img, video, iframe, a[download]')) {
    if (!wrapLines(first, 'slide-title')) first.classList.add('slide-title')
  } else {
    return false
  }
  return true
}

export function arrangeSlide(contentEl) {
  var el = contentEl?.querySelector(':scope > .creative-content')
  if (!el || el.querySelector('.ppt-slide')) return
  // Bare text (a one-line creative) becomes a paragraph so it can be the title.
  if (!el.firstElementChild && el.textContent.trim()) {
    var p = document.createElement('p')
    while (el.firstChild) p.appendChild(el.firstChild)
    el.appendChild(p)
  }
  var first = el.firstElementChild
  if (!first) return
  var titled = markTitle(first)
  Array.from(el.children).forEach(function(child) {
    if (child.tagName === 'P' && !(titled && child === first)) wrapLines(child)
  })
  // A slide that is only a title, maybe with one subtitle line, reads as a cover.
  var cover = titled && el.children.length === 1 && el.querySelectorAll('.slide-line').length <= 1
  el.classList.toggle('slide-cover', cover)
}

function fits(container, contentEl) {
  var style = window.getComputedStyle(container)
  var room = container.clientHeight - (parseFloat(style.paddingTop) || 0) - (parseFloat(style.paddingBottom) || 0)
  return contentEl.offsetHeight <= room + 1 && contentEl.scrollWidth <= contentEl.clientWidth + 1
}

// Picks the largest type scale (1 down to MIN_SCALE) at which the slide fits
// its container without scrolling. Returns the scale applied.
export function fitSlide(container, contentEl) {
  if (!container || !contentEl) return 1
  var apply = function(scale) { contentEl.style.setProperty('--slide-scale', String(scale)); return scale }
  apply(1)
  if (contentEl.querySelector('.ppt-slide') || fits(container, contentEl)) return 1
  apply(MIN_SCALE)
  if (!fits(container, contentEl)) return MIN_SCALE
  var low = MIN_SCALE
  var high = 1
  for (var i = 0; i < FIT_STEPS; i++) {
    var mid = (low + high) / 2
    apply(mid)
    if (fits(container, contentEl)) low = mid
    else high = mid
  }
  return apply(Math.round(low * 1000) / 1000)
}

// Refits the slide whenever its room changes: the window or the chat beside it
// resizes, or media inside it finishes loading.
export function installSlideLayout(container, contentEl) {
  var refit = function() { fitSlide(container, contentEl) }
  if (typeof window.ResizeObserver === 'function') new window.ResizeObserver(refit).observe(container)
  contentEl.addEventListener('load', refit, true)
  return refit
}
