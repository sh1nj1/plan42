import { escapeHtmlText } from './html_escape'
import { isDialogOpen } from './utils/dialog_state'
import visualViewportRect from './viewport_region'

// `renderItem` returns a *markup* string that setItems() assigns to innerHTML,
// so every caller owns escaping whatever it interpolates. The built-in default
// below only ever emits a plain label, so it escapes; overrides that splice in
// user-controlled text (display names, MCP command labels) must do the same.

// Controls inside a row that act on their own (an open link, a remove button):
// pressing one must not select the row.
const ROW_CONTROL_SELECTOR = 'a[href], [data-popup-row-control]'

// Gap between the anchor (caret, button) and the popup edge.
const ANCHOR_GAP = 4
// Breathing room kept between the popup and the edge of its region.
const BOUNDS_PADDING = 8
// Floor for the space-derived max-height. Header + search input already eat
// ~90px, so anything under this leaves no list at all; overflowing the region
// slightly beats rendering a sliver.
const MIN_POPUP_HEIGHT = 160

// Anchor provider for a popup hung off a live element. Pass this to showAt
// instead of the element's rect so placement can re-measure it later; returns
// null once the element leaves the document, where its rect would read as all
// zeros and drag the popup into the top-left corner.
export function elementAnchor(element) {
  return () => (element?.isConnected ? element.getBoundingClientRect() : null)
}

export default class CommonPopup {
  constructor(element, { listElement, onSelect, renderItem, onClose, closeOnOutsideClick = true } = {}) {
    this.element = element
    this.listElement = listElement || element?.querySelector('[data-popup-list]') || element?.querySelector('ul')
    this.onSelect = onSelect || (() => { })
    this.renderItem = renderItem || ((item) => escapeHtmlText(String(item?.label || '')))
    this.onClose = onClose
    this.closeOnOutsideClick = closeOnOutsideClick
    this.items = []
    this.activeIndex = -1
    // Pending showAt placement frame, so hide() can cancel it.
    this._openFrame = null
    // Set by showAt when the caller can re-measure its anchor — see anchorRect.
    this._anchorProvider = null
    this._anchorRect = null
    // True once the placement frame has actually revealed the popup. isOpen() is
    // already true during the frame between display:block and that reveal, so it
    // cannot tell "on screen" apart from "measured but still blank" — and only
    // the first of those may skip the blanking step. See showAt.
    this._revealed = false

    this.handleOutsideClick = this.handleOutsideClick.bind(this)
    this.handleViewportResize = this.handleViewportResize.bind(this)
  }

  // `anchor` is either a rect or a function returning one. Prefer the function
  // (see elementAnchor / caretAnchor): a rect is a snapshot, and the anchor can
  // move while the popup is open — the on-screen keyboard shrinks the viewport
  // and comments--presence lifts the composer clear of it on that same resize,
  // so by the time we re-place, the opening rect points under the keyboard.
  // Rects stay supported for anchors with nothing to re-measure, such as one
  // derived from a text selection that has since been cleared.
  showAt(anchor, boundsElement = null) {
    if (!this.element) return

    // Typeahead popups call showAt on every keystroke to re-anchor a menu that
    // is already up (see modules/command_menu.js). Blanking it to
    // visibility:hidden and waiting a frame would then blink the menu off and
    // back on once per character, so a popup already on screen is only re-placed.
    const wasRevealed = this._revealed && this.element.isConnected

    // When set, the popup is caged inside this element's rect (e.g. the chat
    // box) instead of the viewport — see updatePosition.
    this._boundsElement = boundsElement
    this._anchorProvider = typeof anchor === 'function' ? anchor : null
    // Last known anchor geometry, so reposition() can re-place after the
    // popup's content has changed size, and so a provider that stops resolving
    // has something to fall back on.
    this._anchorRect = this._anchorProvider ? null : anchor
    // Keep the flip decision for the rest of this open: re-anchoring a menu
    // that is already above the caret must not drop it back under the caret
    // for a frame before it flips up again.
    if (!wasRevealed) this._placedAbove = false

    // Re-opening while already open (e.g. clicking the same typo mark twice):
    // a listener from the previous open is still live, so the opening mousedown
    // would bubble to it and hide() the popup right after we set display:block,
    // leaving it stuck (the rAF below only re-flips visibility, not display).
    // Drop stale listeners first so the opening event can't self-close it.
    document.removeEventListener('mousedown', this.handleOutsideClick)
    document.removeEventListener('touchstart', this.handleOutsideClick)

    this.element.style.display = 'block'
    if (wasRevealed) {
      // Already painted, so place it now rather than a frame late — otherwise
      // the menu sits at the previous caret's position for one frame.
      this.updatePosition(this.anchorRect())
    } else {
      this.element.style.visibility = 'hidden'
    }

    cancelAnimationFrame(this._openFrame)
    this._openFrame = requestAnimationFrame(() => {
      this._openFrame = null
      // The popup can be gone before this frame runs: hide() on a rapid
      // open/close, or a Turbo navigation that tears the element out of the
      // document without closing the popup. Registering here regardless would
      // leave document/visualViewport holding this popup and its detached
      // element forever, and hide()'s removals already ran against listeners
      // that did not exist yet.
      if (!this.isOpen() || !this.element.isConnected) return

      this.updatePosition(this.anchorRect())
      this.element.style.visibility = 'visible'
      this._revealed = true
      // Register the outside-click listeners only after the opening event has
      // finished propagating. When a popup is opened from a mousedown handler
      // (e.g. clicking a typo highlight), registering synchronously here would
      // let that same mousedown keep bubbling to document, hit handleOutsideClick
      // (target is outside the popup), and immediately hide() it — the popup
      // would open and instantly vanish. Deferring one frame avoids that race.
      if (this.closeOnOutsideClick) {
        document.addEventListener('mousedown', this.handleOutsideClick)
        document.addEventListener('touchstart', this.handleOutsideClick)
      }
      // The on-screen keyboard shrinks the visual viewport without firing a
      // window resize, and it opens *after* showAt (the consumer focuses its
      // input a frame later), so the placement made here is already stale.
      window.visualViewport?.addEventListener('resize', this.handleViewportResize)
    })
  }

