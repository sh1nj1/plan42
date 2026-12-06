import { Controller } from '@hotwired/stimulus'
import { copyTextToClipboard } from '../utils/clipboard'

export default class extends Controller {
  static values = { url: String, copiedLabel: String }

  copy(event) {
    event.preventDefault()
    const button = this.element
    this.originalLabel ??= button.textContent
    return copyTextToClipboard(this.urlValue).then(() => {
      if (!this.copiedLabelValue) return
      button.textContent = this.copiedLabelValue
      clearTimeout(this.resetTimer)
      this.resetTimer = setTimeout(() => { button.textContent = this.originalLabel }, 2000)
    }).catch(() => {
      window.prompt('', this.urlValue)
    })
  }
}
