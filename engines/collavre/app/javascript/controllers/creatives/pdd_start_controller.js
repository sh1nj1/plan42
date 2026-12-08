import { Controller } from '@hotwired/stimulus'
import csrfFetch from '../../lib/api/csrf_fetch'
import { alertDialog } from '../../lib/utils/dialog'

// The "PDD" button next to a creative's chat button. Starting PDD turns the
// creative into a deck and posts the kickoff messages in its main chat topic,
// so on success the button goes away and that chat opens.
export default class extends Controller {
  static values = { url: String, error: String }

  async start(event) {
    event.preventDefault()
    event.stopPropagation()
    if (this.element.disabled) return

    this.element.disabled = true
    try {
      const response = await csrfFetch(this.urlValue, { method: 'POST', headers: { Accept: 'application/json' } })
      if (response.redirected) {
        // An expired session lands on the sign-in page instead.
        this.redirectTo(response.url)
      } else if (response.ok) {
        this.openChat()
      } else {
        await this.reportFailure(response)
      }
    } catch {
      await this.reportFailure(null)
    }
  }

  redirectTo(url) {
    window.location.href = url
  }

  openChat() {
    const commentsButton = this.element.parentElement?.querySelector('.comments-btn')
    this.element.remove()
    commentsButton?.click()
  }

  async reportFailure(response) {
    this.element.disabled = false
    let message = null
    try {
      message = (await response?.json())?.error
    } catch {
      message = null
    }
    alertDialog(message || this.errorValue)
  }
}