  // Re-run placement against the anchor showAt was given. Call this whenever the
  // popup's content changes size: showAt measures one frame after opening, so a
  // popup whose body arrives asynchronously (a fetched tree, search results) was
  // sized while it still read "Loading…" and would otherwise keep the placement
  // that placeholder height implied.
  reposition() {
    if (!this.isOpen()) return
    this.updatePosition(this.anchorRect())
  }

  // The anchor's geometry now, not as it was when showAt ran.
  anchorRect() {
    if (!this._anchorProvider) return this._anchorRect

    let rect = null
    try {
      rect = this._anchorProvider()
    } catch {
      rect = null
    }
    // The anchor can go away mid-open (Turbo swap, a textarea replaced by a
    // stream update). Keep the last place we saw it rather than collapsing to
    // the origin.
    if (rect) this._anchorRect = rect
    return this._anchorRect
  }

  handleViewportResize() {
    this.reposition()
  }

  // The region the popup must stay inside: an explicit bounds element (the chat
  // box) when caged, otherwise the visual viewport. window.innerHeight is the
  // wrong number on mobile — it still counts the strip the keyboard covers, so
  // the viewport case goes through the shared helper that popup_menu_controller
  // also uses, keeping one definition of "the part of the screen you can see".
  regionRect() {
    const bounds = this._boundsElement?.getBoundingClientRect?.()
    if (bounds) return bounds

    return visualViewportRect()
  }

  updatePosition(anchorRect) {
    if (!this.element) return

    const offsetParent = this.element.offsetParent
    const parentRect = offsetParent?.getBoundingClientRect?.() || { left: 0, top: 0 }
    const parentScrollX = offsetParent?.scrollLeft || 0
    const parentScrollY = offsetParent?.scrollTop || 0
    const rect = anchorRect || this.element.getBoundingClientRect()
    const anchorTop = rect?.top || 0
    const anchorBottom = rect?.bottom || 0

    // Measure unconstrained. A max-height left behind by an earlier placement
    // would make offsetHeight report that cap instead of the content height, so
    // every later call would agree the popup "fits" wherever it was first put.
    this.element.style.maxHeight = ''
    const { offsetWidth: width, offsetHeight: height } = this.element

    const region = this.regionRect()
    const spaceBelow = region.bottom - BOUNDS_PADDING - (anchorBottom + ANCHOR_GAP)
    const spaceAbove = (anchorTop - ANCHOR_GAP) - (region.top + BOUNDS_PADDING)

    // Flip above the anchor when the popup genuinely does not fit below it and
    // there is more room up there — a chat composer pinned to the bottom of the
    // screen leaves almost nothing under the caret. Once flipped, stay flipped
    // for the rest of this open: content that shrinks again (collapsing tree
    // nodes) must not make the popup hop back across the anchor.
    const placeAbove = this._placedAbove || (height > spaceBelow && spaceAbove > spaceBelow)
    this._placedAbove = placeAbove

    // Cap to the space actually available so the list scrolls inside the popup
    // instead of running off-screen, both now and if the content grows later.
    const available = Math.max(placeAbove ? spaceAbove : spaceBelow, MIN_POPUP_HEIGHT)
    this.element.style.maxHeight = `${available}px`
    if (this._boundsElement) {
      this.element.style.maxWidth = `${region.width - BOUNDS_PADDING * 2}px`
    }
    const renderedHeight = Math.min(height, available)

    let viewportLeft = rect?.left || 0
    let viewportTop = placeAbove
      ? anchorTop - ANCHOR_GAP - renderedHeight
      : anchorBottom + ANCHOR_GAP

    const minLeft = region.left + BOUNDS_PADDING
    const maxLeft = region.right - width - BOUNDS_PADDING
    const minTop = region.top + BOUNDS_PADDING
    const maxTop = region.bottom - renderedHeight - BOUNDS_PADDING

    viewportLeft = Math.max(minLeft, Math.min(viewportLeft, maxLeft))
    viewportTop = Math.max(minTop, Math.min(viewportTop, maxTop))

    const left = viewportLeft - parentRect.left + parentScrollX
    const top = viewportTop - parentRect.top + parentScrollY

    this.element.style.left = `${left}px`
    this.element.style.top = `${top}px`
  }

