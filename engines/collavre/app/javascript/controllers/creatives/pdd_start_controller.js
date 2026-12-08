import { Controller } from '@hotwired/stimulus'
import csrfFetch from '../../lib/api/csrf_fetch'
import { alertDialog } from '../../lib/utils/dialog'

// The "PDD" button in the slide view's controls. Starting PDD turns the
// creative into a deck and posts the kickoff messages in its main chat topic,
// so on success the slide view reloads as a deck (with its Approve controls)
// and opens its chat on that topic.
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
        this.openChat(await this.kickoffTopicId(response))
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

  async kickoffTopicId(response) {
    try {
      const topicId = (await response.json())?.topic_id
      return topicId ? String(topicId) : null
    } catch {
      return null
    }
  }

  // Reload the slide view on the same slide, its chat open on the topic
  // holding the kickoff messages rather than whichever topic was left open.
  openChat(topicId) {
    const url = new URL(window.location.href)
    if (topicId) url.searchParams.set('topic_id', topicId)
    else url.searchParams.delete('topic_id')
    this.redirectTo(url.toString())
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
