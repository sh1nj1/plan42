import { Controller } from '@hotwired/stimulus'
import { copyTextToClipboard } from '../utils/clipboard'

export default class extends Controller {
  static values = { url: String, copiedLabel: String }

  copy(event) {
    event.preventDefault()
    const button = this.element
    const original = button.textContent
    return copyTextToClipboard(this.urlValue).then(() => {
      if (!this.copiedLabelValue) return
      button.textContent = this.copiedLabelValue
      setTimeout(() => { button.textContent = original }, 2000)
    }).catch(() => {
      window.prompt('', this.urlValue)
    })
  }
}