  setItems(items = []) {
    this.items = items
    if (!this.listElement) return

    this.listElement.replaceChildren()
    items.forEach((item, index) => {
      const li = document.createElement('li')
      li.className = 'common-popup-item'
      li.dataset.index = String(index)
      li.innerHTML = this.renderItem(item, index)
      li.addEventListener('mouseenter', () => this.setActiveIndex(index))
      li.addEventListener('mousedown', (event) => {
        if (!event.target.closest(ROW_CONTROL_SELECTOR)) event.preventDefault()
      })
      li.addEventListener('click', (event) => {
        if (!event.target.closest(ROW_CONTROL_SELECTOR)) this.handleItemSelect(index)
      })

      // Handle touch events for mobile stability (prevent keyboard dismissal/double-tap issues)
      let touchStartY = null
      li.addEventListener('touchstart', (e) => {
        touchStartY = e.target.closest(ROW_CONTROL_SELECTOR) ? null : e.touches[0].clientY
      }, { passive: false })

      li.addEventListener('touchend', (e) => {
        if (touchStartY === null) return
        const diffY = Math.abs(e.changedTouches[0].clientY - touchStartY)
        if (diffY < 10) { // Threshold for tap vs scroll
          e.preventDefault()
          this.handleItemSelect(index)
        }
        touchStartY = null
      })

      this.listElement.appendChild(li)
    })

    this.activeIndex = items.length > 0 ? 0 : -1
    this.updateActiveItem()
  }

  handleItemSelect(index) {
    if (index < 0 || index >= this.items.length) return
    this.activeIndex = index
    this.updateActiveItem()
    const item = this.items[index]
    if (item) {
      this.onSelect(item)
    }
  }

  setActiveIndex(index) {
    if (this.items.length === 0) {
      this.activeIndex = -1
      this.updateActiveItem()
      return
    }

    if (index < 0) {
      this.activeIndex = this.items.length - 1
    } else {
      this.activeIndex = index % this.items.length
    }
    this.updateActiveItem()
  }

  updateActiveItem() {
    if (!this.listElement) return
    const items = Array.from(this.listElement.children)
    items.forEach((item, index) => {
      item.classList.toggle('active', index === this.activeIndex)
    })

    const activeItem = items[this.activeIndex]
    this.onActiveChange?.(activeItem, this.activeIndex)
    if (activeItem && activeItem.scrollIntoView) {
      activeItem.scrollIntoView({ block: 'nearest' })
    }
  }

  handleKey(event) {
    if (!this.isOpen() || this.items.length === 0) return false

    const key = event.key
    const isCtrl = event.ctrlKey || event.metaKey
    const lowered = key?.toLowerCase?.() || key

    if (key === 'Tab' || key === 'Enter') {
      event.preventDefault()
      this.handleItemSelect(this.activeIndex)
      return true
    }

    if (key === 'ArrowDown' || (isCtrl && lowered === 'n')) {
      event.preventDefault()
      this.setActiveIndex(this.activeIndex + 1)
      return true
    }

    if (key === 'ArrowUp' || (isCtrl && lowered === 'p')) {
      event.preventDefault()
      this.setActiveIndex(this.activeIndex - 1)
      return true
    }

    if (key === 'Escape') {
      this.hide('escape')
      return true
    }

    return false
  }

  hide(reason = 'manual') {
    if (!this.element || !this.isOpen()) return
    // Drop a placement frame that has not run yet, so it cannot re-show and
    // re-register listeners after this close.
    cancelAnimationFrame(this._openFrame)
    this._openFrame = null
    this.element.style.display = 'none'
    this.element.style.visibility = ''
    this._revealed = false
    this.items = []
    this.activeIndex = -1
    this.updateActiveItem()

    document.removeEventListener('mousedown', this.handleOutsideClick)
    document.removeEventListener('touchstart', this.handleOutsideClick)
    window.visualViewport?.removeEventListener('resize', this.handleViewportResize)
    this._anchorRect = null
    this._anchorProvider = null

    if (typeof this.onClose === 'function') {
      this.onClose(reason)
    }
  }

  handleOutsideClick(event) {
    if (!this.element) return
    // A confirm raised from inside the popup (e.g. removing a system context
    // from the context list) is appended to <body>, outside this element.
    // Answering it is not a click away from the popup.
    if (isDialogOpen()) return
    if (!this.element.contains(event.target)) {
      this.hide('outside')
    }
  }

  isOpen() {
    return this.element && this.element.style.display === 'block'
  }
}
