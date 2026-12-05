import { isDocumentView, visitRowLink } from './creative_tree_row_document_view'

const EXCLUDED = 'a, button, input, textarea, select, [contenteditable], img, video, audio, iframe, pre, table, code.lexical-code-block, .mermaid-chart, .lexical-table-wrapper, .table-download-wrapper, #inline-edit-form, .popup-menu, .popup-box, dialog, [role="dialog"]'

const ENTER_DISTANCE = 80
const CHEVRON = '<svg width="18" height="18" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3l5 5-5 5"/></svg>'

function selectedText() {
  const selection = window.getSelection?.()
  return selection && !selection.isCollapsed
}

function available(row) {
  const editor = document.getElementById('inline-edit-form')
  return isDocumentView(row) && !row.isTitle && !row.selectMode &&
    !row.closest('[data-select-mode-active]') && !selectedText() &&
    (!editor || editor.style.display === 'none')
}

// A leftward movement that stays close enough to the horizontal axis.
function leftward(dx, dy) { return dx > 0 && dy <= 24 && dx >= dy * 3 }

// Shows, while the finger is still down, whether releasing opens the row. It
// sits outside the rows, which Lit re-renders, and never takes a touch. It is
// armed by the very distance the release checks, so the two cannot disagree.
class SwipeIndicator {
  show(row, y, dx) {
    if (!this.element) {
      this.element = document.createElement('div')
      this.element.className = 'document-swipe-indicator'
      this.element.setAttribute('aria-hidden', 'true')
      this.element.innerHTML = CHEVRON
      document.body.appendChild(this.element)
    }
    const { style, classList } = this.element
    style.top = `${y}px`
    style.right = `${Math.max(0, window.innerWidth - row.getBoundingClientRect().right)}px`
    style.setProperty('--swipe-progress', Math.min(Math.max(dx, 0) / ENTER_DISTANCE, 1).toFixed(2))
    classList.toggle('is-armed', dx >= ENTER_DISTANCE)
  }

  hide() {
    this.element?.remove()
    this.element = null
  }
}

// Delegation also covers rows loaded later. Passive listeners preserve native
// scrolling; once the initial movement is vertical, this gesture stays rejected.
class DocumentRowSwipe {
  constructor(root) {
    this.root = root
    this.indicator = new SwipeIndicator()
  }

  start(event) {
    this.cancel()
    if (event.touches.length !== 1 || !window.matchMedia('(max-width: 768px)').matches) return
    const row = event.target.closest('creative-tree-row')
    if (!row || !this.root.contains(row) || event.target.closest(EXCLUDED) || !available(row)) return
    const touch = event.touches[0]
    if (touch.clientX > window.innerWidth - 24) return
    this.gesture = { row, id: touch.identifier, x: touch.clientX, y: touch.clientY, horizontal: false }
  }

  move(event) {
    if (!this.gesture) return
    if (event.touches.length !== 1) return this.cancel()
    const touch = event.touches[0]
    if (touch.identifier !== this.gesture.id) return this.cancel()
    const dx = this.gesture.x - touch.clientX
    const dy = Math.abs(this.gesture.y - touch.clientY)
    if (Math.max(Math.abs(dx), dy) >= 12) {
      if (!leftward(dx, dy)) return this.cancel()
      this.gesture.horizontal = true
    }
    if (this.gesture.horizontal) this.indicator.show(this.gesture.row, this.gesture.y, dx)
  }

  end(event) {
    const current = this.gesture
    this.cancel()
    if (!current || event.touches.length || !available(current.row)) return
    const touch = Array.from(event.changedTouches).find(touch => touch.identifier === current.id)
    if (!touch) return
    const dx = current.x - touch.clientX
    const dy = Math.abs(current.y - touch.clientY)
    if (!current.horizontal || dx < ENTER_DISTANCE || !leftward(dx, dy)) return
    visitRowLink(current.row)
  }

  cancel() {
    this.gesture = null
    this.indicator.hide()
  }
}

export function attachDocumentRowSwipe(root) {
  const swipe = new DocumentRowSwipe(root)
  const listeners = Object.fromEntries(['start', 'move', 'end', 'cancel'].map(phase =>
    [`touch${phase}`, swipe[phase].bind(swipe)]))
  Object.entries(listeners).forEach(([type, listener]) => root.addEventListener(type, listener, { passive: true }))
  return () => {
    Object.entries(listeners).forEach(([type, listener]) => root.removeEventListener(type, listener))
    swipe.cancel()
  }
}
