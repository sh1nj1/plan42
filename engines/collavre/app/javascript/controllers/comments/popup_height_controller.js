import { Controller } from '@hotwired/stimulus'

const HEIGHT_PROPERTY = '--comments-popup-height'

export default class extends Controller {
  connect() {
    if (typeof ResizeObserver !== 'function') return

    this.body = this.element.ownerDocument.body
    this.observer = new ResizeObserver(() => {
      this.body.style.setProperty(HEIGHT_PROPERTY, `${this.element.offsetHeight}px`)
    })
    this.observer.observe(this.element, { box: 'border-box' })
  }

  disconnect() {
    this.observer?.disconnect()
    this.body?.style.removeProperty(HEIGHT_PROPERTY)
  }
}
